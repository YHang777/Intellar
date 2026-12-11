import test from 'node:test';
import assert from 'node:assert/strict';
import express, { type RequestHandler } from 'express';
import type { AddressInfo } from 'node:net';
import { createSharedArRouter, createSharedArPagesRouter } from './shared-ar-sessions.routes';

type Doc = Record<string, unknown>;

function fakeDb(docs: Map<string, Doc>) {
  const ref = (path: string) => ({
    get: async () => ({ exists: docs.has(path), data: () => docs.get(path) }),
    set: async (d: Doc, opts?: { merge?: boolean }) => {
      docs.set(path, opts?.merge ? { ...(docs.get(path) ?? {}), ...d } : { ...d });
    },
  });
  return { collection: (c: string) => ({ doc: (id: string) => ref(`${c}/${id}`) }) };
}

const asUser = (uid: string | null): RequestHandler => (req, res, next) => {
  if (!uid) {
    res.status(401).json({});
    return;
  }
  req.user = { uid, email: null, name: null, adminClaim: false };
  next();
};

function app(docs: Map<string, Doc>, uid: string | null) {
  let n = 0;
  const a = express();
  a.use(express.json({ limit: '2mb' }));
  a.use(
    '/api/shared-ar-sessions',
    createSharedArRouter({
      authorize: asUser(uid),
      db: () => fakeDb(docs) as never,
      newToken: () => `artok${++n}abcdef`,
      publicBaseUrl: 'https://host',
    })
  );
  a.use(createSharedArPagesRouter(() => fakeDb(docs) as never));
  a.use((err: { statusCode?: number }, _q: express.Request, res: express.Response, _n: express.NextFunction) => {
    res.status(err.statusCode ?? 500).json({});
  });
  return a;
}

async function serve(a: express.Express, fn: (base: string) => Promise<void>) {
  const server = a.listen(0);
  try {
    await fn(`http://127.0.0.1:${(server.address() as AddressInfo).port}`);
  } finally {
    server.close();
  }
}

const png = Buffer.concat([Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]), Buffer.alloc(32)]);

const body = {
  sessionId: 'sess1',
  name: 'Living <room>',
  items: [
    { label: 'Plant Stand', kind: 'furniture', x: 0, z: 0, yaw: 0, widthM: 0.4, depthM: 0.4, heightM: 0.9, price: 120, productId: 'p1' },
    { label: 'White Paint Wall', kind: 'wall', x: 1, z: -1, yaw: 0.3, widthM: 0.5, heightM: 0.5, colorHex: '#f5f3ee', colorName: 'White', finishType: 'Paint' },
    { label: 'White Paint Wall', kind: 'wall', x: 1.5, z: -1, yaw: 0.3, widthM: 0.5, heightM: 0.5, colorHex: '#f5f3ee', colorName: 'White', finishType: 'Paint' },
    { label: 'Oak Floor', kind: 'floor', x: 0.5, z: 0.5, yaw: 0, widthM: 0.6, depthM: 0.6, colorHex: '#a0522d', colorName: 'Oak', finishType: 'Wood planks' },
  ],
  session: JSON.stringify({ name: 'Living', items: [], walls: [], planeIds: [] }),
  preview: png.toString('base64'),
};

test('sharing an AR layout returns a stable /a/ link per session', async () => {
  const docs = new Map<string, Doc>();
  await serve(app(docs, 'u1'), async (base) => {
    const post = () =>
      fetch(`${base}/api/shared-ar-sessions`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(body),
      });
    const first = await post();
    assert.equal(first.status, 201);
    const { url, token } = (await first.json()) as { url: string; token: string };
    assert.equal(url, `https://host/a/${token}`);
    const again = await post();
    assert.equal(again.status, 200);
    assert.equal(((await again.json()) as { token: string }).token, token);

    const got = (await (await fetch(`${base}/api/shared-ar-sessions/${token}`)).json()) as Doc;
    assert.equal(got.name, 'Living <room>');
    assert.deepEqual(got.session, { name: 'Living', items: [], walls: [], planeIds: [] });
    assert.equal((got as { ownerUid?: string }).ownerUid, undefined);
  });
});

test('the share page lists pieces, groups finishes and escapes text', async () => {
  const docs = new Map<string, Doc>();
  await serve(app(docs, 'u1'), async (base) => {
    const { token } = (await (
      await fetch(`${base}/api/shared-ar-sessions`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(body),
      })
    ).json()) as { token: string };
    const page = await fetch(`${base}/a/${token}`);
    assert.equal(page.status, 200);
    const html = await page.text();
    assert.match(html, /Living &lt;room&gt;/);
    assert.doesNotMatch(html, /Living <room>/);
    assert.match(html, /Plant Stand/);
    assert.match(html, /40 × 40 × 90 cm/);
    assert.doesNotMatch(html, /× \?/);
    assert.match(html, /RM 120/);
    assert.match(html, /<td class="num">2<\/td><td class="num">0\.50 m²<\/td>/);
    assert.match(html, /<svg class="plan"/);
    assert.match(html, /intellar:\/\/open\/a\//);

    const img = await fetch(`${base}/a/${token}/preview.png`);
    assert.equal(img.status, 200);
    assert.equal(img.headers.get('content-type'), 'image/png');
  });
});

test('signed-out sharing, bad bodies and unknown links are refused', async () => {
  const docs = new Map<string, Doc>();
  await serve(app(docs, null), async (base) => {
    const r = await fetch(`${base}/api/shared-ar-sessions`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(body),
    });
    assert.equal(r.status, 401);
  });
  await serve(app(docs, 'u1'), async (base) => {
    const bad = await fetch(`${base}/api/shared-ar-sessions`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ ...body, session: '{not json' }),
    });
    assert.equal(bad.status, 400);
    assert.equal((await fetch(`${base}/a/missingtoken123`)).status, 404);
    assert.equal((await fetch(`${base}/api/shared-ar-sessions/missingtoken123`)).status, 404);
  });
});
