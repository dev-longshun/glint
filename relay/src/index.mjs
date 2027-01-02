import { createRelayServer, parseMembers } from './server.mjs';

const port = Number(process.env.PORT || 8120);
const host = process.env.HOST || '0.0.0.0';
const dataDir = process.env.DATA_DIR || './data';
const members = parseMembers(process.env.RELAY_MEMBERS || '');

if (members.length === 0) {
  console.error('[glint-relay] RELAY_MEMBERS is empty; refusing to start');
  process.exit(1);
}

const relay = createRelayServer({ port, host, dataDir, members });
relay.listen().then((addr) => {
  console.log(`[glint-relay] listening on ${addr.address}:${addr.port} with ${members.length} members`);
});
