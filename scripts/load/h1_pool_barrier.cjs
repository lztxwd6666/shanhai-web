// Application barrier for one normal response during a client pool close.
module.exports = function h1PoolBarrier() {
  let held;
  let waiter;
  function reply(res, text) {
    res.writeHead(200, {
      'Content-Length': Buffer.byteLength(text),
      'X-Fixture-Socket': String(res.socket.remotePort),
    });
    res.end(text);
  }
  return (req, res) => {
    if (req.url === '/pool-held') {
      held = res;
      if (waiter) {
        reply(waiter, 'request received');
        waiter = undefined;
      }
    } else if (req.url === '/pool-ready') {
      if (held) reply(res, 'request received');
      else waiter = res;
    } else if (req.url === '/pool-release') {
      reply(held, 'completed before reuse');
      held = undefined;
      reply(res, 'released');
    } else if (req.url === '/pool-next') {
      reply(res, 'fresh request');
    } else {
      return false;
    }
    return true;
  };
};
