// Ordinary correlation for a same-origin 303 receipt; no credential headers.
module.exports = function requestIdFixture() {
  const id = 'catalog-ops.42_A';
  const submitted = new Map();
  const received = new Set();
  return (path, method, headers, input, peer, reply) => {
    if (path !== '/correlation-submit' && path !== '/correlation-receipt') return false;
    let body = '';
    input.on('data', chunk => { body += chunk.toString(); });
    input.on('end', () => {
      const { protocol, tunnel, session, streamId, proxied, sni } = peer;
      const before = submitted.get(protocol);
      const common = headers['x-request-id'] === id && headers.accept === 'text/plain' &&
        headers['proxy-authorization'] === undefined && sni === 'localhost' &&
        (!proxied || tunnel !== undefined);
      if (path === '/correlation-submit' && !before && common && method === 'POST' &&
          body === '{"title":"Oak"}' && headers['content-type'] === 'application/json' &&
          headers['content-length'] === '15') {
        submitted.set(protocol, peer);
        reply(303, '', { location: '/correlation-receipt' });
        return;
      }
      const routed = before && (proxied ? tunnel > before.tunnel && session !== before.session :
        protocol === 'h2' && session === before.session && streamId > before.streamId);
      if (path === '/correlation-receipt' && !received.has(protocol) && common && routed &&
          method === 'GET' && body.length === 0 &&
          headers['content-type'] === undefined && headers['content-length'] === undefined) {
        received.add(protocol);
        reply(200, 'correlated receipt: one POST, one GET', {
          'x-request-id': id, 'x-fixture-protocol': protocol,
          'x-fixture-route': proxied ? 'two tunnels' : 'same session',
        });
        return;
      }
      reply(400, 'unexpected correlation exchange', {});
    });
    return true;
  };
};
