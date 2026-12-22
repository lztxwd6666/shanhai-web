// Matched, serial ordinary GETs using two authenticated loopback connections.
const assert = require('node:assert/strict');
const { once } = require('node:events');
const { readFileSync } = require('node:fs');
const https = require('node:https');
const http2 = require('node:http2');
const { setTimeout: delay } = require('node:timers/promises');
const { sample, readComplete, now, expected, SPACING_MS } = require('./hello_h2_latency.cjs');

const PAIRS = 8;
const protocols = ['http1', 'http2'];

function summary(values) {
  assert.ok(values.length > 0 && values.every(Number.isFinite));
  const ordered = [...values].sort((a, b) => a - b);
  const median = (ordered[(ordered.length - 1) >> 1] + ordered[ordered.length >> 1]) / 2;
  return {
    median_ms: +median.toFixed(3),
    min_ms: +ordered[0].toFixed(3),
    max_ms: +ordered.at(-1).toFixed(3),
  };
}

async function pacedPairs(samplers, clock = now, sleep = delay) {
  let previousStart;
  let minSpacing = Infinity;
  async function run(protocol) {
    if (previousStart !== undefined) {
      let remaining;
      while ((remaining = previousStart + SPACING_MS - clock()) > 0) {
        await sleep(Math.ceil(remaining));
      }
    }
    const entry = await samplers[protocol]();
    assert.ok(Number.isFinite(entry.start) && Number.isFinite(entry.body) && entry.body >= 0);
    if (previousStart !== undefined) {
      const interval = entry.start - previousStart;
      assert.ok(interval >= SPACING_MS);
      minSpacing = Math.min(minSpacing, interval);
    }
    previousStart = entry.start;
    return entry.body;
  }
  for (const protocol of protocols) await run(protocol); // warm up once each
  const pairs = [];
  for (let i = 0; i < PAIRS; i++) {
    const order = i % 2 === 0 ? protocols : [...protocols].reverse();
    const pair = {};
    for (const protocol of order) pair[protocol] = await run(protocol);
    pairs.push(pair);
  }
  return summarizePairs(pairs, minSpacing);
}

function summarizePairs(pairs, minSpacing) {
  assert.equal(pairs.length, PAIRS);
  assert.ok(Number.isFinite(minSpacing) && minSpacing >= SPACING_MS);
  for (const pair of pairs) {
    assert.ok(protocols.every(p => Number.isFinite(pair[p]) && pair[p] >= 0));
  }
  return {
    pairs: PAIRS,
    warmup_per_protocol: 1,
    order_counts: { http1_first: PAIRS / 2, http2_first: PAIRS / 2 },
    start_spacing_ms: SPACING_MS,
    min_observed_start_spacing_ms: +minSpacing.toFixed(3),
    ...Object.fromEntries(protocols.map(p => [p, {
      samples: pairs.length,
      response_complete: summary(pairs.map(pair => pair[p])),
    }])),
    paired_h2_minus_h1_ms: summary(pairs.map(pair => pair.http2 - pair.http1)),
  };
}

function tlsInfo(socket, alpn) {
  assert.equal(socket.authorized, true);
  assert.equal(socket.alpnProtocol, alpn);
  const tls = socket.getProtocol();
  const cipher = socket.getCipher().standardName;
  assert.ok(tls && cipher);
  return { tls, cipher };
}

function h1Sampler(port, agent, tlsOptions) {
  let firstSocket;
  let info;
  return {
    info: () => info,
    async sample() {
      const start = now();
      const [request, response] = await new Promise((resolve, reject) => {
        const request = https.get({
          ...tlsOptions, hostname: '127.0.0.1', port, path: '/', agent,
          ALPNProtocols: ['http/1.1'], headers: { Host: 'localhost' },
        }, response => resolve([request, response]));
        request.once('error', reject);
      });
      const socket = response.socket;
      if (firstSocket) {
        assert.equal(socket, firstSocket);
        assert.equal(request.reusedSocket, true);
      } else {
        firstSocket = socket;
        info = tlsInfo(socket, 'http/1.1');
      }
      assert.equal(response.httpVersion, '1.1');
      assert.equal(response.statusCode, 200);
      const { done, body } = await readComplete(response);
      assert.deepEqual(body, expected);
      assert.equal(request.socket, firstSocket);
      assert.deepEqual(tlsInfo(firstSocket, 'http/1.1'), info);
      assert.ok(response.complete);
      return { start, body: done - start };
    },
  };
}

async function main(port) {
  assert.ok(Number.isInteger(port) && port > 0 && port <= 65535);
  const tlsOptions = {
    ca: readFileSync('server/tls/test_fixtures/cert.pem'),
    servername: 'localhost',
    rejectUnauthorized: true,
  };
  const agent = new https.Agent({ keepAlive: true, maxSockets: 1, maxFreeSockets: 1, maxCachedSessions: 0 });
  const session = http2.connect(`https://127.0.0.1:${port}`, tlsOptions);
  try {
    await once(session, 'connect');
    const h2Socket = session.socket;
    const info = tlsInfo(h2Socket, 'h2');
    const h1 = h1Sampler(port, agent, tlsOptions);
    let id = 1;
    const result = await pacedPairs({
      http1: h1.sample,
      async http2() {
        assert.equal(session.socket, h2Socket);
        const entry = await sample(session, id);
        id += 2;
        assert.equal(session.socket, h2Socket);
        assert.deepEqual(tlsInfo(h2Socket, 'h2'), info);
        return entry;
      },
    });
    assert.deepEqual(h1.info(), info);
    console.log(JSON.stringify({
      mode: 'https-paired', node: process.version, node_openssl: process.versions.openssl,
      ...info, alpn: { http1: 'http/1.1', http2: 'h2' },
      sessions: { http1: 1, http2: 1 }, ...result,
    }));
  } finally {
    session.destroy();
    agent.destroy();
  }
}

if (require.main === module) {
  main(Number(process.argv[2])).catch(error => { console.error(error); process.exitCode = 1; });
}
module.exports = { pacedPairs, summarizePairs };
