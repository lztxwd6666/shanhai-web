# shanhai/server

The async runtime side of the framework: accept connections and drive HTTP.

```moonbit nocheck
@server.run(app, config=@server.Config::new(host="127.0.0.1", port=8080))
@server.run_tls(app, "cert.pem", "key.pem", config=@server.Config::new(port=8443))
```

- `Connection` owns one byte buffer, parses heads, reads bodies according to
  framing, and writes responses.
- The driver keeps connections alive per HTTP/1.1 rules and stops on
  `Connection: close`.
- `Transport` abstracts plaintext TCP and TLS so the same driver serves both.
- `Config` carries host, port, max connections, and head limits. The connection
  cap and all three read timeouts must be positive. `run_with` reports invalid
  values as `StartError` before binding. After setting code defaults and applying
  `Config::from_env`, call `config.check_tcp_listener()` to check the effective
  numeric address and limits without binding. For a TCP listen host, use
  numeric IPv4 (e.g. `127.0.0.1`) or bracketed IPv6 (e.g. `[::1]`), not
  a DNS name such as `localhost`. A programmatic port of zero still
  requests an OS-assigned port; the environment override accepts `1..65535`.
  This does not probe port availability or validate a standalone QUIC listener.
  On a plaintext socket, protocol
  detection shares the first request's head deadline.
- `ScriptedTransport` is the in-process byte seam for driver tests:

```moonbit nocheck
let scripted = @server.ScriptedTransport::new(b"GET / HTTP/1.1\r\nHost: a\r\n\r\n")
let transport : &@server.Transport = scripted
let conn = @server.Connection::new(transport)
@server.serve_connection(app, conn, @server.Config::new())
let response = scripted.written()
let closed = scripted.is_closed()
```

`new(input)` feeds the request bytes, `written()` returns the response bytes,
and `is_closed()` observes close propagation. Because `read_some` never blocks,
it covers byte-level protocol behaviour and the `Config::limits` head and body
caps; head, idle, and body timeouts, `max_connections`, `reuse_port`, and
`http2` need a blocking transport or a real port. It is not a `serve_h2` seam.

## HTTP/2 response length

The ordinary HTTP/2 listener fills a missing Content-Length from known
buffered bytes or a sized stream, including the representation metadata
on HEAD (without DATA or a running producer). Unsized streams get no
derived length; 1xx, 204, 205 and 304 have no Content-Length. Explicit
handler-supplied HTTP/2 Content-Length fields keep their existing precedence.
The [curl GET/HEAD check](../examples/h2/README.md#verify-response-length)
compares the default HTTP/1.1 and cleartext HTTP/2 paths on one owned listener.

## Caller-owned raw TCP reads

An existing MoonBit TCP socket can also be passed directly as a
`Transport`. Its bounded read consumes only the requested prefix, retaining
the rest in the socket's reader; a zero-size raw read consumes nothing. The
public `sniff_h2` and `serve_h2_with_prefix` can therefore be used together
without losing a SETTINGS frame or ordinary request coalesced with the
24-byte preface. The default listener's `TcpTransport` wrapper is unchanged.

The focused native check includes a small coalesced request on a real loopback
socket. With an HTTP/2-capable curl installed, enable an additional independent
GET that requires HTTP/2 and the exact catalog receipt:

```sh
SHANHAI_RAW_TCP_INTEROP=1 moon test server/raw_tcp_transport_wbtest.mbt \
  --target native --frozen --deny-warn
```

## Explicit outbound TCP

`TcpTransport::connect_numeric(authority, timeout_ms=...)` makes one plain
TCP connection to a numeric IPv4 or bracketed IPv6 endpoint. It rejects
hostnames, wildcard addresses, and a zero port. If the authority omits its
port, supply a nonzero `default_port` explicitly. `TcpConnectError` separates
invalid settings, expiration of the connect deadline, and connection failure.

The returned `TcpTransport` retains bytes that a bounded read does not hand
back. The caller owns it. The deadline covers connection establishment only;
this API does not resolve hostnames, discover proxies, try other addresses,
negotiate TLS, or pool streams.

For a hostname, `TcpTransport::connect_host_once(host, port=..., timeout_ms=...)`
resolves the first address selected by the OS and tries it once. Its single
deadline covers resolution and connect. The returned transport has the same
ownership and pending-byte behavior; by default it does not try other
addresses or negotiate TLS. The additive optional
`fallback_other_family=true` lets a DNS caller try the first available
opposite-family address only after a failed initial concrete TCP connect.
In this optional DNS mode, both candidates are checked for unspecified,
scoped-unspecified and IPv4-mapped unspecified addresses before dialing.
A concrete IPv4-mapped first result may succeed, but mapped IPv6 cannot
trigger or satisfy an alternate-family attempt. Each returned connection
uses the original port; numeric peers still get one attempt. One deadline covers both resolutions and attempts, without
racing, trying later same-family addresses or exchanging application bytes.
Existing calls omit the option and retain their one-address contract.

## Streaming uploads over HTTP/1.x

Set `streaming=true` on the route and read until `None`. The stream delivers
content bytes, whether the client sends a known length or uses chunked
transfer coding. Reads can split or span transport packets. Do not depend
on one read per client write.

```moonbit nocheck
///|
let app = @web.App::new().try_post(
  "/upload",
  req => {
    guard req.body_stream() is Some(body) else {
      raise @web.HttpError::Internal("missing upload stream")
    }
    let mut count = 0L
    while body.read(max_len=8192) is Some(part) {
      count = count + part.length().to_int64()
    }
    @web.Response::text(count.to_string())
  },
  streaming=true,
  body_limit=8L * 1024L * 1024L,
)
```

The route limit counts decoded bytes. Chunk extensions and trailers have
separate bounds and are not returned as part of the content. Uncaught
read errors become 400 for an incomplete body, 413 for an oversized
upload or 408 when the upload read deadline expires. A handler may return
early; the server then sends its response with `Connection: close` instead
of waiting for the rest of the upload. Read to EOF for connection reuse.

## Serve HTTPS and HTTP/3 on one port

`run_https_with_h3(app, cert_path, key_path, config=...)` and
`run_host_https_with_h3(router, cert_path, key_path, config=...)` are opt-in
entry points that bind TCP HTTPS and UDP HTTP/3 on one numeric IPv4 port.
They require one certificate/key pair covering the served names, no
`reuse_port`, and an available libquiche provider. With port 0, UDP binds to
the port TCP selected, and `on_ready` receives that port. Both providers are
prepared and both sockets are bound before either serves; startup failure does
not fall back to TCP-only. The final dispatched TCP response advertises the
HTTP/3 alternative with `Alt-Svc` while both owners are ready, leaving an
application-supplied `Alt-Svc` field alone. Each transport keeps its own
connection limit, and both drain under the configured shutdown deadline.

Host routing uses the same `HostRouter` lookup on the parsed host or authority
for TCP and HTTP/3, including exact and one-label wildcard precedence. One
certificate covers all routed names; routing does not select certificates by
SNI or change client authentication.

`check_https_h3(cert_path, key_path, config=..., app=...)` or `router=...`
runs the same preparation without binding and returns loaded provider
versions plus whether HTTP/2 was requested and configured. Pass
`on_reload_ready` to receive a `HttpsH3CertificateReload` handle;
`replace(cert_path, key_path)` prepares both providers before publishing one
replacement generation for new connections. Established connections keep
their negotiated certificate, at most one retired generation can remain live,
and shutdown disables replacement. See
[Protocol behavior](../docs/PROTOCOL.md#one-https-origin-on-tcp-and-quic) and
the [HTTP/3 example](../examples/h3/README.md#verify-the-combined-https-and-http3-listener)
for exact boundaries and verification commands.

## Shutdown

Cancelling the task that runs `run`, `run_with`, `run_tls`, or `run_h3` stops
the server gracefully:

- the listening socket closes immediately, so new connects are refused;
- for HTTP/1.x, once the request head has been accepted, its body read,
  `100 Continue`, and dispatch are shielded from shutdown cancellation.
  The response head and any buffered response body are also shielded while
  being written, subject to successful transport writes and the drain deadline;
- an HTTP/1.x streaming producer stays cancellable, even if it declared a
  `Content-Length`. Cancellation can leave fewer bytes than declared; an
  interrupted chunked response does not get a final chunk;
- HTTP/2 sends `GOAWAY(NO_ERROR)` for the streams actually dispatched and waits
  for their responses; a WebSocket sends Close 1001.

`Config::shutdown_timeout_ms(ms)` (or `SHANHAI_SHUTDOWN_TIMEOUT_MS`) bounds the
drain. The default is 30 000 ms; `0` disables the deadline, which is what an
in-process embedding wants. A drain that misses the deadline exits the process
with status 1, so a handler that ignores cancellation cannot keep the process
alive.


## Request-outcome observation

`Config::request_observer(observer)` installs an optional synchronous callback
for every completed request/response. The callback receives one
`@web.RequestOutcome` with bounded safe `verb` and `path` (empty when the head
could not be parsed), `status`, `duration_ms`, an `outcome` classification
(`completed`, `parse_error`, `head_timeout`, `body_timeout`, `body_too_large`,
`header_too_large`, `expectation_failed`), optional `route_pattern`, and
optional `peer`; it never contains body or header text. The HTTP/1.x, HTTP/2,
and HTTP/3 drivers report normal responses (including 404/405/OPTIONS),
streaming responses after their producer finishes, pre-dispatch early responses
(400/408/413/417/431), and H2/H3 request-level rejections. An upgraded response
is reported once when its head is written; takeover bytes are not events.
Observer raises are swallowed and never disturb the response; a slow callback
runs after the response is on the wire and delays only the connection loop.
Observation is off by default. `middleware.logger_observer` and
`observe.request_metrics(registry)` are ready-made adapters.

## Verified outbound TLS transport

`VerifiedClientTlsTransport::connect(host, port~, timeout_ms~, ca_file?)`
connects to an explicit DNS hostname using the standard async TLS client
and either system roots or a supplied PEM trust file. It verifies the
original hostname and sends its SNI, owns both TCP and TLS, and provides the
existing bounded `Transport` operations. The verified WSS loopback uses
this no-ALPN HTTP/1 transport with a local temporary CA. This is a separate
outbound adapter, not a change to the listening server's TLS provider or
a claim about the full TLS version matrix. No unverified or plaintext
fallback mode is exposed. Use `shutdown()` under the caller's deadline for
normal TLS termination, then `Transport::close`; close alone releases TLS
before TCP.

### Observe confirmed local response writes

`Config::response_write_observer((protocol, status, route_pattern) => ...)`
is a separate opt-in from `request_observer`. It reports one locally
confirmed final write for a dispatched response, with the actual emitted
HTTP status and optional registered route pattern. It does not report
pre-dispatch rejections, interim heads, or unconfirmed writes. It never
carries the raw request target, headers, body, or peer address.

For HTTP/1.x it covers the final response framing or successful
close-delimited body writes handed off for normal connection teardown. A
successful takeover reports its HTTP head only, not the takeover bytes.
For HTTP/2 it covers the checked write of the response and END_STREAM; a
fallback response reports its emitted 501. For HTTP/3 it reports the UDP
owner's successful acceptance of the terminal write. None of these is a
peer acknowledgement or proof of delivery. Callbacks are synchronous,
and their errors are contained. When disabled, no callback or separate event
metadata is allocated; drivers still branch on whether the option is set.

The historical request observer and `shanhai_wire_requests_total` behavior
are unchanged. To count confirmed local writes, record a distinct series
such as `shanhai_response_local_writes_total` from this callback, using
fixed protocol labels and status classes. Do not sum the two series or
interpret their ratio as peer delivery. The
[owned TLS report fixture](../examples/h3/README.md#verify-streamed-response-trailers)
checks both observations independently of the received body and trailers.

For separate instrumented provider-backed HTTP/3 root, streamed form, grouped response and sequential preference exchanges, see
[the positive coverage witness and reproduction command](../docs/PERFORMANCE.md#separate-provider-backed-http3-coverage-witness).

## Load nonsecret listener settings

`Config::from_json(text, base~)` validates a JSON object and updates only its
present fields; it neither discovers files nor reads the environment. Existing
base settings, including the bind host and application observers, are otherwise
preserved. The parser accepts up to 8192 UTF-16 code units. Unknown or duplicate
keys and invalid values raise `StartError` without echoing the input.

Apply the result as the base for `Config::from_env` if deployment environment
variables should win. See the [native Hello profile](../examples/hello/configured/README.md)
for the supported fields, runnable service and HTTP check.

On native Linux, use `Config::from_json_file(path, base~)` at startup when
the application has explicitly selected a trusted path. It uses the same
schema, reads at most 8193 bytes to enforce an 8192-byte UTF-8 file limit,
and rejects missing or non-regular files without printing their paths.
It neither watches nor discovers files. Both generated `shanhai.py new`
starters use it via `--config PATH`; verify fresh projects with
`python3 -B scripts/scaffold/verify_listener_profile.py` from the checkout.
