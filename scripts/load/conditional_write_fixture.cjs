// Optimistic catalog update on a fresh resource. The prior ETag is required.
module.exports = function conditionalWrite() {
  const prior = '{"title":"Original","edition":2}';
  const revised = '{"title":"Revised","edition":2}';
  const updated = new Set();
  return (path, method, headers, input, reply) => {
    const route = /^\/conditional-catalog\/(put|patch)$/.exec(path);
    if (!route) return false;
    const saved = updated.has(path);
    if (method === 'GET') {
      reply(200, saved ? revised : prior, saved ? '"edition-3"' : '"edition-2"');
      return true;
    }
    let body = '';
    input.on('data', bytes => { body += bytes.toString(); });
    input.on('end', () => {
      const expected = route[1] === 'put' ? revised : '{"title":"Revised"}';
      const valid = !saved && method === route[1].toUpperCase() &&
        headers['if-match'] === '"edition-2"' &&
        headers['content-type'] === 'application/json' &&
        headers['content-length'] === String(Buffer.byteLength(expected)) &&
        body === expected;
      if (valid) updated.add(path);
      reply(valid ? 200 : 400, valid ? revised : 'unexpected conditional update',
        valid ? '"edition-3"' : '"edition-2"');
    });
    return true;
  };
};
