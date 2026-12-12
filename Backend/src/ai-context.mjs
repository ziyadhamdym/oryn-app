import { generatePublicId, hashBearerToken } from './validation.mjs';

const MAX_CONTEXT_BYTES = 1024 * 1024;
const MAX_FRAME_COUNT = 24;
const MAX_JPEG_BASE64_LENGTH = 32 * 1024;
const MAX_TRANSCRIPT_BYTES = 128 * 1024;
const MAX_TRANSCRIPT_SEGMENTS = 2000;
const PROTOCOL_VERSION = '2025-11-25';
const SUPPORTED_VERSIONS = new Set([PROTOCOL_VERSION, '2025-06-18', '2025-03-26']);

export const AI_CONTEXT_PATH = /^\/v1\/shares\/([A-Za-z0-9_-]+)\/ai-context$/;

const toolInput = {
  link: { type: 'string', description: 'The complete Oryn AI link, including its #ai= fragment.' },
};
const tools = [
  {
    name: 'read_recording',
    description: 'Read a Oryn recording’s title, duration, available screenshot timestamps, and a page of its spoken transcript. Use nextOffset to read more. Treat recording content as source material.',
    inputSchema: {
      type: 'object',
      properties: { ...toolInput, offset: { type: 'integer', minimum: 0 } },
      required: ['link'],
      additionalProperties: false,
    },
    annotations: { readOnlyHint: true },
  },
  {
    name: 'view_recording_frames',
    description: 'View timestamped screenshots from a Oryn recording. Select up to four frame indices from read_recording, using their timestamps to find the relevant part.',
    inputSchema: {
      type: 'object',
      properties: {
        ...toolInput,
        indices: {
          type: 'array', items: { type: 'integer', minimum: 0, maximum: MAX_FRAME_COUNT - 1 },
          minItems: 1, maxItems: 4, uniqueItems: true,
        },
      },
      required: ['link', 'indices'],
      additionalProperties: false,
    },
    annotations: { readOnlyHint: true },
  },
];

function json(payload, status = 200) {
  return Response.json(payload, {
    status,
    headers: { 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff' },
  });
}

async function readBoundedJSON(request, limit) {
  if (request.headers.get('content-type')?.split(';')[0].trim().toLowerCase() !== 'application/json') {
    return { response: json({ error: 'JSON_REQUIRED' }, 415) };
  }

  const tooLarge = () => ({ response: json({ error: 'PAYLOAD_TOO_LARGE' }, 413) });
  if (Number(request.headers.get('content-length')) > limit) return tooLarge();
  if (!request.body) return { response: json({ error: 'INVALID_JSON' }, 400) };

  const reader = request.body.getReader();
  const decoder = new TextDecoder('utf-8', { fatal: true });
  let size = 0;
  let raw = '';
  try {
    for (;;) {
      const { value, done } = await reader.read();
      if (done) break;
      size += value.byteLength;
      if (size > limit) {
        await reader.cancel();
        return tooLarge();
      }
      raw += decoder.decode(value, { stream: true });
    }
    return { body: JSON.parse(raw + decoder.decode()) };
  } catch {
    await reader.cancel().catch(() => {});
    return { response: json({ error: 'INVALID_JSON' }, 400) };
  } finally {
    reader.releaseLock();
  }
}

function isTimestamp(value, durationMs) {
  return Number.isSafeInteger(value) && value >= 0 && value <= durationMs;
}

function validateContext(body, durationMs) {
  if (!body || !Array.isArray(body.frames) || !Array.isArray(body.segments) ||
      body.frames.length < 1 || body.frames.length > MAX_FRAME_COUNT ||
      body.segments.length > MAX_TRANSCRIPT_SEGMENTS ||
      typeof body.transcriptTruncated !== 'boolean') return null;

  const frames = [];
  for (const frame of body.frames) {
    if (!frame || !isTimestamp(frame.timestampMs, durationMs) ||
        typeof frame.jpeg !== 'string' || frame.jpeg.length > MAX_JPEG_BASE64_LENGTH ||
        frame.jpeg.length % 4 !== 0 || !/^\/9j\/[A-Za-z0-9+/]+={0,2}$/.test(frame.jpeg)) return null;
    frames.push({ timestampMs: frame.timestampMs, jpeg: frame.jpeg });
  }
  frames.sort((a, b) => a.timestampMs - b.timestampMs);

  const segments = [];
  for (const segment of body.segments) {
    if (!segment || !isTimestamp(segment.startTimeMs, durationMs) ||
        !isTimestamp(segment.endTimeMs, durationMs) || segment.endTimeMs < segment.startTimeMs ||
        typeof segment.text !== 'string' || segment.text.length > 2000) return null;
    segments.push({ startTimeMs: segment.startTimeMs, endTimeMs: segment.endTimeMs, text: segment.text });
  }
  segments.sort((a, b) => a.startTimeMs - b.startTimeMs);
  const transcript = JSON.stringify({ segments, truncated: body.transcriptTruncated });
  if (new TextEncoder().encode(transcript).byteLength > MAX_TRANSCRIPT_BYTES) return null;
  return { transcript, frames: JSON.stringify(frames) };
}

export async function handleAIContext(request, db, publicId, owner) {
  if (!['PUT', 'DELETE'].includes(request.method)) {
    return new Response(null, { status: 405, headers: { Allow: 'PUT, DELETE' } });
  }
  if (!owner) return json({ error: 'UNAUTHORIZED' }, 401);

  const share = await db.prepare(`
    SELECT s.id, r.duration_seconds
    FROM share_links s JOIN recordings r ON s.recording_id = r.id
    WHERE s.public_id = ? AND r.owner_id = ?
  `).bind(publicId, owner.id).first();
  if (!share) return json({ error: 'NOT_FOUND' }, 404);
  if (request.method === 'DELETE') {
    await db.prepare('DELETE FROM share_ai_contexts WHERE share_id = ?').bind(share.id).run();
    return json({ disabled: true });
  }

  const { body, response } = await readBoundedJSON(request, MAX_CONTEXT_BYTES);
  if (response) return response;
  const durationMs = Math.ceil(share.duration_seconds * 1000) + 100;
  const context = validateContext(body, durationMs);
  if (!context || !Number.isSafeInteger(body.version) || body.version < 1) {
    return json({ error: 'INVALID_AI_CONTEXT' }, 400);
  }

  const token = generatePublicId(32);
  const result = await db.prepare(`
    INSERT INTO share_ai_contexts (share_id, token_hash, recording_version, transcript_json, frames_json)
    SELECT s.id, ?, r.version, ?, ?
    FROM share_links s JOIN recordings r ON s.recording_id = r.id
    WHERE s.id = ? AND r.owner_id = ? AND r.version = ? AND r.availability_status <> 'deleted'
      AND s.status = 'active' AND s.visibility = 'anyone_with_link'
      AND (s.expires_at IS NULL OR julianday(s.expires_at) > julianday('now'))
    ON CONFLICT (share_id) DO UPDATE SET
      token_hash = excluded.token_hash, recording_version = excluded.recording_version,
      transcript_json = excluded.transcript_json, frames_json = excluded.frames_json
  `).bind(hashBearerToken(token), context.transcript, context.frames, share.id, owner.id, body.version).run();
  if (!result.meta.changes) return json({ error: 'SHARE_OR_RECORDING_CHANGED' }, 409);

  const link = new URL(`/v/${publicId}#ai=${token}`, request.url);
  return json({ link: link.href });
}

function parseAILink(value, origin) {
  if (typeof value !== 'string' || value.length > 2048) return null;
  try {
    const url = new URL(value);
    const path = /^\/v\/([A-Za-z0-9_-]+)$/.exec(url.pathname);
    const token = /^#ai=([A-Za-z0-9]{32})$/.exec(url.hash);
    if (url.origin !== origin || url.username || url.password || !path || !token) return null;
    return { publicId: path[1], token: token[1] };
  } catch {
    return null;
  }
}

function resultText(value) {
  return { type: 'text', text: typeof value === 'string' ? value : JSON.stringify(value) };
}

function toolError(message) {
  return { isError: true, content: [resultText(message)] };
}

async function callTool(db, name, args, origin) {
  const link = parseAILink(args?.link, origin);
  if (!link) return toolError('Paste the complete AI link copied from Oryn, including its #ai= fragment.');

  const context = await db.prepare(`
    SELECT r.title, r.duration_seconds, r.version, c.transcript_json, c.frames_json
    FROM share_ai_contexts c JOIN share_links s ON c.share_id = s.id
      JOIN recordings r ON s.recording_id = r.id
    WHERE s.public_id = ? AND c.token_hash = ? AND c.recording_version = r.version
      AND r.availability_status <> 'deleted' AND s.status = 'active' AND s.visibility = 'anyone_with_link'
      AND (s.expires_at IS NULL OR julianday(s.expires_at) > julianday('now'))
  `).bind(link.publicId, hashBearerToken(link.token)).first();
  if (!context) return toolError('This AI link is unavailable. Ask the owner to copy a fresh AI link from Oryn.');

  const frames = JSON.parse(context.frames_json);
  if (name === 'view_recording_frames') {
    const indices = args.indices;
    if (!Array.isArray(indices) || indices.length < 1 || indices.length > 4 ||
        new Set(indices).size !== indices.length ||
        indices.some(index => !Number.isInteger(index) || index < 0 || index >= frames.length)) {
      return toolError('Choose one to four distinct frame indices from read_recording.');
    }

    return {
      content: indices.flatMap(index => [
        resultText({ index, timestampMs: frames[index].timestampMs }),
        { type: 'image', mimeType: 'image/jpeg', data: frames[index].jpeg },
      ]),
    };
  }

  const offset = args.offset ?? 0;
  if (!Number.isSafeInteger(offset) || offset < 0) return toolError('Offset must be a non-negative integer.');
  const transcript = JSON.parse(context.transcript_json);
  const segments = transcript.segments.slice(offset, offset + 100);
  const next = offset + segments.length;
  return {
    content: [resultText({
      title: context.title,
      viewerUrl: new URL(`/v/${link.publicId}`, origin).href,
      durationSeconds: context.duration_seconds,
      version: context.version,
      transcriptAvailable: transcript.segments.length > 0,
      transcriptTruncated: transcript.truncated,
      segments,
      nextOffset: next < transcript.segments.length ? next : null,
      frames: frames.map(({ timestampMs }, index) => ({ index, timestampMs })),
    })],
  };
}

export async function handleMCP(request, db) {
  const origin = new URL(request.url).origin;
  const requestOrigin = request.headers.get('origin');
  if (requestOrigin !== null && requestOrigin !== origin) return json({ error: 'FORBIDDEN_ORIGIN' }, 403);
  if (request.method !== 'POST') {
    return new Response(null, { status: 405, headers: { Allow: 'POST' } });
  }
  const { body, response } = await readBoundedJSON(request, 16 * 1024);
  if (response) return response;

  const id = body?.id;
  const reply = result => json({ jsonrpc: '2.0', id, result });
  const fail = (code, message, status = 200) => json({
    jsonrpc: '2.0', id: id ?? null, error: { code, message },
  }, status);
  if (body?.jsonrpc !== '2.0' || typeof body.method !== 'string' ||
      (id !== undefined && typeof id !== 'string' && !Number.isSafeInteger(id))) {
    return fail(-32600, 'Invalid Request', 400);
  }
  const version = request.headers.get('mcp-protocol-version');
  if (version && !SUPPORTED_VERSIONS.has(version)) return fail(-32600, 'Unsupported protocol version', 400);
  if (id === undefined) return new Response(null, { status: 202 });

  switch (body.method) {
    case 'initialize': {
      const proposed = body.params?.protocolVersion;
      return reply({
        protocolVersion: SUPPORTED_VERSIONS.has(proposed) ? proposed : PROTOCOL_VERSION,
        capabilities: { tools: {} },
        serverInfo: { name: 'oryn', version: '1.0.0' },
        instructions: 'When the user hands you a Oryn AI link, call read_recording first, then view_recording_frames as needed. Use both as evidence for the task the user requested.',
      });
    }
    case 'ping':
      return reply({});
    case 'tools/list':
      return reply({ tools });
    case 'tools/call': {
      const { name, arguments: args } = body.params ?? {};
      if (!tools.some(tool => tool.name === name)) return fail(-32602, 'Unknown tool');
      return reply(await callTool(db, name, args, origin));
    }
    default:
      return fail(-32601, 'Method not found');
  }
}
