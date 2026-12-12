import assert from 'node:assert/strict';
import test from 'node:test';
import worker from '../src/worker.mjs';

test('Download portal, direct DMG route, and release manifest endpoints respond with expected headers', async () => {
  const sampleManifest = JSON.stringify({
    version: '1.0.0',
    buildNumber: 1,
    dmgURL: 'https://oryn.example/download/mac',
    zipURL: 'https://oryn.example/releases/Oryn.zip',
    sha256: 'a'.repeat(64),
    ed25519Signature: 'c2lnbmF0dXJl',
    fileSizeBytes: 1024,
  });

  const ASSETS = {
    async fetch(req) {
      const { pathname } = new URL(req.url);
      if (pathname === '/download.html') {
        return new Response('<!doctype html><title>Download Oryn</title>', {
          status: 200,
          headers: { 'Content-Type': 'text/html; charset=utf-8' },
        });
      }
      if (pathname === '/releases/Oryn.dmg') {
        return new Response(new Uint8Array([1, 2, 3, 4]), { status: 200 });
      }
      if (pathname === '/releases/Oryn.zip') {
        return new Response(new Uint8Array([80, 75, 3, 4]), { status: 200 });
      }
      if (pathname === '/releases/latest.json') {
        return new Response(sampleManifest, { status: 200 });
      }
      if (pathname === '/releases/appcast.xml') {
        return new Response('<rss version="2.0"></rss>', { status: 200 });
      }
      return new Response('Not found', { status: 404 });
    },
  };

  const env = { ASSETS, DB: {} };

  const dlPage = await worker.fetch(new Request('https://oryn.example/download'), env);
  assert.equal(dlPage.status, 200);
  assert.match(await dlPage.text(), /Download Oryn/);

  const dmgRes = await worker.fetch(new Request('https://oryn.example/download/mac'), env);
  assert.equal(dmgRes.status, 200);
  assert.equal(dmgRes.headers.get('content-type'), 'application/x-apple-diskimage');
  assert.match(dmgRes.headers.get('content-disposition') || '', /Oryn\.dmg/);

  const zipRes = await worker.fetch(new Request('https://oryn.example/releases/Oryn.zip'), env);
  assert.equal(zipRes.status, 200);
  assert.equal(zipRes.headers.get('content-type'), 'application/zip');

  const manifestRes = await worker.fetch(new Request('https://oryn.example/v1/releases/latest'), env);
  assert.equal(manifestRes.status, 200);
  assert.equal(manifestRes.headers.get('cache-control'), 'no-store');
  const parsed = await manifestRes.json();
  assert.equal(parsed.version, '1.0.0');

  const appcastRes = await worker.fetch(new Request('https://oryn.example/appcast.xml'), env);
  assert.equal(appcastRes.status, 200);
  assert.match(appcastRes.headers.get('content-type') || '', /application\/xml/);
});
