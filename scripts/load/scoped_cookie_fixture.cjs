// Ordinary synthetic catalog preferences; no auth or external endpoints.
module.exports = function scopedCookie(path, headers, reply) {
  const prefs = {
    '/catalog-cookie/setup': 'theme=light; Path=/catalog-cookie',
    '/catalog-cookie/clear': 'theme=cleared; Path=/catalog-cookie; Max-Age=0',
    '/catalog-default/setup': 'layout=compact',
    '/catalog-cookie/reports/setup': 'theme=dark; Path=/catalog-cookie/reports; Max-Age=2',
  };
  if (Object.hasOwn(prefs, path)) {
    reply('preference saved', { 'set-cookie': prefs[path] });
    return true;
  }
  if (['/catalog-cookie/list', '/catalog-cookie/reports/today',
       '/catalog-cookie/reports-archive', '/catalog-default/list', '/other-cookie'].includes(path)) {
    reply(headers.cookie || '(none)', {});
    return true;
  }
  return false;
};
