// A fresh streaming request followed by an ordinary same-cookie readback.
module.exports = function coldUploadFixture() {
  let hasFirst = false;
  let waiter;
  return (path, method, headers, input, socket, reply) => {
    if (path === '/cold-upload-ready') {
      if (hasFirst) reply(200, 'first cold upload chunk received');
      else waiter = reply;
      return true;
    }
    if (path === '/cold-upload-readback') {
      const ok = method === 'GET' && headers.cookie === 'theme=dark';
      reply(ok ? 200 : 400, ok ? 'cold upload cookie retained' : 'unexpected cookie', {
        'x-fixture-socket': socket,
      });
      return true;
    }
    if (path !== '/cold-upload') return false;
    let body = '';
    input.on('data', bytes => {
      body += bytes.toString();
      if (!hasFirst && body === 'first ') {
        hasFirst = true;
        if (waiter) waiter(200, 'first cold upload chunk received');
      }
    });
    input.on('end', () => {
      const ok = method === 'POST' && body === 'first second' &&
        headers['content-length'] === '12' &&
        headers['content-type'] === 'application/octet-stream' &&
        headers.cookie === undefined && hasFirst;
      reply(ok ? 201 : 400, ok ? 'verified cold upload receipt' : 'unexpected upload', {
        'x-fixture-socket': socket,
        ...(ok ? { 'set-cookie': 'theme=dark; Path=/' } : {}),
      });
    });
    return true;
  };
};
