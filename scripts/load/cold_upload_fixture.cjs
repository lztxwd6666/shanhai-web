// A fresh streaming request followed by an ordinary same-cookie readback.
module.exports = function coldUploadFixture() {
  const firstSeen = new Set();
  const waiters = new Map();
  const uploadsByMode = new Map();
  return (path, method, headers, input, socket, protocol, reply) => {
    const mode = path.startsWith('/unknown-upload') ? 'unknown' : 'cold';
    if (path === '/cold-upload-ready' || path === '/unknown-upload-ready') {
      const body = `first ${mode} upload chunk received`;
      if (firstSeen.has(mode)) reply(200, body);
      else waiters.set(mode, reply);
      return true;
    }
    if (path === '/cold-upload-readback' || path === '/unknown-upload-readback') {
      const ok = method === 'GET' && headers.cookie === 'theme=dark';
      reply(ok ? 200 : 400, ok ? 'cold upload cookie retained' : 'unexpected cookie', {
        'x-fixture-socket': socket,
        'x-fixture-upload-count': String(uploadsByMode.get(mode) ?? 0),
      });
      return true;
    }
    if (path !== '/cold-upload' && path !== '/unknown-upload') return false;
    uploadsByMode.set(mode, (uploadsByMode.get(mode) ?? 0) + 1);
    let body = '';
    input.on('data', bytes => {
      body += bytes.toString();
      if (!firstSeen.has(mode) && body === 'first ') {
        firstSeen.add(mode);
        const waiter = waiters.get(mode);
        if (waiter) {
          waiters.delete(mode);
          waiter(200, `first ${mode} upload chunk received`);
        }
      }
    });
    input.on('end', () => {
      const lengthOK = mode === 'cold' ? headers['content-length'] === '12' :
        headers['content-length'] === undefined &&
        (protocol === 'http/1.1' ? headers['transfer-encoding'] === 'chunked' :
          protocol === 'h2' && headers['transfer-encoding'] === undefined);
      const ok = method === 'POST' && body === 'first second' && lengthOK &&
        headers['content-type'] === 'application/octet-stream' &&
        headers.cookie === undefined && firstSeen.has(mode);
      reply(ok ? 201 : 400, ok ? `verified ${mode} upload receipt` : 'unexpected upload', {
        'x-fixture-socket': socket,
        'x-fixture-protocol': protocol,
        ...(ok ? { 'set-cookie': 'theme=dark; Path=/' } : {}),
      });
    });
    return true;
  };
};
