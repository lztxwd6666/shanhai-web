// A streamed report request followed by a finite report on the same exchange.
module.exports = function exchangeReport() {
  let requests = 0;
  let firstSeen = false;
  let firstControl;
  let release;
  let released = false;
  const first = Buffer.alloc(10240, 0x61);
  const second = Buffer.alloc(10240, 0x62);
  return (path, method, headers, input, peer, reply, start) => {
    if (path === '/exchange-report/first') {
      if (method !== 'GET' || firstControl) reply(400, 'unexpected input receipt');
      else if (firstSeen) reply(200, 'first request piece received');
      else firstControl = reply;
      return true;
    }
    if (path === '/exchange-report/release') {
      if (method !== 'GET' || !release || released) reply(400, 'unexpected report receipt');
      else {
        released = true;
        reply(200, 'first response piece received');
        release();
      }
      return true;
    }
    if (path !== '/exchange-report') return false;
    requests++;
    let body = '';
    input.on('data', bytes => {
      body += bytes.toString();
      if (!firstSeen && body === 'first ') {
        firstSeen = true;
        if (firstControl) {
          firstControl(200, 'first request piece received');
          firstControl = undefined;
        }
      }
    });
    input.on('end', () => {
      if (requests !== 1 || !firstSeen || method !== 'POST' ||
          peer.sni !== 'localhost' || (peer.proxied && peer.tunnel === undefined) || body !== 'first second' ||
          headers['content-length'] !== '12' || headers['transfer-encoding'] !== undefined ||
          headers['content-type'] !== 'text/plain' || headers.accept !== 'text/csv' ||
          headers.authorization !== undefined || headers['proxy-authorization'] !== undefined ||
          headers.cookie !== undefined) {
        reply(400, 'unexpected streamed report exchange');
        return;
      }
      release = start({
        'content-type': 'text/csv',
        'x-fixture-protocol': peer.protocol,
        ...(peer.proxied ? { 'x-fixture-tunnel': 'yes' } : {}),
        'x-fixture-request-count': String(requests),
        trailer: 'x-report-complete',
        ...(peer.protocol === 'h2' ? { 'content-length': String(first.length + second.length) } :
          { 'transfer-encoding': 'chunked' }),
      }, first, second);
    });
    return true;
  };
};
