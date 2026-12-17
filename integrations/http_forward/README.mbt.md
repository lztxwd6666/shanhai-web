# shanhai/integrations/http_forward

An optional native integration between `client` and `server`. Neither package
depends on this one, and selecting it does not change `Client::send`.

`exchange_owned` validates one plain HTTP GET or HEAD before calling
`acquire(proxy_authority)`. The argument is the configured proxy authority,
not the request destination. The callback supplies a new `&@server.Transport`
and transfers its ownership to the exchange. One cooperative deadline covers
acquisition, the request write and the response read. The integration closes
the channel once, on success or failure. If acquisition never returns a
channel, the callback is responsible for cleaning up what it opened.

Use a transport whose `read_some` respects the requested byte maximum, keeps
any excess for a later read, and returns `None` only at EOF. The result has the
same bodyless or fixed-length response scope as `HttpForwardProxy::exchange_once`. Any
bytes already read beyond the response are reported, not interpreted as another
response. The integration never reuses a channel, opens one itself, retries, or falls back.

```mbt check
///|
async test "own one forward exchange using a scripted channel" {
  let proxy = @client.HttpForwardProxy::parse("http://relay.test:3128")
  let channel = @server.ScriptedTransport::new(
    b"HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello",
  )
  let result = @http_forward.exchange_owned(
    proxy,
    @client.Get,
    "http://catalog.test/items",
    acquire=_ => channel,
    max_body_bytes=64,
    timeout_ms=1000,
  )
  assert_eq(result.body, b"hello")
  assert_true(channel.is_closed())
}
```

## Socket ownership

[Repository layering](../../CONVENTIONS.md#2-layering-is-one-directional)
reserves `@async/socket` access for `server`. This integration only knows the
`server.Transport` interface. For a configured numeric proxy,
`server.TcpTransport::connect_numeric` opens one explicit peer and returns the
[buffer-preserving `TcpTransport`](../../server/run.mbt). Call it from `acquire`
with the validated authority and `default_port=80` for plain HTTP, because the
proxy planner omits its default port. `timeout_ms` limits establishment; the
integration's separate deadline also covers the request and response. This
connector has no DNS, proxy discovery, or address fallback. A hostname needs
a separate caller-selected acquisition policy.

```moonbit nocheck
acquire=async fn(proxy_authority) {
  @server.TcpTransport::connect_numeric(
    proxy_authority,
    default_port=80,
    timeout_ms=500,
  )
}
```

The [bare TCP transport implementation](../../server/transport.mbt) does not
preserve excess bytes after a bounded read, so it is not suitable here.
