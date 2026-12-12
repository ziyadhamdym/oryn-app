import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { DatabaseSync } from 'node:sqlite';
import test from 'node:test';
import worker from '../src/worker.mjs';

test('AI links expose transcript and frames only for the authorized share and recording version', async () => {
  const database = new DatabaseSync(':memory:');
  for (const migration of ['0001_init.sql', '0002_ai_context.sql']) {
    database.exec(readFileSync(new URL(`../migrations/${migration}`, import.meta.url), 'utf8'));
  }

  // Match the Worker binding against SQLite so the actual queries and triggers are exercised.
  const DB = {
    prepare(sql) {
      const stmt = database.prepare(sql);
      return {
        bind(...values) {
          return {
            first: () => stmt.get(...values) ?? null,
            run: () => ({ meta: { changes: stmt.run(...values).changes } }),
          };
        },
      };
    },
  };

  const host = 'https://oryn.example';
  const ownerToken = 'Bearer owner-test-token';
  const request = (method, path, body, authorization, headers = {}) => worker.fetch(new Request(host + path, {
    method,
    headers: {
      ...(authorization && { authorization }),
      ...(body !== undefined && { 'content-type': 'application/json' }),
      ...headers,
    },
    ...(body !== undefined && { body: JSON.stringify(body) }),
  }), { DB });
  const rpc = (method, params, headers) => request('POST', '/mcp', { jsonrpc: '2.0', id: 1, method, params }, undefined, headers);

  try {
    const rec = await request('POST', '/v1/recordings', {
      title: 'Login walkthrough',
      providerFileId: 'drive-file',
      playbackUrl: 'https://drive.google.com/file/d/drive-file/preview',
      durationSeconds: 5,
      version: 1,
    }, ownerToken);
    assert.equal(rec.status, 201);
    const { id } = await rec.json();

    const share = await request('POST', `/v1/recordings/${id}/share`, { visibility: 'anyone_with_link' }, ownerToken);
    assert.equal(share.status, 201);
    const { publicId } = await share.json();
    const aiPath = `/v1/shares/${publicId}/ai-context`;
    const frames = [{ timestampMs: 2300, jpeg: '/9j/2Q==' }];
    const segments = [{ startTimeMs: 2000, endTimeMs: 3000, text: 'This is the error.' }];
    const context = { version: 1, frames, segments, transcriptTruncated: false };
    const read = async link => (await (await rpc('tools/call', {
      name: 'read_recording', arguments: { link },
    })).json()).result;
    const publish = async () => {
      const response = await request('PUT', aiPath, context, ownerToken);
      assert.equal(response.status, 200);
      assert.equal(response.headers.get('Cache-Control'), 'no-store');
      return (await response.json()).link;
    };

    assert.equal((await rpc('initialize', { protocolVersion: '2025-11-25' })).status, 200);
    const list = await (await rpc('tools/list')).json();
    assert.deepEqual(list.result.tools.map(tool => tool.name), ['read_recording', 'view_recording_frames']);
    assert.equal((await rpc('tools/list', {}, { origin: 'https://other.example' })).status, 403);
    assert.equal((await request('PUT', aiPath, context)).status, 401);
    assert.equal((await request('PUT', aiPath, context, 'Bearer another-user-token')).status, 404);
    assert.equal((await request('PUT', aiPath, { ...context, version: 2 }, ownerToken)).status, 409);
    assert.equal((await request('PUT', aiPath, { ...context, frames: [] }, ownerToken)).status, 400);
    assert.equal((await request('PUT', aiPath, context, ownerToken, { 'content-length': '1048577' })).status, 413);
    assert.equal((await request('PUT', aiPath, context, ownerToken, { 'content-type': 'video/mp4' })).status, 415);

    const original = await publish();
    assert.equal((await read(`${host}/v/${publicId}`)).isError, true);
    assert.equal((await read(original.replace('oryn.example', 'other.example'))).isError, true);
    const result = JSON.parse((await read(original)).content[0].text);
    assert.equal(result.title, 'Login walkthrough');
    assert.deepEqual(result.segments, segments);
    assert.deepEqual(result.frames, [{ index: 0, timestampMs: 2300 }]);

    const images = await (await rpc('tools/call', {
      name: 'view_recording_frames', arguments: { link: original, indices: [0] },
    })).json();
    assert.deepEqual(images.result.content[1], { type: 'image', mimeType: 'image/jpeg', data: frames[0].jpeg });

    const replacement = await publish();
    assert.equal((await read(original)).isError, true);
    assert.equal((await request('DELETE', aiPath, undefined, ownerToken)).status, 200);
    assert.equal((await read(replacement)).isError, true);

    const beforePrivate = await publish();
    await request('POST', `/v1/recordings/${id}/share`, { visibility: 'private' }, ownerToken);
    await request('POST', `/v1/recordings/${id}/share`, { visibility: 'anyone_with_link' }, ownerToken);
    assert.equal((await read(beforePrivate)).isError, true);

    const beforeEdit = await publish();
    await request('PATCH', `/v1/recordings/${id}`, { version: 2 }, ownerToken);
    assert.equal((await read(beforeEdit)).isError, true);
    assert.equal(database.prepare('SELECT COUNT(*) AS count FROM share_ai_contexts').get().count, 0);
  } finally {
    database.close();
  }
});
