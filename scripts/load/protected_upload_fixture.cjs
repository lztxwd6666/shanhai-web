// One ordinary synthetic protected document upload and public receipt per peer.
module.exports = function protectedUpload() {
  let saved;
  let uploads = 0;
  return (path, method, headers, input, peer, reply) => {
    if (path !== '/protected-upload' && path !== '/protected-upload-receipt') return false;
    const { protocol, sni, proxied, tunnel, connection } = peer;
    const routeOK = sni === 'localhost' && (!proxied || tunnel !== undefined) &&
      headers['proxy-authorization'] === undefined;
    const fields = {
      'x-fixture-protocol': protocol,
      'x-fixture-route': proxied ? 'connect' : 'direct',
      'x-fixture-connection': String(proxied ? tunnel : connection),
    };
    if (path.endsWith('-receipt')) {
      const ok = routeOK && method === 'GET' && headers.authorization === undefined;
      reply(ok ? 200 : 400, ok ? saved || 'unsaved' : 'unexpected receipt', fields);
      return true;
    }
    uploads++;
    const chunks = [];
    input.on('data', part => chunks.push(part));
    input.on('end', () => {
      const body = Buffer.concat(chunks).toString();
      const framed = proxied
        ? headers['content-length'] === undefined &&
          headers['transfer-encoding'] === (protocol === 'http/1.1' ? 'chunked' : undefined)
        : headers['content-length'] === '12' && headers['transfer-encoding'] === undefined;
      const valid = routeOK && uploads === 1 && method === 'POST' && framed &&
        headers.authorization === 'Bearer fixture.upload_v1~=' &&
        headers['content-type'] === 'text/plain' && headers.accept === 'text/plain' &&
        body === 'first second';
      if (!valid) {
        reply(400, 'unexpected upload', fields);
        return;
      }
      saved = body;
      if (proxied) {
        // The streaming API returns the ordinary receipt redirect. The
        // caller, not the upload producer, chooses the following GET.
        reply(303, '', { ...fields, location: '/protected-upload-receipt' });
      } else {
        reply(201, 'protected upload saved', fields);
      }
    });
    return true;
  };
};
