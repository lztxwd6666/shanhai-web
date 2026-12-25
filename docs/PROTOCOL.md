# Protocol behavior

This document records the exact protocol behavior Shanhai implements, version by
version, so a change in behavior is a change in this file.

## Versions

| Version | State |
|---|---|
| HTTP/1.0 | supported: parsed, keep-alive defaults off, no chunked framing emitted (close-delimited), `Transfer-Encoding` stripped from responses |
| HTTP/1.1 | supported: chunked, keep-alive, pipelining |
| HTTP/2 | supported over TLS (ALPN `h2`) and cleartext prior knowledge (h2c): HPACK, multiplexed stream state, flow control, `SETTINGS`/`GOAWAY`/`RST_STREAM` |
| HTTP/3 (QUIC) | supported over QUIC (libquiche transport + HTTP/3/QPACK), verified end to end with `aioquic` on a host that provides `libquiche`; the CI job exits green without it, so a bare runner does not exercise this path; see the roadmap for the Shanhai/transport split |

Support here means the documented paths have tests, not that the full RFC
feature space is implemented. Scripted transports exercise parser and driver
contracts. The [HTTP/1.1 and HTTP/2 smoke](../scripts/load/http2_smoke.py)
checks request-target and HEAD behavior over a persistent HTTP/1.1 socket,
then uses hyper-h2 over cleartext and curl over TLS. The [HTTP/3 smoke](../scripts/load/h3_smoke.py)
requires a real libquiche provider and requires decoded HTTP status and the
complete response, not just received UDP bytes. The
[WebSocket smoke](../scripts/load/ws_smoke.py) exercises plain and compressed
messages with an independent client. A missing provider is a skip, never
interoperability evidence for the deployment.

## HTTP/2

- One port serves HTTP/1.x and HTTP/2: over TLS, ALPN selects; on plaintext, the
  listener sniffs the `PRI * HTTP/2.0` preface. Caller-owned raw TCP
  [bounded reads and preface detection](../server/README.mbt.md#caller-owned-raw-tcp-reads)
  preserve coalesced SETTINGS and request bytes rather than discarding them.
- The response encoder never adds to the HPACK dynamic table, so it cannot
  desync a client's decoder; the decoder supports the full table because every
  browser uses it.
- Receive limits: 64 KiB header block, 32 KiB decoded field list, and the
  `SETTINGS_MAX_FRAME_SIZE` we advertise (16384 by default), which bounds every
  inbound frame. The peer's `SETTINGS_MAX_FRAME_SIZE` is tracked separately and
  governs the frames we send.
- Each stream is dispatched to its own task, so a slow handler does not delay
  another stream's response; frame production runs off the read loop and the
  writes are serialized by a connection write lock. Interleaved frames are
  accepted and buffered, and flow control is enforced per stream.

### HTTP/2 application and flow-control contracts

- A handler sees one joined Cookie field when the peer split it across
  fields. The server also keeps the matched route's captures, extensions and
  direct peer address when it attaches the request body.
- The connection acknowledges non-ACK SETTINGS frames in order, including
  while a request body is arriving. DATA uses both stream and connection
  flow-control credit; padding counts toward the wire window, but is not
  delivered as application body bytes. See [RFC 9113 §§6.1, 6.5 and
  8.2.3](https://www.rfc-editor.org/rfc/rfc9113.html).
- HTTP/2 can answer `100 Continue` before receiving request DATA. The live
  multiplexing test waits for the interim status with and without a declared
  body length. Normal buffered and streaming responses reserve shared
  connection and stream credit under the write lock.
- For ordinary buffered responses and sized streams, the HTTP/2 driver
  derives a missing Content-Length from the representation's known byte
  count. A HEAD sends the same metadata without DATA. Unknown-length
  streams have no derived length; 1xx, 204, 205 and 304 carry no length.
  A handler-supplied Content-Length retains its existing HTTP/2 precedence.
  [Compare ordinary HTTP/1.1 and HTTP/2 GET/HEAD](../examples/h2/README.md#verify-response-length).
- Application-owned `Connection` options can designate additional hop-specific
  response fields ([RFC 9110 §7.6.1](https://www.rfc-editor.org/rfc/rfc9110.html#section-7.6.1)).
  The HTTP/2 and HTTP/3 response encoders omit those nominated fields, matching
  names case-insensitively across all Connection fields. This does not change
  HTTP/1.x behavior, representation framing, Date generation or wrapper cookies.
  Do not nominate end-to-end metadata. The [combined listener check](../examples/h3/README.md#verify-nominated-response-hop-fields)
  verifies the same body and end-to-end receipt over each authenticated protocol.
- Trailers can close an existing request and advance the HPACK table. They
  never become initial header fields. Buffered routes may read the declared
  completion snapshot described below.
- One frame reader keeps bounded state per active request. A later buffered
  request can complete while an earlier upload is still open. Routes that
  opt into streaming can consume HTTP/2 DATA before END_STREAM. The current
  buffer budget is per active stream, and the read timeout is for the
  connection, not for each request. The real-client
  [multiplexing check](../scripts/load/h2_concurrency.py) tests both ordering
  and duplex reads without relying on sleeps between upload parts.

## HTTP/3 request and response scope

Libquiche supplies QUIC, TLS and QPACK. Shanhai translates request metadata,
applies the route's bounded body policy, and dispatches response producers
independently of the UDP loop. Each response worker submits one write at a
time to the loop, which owns native provider calls and flushes accepted writes.
Grouped calls to a single body sink are serialized without promising their
order. Flow-controlled writes retain unsent bytes until the stream can progress. The live test checks an ordinary GET completing
between two SSE events on the same connection, an SSE reconnect, and a buffered
upload under a small flow window. See [RFC 9114 §§4 and 6](https://www.rfc-editor.org/rfc/rfc9114.html).

Ordinary HTTP/3 routes continue to buffer request bodies under their configured
cap. Streaming routes can admit uploads without Content-Length, or with one
unsigned decimal Content-Length within the route's body limit. The handler
reads from `Request::body_stream()`; the UDP loop pulls at most 16 KiB per
demand and confirms EOF only after the transport's Finished event. It enforces
the route cap and checks the declared byte count when present. This limits
each read, not the provider's flow window.
The handler owns the input before it returns a response. If it returns early,
the UDP loop stops the request direction without interrupting the response.
A complete valid declared-length upload exceeding the matched streaming
route's cap returns 413 instead of the unsupported-stream 501 fallback:
the handler is not invoked and the observer reports body_too_large.
[Verify the 64/65-byte wildcard-host case](../examples/h3/README.md#verify-the-streamed-host-body-cap).
Invalid or repeated length declarations are not admitted on the streaming
path. Protocol upgrades are unsupported. Request trailers are exposed only
in the bounded buffered snapshot, not on a streamed payload.

For a resolved POST, PUT, or PATCH with one `Expect: 100-continue` and a
positive declared length within its route cap, a provider with
`quiche_h3_send_additional_headers` can send a separate 100 before the body.
An admitted streaming upload without Content-Length can also get 100 if
the provider reports more frames may follow its request HEADERS. That hint
is not a byte count: the route cap and transport FIN still govern the body.
The owner queues the final non-trailer HEADERS only after the interim head.
The additional-headers and more-frames symbols are optional at startup; an
older provider does not gain a new startup requirement. This does not implement general H3 expectations or
arbitrary informational responses.

With `server.run_host_h3`, the listener uses the normalized request authority
to select one application before resolving its route, for both buffered and
streamed requests. Exact hosts take precedence over explicitly registered
one-label DNS wildcards, then the default app applies. This is application routing, not
certificate selection by SNI or an authorization policy. The configured
certificate must already cover the names used by clients.

On normal shutdown, HTTP/3 stops admitting new connections and freezes the
exclusive request-stream cutoff at one stream ID past the highest admitted
request. Newly delivered headers on already opened lower stream IDs can
still be admitted; no higher stream can move the cutoff. The UDP owner
continues under the configured shutdown deadline and sends GOAWAY when the
provider exposes it.
After admitted work ends, it keeps processing transport events until the peer
closes or a short post-send grace expires. That grace is not a delivery or
acknowledgement guarantee; the deadline can still end unfinished work.

### One HTTPS origin on TCP and QUIC

`server.run_https_with_h3` is opt-in and requires numeric IPv4, one
certificate and key for both providers, and no reuse-port mode. It prepares
both providers and binds TCP and UDP before serving either. With port 0, UDP
binds to the actual TCP port, reported by the optional readiness callback.
The listener adds same-origin Alt-Svc to the final dispatched TLS response
only while both owners are ready. This includes a successful response produced
directly by application middleware. An explicit application field, such as
`Alt-Svc: clear` added after a handler returns, is left alone; the listener
does not append a competing advertisement. This does not add Alt-Svc to
early transport errors. Startup failure does not launch a TCP-only service.
Connection limits apply per listener, not as a combined quota.

`server.run_host_https_with_h3` applies the same listener lifecycle to
an existing `web.HostRouter`. Both listeners select the application from
the parsed HTTP host or authority once, before route lookup. Exact names
win over registered one-label wildcard patterns, and the registry's
default and route-miss behavior are unchanged. The TCP drivers add the
pair's Alt-Svc after dispatch only when the selected application has not
supplied its own value; HTTP/3 gets no automatically added Alt-Svc. Supply
one certificate covering the intended host names. HTTP routing does not
configure SNI, select a certificate or change client authentication.

`server.check_https_h3(cert, key, config~, app~)` (or `router~`) is a
bind-free preflight for the same preparation path. It validates routes and
the listener configuration, prepares and closes both native contexts, and
returns the loaded OpenSSL and libquiche version strings and whether HTTP/2
was requested and configured. This does not verify that either port can bind
or that a peer handshake will negotiate a protocol. It does not change
fallback policy or establish a supported provider version range.

Both managed entry points can supply `on_reload_ready` to receive a live
`HttpsH3CertificateReload` handle. Its `replace(cert, key)` prepares both
contexts from caller-owned immutable PEM paths before publishing one
replacement. It keeps effective HTTP/2 configuration unchanged and does
not change SNI or client authentication. Each TCP handshake or new QUIC
connection selects one generation; established and already selected
connections keep their negotiated state even if a handshake finishes later.
Previous contexts close after their last native connection is freed. A
further replacement must wait until that previous generation is no longer
in use. Shutdown disables replacement. The publication is not a claim
about packet arrival order or peer acknowledgment.

On shutdown, the pair disables new automatic advertisements before draining.
A response already decorated while ready can still carry that header, and
clients can retain an earlier advertisement until its cache lifetime expires.
Application-supplied headers are not removed. The pair closes TCP admission
and drains admitted QUIC work under one configured deadline. The same deadline
starts if either serving owner exits first. This is not a provider
availability, retry, or delivery guarantee.

## Request head

- Request line: `METHOD SP request-target SP HTTP-version CRLF`.
- Accepted versions: `HTTP/1.0`, `HTTP/1.1`. Anything else is a `400`: the
  parser raises `UnsupportedVersion`, and the server maps every non-`TooLarge`
  parse error to `400`.
- The keep-alive default is version-based: persistent for 1.1, non-persistent
  for 1.0 unless `Connection: keep-alive` is present.
- The request target keeps the path and raw query separate. An absolute
  target with an empty path maps to `/`; a slash inside its query is not a
  route segment. `OPTIONS *` addresses the server and does not run the
  resource at `/`. See [RFC 9112 §3.2](https://www.rfc-editor.org/rfc/rfc9112.html#name-request-target).
- Every byte of the method, target, and version is checked to be ASCII; a
  non-ASCII byte is rejected as malformed rather than decoded.
- Header names must match the RFC 9110 token grammar. Header values may carry
  HTAB and visible ASCII / obs-text, but no other control character (RFC 9110
  §5.5). Leading and trailing OWS is stripped from a value.
- An HTTP/1.1 request must carry exactly one valid wire `Host` field even
  when its request target is absolute. For absolute-form, routing takes
  its authority from the target after that field is validated. HTTP/1.0
  may omit it. See [RFC 9112 §§3.2 and 3.2.2](https://www.rfc-editor.org/rfc/rfc9112.html#name-request-target).

### Limits

| Limit | Default | Exceeded by |
|---|---|---|
| head bytes | 16 KiB | `431` |
| header fields | 100 | `431` |
| header line | 8 KiB | `431` |

The parser is a pull parser over a byte prefix. It returns `Incomplete` until a
complete head is present, so the server can feed arbitrary chunks without
tracking a state machine.

Route registrations may set a buffered `body_limit=` (default 2 MiB) and a
JSON decoding `json_limit=` (default 2 MiB). The effective JSON cap is
`min(json_limit, body_limit)` when a body cap is declared; an over-cap JSON
body is answered `413` by the handler's extractor.

## Body framing

- `Content-Length` and `Transfer-Encoding` together are **rejected**. This is
  the request-smuggling ambiguity, not a compatibility case.
- `Transfer-Encoding: chunked` is decoded; any other transfer coding on a
  request is a framing conflict answered `400`.
- A response without either header, when it must be delimited, is chunked to a
  1.1 peer.
- Body size is capped before buffering (`413`).

## Chunked coding

- Chunk size lines are hexadecimal, optional `;ext=value` extensions are
  ignored.
- A chunk must end with CRLF; a missing one is a malformed body.
- The terminating chunk is size 0, followed by a trailer section ending with a
  blank line.
- Decoded size is capped independently of the wire size.

## Responses

- The status line is `HTTP/1.x SP code SP reason CRLF`; the reason phrase defaults
  to the canonical one and may be overridden.
- `Content-Length` is emitted automatically only when it is known and no framing
  header was supplied.
- `HEAD` responses carry the head a `GET` would, with no body.
- 1xx, 204, 205, and 304 responses never carry a body, a `Content-Length`, a
  `Transfer-Encoding`, or a running stream producer. The rule lives in
  `Response::wire_body` and is shared by the HTTP/1.x and HTTP/2 drivers.
- Every response carries `Date` unless a handler supplied one (RFC 9110 §6.6.1).

## Dates

- Always written as IMF-fixdate (`Sun, 06 Nov 1994 08:49:37 GMT`).
- Parsed from IMF-fixdate, RFC 850, and asctime.

## Range requests

- The byte range unit matches ASCII case-insensitively (RFC 9110 §14.1);
  [ordinary HTTP/2 disk-file requests](../files/README.mbt.md#verify-byte-range-unit-spelling-over-http2)
  with `bytes` and `Bytes` both produce the same exact 206.
- A `Range` header lists at most 16 ranges, and the resolved ranges together
  cover at most 4x the representation. A request over either cap is answered
  `416` (the parse returns `None`, and both `files` and `resource` map `None`
  to `416`), so repeated or overlapping ranges cannot amplify into many
  full-file reads (RFC 9110 §14.2).

## Conditional requests

- Order: `If-Match` before `If-Unmodified-Since`; `If-None-Match` before
  `If-Modified-Since`.
- `If-None-Match` uses weak comparison; `If-Match` uses strong comparison, so a
  `W/`-prefixed tag never satisfies it.
- A failed precondition on a safe method is `304`; on an unsafe method it is
  `412`.

## WebSocket

- Handshake requires `GET`, `Upgrade: websocket`, `Connection: upgrade`,
  `Sec-WebSocket-Version: 13`, and a 16-byte base64 key.
- Accept key is `base64(SHA1(client-key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"))`.
- Frames from a client must be masked; frames from a server must not be.
- Reserved bits are rejected unless an extension negotiated them.
- When this build negotiates permessage-deflate, it requires no context takeover
  in both directions. Unsupported extension offers are declined rather than
  interpreted as a different compression mode. See [RFC 7692 §7](https://www.rfc-editor.org/rfc/rfc7692.html#section-7).
- Control frames must be unfragmented and ≤125 bytes.
- Ping is answered with a Pong carrying the same payload.
- A fragmented message is assembled across `Continuation` frames.
- A `Text` message is validated as UTF-8 after reassembly and decompression; an
  invalid one fails the connection with `1007` (RFC 6455 §5.6). `Binary`
  messages are not validated.
- A received `Close` frame is validated (§5.5.1, §7.1.6): empty is legal, a
  one-byte payload is a protocol error, codes `1005`/`1006`/`1015` are refused,
  and the reason must be UTF-8. A protocol error answers `1002`.

## Server-sent events

`sse.response` sends the event-stream media type and optional idle heartbeats.
It does not add a hop-by-hop Connection field. The framework exposes
Last-Event-ID to the handler; the application owns event retention,
authorization and replay. An empty event id resets browser tracking.
See the [HTML EventSource standard](https://html.spec.whatwg.org/multipage/server-sent-events.html)
and the [SSE package guide](../sse/README.mbt.md).

Test long-lived connections and reconnection through the actual load balancer or
reverse proxy. A finite local stream does not verify buffering policy, idle
timeouts or replay durability.

## Shutdown

- On cancellation the server stops accepting new connections. HTTP/2 sends
  `GOAWAY(NO_ERROR)` and drains only the streams already dispatched; a
  WebSocket is closed with code `1001`.
- The drain is bounded by `Config::shutdown_timeout_ms` (default 30000 ms);
  `0` disables the deadline.

## TLS

- TLS is terminated by Shanhai's binding; the HTTP layer is unchanged above it.
- The handshake is pumped from the async loop; the record layer never blocks.
- OpenSSL loads PEM certificate chains and keys; a mismatched pair is rejected
  at startup. When the client offers ALPN but no protocol overlaps, the
  handshake does not silently fall through to HTTP/1.1. An SNI switch retains
  the listener’s client-certificate policy and trust store.

### Verify an HTTP/1.1 upload gated on 100 Continue

From the checkout root with Node.js available:

```sh
moon run server/multipart_interop --target native --frozen --deny-warn -- --expect-continue
```

The independent Node HTTP client sends only the request headers to an owned
loopback listener. It sends the multipart attachment only after the client's
`continue` event, and checks the final 200 and exact receipt. The server
checks both decoded parts, including the exact UTF-8 field and file bytes.

### Buffered request completion trailers

A buffered upload on HTTP/1.1, HTTP/2, or HTTP/3 can declare bounded custom
completion metadata in its initial `Trailer` field. After the full body
and actual protocol terminator, `Request::completed_trailers()` exposes a
separate snapshot in declaration order. Use one to eight distinct
case-insensitive `x-` names of at most 64 ASCII characters each, and send
exactly one value per name (at most 256 printable ASCII characters).
HTTP/1.1 uses chunked framing; HTTP/2 uses terminal request HEADERS;
HTTP/3 waits for the provider's Finished event.

Undeclared or unsupported snapshots are unavailable and the legacy
request processing rules still apply. The snapshot never changes the
initial headers, routing, body framing, or authentication. It is for
non-authoritative completion metadata such as a sender's report row count,
not auth, cache, or representation policy. Streamed and synthetic requests
do not get automatically collected trailers. The bounds apply to wire
collection; a synthetic fixture that uses the explicit attachment hook is
responsible for the values it supplies.

Check the [owned report fixture](../examples/h3/README.md#verify-buffered-request-trailers)
for independently sent trailer sections on all three transports.

### Streamed response trailers

`Response::stream_with_trailers` declares required completion-only custom
`x-` fields for an unknown-length response. Supply one to eight names (at
most 64 ASCII characters each) and a synchronous completion callback with
exactly one printable ASCII value per name (at most 256 bytes each, no edge
spaces). Names are case-insensitive and emitted in declaration order. Use
this for optional-to-the-business-logic metadata such as actual report row
counts, not framing, auth, routing, cache or representation policy. The
trailer section itself is required to complete this opt-in response.

The existing `BodySink` interface is unchanged. In this mode, `end()` only
seals DATA; after the producer returns successfully and its writes complete,
the driver invokes the completion callback once and sends the trailing
fields. A failed producer/write or invalid completion never earns the
successful terminator. For a HEAD or a bodyless status, neither callback
runs and no trailers are declared. Takeover responses cannot use trailers.
TestKit's in-process body capture does not model this wire feature.

- HTTP/1.1 requires `TE: trailers` and uses a chunked terminal trailer
  section; without willingness the server sends a separate 406 before
  starting the producer. HTTP/1.0 returns 501 for a trailer-bearing body.
- HTTP/2 sends a final HEADERS block with END_STREAM and no status field.
- HTTP/3 sends trailer HEADERS with FIN through the UDP owner. It requires
  the optional libquiche `quiche_h3_send_additional_headers` entry point;
  on providers without it the server sends 501 before starting the producer.
  This capability is not required to start the listener or serve an ordinary
  response.

The [dual-transport example](../examples/h3/README.md#verify-streamed-response-trailers)
checks one report independently over HTTPS/1.1, HTTPS/2 and HTTP/3.
