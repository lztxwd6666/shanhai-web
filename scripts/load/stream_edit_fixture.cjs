// A single ordinary catalog record, with observable streaming update chunks.
module.exports = function streamEditFixture() {
  let record;
  const first = new Set();
  const waiters = new Map();
  const offers = {
    PUT: ['{"title":', '{"title":"Oak","stock":2}'],
    PATCH: ['{"stock":', '{"stock":3}'],
  };
  return (path, method, headers, input, reply) => {
    const target = new URL(path, 'https://localhost');
    if (target.pathname === '/stream-edit-ready') {
      const verb = target.searchParams.get('verb');
      if (first.has(verb)) reply(200, 'first edit chunk received');
      else waiters.set(verb, reply);
      return true;
    }
    if (target.pathname !== '/stream-edit/7') return false;
    if (method === 'GET') {
      reply(record ? 200 : 404, record ? JSON.stringify(record) : 'no record');
      return true;
    }
    const offered = offers[method];
    let raw = '';
    input.on('data', chunk => {
      raw += chunk.toString();
      if (offered && raw === offered[0] && !first.has(method)) {
        first.add(method);
        if (waiters.has(method)) {
          waiters.get(method)(200, 'first edit chunk received');
          waiters.delete(method);
        }
      }
    });
    input.on('end', () => {
      const ok = offered && first.has(method) && raw === offered[1] &&
        headers['content-length'] === String(Buffer.byteLength(raw)) &&
        headers['content-type'] === 'application/json' &&
        (method === 'PUT' || record !== undefined);
      if (!ok) {
        reply(400, 'unexpected edit');
        return;
      }
      const value = JSON.parse(raw);
      record = method === 'PUT' ? value : { ...record, ...value };
      reply(200, 'edit saved');
    });
    return true;
  };
};
