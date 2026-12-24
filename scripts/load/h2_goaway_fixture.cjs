// Ordinary graceful shutdown: the old connection keeps the accepted POST
// pending until an independent request arrives on a fresh session.
const { NGHTTP2_NO_ERROR } = require('node:http2').constants;

module.exports = function makeGoawayFixture() {
  let held, watching, announced = false, posts = 0;
  function reply(stream, status, text, fields = {}) {
    stream.respond({
      ':status': status, 'content-length': String(Buffer.byteLength(text)),
      'x-fixture-session': String(stream.session.__id),
      'x-fixture-stream': String(stream.id),
      'x-fixture-protocol': stream.session.alpnProtocol,
      ...fields,
    });
    stream.end(text);
  }
  function announce() {
    if (!held || !watching || announced) return;
    if (held.session !== watching.session) {
      reply(watching, 409, 'both active streams must share a session');
      return;
    }
    announced = true;
    const last = Math.max(held.id, watching.id);
    held.session.goaway(NGHTTP2_NO_ERROR, last);
    reply(watching, 200, 'draining', { 'x-fixture-last-stream': String(last) });
  }
  return function handle(path, method, stream) {
    if (path === '/drain/hold' && method === 'POST') {
      posts++;
      let body = '';
      stream.setEncoding('utf8').on('data', chunk => { body = (body + chunk).slice(0, 8); });
      stream.once('end', () => {
        if (posts !== 1 || body !== 'order') return reply(stream, 409, 'unexpected POST');
        held = stream;
        announce();
      });
    } else if (path === '/drain/notice' && method === 'GET') {
      watching = stream;
      announce();
    } else if (path === '/drain/release' && method === 'GET') {
      if (!announced || held.destroyed || held.closed ||
          held.session === stream.session) {
        reply(stream, 409, 'accepted stream needs a fresh session');
      } else {
        reply(held, 201, 'applied once', { 'x-fixture-posts': String(posts) });
        reply(stream, 200, 'fresh session');
        held = watching = undefined;
        announced = false;
        posts = 0;
      }
    } else return false;
    return true;
  };
};
