const assert = require('node:assert/strict');
const { EventEmitter } = require('node:events');
const { test } = require('node:test');
const {
  MDNS_ADDRESS,
  MDNS_PORT,
  buildMdnsQuery,
  createLanDiscovery,
  encodeDnsName,
  parseMdnsPacket
} = require('../lib/lan-discovery.cjs');

function buildMockMdnsResponse({ instanceName, targetHost, ip, port, ttl = 120 }) {
  const header = Buffer.alloc(12);
  header.writeUInt16BE(0x8400, 2); // QR=1, AA=1
  header.writeUInt16BE(4, 6);      // ANCOUNT=4 (PTR, SRV, A, TXT)

  const makeRR = (name, type, rdata) => {
    const nameBuf = encodeDnsName(name);
    const meta = Buffer.alloc(10);
    meta.writeUInt16BE(type, 0);
    meta.writeUInt16BE(1, 2);
    meta.writeUInt32BE(ttl, 4);
    meta.writeUInt16BE(rdata.length, 8);
    return Buffer.concat([nameBuf, meta, rdata]);
  };

  const ptr = makeRR('_nvstream._tcp.local', 12, encodeDnsName(instanceName));

  const srvMeta = Buffer.alloc(6);
  srvMeta.writeUInt16BE(0, 0);
  srvMeta.writeUInt16BE(0, 2);
  srvMeta.writeUInt16BE(port, 4);
  const srv = makeRR(instanceName, 33, Buffer.concat([srvMeta, encodeDnsName(targetHost)]));

  const ipBytes = Buffer.from(ip.split('.').map(Number));
  const a = makeRR(targetHost, 1, ipBytes);

  const txtEntry = Buffer.from('platform=windows', 'utf8');
  const txt = makeRR(instanceName, 16, Buffer.concat([Buffer.from([txtEntry.length]), txtEntry]));

  return Buffer.concat([header, ptr, srv, a, txt]);
}

class FakeUdpSocket extends EventEmitter {
  constructor() {
    super();
    this.sent = [];
    this.memberships = [];
    this.closed = false;
  }
  bind(_port, cb) { queueMicrotask(() => cb?.()); }
  addMembership(addr) { this.memberships.push(addr); }
  send(buf, offset, length, port, address, cb) {
    this.sent.push({ buf: Buffer.from(buf.subarray(offset, offset + length)), port, address });
    cb?.();
  }
  close() { this.closed = true; }
}

test('buildMdnsQuery builds a valid PTR query and parseMdnsPacket decodes PTR/SRV/A/TXT records', () => {
  const query = buildMdnsQuery();
  assert.equal(query.readUInt16BE(4), 1); // QDCOUNT = 1
  assert.equal(query.readUInt16BE(query.length - 4), 12); // QTYPE = PTR

  const response = buildMockMdnsResponse({
    instanceName: 'STUDIO-PC._nvstream._tcp.local',
    targetHost: 'STUDIO-PC.local',
    ip: '192.168.1.28',
    port: 47989
  });
  const parsed = parseMdnsPacket(response);
  assert.equal(parsed.records.length, 4);
  assert.equal(parsed.records.find(r => r.type === 'PTR').target, 'STUDIO-PC._nvstream._tcp.local');
  assert.equal(parsed.records.find(r => r.type === 'SRV').port, 47989);
  assert.equal(parsed.records.find(r => r.type === 'A').ip, '192.168.1.28');
  assert.equal(parsed.records.find(r => r.type === 'TXT').txt.platform, 'windows');
});

test('parseMdnsPacket safely rejects truncated packets and compression pointer loops', () => {
  assert.equal(parseMdnsPacket(Buffer.from([0, 1, 2])), null);

  // Crafted packet with a self-referential compression pointer at offset 12 (0xc0, 0x0c)
  const loopPacket = Buffer.alloc(16);
  loopPacket.writeUInt16BE(1, 4); // QDCOUNT=1
  loopPacket[12] = 0xc0;
  loopPacket[13] = 0x0c;
  assert.equal(parseMdnsPacket(loopPacket), null);
});

test('createLanDiscovery discovers hosts, sends queries, and expires stale entries', async () => {
  const socket = new FakeUdpSocket();
  let clock = 1000;
  const snapshots = [];

  const discovery = createLanDiscovery({
    createSocket: () => socket,
    queryIntervalMs: 60000,
    hostTtlMs: 5000,
    now: () => clock,
    onChange: (hosts) => snapshots.push(hosts)
  });

  discovery.start();
  await new Promise(r => setImmediate(r));
  assert.deepEqual(socket.memberships, [MDNS_ADDRESS]);
  assert.equal(socket.sent.length, 1);
  assert.equal(socket.sent[0].port, MDNS_PORT);
  assert.equal(socket.sent[0].address, MDNS_ADDRESS);

  const packet = buildMockMdnsResponse({
    instanceName: 'LivingRoom._nvstream._tcp.local',
    targetHost: 'livingroom.local',
    ip: '192.168.1.44',
    port: 47989
  });
  socket.emit('message', packet, { address: '192.168.1.44' });

  const hosts = discovery.getHosts();
  assert.equal(hosts.length, 1);
  assert.equal(hosts[0].name, 'LivingRoom');
  assert.equal(hosts[0].address, '192.168.1.44');
  assert.equal(hosts[0].port, 47989);
  assert.equal(hosts[0].route, 'lan');
  assert.equal(snapshots.length, 1);

  // Advance clock past TTL and refresh -> entry expires.
  clock += 6000;
  discovery.refresh();
  assert.equal(discovery.getHosts().length, 0);
  assert.equal(snapshots.length, 2);

  discovery.stop();
  assert.equal(socket.closed, true);
});

test('createLanDiscovery falls back to fresh ephemeral socket on async UDP 5353 EADDRINUSE error', async () => {
  const sockets = [];
  const discovery = createLanDiscovery({
    createSocket: () => {
      const sock = new FakeUdpSocket();
      const idx = sockets.length;
      sockets.push(sock);
      sock.boundPort = null;
      sock.bind = (port, cb) => {
        sock.boundPort = port;
        if (idx === 0 && port === MDNS_PORT) {
          const err = new Error('bind EADDRINUSE 0.0.0.0:5353');
          err.code = 'EADDRINUSE';
          queueMicrotask(() => sock.emit('error', err));
          return;
        }
        queueMicrotask(() => cb?.());
      };
      return sock;
    },
    queryIntervalMs: 60000
  });

  discovery.start();
  await new Promise(r => setImmediate(r));
  await new Promise(r => setImmediate(r));

  assert.equal(sockets.length, 2);
  assert.equal(sockets[0].boundPort, MDNS_PORT);
  assert.equal(sockets[0].closed, true);
  assert.equal(sockets[1].boundPort, 0);
  assert.equal(sockets[1].closed, false);
  assert.deepEqual(sockets[1].memberships, [MDNS_ADDRESS]);
  assert.equal(sockets[1].sent.length, 1);

  const packet = buildMockMdnsResponse({
    instanceName: 'StudioMac._nvstream._tcp.local',
    targetHost: 'studiomac.local',
    ip: '192.168.1.99',
    port: 47989
  });
  sockets[1].emit('message', packet, { address: '192.168.1.99' });
  assert.equal(discovery.getHosts().length, 1);
  assert.equal(discovery.getHosts()[0].name, 'StudioMac');

  discovery.stop();
  assert.equal(sockets[1].closed, true);
});
