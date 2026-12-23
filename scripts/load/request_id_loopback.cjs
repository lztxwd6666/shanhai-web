// Same-origin receipts with correlation or synthetic origin authentication.
module.exports = function requestIdFixture() {
  const id = 'catalog-ops.42_A';
  const submitted = new Map();
  const received = new Set();
  return (path, method, headers, input, peer, reply) => {
    const match = /^\/(correlation|bearer)-(submit|receipt)$/.exec(path);
    if (!match) return false;
    const [, mode, action] = match;
    const bearer = mode === 'bearer';
    let body = '';
    input.on('data', chunk => { body += chunk.toString(); });
    input.on('end', () => {
      const { protocol, tunnel, session, streamId, proxied, sni } = peer;
      const key = mode + ':' + protocol;
      const before = submitted.get(key);
      const metadata = bearer ? headers.authorization === 'Bearer fixture.origin_42~==' :
        headers['x-request-id'] === id && headers.authorization === undefined;
      const common = metadata && headers.accept === 'text/plain' &&
        headers['proxy-authorization'] === undefined && sni === 'localhost' &&
        (!proxied || tunnel !== undefined);
      if (action === 'submit' && !before && common && method === 'POST' &&
          body === '{"title":"Oak"}' && headers['content-type'] === 'application/json' &&
          headers['content-length'] === '15') {
        submitted.set(key, peer);
        reply(303, '', { location: `/${mode}-receipt` });
        return;
      }
      const routed = before && (proxied ? tunnel > before.tunnel && session !== before.session :
        protocol === 'h2' && session === before.session && streamId > before.streamId);
      if (action === 'receipt' && !received.has(key) && common && routed &&
          method === 'GET' && body.length === 0 &&
          headers['content-type'] === undefined && headers['content-length'] === undefined) {
        received.add(key);
        reply(200, bearer ? 'authenticated receipt: one POST, one GET' : 'correlated receipt: one POST, one GET', {
          ...(bearer ? {} : { 'x-request-id': id }), 'x-fixture-protocol': protocol,
          'x-fixture-route': proxied ? 'two tunnels' : 'same session',
        });
        return;
      }
      reply(400, 'unexpected receipt exchange', {});
    });
    return true;
  };
};
