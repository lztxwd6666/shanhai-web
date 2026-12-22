const assert = require('node:assert/strict');
const { test } = require('node:test');
const { Readable } = require('node:stream');
const { pacedPairs, summarizePairs } = require('./hello_https_paired.cjs');
const { readComplete, expected } = require('./hello_h2_latency.cjs');

test('pairs alternate first protocol with one active request and global pacing', async () => {
  let time = 0;
  let active = 0;
  const order = [];
  const starts = [];
  const sample = (name, duration) => async () => {
    assert.equal(++active, 1);
    order.push(name);
    const start = time;
    starts.push(start);
    await Promise.resolve();
    time += duration;
    active--;
    return { start, body: duration };
  };
  const result = await pacedPairs({
    http1: sample('http1', 4), http2: sample('http2', 2),
  }, () => time, async ms => { time += ms; });
  assert.equal(order.length, 18);
  assert.deepEqual(order.slice(0, 2), ['http1', 'http2']);
  for (let i = 0; i < 8; i++) {
    assert.deepEqual(order.slice(2 + 2 * i, 4 + 2 * i),
      i % 2 ? ['http2', 'http1'] : ['http1', 'http2']);
  }
  assert.ok(starts.slice(1).every((t, i) => t - starts[i] === 50));
  assert.equal(result.min_observed_start_spacing_ms, 50);
  assert.equal(result.http1.samples, 8);
  assert.equal(result.http2.samples, 8);
  assert.deepEqual(result.paired_h2_minus_h1_ms, { median_ms: -2, min_ms: -2, max_ms: -2 });
});

test('within-pair median uses paired differences, not marginal medians', () => {
  const pairs = [1, 2, 3, 4, 5, 6, 100, 101].map((http1, i) => ({
    http1, http2: [9, 2, 3, 4, 5, 6, 7, 8][i],
  }));
  const result = summarizePairs(pairs, 50);
  assert.equal(result.http1.response_complete.median_ms, 4.5);
  assert.equal(result.http2.response_complete.median_ms, 5.5);
  assert.deepEqual(result.paired_h2_minus_h1_ms, { median_ms: 0, min_ms: -93, max_ms: 8 });
  assert.throws(() => summarizePairs(pairs.slice(0, 7), 50));
  assert.throws(() => summarizePairs([{ http1: 1 }, ...pairs.slice(1)], 50));
});

test('shared body reader returns a complete exact response across normal chunks', async () => {
  const response = Readable.from([expected.subarray(0, 5), expected.subarray(5)]);
  const result = await readComplete(response);
  assert.deepEqual(result.body, expected);
  assert.ok(Number.isFinite(result.done));
});
