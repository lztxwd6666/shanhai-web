// One bounded report with two existing display-preference cookies. The
// request deliberately uses the documented non-multiplexed long-jar path.
module.exports = function extendedPreferences() {
  const prefix = 'columns=' + 'c'.repeat(2050) + '; filters=' + 'f'.repeat(2050);
  const expectedBody = Buffer.from('{"report":"' + 'r'.repeat(8179) + '"}');
  let reports = 0;
  return (path, method, headers, input, reply) => {
    if (path !== '/extended-preferences/report') return false;
    if (method === 'GET') {
      const valid = reports === 1 && headers.cookie === prefix + '; theme=dark';
      reply(valid ? 200 : 400, valid ? 'report saved with dark theme' : 'unexpected readback', {});
      return true;
    }
    const parts = [];
    input.on('data', chunk => parts.push(chunk));
    input.on('end', () => {
      reports += 1;
      const valid = reports === 1 && method === 'POST' &&
        headers.cookie === prefix + '; theme=light' &&
        headers['content-type'] === 'application/json' &&
        headers['content-length'] === String(expectedBody.length) &&
        headers.accept === 'text/plain' && Buffer.concat(parts).equals(expectedBody);
      reply(valid ? 201 : 400, valid ? 'accepted exact 8192-byte report' : 'unexpected report', {
        'x-fixture-report-count': String(reports),
        ...(valid ? { 'set-cookie': 'theme=dark' } : {}),
      });
    });
    return true;
  };
};
