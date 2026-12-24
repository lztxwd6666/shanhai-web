// Compare Node's raw :path, not a parsed URL that might normalize the client's mistake.
module.exports = function archiveRedirect(stream, headers) {
  const path = headers[':path'];
  if (headers[':method'] !== 'GET' || !path.startsWith('/archive-reference/')) return false;
  const authority = headers[':authority'];
  if (path === '/archive-reference/latest') {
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
