// A finite ordinary report: release the second piece only after consumer receipt.
module.exports = function streamedReport() {
  const reports = new Map();
  const first = Buffer.alloc(10240, 0x61);
  const second = Buffer.alloc(10240, 0x62);
  return (path, method, headers, peer, reply, start) => {
    const match = /^\/client-report\/(download|received)\?mode=(fixed|chunked|h2|tls-close)(&protected=1)?$/.exec(path);
    if (!match) return false;
    const [, action, mode, protectedReport] = match;
    const key = peer.protocol + ':' + mode + ':' + (peer.forwarded ? 'forward' : protectedReport ? 'protected' : 'public');
    const state = reports.get(key);
    if (action === 'received') {
      if (method === 'GET' && state && !state.released && headers.authorization === undefined &&
          headers['proxy-authorization'] === undefined &&
          (!peer.forwarded || headers.cookie === 'theme=light')) {
        state.released = true;
        reply(200, 'first report piece received');
        state.release();
      } else {
        reply(400, 'unexpected report receipt');
      }
      return true;
    }
    const route = peer.forwarded
      ? peer.routed && !protectedReport && headers.host === peer.authority &&
        headers.accept === undefined && headers.cookie === 'theme=light'
      : peer.sni === 'localhost' && (!peer.proxied || peer.tunnel !== undefined) &&
        headers.accept === 'text/csv' && headers['accept-encoding'] === 'identity' &&
        headers.cookie === undefined;
    const valid = !state && method === 'GET' && route &&
      headers.authorization === (protectedReport ? 'Bearer fixture.report_42~=' : undefined) &&
      headers['proxy-authorization'] === undefined && headers['content-length'] === undefined &&
      ((mode === 'h2') === (peer.protocol === 'h2')) &&
      (mode !== 'tls-close' || (!peer.forwarded && !peer.proxied && peer.protocol === 'http/1.1'));
    if (!valid) {
      reply(400, 'unexpected report request');
      return true;
    }
    const fields = {
      'content-type': 'text/csv',
      'x-fixture-protocol': peer.protocol,
      'x-fixture-route': peer.forwarded ? 'forward' : peer.proxied ? 'connect' : 'direct',
      ...(peer.forwarded ? { 'set-cookie': 'theme=dark; Path=/client-report' } : {}),
      ...(mode === 'tls-close' ? { connection: 'close' } : mode === 'chunked' ?
        { 'transfer-encoding': 'chunked' } : { 'content-length': String(first.length + second.length) }),
      ...(mode === 'chunked' || mode === 'h2' ? { trailer: 'x-report-complete' } : {}),
    };
    reports.set(key, { released: false, release: start(fields, first, second, mode) });
    return true;
  };
};
