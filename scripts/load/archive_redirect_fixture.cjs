// Compare Node's raw :path, not a parsed URL that might normalize the client's mistake.
const spellingRedirects = new WeakSet();
module.exports = function archiveRedirect(stream, headers) {
  const path = headers[':path'];
  if (headers[':method'] !== 'GET' || !path.startsWith('/archive-reference/')) return false;
  const authority = headers[':authority'];
  if (path === '/archive-reference/case-start') {
    if (stream.session.socket.servername === 'localhost' &&
        authority === `localhost:${stream.session.socket.localPort}` && headers['x-request-id'] === 'catalog.edition-42') {
      spellingRedirects.add(stream.session);
    }
    stream.respond({
      ':status': 302,
      location: `https://${authority.toUpperCase()}/archive-reference/case-result`,
    });
  } else if (path === '/archive-reference/case-result') {
    const id = headers['x-request-id'];
    const reused = spellingRedirects.delete(stream.session);
    const valid = reused && authority === authority.toUpperCase() && id === 'catalog.edition-42' &&
      stream.session.socket.servername === 'localhost';
    stream.respond({ ':status': valid ? 200 : 409, 'x-fixture-authority': authority,
      'x-fixture-sni': stream.session.socket.servername || 'none' });
    stream.end(id || 'no request ID');
    return true;
  } else if (path === '/archive-reference/latest') {
    stream.respond({
      ':status': 302,
      location: `https://${authority}/archive-reference/v1/../v2/.//index?link=/old/../guide#toc`,
    });
  } else if (path === '/archive-reference/v2//index?link=/old/../guide') {
    stream.respond({
      ':status': 302,
      location: `//${authority}/archive-reference/year/../%2e/./book?ref=../guide#notes`,
    });
  } else if (path === '/archive-reference/%2e/book?ref=../guide') {
    stream.respond({ ':status': 200 });
    stream.end('archive entry');
    return true;
  } else {
    stream.respond({ ':status': 404 });
  }
  stream.end();
  return true;
};
