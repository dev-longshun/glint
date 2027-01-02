import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { afterEach, beforeEach, test } from 'node:test';
import WebSocket from 'ws';
import { createRelayServer } from '../src/server.mjs';

const MEMBERS = [
  { id: 'longshun', name: 'Longshun', token: 'tok-longshun-test' },
  { id: 'jennie', name: 'Jennie', token: 'tok-jennie-test' },
];

let tmpDir;
let relay;
let baseURL;
let wsURL;

beforeEach(async () => {
  tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'glint-relay-test-'));
  relay = createRelayServer({ port: 0, host: '127.0.0.1', dataDir: tmpDir, members: MEMBERS });
  const addr = await relay.listen();
  baseURL = `http://127.0.0.1:${addr.port}`;
  wsURL = `ws://127.0.0.1:${addr.port}/v1/stream`;
});

afterEach(async () => {
  await relay.close();
  fs.rmSync(tmpDir, { recursive: true, force: true });
});

function auth(token) {
  return { Authorization: `Bearer ${token}` };
}

function openWS(token) {
  return new Promise((resolve, reject) => {
    const ws = new WebSocket(wsURL, { headers: auth(token) });
    const messages = [];
    ws.on('message', (data) => {
      messages.push(JSON.parse(data.toString('utf8')));
    });
    ws.once('open', () => resolve({ ws, messages }));
    ws.once('error', reject);
  });
}

async function waitFor(fn, timeoutMs = 2000) {
  const start = Date.now();
  while (Date.now() - start < timeoutMs) {
    const res = fn();
    if (res) return res;
    await new Promise((r) => setTimeout(r, 20));
  }
  throw new Error('Timed out waiting for condition');
}

test('health, auth rejection, and /v1/me', async () => {
  const health = await fetch(`${baseURL}/health`);
  assert.equal(health.status, 200);
  assert.deepEqual(await health.json(), { ok: true });

  const unauth = await fetch(`${baseURL}/v1/me`);
  assert.equal(unauth.status, 401);

  const meRes = await fetch(`${baseURL}/v1/me`, { headers: auth(MEMBERS[0].token) });
  assert.equal(meRes.status, 200);
  const me = await meRes.json();
  assert.equal(me.member.id, 'longshun');
  assert.equal(me.members.length, 2);
});

test('asset upload dedup and download roundtrip', async () => {
  const payload = Buffer.from('fake-png-binary-content');
  const up1 = await fetch(`${baseURL}/v1/assets`, {
    method: 'POST',
    headers: { ...auth(MEMBERS[0].token), 'X-Filename': encodeURIComponent('截图1.png') },
    body: payload,
  });
  assert.equal(up1.status, 200);
  const meta1 = await up1.json();
  assert.equal(meta1.size, payload.length);

  const up2 = await fetch(`${baseURL}/v1/assets`, {
    method: 'POST',
    headers: { ...auth(MEMBERS[1].token), 'X-Filename': encodeURIComponent('截图1.png') },
    body: payload,
  });
  const meta2 = await up2.json();
  assert.equal(meta2.sha256, meta1.sha256);

  const dl = await fetch(`${baseURL}/v1/assets/${meta1.sha256}`, { headers: auth(MEMBERS[1].token) });
  assert.equal(dl.status, 200);
  assert.deepEqual(Buffer.from(await dl.arrayBuffer()), payload);
  assert.equal(decodeURIComponent(dl.headers.get('x-filename')), '截图1.png');
});

test('task dispatch -> WS push -> colleague marks done -> WS push back + offline catch-up', async () => {
  const jennie = await openWS(MEMBERS[1].token);
  const longshun = await openWS(MEMBERS[0].token);
  await waitFor(() => jennie.messages.find((m) => m.type === 'hello'));
  await waitFor(() => longshun.messages.find((m) => m.type === 'hello'));

  const dRes = await fetch(`${baseURL}/v1/projects/languageLearnByVideo/tasks`, {
    method: 'POST',
    headers: { ...auth(MEMBERS[0].token), 'Content-Type': 'application/json' },
    body: JSON.stringify({
      syncId: 'task-abc-1',
      repo: 'main',
      title: '遮挡背词再来一组',
      status: '待办',
      node: '词汇与词典/刷高频词',
      assignee: 'jennie',
      filename: '548-test.md',
      markdown: '---\nid: 548\ntitle: 遮挡背词再来一组\nproject: {{PROJECT_ROOT}}\n---\n',
      assets: [],
    }),
  });
  assert.equal(dRes.status, 200);
  const dispatched = await dRes.json();
  assert.equal(dispatched.task.rev, 1);

  const jEv = await waitFor(() => jennie.messages.find((m) => m.type === 'task.dispatched'));
  assert.equal(jEv.syncId, 'task-abc-1');
  assert.equal(jEv.actor, 'longshun');

  const doneRes = await fetch(`${baseURL}/v1/projects/languageLearnByVideo/tasks`, {
    method: 'POST',
    headers: { ...auth(MEMBERS[1].token), 'Content-Type': 'application/json' },
    body: JSON.stringify({
      syncId: 'task-abc-1',
      status: '完成',
      title: '遮挡背词再来一组',
      markdown: '---\nid: 548\ntitle: 遮挡背词再来一组\nstatus: 完成\nproject: {{PROJECT_ROOT}}\n---\n',
      expectedRev: 1,
    }),
  });
  assert.equal(doneRes.status, 200);
  const doneBody = await doneRes.json();
  assert.equal(doneBody.task.rev, 2);

  const lEv = await waitFor(() => longshun.messages.find((m) => m.type === 'task.updated'));
  assert.equal(lEv.actor, 'jennie');
  assert.equal(lEv.taskStatus, '完成');

  const catchup = await fetch(`${baseURL}/v1/events?since=0`, { headers: auth(MEMBERS[1].token) });
  const cJson = await catchup.json();
  assert.equal(cJson.events.length, 2);

  jennie.ws.close();
  longshun.ws.close();
});

test('bidirectional map sync computes added/updated nodes and detects conflicts', async () => {
  const jennie = await openWS(MEMBERS[1].token);
  await waitFor(() => jennie.messages.find((m) => m.type === 'hello'));

  const put1 = await fetch(`${baseURL}/v1/projects/languageLearnByVideo/map`, {
    method: 'PUT',
    headers: { ...auth(MEMBERS[0].token), 'Content-Type': 'application/json' },
    body: JSON.stringify({
      baseRev: 0,
      body: '- 播放\n  - 意群字幕：初版\n',
      nodes: { '播放/意群字幕': 'h1' },
    }),
  });
  assert.equal(put1.status, 200);
  const p1 = await put1.json();
  assert.equal(p1.map.rev, 1);
  assert.deepEqual(p1.map.addedNodes, ['播放/意群字幕']);

  const mapEv = await waitFor(() => jennie.messages.find((m) => m.type === 'map.updated'));
  assert.deepEqual(mapEv.addedNodes, ['播放/意群字幕']);

  // Stale baseRev returns 409
  const stale = await fetch(`${baseURL}/v1/projects/languageLearnByVideo/map`, {
    method: 'PUT',
    headers: { ...auth(MEMBERS[1].token), 'Content-Type': 'application/json' },
    body: JSON.stringify({ baseRev: 0, body: 'stale', nodes: {} }),
  });
  assert.equal(stale.status, 409);

  // Colleague updates map with baseRev: 1 -> succeeds (bidirectional)
  const put2 = await fetch(`${baseURL}/v1/projects/languageLearnByVideo/map`, {
    method: 'PUT',
    headers: { ...auth(MEMBERS[1].token), 'Content-Type': 'application/json' },
    body: JSON.stringify({
      baseRev: 1,
      body: '- 播放\n  - 意群字幕：更新\n  - 新功能：测试\n',
      nodes: { '播放/意群字幕': 'h2', '播放/新功能': 'h3' },
    }),
  });
  assert.equal(put2.status, 200);
  const p2 = await put2.json();
  assert.equal(p2.map.rev, 2);
  assert.deepEqual(p2.map.addedNodes, ['播放/新功能']);
  assert.deepEqual(p2.map.updatedNodes, ['播放/意群字幕']);

  jennie.ws.close();
});
