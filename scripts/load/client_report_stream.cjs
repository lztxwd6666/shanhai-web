// A finite ordinary report: release the second piece only after consumer receipt.
module.exports = function streamedReport() {
  const reports = new Map();
  const first = Buffer.alloc(10240, 0x61);
  const second = Buffer.alloc(10240, 0x62);
  return (path, method, headers, peer, reply, start) => {
    const match = /^\/client-report\/(download|received)\?mode=(fixed|chunked|h2)(&protected=1)?$/.exec(path);
    if (!match) return false;
    const [, action, mode, protectedReport] = match;
    const key = peer.protocol + ':' + mode + ':' + (protectedReport ? 'protected' : 'public');
    const state = reports.get(key);
    if (action === 'received') {
      if (method === 'GET' && state && !state.released && headers.authorization === undefined &&
          headers['proxy-authorization'] === undefined) {
        state.released = true;
        reply(200, 'first report piece received');
        state.release();
      } else {
        reply(400, 'unexpected report receipt');
      }
      return true;
    }
    const valid = !state && method === 'GET' && peer.sni === 'localhost' &&
      (!peer.proxied || peer.tunnel !== undefined) &&
      headers.accept === 'text/csv' && headers['accept-encoding'] === 'identity' &&
      headers.authorization === (protectedReport ? 'Bearer fixture.report_42~=' : undefined) &&
      headers['proxy-authorization'] === undefined &&
      headers.cookie === undefined && headers['content-length'] === undefined &&
      ((mode === 'h2') === (peer.protocol === 'h2'));
    if (!valid) {
      reply(400, 'unexpected report request');
      return true;
    }
    const fields = {
      'content-type': 'text/csv',
      'x-fixture-protocol': peer.protocol,
      'x-fixture-route': peer.proxied ? 'connect' : 'direct',
      ...(mode === 'chunked' ? { 'transfer-encoding': 'chunked' } : { 'content-length': String(first.length + second.length) }),
      ...(mode === 'fixed' ? {} : { trailer: 'x-report-complete' }),
    };
    reports.set(key, { released: false, release: start(fields, first, second, mode) });
    return true;
  };
};
