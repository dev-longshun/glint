import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';

const MAX_EVENTS = 5000;
const MAX_ASSET_BYTES = 20 * 1024 * 1024;
const SHA256_RE = /^[a-f0-9]{64}$/;
const SLUG_RE = /^[A-Za-z0-9._-]{1,128}$/;

export function sanitizeFilename(raw) {
  const base = path.basename(String(raw || 'attachment')).replace(/[\r\n\0/\\]/g, '_').trim();
  if (!base || base === '.' || base === '..') return 'attachment';
  return base.slice(0, 128);
}

export function isValidSlug(slug) {
  return typeof slug === 'string' && SLUG_RE.test(slug) && slug !== '.' && slug !== '..';
}

export function diffMapNodes(prevNodes = {}, nextNodes = {}) {
  const addedNodes = [];
  const updatedNodes = [];
  for (const [key, hash] of Object.entries(nextNodes || {})) {
    if (!Object.prototype.hasOwnProperty.call(prevNodes, key)) {
      addedNodes.push(key);
    } else if (prevNodes[key] !== hash) {
      updatedNodes.push(key);
    }
  }
  addedNodes.sort();
  updatedNodes.sort();
  return { addedNodes, updatedNodes };
}

function emptyState() {
  return { nextSeq: 1, projects: {} };
}

function emptyProject() {
  return {
    tasks: {},
    map: {
      rev: 0,
      body: '',
      nodes: {},
      updatedBy: null,
      updatedAt: null,
      addedNodes: [],
      updatedNodes: [],
    },
  };
}

export class RelayStore {
  constructor(dataDir) {
    this.dataDir = dataDir;
    this.assetsDir = path.join(dataDir, 'assets');
    this.stateFile = path.join(dataDir, 'state.json');
    this.eventsFile = path.join(dataDir, 'events.jsonl');
    fs.mkdirSync(this.assetsDir, { recursive: true });
    this.state = this._loadState();
    this.events = this._loadEvents();
  }

  _loadState() {
    if (!fs.existsSync(this.stateFile)) return emptyState();
    try {
      const parsed = JSON.parse(fs.readFileSync(this.stateFile, 'utf8'));
      if (parsed && typeof parsed === 'object' && typeof parsed.nextSeq === 'number' && parsed.projects) {
        return parsed;
      }
    } catch {
      // Corrupt state falls back safely rather than crashing startup.
    }
    return emptyState();
  }

  _saveState() {
    const tmp = `${this.stateFile}.tmp.${process.pid}.${Date.now()}`;
    fs.writeFileSync(tmp, JSON.stringify(this.state, null, 2), { mode: 0o600 });
    fs.renameSync(tmp, this.stateFile);
  }

  _loadEvents() {
    if (!fs.existsSync(this.eventsFile)) return [];
    const lines = fs.readFileSync(this.eventsFile, 'utf8').split('\n').filter(Boolean);
    const out = [];
    for (const line of lines.slice(-MAX_EVENTS)) {
      try {
        out.push(JSON.parse(line));
      } catch {
        // Ignore partial line.
      }
    }
    const maxSeq = out.reduce((m, e) => Math.max(m, e.seq || 0), 0);
    if (this.state.nextSeq <= maxSeq) {
      this.state.nextSeq = maxSeq + 1;
    }
    return out;
  }

  _appendEvent(partial) {
    const event = {
      seq: this.state.nextSeq++,
      ts: new Date().toISOString(),
      ...partial,
    };
    this.events.push(event);
    if (this.events.length > MAX_EVENTS) {
      this.events.splice(0, this.events.length - MAX_EVENTS);
      const body = this.events.map((e) => JSON.stringify(e)).join('\n') + '\n';
      const tmp = `${this.eventsFile}.tmp.${process.pid}.${Date.now()}`;
      fs.writeFileSync(tmp, body, { mode: 0o600 });
      fs.renameSync(tmp, this.eventsFile);
    } else {
      fs.appendFileSync(this.eventsFile, JSON.stringify(event) + '\n', { mode: 0o600 });
    }
    return event;
  }

  _ensureProject(slug) {
    if (!this.state.projects[slug]) {
      this.state.projects[slug] = emptyProject();
    }
    return this.state.projects[slug];
  }

  listProjects() {
    return Object.keys(this.state.projects).sort();
  }

  getLatestSeq() {
    return this.state.nextSeq - 1;
  }

  getEventsSince(sinceSeq = 0) {
    const n = Number.isFinite(sinceSeq) ? sinceSeq : 0;
    return {
      latestSeq: this.getLatestSeq(),
      events: this.events.filter((e) => e.seq > n),
    };
  }

  getTasks(slug) {
    const project = this.state.projects[slug];
    if (!project) return [];
    return Object.values(project.tasks).sort((a, b) => (a.updatedAt < b.updatedAt ? 1 : -1));
  }

  upsertTask(slug, actor, payload) {
    if (!payload || typeof payload.syncId !== 'string' || !payload.syncId.trim()) {
      return { error: 'missing_sync_id', status: 400 };
    }
    if (typeof payload.markdown !== 'string') {
      return { error: 'missing_markdown', status: 400 };
    }
    const syncId = payload.syncId.trim();
    const project = this._ensureProject(slug);
    const existing = project.tasks[syncId];

    if (existing && payload.expectedRev != null && payload.expectedRev < existing.rev) {
      return {
        conflict: true,
        status: 409,
        task: existing,
      };
    }

    const now = new Date().toISOString();
    const nextRev = existing ? existing.rev + 1 : 1;
    const isNew = !existing;
    const assigneeChanged = existing && payload.assignee && payload.assignee !== existing.assignee;
    const originBy = existing ? existing.originBy : (payload.originBy || actor);

    const record = {
      syncId,
      project: slug,
      repo: payload.repo === 'marketing' ? 'marketing' : 'main',
      title: typeof payload.title === 'string' ? payload.title : (existing?.title || ''),
      status: typeof payload.status === 'string' ? payload.status : (existing?.status || ''),
      node: typeof payload.node === 'string' ? payload.node : (existing?.node || null),
      originBy,
      assignee: typeof payload.assignee === 'string' ? payload.assignee : (existing?.assignee || null),
      filename: payload.filename ? sanitizeFilename(payload.filename) : (existing?.filename || `${syncId}.md`),
      markdown: payload.markdown,
      assets: Array.isArray(payload.assets) ? payload.assets.filter((a) => a && SHA256_RE.test(a.sha256)).map((a) => ({
        sha256: a.sha256,
        filename: sanitizeFilename(a.filename),
      })) : (existing?.assets || []),
      rev: nextRev,
      updatedBy: actor,
      updatedAt: now,
      createdAt: existing?.createdAt || now,
    };

    project.tasks[syncId] = record;
    const eventType = (isNew || assigneeChanged) ? 'task.dispatched' : 'task.updated';
    const event = this._appendEvent({
      type: eventType,
      project: slug,
      actor,
      syncId,
      rev: nextRev,
      title: record.title,
      taskStatus: record.status,
      node: record.node,
      assignee: record.assignee,
      originBy: record.originBy,
    });
    this._saveState();
    return { task: record, event };
  }

  getMap(slug) {
    const project = this.state.projects[slug];
    if (!project) return emptyProject().map;
    return project.map;
  }

  putMap(slug, actor, payload) {
    if (!payload || typeof payload.body !== 'string') {
      return { error: 'missing_body', status: 400 };
    }
    const project = this._ensureProject(slug);
    const current = project.map;

    if (payload.baseRev != null && payload.baseRev < current.rev) {
      return {
        conflict: true,
        status: 409,
        currentRev: current.rev,
        body: current.body,
        nodes: current.nodes,
        updatedBy: current.updatedBy,
        updatedAt: current.updatedAt,
      };
    }

    const nextNodes = (payload.nodes && typeof payload.nodes === 'object' && !Array.isArray(payload.nodes))
      ? payload.nodes
      : {};
    const { addedNodes, updatedNodes } = diffMapNodes(current.nodes, nextNodes);
    const now = new Date().toISOString();
    const nextRev = current.rev + 1;

    const record = {
      rev: nextRev,
      body: payload.body,
      nodes: nextNodes,
      updatedBy: actor,
      updatedAt: now,
      addedNodes,
      updatedNodes,
    };
    project.map = record;
    const event = this._appendEvent({
      type: 'map.updated',
      project: slug,
      actor,
      rev: nextRev,
      addedNodes,
      updatedNodes,
    });
    this._saveState();
    return { map: record, event };
  }

  saveAsset(buffer, filenameRaw, contentType = 'application/octet-stream') {
    if (!Buffer.isBuffer(buffer) || buffer.length === 0) {
      return { error: 'empty_asset', status: 400 };
    }
    if (buffer.length > MAX_ASSET_BYTES) {
      return { error: 'asset_too_large', status: 413 };
    }
    const sha256 = crypto.createHash('sha256').update(buffer).digest('hex');
    const filename = sanitizeFilename(filenameRaw);
    const filePath = path.join(this.assetsDir, sha256);
    const metaPath = path.join(this.assetsDir, `${sha256}.json`);

    if (!fs.existsSync(filePath)) {
      const tmp = `${filePath}.tmp.${process.pid}.${Date.now()}`;
      fs.writeFileSync(tmp, buffer, { mode: 0o600 });
      fs.renameSync(tmp, filePath);
    }
    const meta = {
      sha256,
      filename,
      contentType: String(contentType || 'application/octet-stream').slice(0, 128),
      size: buffer.length,
    };
    if (!fs.existsSync(metaPath)) {
      fs.writeFileSync(metaPath, JSON.stringify(meta), { mode: 0o600 });
    }
    return meta;
  }

  getAsset(sha256) {
    if (!SHA256_RE.test(sha256)) return null;
    const filePath = path.join(this.assetsDir, sha256);
    const metaPath = path.join(this.assetsDir, `${sha256}.json`);
    if (!fs.existsSync(filePath)) return null;
    let meta = { sha256, filename: sha256, contentType: 'application/octet-stream' };
    if (fs.existsSync(metaPath)) {
      try {
        meta = { ...meta, ...JSON.parse(fs.readFileSync(metaPath, 'utf8')) };
      } catch {
        // Use default metadata.
      }
    }
    return { filePath, meta };
  }
}

export { MAX_ASSET_BYTES };
