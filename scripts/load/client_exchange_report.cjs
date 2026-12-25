// A streamed report request followed by a finite report on the same exchange.
module.exports = function exchangeReport() {
  const open = exchangeReportRoute('/exchange-report', undefined);
  const protectedReport = exchangeReportRoute('/exchange-report-protected', 'Bearer report.v1+/=');
  const forwarded = exchangeReportRoute('/exchange-report-forward', undefined, true);
  const closeDelimited = exchangeReportRoute('/exchange-report-close', undefined, false, true);
  return (...args) => open(...args) || protectedReport(...args) || forwarded(...args) || closeDelimited(...args);
};

function exchangeReportRoute(endpoint, bearer, forward = false, closeDelimited = false) {
  let requests = 0;
  let firstSeen = false;
  let firstControl;
  let release;
  let released = false;
  const first = Buffer.alloc(10240, 0x61);
  const second = Buffer.alloc(10240, 0x62);
  return (path, method, headers, input, peer, reply, start) => {
    if (path === endpoint + '/first') {
      if (method !== 'GET' || headers.authorization !== undefined ||
          headers['proxy-authorization'] !== undefined || firstControl) reply(400, 'unexpected input receipt');
      else if (firstSeen) reply(200, 'first request piece received');
      else firstControl = reply;
      return true;
    }
    if (path === endpoint + '/release') {
      if (method !== 'GET' || headers.authorization !== undefined ||
          headers['proxy-authorization'] !== undefined || !release || released) reply(400, 'unexpected report receipt');
      else {
        released = true;
        reply(200, 'first response piece received');
        release();
      }
      return true;
    }
    if (path !== (forward ? endpoint + '?batch=7' : endpoint)) return false;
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
          (closeDelimited && (peer.protocol !== 'http/1.1' || peer.forwarded)) ||
          (forward
            ? !peer.forwarded || !peer.routed || headers.host !== peer.authority
            : peer.sni !== 'localhost' || (peer.proxied && peer.tunnel === undefined)) ||
          body !== 'first second' ||
          headers['content-length'] !== '12' || headers['transfer-encoding'] !== undefined ||
          headers['content-type'] !== 'text/plain' || headers.accept !== (forward ? undefined : 'text/csv') ||
          headers.authorization !== bearer || headers['proxy-authorization'] !== undefined ||
          headers.cookie !== undefined) {
        reply(400, 'unexpected streamed report exchange');
        return;
      }
      release = start({
        'content-type': 'text/csv',
        'x-fixture-protocol': peer.protocol,
        ...(forward ? { 'x-fixture-forwarded': 'yes' } : {}),
        ...(bearer ? { 'x-fixture-protected': 'yes' } : {}),
        ...(peer.proxied ? { 'x-fixture-tunnel': 'yes' } : {}),
        'x-fixture-request-count': String(requests),
        ...(closeDelimited ? { connection: 'close' } : {
          trailer: 'x-report-complete',
          ...(peer.protocol === 'h2' ? { 'content-length': String(first.length + second.length) } :
            { 'transfer-encoding': 'chunked' }),
        }),
      }, first, second, closeDelimited);
    });
    return true;
  };
}
