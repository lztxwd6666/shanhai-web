import fs from 'node:fs';
import http2 from 'node:http2';
import assert from 'node:assert/strict';
const config = {key: fs.readFileSync(process.argv[2]), cert: fs.readFileSync(process.argv[3])};
const make = label => {
  const server = http2.createSecureServer(config);
  if (process.env.SHANHAI_H2_SHORT === '1') {
    server.on('connection', () => console.error(label, 'TCP accepted', Date.now()));
    server.on('secureConnection', () => console.error(label, 'TLS ready', Date.now()));
  }
  let ordinal = 0;
  const ids = new WeakMap();
  server.on('session', s => ids.set(s, ++ordinal));
  server.on('stream', (s, h) => {
    assert.ok(['GET','HEAD'].includes(h[':method']));
    const path = h[':path'];
    assert.ok(['/large', '/drain', '/wait', '/idle', '/complete', '/assign-cookie', '/with-cookie'].includes(path));
    console.log(JSON.stringify({label, session: ids.get(s.session), stream: s.id, path, verb: h[':method']}));
    if (path === '/assign-cookie') {
      assert.equal(h.cookie, undefined);
      s.respond({':status': 200, 'content-length': '0',
        'set-cookie': 'catalog=summer; Secure; Path=/'}, {endStream: true});
      return;
    }
    if (path === '/with-cookie') {
      assert.equal(h.cookie, 'catalog=summer');
      s.respond({':status': 200, 'content-length': '0'}, {endStream: true});
      return;
    }
    if (path === '/complete') {
      setTimeout(() => {
        s.respond({':status': 200, 'content-length': '0'}, {endStream: true});
      }, 120);
      return;
    }
    if (path === '/idle') {
      const session = s.session;
      s.respond({':status': 200, 'content-length': '0'}, {endStream: true});
      setTimeout(() => session.destroy(), 40);
      return;
    }
    if (path === '/wait') return; // Client cancels an ordinary slow response.
    if (path === '/drain') {
      const session = s.session;
      const streamID = s.id;
      s.respond({':status': 200, 'content-length': '0'}, {endStream: true});
      session.goaway(0, streamID);
      return;
    }
    if (h[':method'] === 'GET') {
      // Normal connection receive-window adjustments before and after DATA.
      const session = s.session;
      session.setLocalWindowSize(131070);
      s.once('finish', () => {
        if (!session.destroyed) session.setLocalWindowSize(196605);
      });
    }
    s.respond({':status': 200, 'content-length': '2200000', 'x-catalog-edition': 'nightly'});
    s.end(h[':method'] === 'HEAD' ? undefined : Buffer.alloc(2200000, 'x'));
  });
  return server;
};
const listen = s => new Promise(resolve => s.listen(0, '127.0.0.1', () => resolve(s.address().port)));
console.log((await Promise.all([listen(make('origin')), listen(make('other'))])).join(' '));
