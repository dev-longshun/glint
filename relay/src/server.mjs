import crypto from 'node:crypto';
import fs from 'node:fs';
import http from 'node:http';
import { WebSocketServer } from 'ws';
import { MAX_ASSET_BYTES, RelayStore, isValidSlug } from './store.mjs';

export function parseMembers(raw) {
  const members = [];
  for (const entry of String(raw || '').split(',')) {
    const trimmed = entry.trim();
    if (!trimmed) continue;
    const parts = trimmed.split(':');
    if (parts.length < 3) continue;
    const id = parts[0].trim();
    const name = parts[1].trim();
    const token = parts.slice(2).join(':').trim();
    if (id && name && token) {
      members.push({ id, name, token });
    }
  }
  return members;
}

function timingSafeEqualString(a, b) {
  const ba = Buffer.from(String(a));
  const bb = Buffer.from(String(b));
  if (ba.length !== bb.length) return false;
  return crypto.timingSafeEqual(ba, bb);
}

function sendJSON(res, status, data) {
  const body = JSON.stringify(data);
  res.writeHead(status, {
    'Content-Type': 'application/json; charset=utf-8',
    'Content-Length': Buffer.byteLength(body),
  });
  res.end(body);
}

function readRawBody(req, maxBytes) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let total = 0;
    req.on('data', (chunk) => {
      total += chunk.length;
      if (total > maxBytes) {
        req.destroy();
        reject(Object.assign(new Error('payload_too_large'), { status: 413 }));
        return;
      }
      chunks.push(chunk);
    });
    req.on('end', () => resolve(Buffer.concat(chunks)));
    req.on('error', reject);
  });
}

async function readJSONBody(req, maxBytes = 2 * 1024 * 1024) {
  const raw = await readRawBody(req, maxBytes);
  if (raw.length === 0) return {};
  try {
    return JSON.parse(raw.toString('utf8'));
  } catch {
    throw Object.assign(new Error('invalid_json'), { status: 400 });
  }
}

export function createRelayServer({ port = 8120, host = '0.0.0.0', dataDir = './data', members = [] } = {}) {
  const store = new RelayStore(dataDir);
  const publicMembers = members.map(({ id, name }) => ({ id, name }));
  const sockets = new Set();

  function authenticate(req) {
    const header = req.headers.authorization || '';
    const match = /^Bearer\s+(.+)$/i.exec(header.trim());
    if (!match) return null;
    const token = match[1].trim();
    for (const m of members) {
      if (timingSafeEqualString(m.token, token)) return m;
    }
    return null;
  }

  function broadcast(event, excludeMemberId) {
    const payload = JSON.stringify(event);
    for (const client of sockets) {
      if (client.readyState !== 1) continue;
      if (excludeMemberId && client._memberId === excludeMemberId) continue;
      try {
        client.send(payload);
      } catch {
        // Dead socket will be cleaned up on close/ping.
      }
    }
  }

  const server = http.createServer(async (req, res) => {
    try {
      const url = new URL(req.url || '/', 'http://localhost');
      const pathname = url.pathname;
      const method = req.method || 'GET';

      if (method === 'GET' && pathname === '/health') {
        return sendJSON(res, 200, { ok: true });
      }

      const member = authenticate(req);
      if (!member) {
        return sendJSON(res, 401, { error: 'unauthorized' });
      }

      if (method === 'GET' && pathname === '/v1/me') {
        return sendJSON(res, 200, {
          member: { id: member.id, name: member.name },
          members: publicMembers,
          projects: store.listProjects(),
          latestSeq: store.getLatestSeq(),
        });
      }

      if (method === 'GET' && pathname === '/v1/events') {
        const since = Number(url.searchParams.get('since') || '0');
        return sendJSON(res, 200, store.getEventsSince(since));
      }

      if (method === 'POST' && pathname === '/v1/assets') {
        const raw = await readRawBody(req, MAX_ASSET_BYTES);
        const filename = req.headers['x-filename'] ? decodeURIComponent(String(req.headers['x-filename'])) : 'attachment';
        const contentType = req.headers['content-type'] || 'application/octet-stream';
        const saved = store.saveAsset(raw, filename, contentType);
        if (saved.error) return sendJSON(res, saved.status || 400, { error: saved.error });
        return sendJSON(res, 200, saved);
      }

      const assetMatch = /^\/v1\/assets\/([a-f0-9]{64})$/.exec(pathname);
      if (method === 'GET' && assetMatch) {
        const found = store.getAsset(assetMatch[1]);
        if (!found) return sendJSON(res, 404, { error: 'not_found' });
        const stat = fs.statSync(found.filePath);
        res.writeHead(200, {
          'Content-Type': found.meta.contentType || 'application/octet-stream',
          'Content-Length': stat.size,
          'X-Filename': encodeURIComponent(found.meta.filename || assetMatch[1]),
          'Cache-Control': 'private, max-age=31536000, immutable',
        });
        fs.createReadStream(found.filePath).pipe(res);
        return;
      }

      const tasksMatch = /^\/v1\/projects\/([^/]+)\/tasks$/.exec(pathname);
      if (tasksMatch) {
        const slug = decodeURIComponent(tasksMatch[1]);
        if (!isValidSlug(slug)) return sendJSON(res, 400, { error: 'invalid_project_slug' });
        if (method === 'GET') {
          return sendJSON(res, 200, { tasks: store.getTasks(slug) });
        }
        if (method === 'POST') {
          const body = await readJSONBody(req);
          const result = store.upsertTask(slug, member.id, body);
          if (result.error) return sendJSON(res, result.status || 400, { error: result.error });
          if (result.conflict) return sendJSON(res, 409, { error: 'conflict', task: result.task });
          broadcast(result.event, member.id);
          return sendJSON(res, 200, result);
        }
      }

      const mapMatch = /^\/v1\/projects\/([^/]+)\/map$/.exec(pathname);
      if (mapMatch) {
        const slug = decodeURIComponent(mapMatch[1]);
        if (!isValidSlug(slug)) return sendJSON(res, 400, { error: 'invalid_project_slug' });
        if (method === 'GET') {
          return sendJSON(res, 200, store.getMap(slug));
        }
        if (method === 'PUT') {
          const body = await readJSONBody(req);
          const result = store.putMap(slug, member.id, body);
          if (result.error) return sendJSON(res, result.status || 400, { error: result.error });
          if (result.conflict) {
            return sendJSON(res, 409, {
              error: 'conflict',
              currentRev: result.currentRev,
              body: result.body,
              nodes: result.nodes,
              updatedBy: result.updatedBy,
              updatedAt: result.updatedAt,
            });
          }
          broadcast(result.event, member.id);
          return sendJSON(res, 200, result);
        }
      }

      return sendJSON(res, 404, { error: 'not_found' });
    } catch (err) {
      const status = err?.status || 500;
      const code = err?.message || 'internal_error';
      if (!res.headersSent) sendJSON(res, status, { error: code });
    }
  });

  const wss = new WebSocketServer({ noServer: true });

  server.on('upgrade', (req, socket, head) => {
    const url = new URL(req.url || '/', 'http://localhost');
    if (url.pathname !== '/v1/stream') {
      socket.write('HTTP/1.1 404 Not Found\r\n\r\n');
      socket.destroy();
      return;
    }
    const member = authenticate(req);
    if (!member) {
      socket.write('HTTP/1.1 401 Unauthorized\r\n\r\n');
      socket.destroy();
      return;
    }
    wss.handleUpgrade(req, socket, head, (ws) => {
      wss.emit('connection', ws, member);
    });
  });

  wss.on('connection', (ws, member) => {
    ws._memberId = member.id;
    ws._isAlive = true;
    sockets.add(ws);
    ws.on('pong', () => { ws._isAlive = true; });
    ws.on('close', () => { sockets.delete(ws); });
    ws.on('error', () => { sockets.delete(ws); });
    ws.send(JSON.stringify({
      type: 'hello',
      member: { id: member.id, name: member.name },
      latestSeq: store.getLatestSeq(),
    }));
  });

  const heartbeat = setInterval(() => {
    for (const ws of sockets) {
      if (!ws._isAlive) {
        sockets.delete(ws);
        ws.terminate();
        continue;
      }
      ws._isAlive = false;
      try { ws.ping(); } catch { /* ignore */ }
    }
  }, 30_000);
  heartbeat.unref?.();

  server.on('close', () => {
    clearInterval(heartbeat);
    for (const ws of sockets) {
      try { ws.close(); } catch { /* ignore */ }
    }
    sockets.clear();
  });

  return {
    server,
    wss,
    store,
    listen() {
      return new Promise((resolve) => {
        server.listen(port, host, () => resolve(server.address()));
      });
    },
    close() {
      return new Promise((resolve, reject) => {
        clearInterval(heartbeat);
        for (const ws of sockets) {
          try { ws.terminate(); } catch { /* ignore */ }
        }
        server.close((err) => (err ? reject(err) : resolve()));
      });
    },
  };
}
