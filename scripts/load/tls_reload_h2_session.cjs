// Independent Node client for a positive, owned loopback mTLS lifecycle check.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const http2 = require('node:http2');
const { once } = require('node:events');
const { createInterface } = require('node:readline');
const { X509Certificate } = require('node:crypto');

const [port, mode = 'default'] = process.argv.slice(2);
assert.ok(['default', 'sni', 'sni-tls12', 'shutdown', 'shutdown-active', 'both'].includes(mode));
const rotateSni = mode === 'sni' || mode === 'sni-tls12';
const name = rotateSni ? 'alt.fixture.test' : 'fixture.test';
const authority = `https://127.0.0.1:${port}`;
const defaultPath = 'server/tls/test_fixtures/cert.pem';
const certPath = rotateSni ? 'server/tls/test_fixtures/alt_cert.pem' : defaultPath;
const options = {
  ca: fs.readFileSync('trusted.pem'),
  cert: fs.readFileSync('member.pem'), key: fs.readFileSync('member.key'),
  rejectUnauthorized: true,
};
const active = mode === 'shutdown-active';
const shutdown = active || mode === 'shutdown';
const version = shutdown ? 'TLSv1.3' : mode === 'sni-tls12' ? 'TLSv1.2' : null;
if (version) {
  options.minVersion = version;
  options.maxVersion = version;
}
const configured = path => new X509Certificate(fs.readFileSync(path)).raw;

async function open(host = name) {
  const session = http2.connect(authority, { ...options, servername: host });
  try {
    await once(session, 'connect');
    assert.equal(session.alpnProtocol, 'h2');
    assert.equal(session.socket.authorized, true);
    if (version) assert.equal(session.socket.getProtocol(), version);
    return session;
  } catch (error) {
    session.destroy();
    throw error;
  }
}

async function check(session, expectedStream, host = name, path = '/') {
  const stream = session.request({ ':authority': host, ':path': path });
  let status;
  stream.once('response', headers => { status = headers[':status']; });
  const chunks = [];
  for await (const chunk of stream) chunks.push(chunk);
  assert.equal(stream.id, expectedStream);
  assert.equal(status, 200);
  assert.equal(Buffer.concat(chunks).toString('utf8'), 'hello over TLS');
}

async function checkShutdown() {
  const session = await open();
  try {
    assert.deepEqual(session.socket.getPeerCertificate().raw, configured(certPath));
    if (!active) await check(session, 1);
    const closed = once(session, 'close');
    const goaway = once(session, 'goaway');
    const response = active
      ? check(session, 1, name, '/_fixture/drain').then(() => null, error => error)
      : null;
    if (!active) fs.writeFileSync('first-h2-ready', 'ready\n');
    const result = await Promise.race([goaway, closed.then(() => null)]);
    assert.ok(result, 'HTTP/2 session closed without GOAWAY');
    const [code, lastStream] = result;
    assert.equal(code, http2.constants.NGHTTP2_NO_ERROR);
    assert.equal(lastStream, 1);
    if (active) {
      fs.writeFileSync('h2-goaway-observed', 'verified\n');
      const error = await response;
      if (error) throw error;
    }
    await closed;
    fs.writeFileSync('h2-goaway-verified', 'verified\n');
    console.log(active
      ? 'mTLS HTTP/2: active stream 1 completed with the exact response after GOAWAY(NO_ERROR)'
      : 'mTLS HTTP/2: idle TLS 1.3 session received GOAWAY(NO_ERROR) covering stream 1');
  } finally {
    session.destroy();
  }
}

async function checkBoth() {
  const sessions = [];
  try {
    for (const [host, path] of [
      ['fixture.test', defaultPath],
      ['alt.fixture.test', 'server/tls/test_fixtures/alt_cert.pem'],
    ]) {
      const session = await open(host);
      const socket = session.socket;
      const leaf = configured(path);
      sessions.push({ host, path, session, socket, leaf });
      assert.deepEqual(socket.getPeerCertificate().raw, leaf);
      await check(session, 1, host);
    }
    const input = createInterface({ input: process.stdin });
    try {
      const command = once(input, 'line');
      fs.writeFileSync('first-h2-ready', 'ready\n');
      assert.deepEqual(await command, ['reload']);
    } finally {
      input.close();
    }
    for (const { host, path, session, socket, leaf } of sessions) {
      const next = configured(path);
      assert.notDeepEqual(next, leaf);
      await check(session, 3, host);
      assert.equal(session.socket, socket);
      assert.deepEqual(socket.getPeerCertificate().raw, leaf);
      const fresh = await open(host);
      try {
        assert.deepEqual(fresh.socket.getPeerCertificate().raw, next);
        await check(fresh, 1, host);
      } finally {
        fresh.destroy();
      }
    }
  } finally {
    for (const { session } of sessions) session.destroy();
  }
  console.log('mTLS HTTP/2: both retained and fresh sessions verified paired rotation');
}

async function main() {
  if (mode === 'both') return checkBoth();
  if (shutdown) return checkShutdown();
  const originalDefault = configured(defaultPath);
  const old = await open();
  try {
    const socket = old.socket;
    const leaf = configured(certPath);
    assert.deepEqual(socket.getPeerCertificate().raw, leaf);
    await check(old, 1);
    const input = createInterface({ input: process.stdin });
    try {
      const command = once(input, 'line');
      fs.writeFileSync('first-h2-ready', 'ready\n');
      assert.deepEqual(await command, ['reload']);
    } finally {
      input.close();
    }
    const next = configured(certPath);
    assert.notDeepEqual(next, leaf);
    await check(old, 3);
    assert.equal(old.socket, socket);
    if (version) assert.equal(socket.getProtocol(), version);
    assert.deepEqual(socket.getPeerCertificate().raw, leaf);
    const fresh = await open();
    try {
      assert.deepEqual(fresh.socket.getPeerCertificate().raw, next);
      await check(fresh, 1);
    } finally {
      fresh.destroy();
    }
  } finally {
    old.destroy();
  }
  if (rotateSni) {
    assert.deepEqual(configured(defaultPath), originalDefault);
    const defaultSession = await open('fixture.test');
    try {
      assert.deepEqual(defaultSession.socket.getPeerCertificate().raw, originalDefault);
      await check(defaultSession, 1, 'fixture.test');
    } finally {
      defaultSession.destroy();
    }
  }
  const label = rotateSni ? "SNI-only" : "default";
  const selected = version ? ` over ${version}` : "";
  console.log(`mTLS HTTP/2: retained and fresh sessions verified ${label} rotation${selected}`);
}

main().catch(error => {
  console.error(error);
  process.exitCode = 1;
});
