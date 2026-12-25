// Same-origin receipts with correlation or synthetic origin authentication.
module.exports = function requestIdFixture() {
  const id = 'catalog-ops.42_A';
  const submitted = new Map();
  const received = new Set();
  const trace = '00-0123456789abcdef0123456789abcdef-0123456789abcdef-01';
  const traceStarts = new Map();
  const traceReceipts = new Set();
  return (path, method, headers, input, peer, reply) => {
    if (['/trace-catalog/alias', '/trace-catalog/receipt', '/trace-catalog/head',
         '/trace-catalog/foreign', '/trace-catalog/foreign-target'].includes(path)) {
      let bodyBytes = 0;
      input.on('data', piece => { bodyBytes += piece.length; });
      input.on('end', () => {
        const { protocol, tunnel, session, proxied, sni } = peer;
        const common = proxied && tunnel !== undefined && sni === 'localhost' &&
          bodyBytes === 0 &&
          headers.traceparent === trace && headers.accept === 'text/plain' &&
          headers.authorization === undefined && headers['proxy-authorization'] === undefined;
        const before = traceStarts.get(protocol);
        if (path.endsWith('/alias') && common && method === 'GET' && !before) {
          traceStarts.set(protocol, peer);
          reply(302, '', { location: '/trace-catalog/receipt' });
        } else if (path.endsWith('/receipt') && common && method === 'GET' && before &&
            !traceReceipts.has(protocol) && tunnel > before.tunnel && session !== before.session) {
          traceReceipts.add(protocol);
          reply(200, 'traced catalog receipt', {
            'x-fixture-traceparent': trace,
            'x-fixture-protocol': protocol,
            'x-fixture-route': 'two tunnels',
          });
        } else if (path.endsWith('/head') && common && method === 'HEAD') {
          reply(200, '', { 'x-fixture-traceparent': trace, 'x-fixture-protocol': protocol });
        } else if (path.endsWith('/foreign') && common && method === 'GET' && peer.otherOrigin) {
          // The destination is a second owned loopback TLS listener. The
          // configured CONNECT client must refuse before following it.
          reply(302, '', { location: peer.otherOrigin + '/trace-catalog/foreign-target' });
        } else {
          reply(400, 'unexpected trace receipt', {});
        }
      });
      return true;
    }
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
