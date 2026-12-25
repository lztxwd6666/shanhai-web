# shanhai/client

An HTTP client with connection reuse, redirects, and cookies.

```moonbit nocheck
let client = Client::new()
defer client.close()
let response = client.send(
  Request::new(verb="GET", url="https://example.com/")
)
println(response.status)
println(response.text())
```

## What it adds over the transport

The standard library's `ClientConnection` sends one request and exposes the
socket. A service needs three things on top of that:

| Concern | Behaviour |
|---|---|
| Pooling | an idle keep-alive connection is keyed by origin and reused; at most `max_idle_per_host` are kept |
| Redirects | `301`/`302`/`303`/`307`/`308` followed up to five times, with the [method rules](#redirects) below |
| Cookies | `Set-Cookie` stored per host and sent back on later requests |

A response that says `Connection: close` is not pooled. The legacy native
transport also retires a connection once an ordinary response body is
delimited by socket EOF, even if the peer did not send a close header.
HEAD, 204 and 304 instead end at their response head; a complete fixed or
chunked body can keep a persistent connection. The independent local
fixture reads a close-delimited HTTP/1.0 catalog snapshot, makes one
non-idempotent POST on a fresh socket, then reuses that HTTP/1.1 socket
for bodyless metadata, conditional and framed readback requests.

```sh
python3 -B scripts/load/client_eof_pool_smoke.py
```

On a transport
I/O error during an attempt, the client can retry **once** on a fresh
connection for an idempotent method (`GET`, `HEAD`, `PUT`, `DELETE`,
`OPTIONS`, `TRACE`). That can recover from a server closing an idle pooled
connection. The client does not transport-retry a `POST`; following a
redirect is a separate operation.

Timeout and response-size variants share the original client's idle pool.
Calling `close()` clears the shared pool; a later request opens a fresh
connection.

The independent loopback fixture also warms both negotiated HTTPS pools
(HTTP/1.1 and HTTP/2) through shared option variants. After one variant
calls `close()`, the surviving variants reopen both connections with new
peer-observed identities:

```sh
python3 -B scripts/load/client_default_loopback.py --filter 'default HTTPS close through an option*'
```

## Limits and deadlines

| Option | Default | Meaning |
|---|---|---|
| `timeout_ms(ms)` | 30,000 | per-attempt deadline covering connect, send, and body read |
| `max_body_bytes(n)` | 16 MiB | response body cap, enforced on every chunk including a chunked body |

A response over `max_body_bytes` raises `ClientError::BodyTooLarge`; a request
that exceeds the deadline raises `ClientError::Timeout`. Both are final — neither
is retried.

For a deadline during a partially received response, this independent
[finite catalog witness](../docs/PERFORMANCE.md#default-verified-client-response-body-deadline)
checks exact timeout, no extra request, disposal of the timed HTTP/1.1
socket, and cancellation of just the timed HTTP/2 stream. A later ordinary
GET returns a verified recovery receipt.

```sh
python3 -B scripts/load/client_body_deadline_smoke.py
```

Closing a Client clears its idle pool. An HTTP/1.1 request already in flight
may finish normally, but its connection cannot refill the closed pool. A later
explicit request can create a fresh connection. An HTTP/2 startup already in
progress at close can finish its initiating request on an unshared session;
that session is retired instead of entering the pool.

HTTP/2 startup and the idle liveness check coordinate requests for the same
pool key (origin and TLS roots). They do not block requests on another
origin's existing session. The independent Node fixture checks that a GET
reuses one warm HTTP/2 session while a distinct origin is still in TLS startup.
The warm-origin and close-during-startup checks each own a separate one-shot
startup gate, so running them together does not consume a shared fixture:

```sh
python3 -B scripts/load/client_default_loopback.py --filter 'default HTTP2 reuses a warm origin*'
```

## Default HTTP/2 multiplexing, streaming upload, and proxy auth

For eligible direct `https` requests (verified system or custom PEM trust,
no configured proxy, a supported bounded request shape for GET/HEAD/POST/PUT/
PATCH/DELETE/OPTIONS, and absent or valid stored Cookie of at most 4096 UTF-8
bytes), `Client::send` shares one verified HTTP/2
connection per origin and trust key. Concurrent calls multiplex streams on that
connection. Its first peer frame must be a non-ACK connection SETTINGS.
The peer's `SETTINGS_MAX_CONCURRENT_STREAMS` bounds active streams,
`SETTINGS_INITIAL_WINDOW_SIZE` and `WINDOW_UPDATE` credit both upload and
response flow, and `SETTINGS_MAX_FRAME_SIZE` bounds DATA frames. The driver
handles PING/ACK, GOAWAY draining (new requests use a fresh connection),
RST_STREAM, response trailers, timeouts/cancellation (a cancelled stream sends
RST_STREAM and does not leak its slot), and idle reuse with a bounded PING
probe so a delayed GOAWAY or server close replaces the pooled session. A
non-idempotent POST is never retried after it is sent; an idempotent GET/HEAD
may retry once on a fresh connection after a closed/goaway transport failure.

On a connection-level [GOAWAY](https://www.rfc-editor.org/rfc/rfc9113.html#section-6.8),
streams above the peer's cutoff are excluded. Streams at or below it can still
finish on the old connection even when another call opens a replacement. The
retired connection's TLS lease lives until its final stream, pending borrower
and reader have left. The peer's error code is distinct from the stream cutoff. To run the independent
Node check with a pending POST and a fresh GET:

```sh
python3 -B scripts/load/client_default_loopback.py --filter 'default HTTP/2 graceful GOAWAY preserves*'
```

For ordinary default requests the existing host-keyed cookie jar is consulted
on each dispatch, and the response's Set-Cookie updates that jar for subsequent
requests. The pooled session itself does not own a cookie. The independent
Node fixture verifies a light display preference, changes it to dark with
a buffered POST, and reads the new preference; all four requests reuse one
verified H2 session (or one negotiated H1 connection when available).
The sequential H2 path sends the same preference on fresh connections.
Cookie scope and expiry limitations are unchanged; valid longer jar headers
keep their existing non-multiplexed path. A nonempty buffered HTTPS/2 write
on that path uses a private flow-controlled exchange rather than requiring
the entire body to fit the peer's initial stream credit. The prior serial
peer-header and initial-stream-slot checks still apply; there is no new pool
entry or write retry. The independent H2-only peer accepts an 8 KiB report
with 4 KiB initial credit and two existing display preferences plus a theme
cookie (over 4096 bytes combined); the changed theme is read back on a fresh
connection. The same report and cookie readback reuse the H1 TLS connection.
Streaming uploads retain their existing cookie eligibility boundary.

```sh
python3 -B scripts/load/client_default_loopback.py --filter 'default extended preferences buffered report*'
```

```sh
python3 -B scripts/load/client_default_loopback.py --filter 'default preference cookie*'
```

On plain HTTP/1.1, the transport can return parsed cookies instead of raw
`Set-Cookie` fields. The default host jar still honors the `Secure` flag
and an explicit `Max-Age=0`. The direct-HTTP example saves two display
preferences, removes one, and checks the remaining Cookie header at the server:

```sh
python3 -B scripts/load/client_default_loopback.py --filter 'direct plain HTTP keeps only remaining preferences*'
```

The same loopback check includes a preference POST returning 303 with an
updated cookie. The redirect target sees a bodyless GET with the new
preference on the same verified HTTP/2 session, and a subsequent GET sees it
too. The independent peer checks the method, upload bytes and stream IDs.

When the peer negotiates HTTP/1.1, the default client sends on that same
verified connection and reuses it when the response permits. The focused
loopback example verifies two GETs over exactly one TLS handshake. The
HTTP/1.1 connection-count and HTTP/2 multiplexing-count tests use dedicated
Node listeners so unrelated tests cannot contribute to their counters:

```sh
python3 -B scripts/load/client_default_loopback.py --filter 'HTTPS HTTP/1.1 fallback retains*'
```

Before a buffered POST, PUT, PATCH or DELETE reuses a direct verified
HTTP/1.1 lease on Linux, the client makes a passive, non-consuming socket
check. Already queued ciphertext or EOF makes the lease unsuitable for
that mutation; it is retired before any new request bytes. A quiet
lease is reused normally; an unavailable check keeps the previous
transport path. This does not predict a later close, guarantee request
delivery, or add a retry after a mutation is sent.

The independent peer verifies a fully framed catalog GET followed by
ordinary graceful idle retirement, one buffered POST on a fresh
verified socket, and exact readback. A separate quiet case keeps all
three requests on the same socket.

```sh
python3 -B scripts/load/client_default_loopback.py --filter 'default buffered idle HTTPS HTTP1*'
```

A peer that selects no ALPN also falls back to HTTP/1.1 without relaxing
certificate or hostname verification. The companion check requires two
`200 books` responses from the same verified connection:

```sh
python3 -B scripts/load/client_default_loopback.py --filter 'HTTPS without ALPN*'
```

The same default path also reads a chunked HTTP/1.1 response before returning
the negotiated TLS connection to the pool. An independent peer sends
two chunks without a Content-Length; the client receives only the decoded
body and reuses the connection for a fixed-length follow-up:

```sh
python3 -B scripts/load/client_default_loopback.py --filter 'HTTPS HTTP/1.1 fallback decodes a chunked body*'
```

If a redirect rewrites a request to a bodyless GET, the default client drops
headers that described the old body, such as `Content-Type`. The loopback
fixture verifies one buffered POST followed by a bodyless HTTP/2 GET on the
same session after a same-origin 303 with Content-Length: 0, keeping `Accept`
and returning the receipt without replaying the POST body:

```sh
python3 -B scripts/load/client_default_loopback.py --filter 'default HTTPS 303*'
```

For a same-origin 307, the default client preserves the buffered POST instead.
The same Node fixture checks the method, exact JSON bytes, Content-Type,
Content-Length, and Accept on both HTTP/2 streams of one verified TLS
session, then returns 201 from the redirect target. This is a response-directed
follow-up, not an automatic transport retry.

```sh
python3 -B scripts/load/client_default_loopback.py --filter 'default HTTPS 307*'
```

For request correlation on the default negotiated HTTPS path, supply one
`X-Request-Id` via `Request::header`. It must be 1–128 ASCII letters, digits,
periods, underscores, or hyphens, matching the request-id middleware's
accepted format. Use an opaque identifier, not a secret or authentication
token. A same-origin redirect keeps it; a redirect across origins drops it
when the prior request used negotiated HTTPS. The legacy HTTP/1.1 header
path, public explicit helpers, and plain forward-proxy admission are
unchanged. The owned Node fixture verifies exact ID and one POST followed
by a bodyless 303 receipt GET on one direct H2 session or two authenticated
CONNECT tunnels over negotiated H1/H2.

For verified negotiated HTTPS, direct or through configured CONNECT, an
otherwise eligible buffered GET or HEAD may send one explicit `traceparent`
via `Request::header`. Use the canonical version-00 spelling emitted by
`observe.Trace::to_header()`, with lowercase nonzero trace/span IDs and flags
`00` or `01`. A same-origin redirect retains it; on direct negotiated HTTPS
a cross-origin redirect drops it, and configured CONNECT refuses cross-origin
redirects. The trace field is sent inside the verified origin exchange,
not in the proxy's CONNECT head. No header is added automatically.
Streaming, the explicit one-shot helpers, and the legacy HTTP/1.1 path
are unchanged; this does not accept `tracestate` or `baggage` on the
negotiated path. The [OTLP example](../examples/otlp_access_logs/README.md)
verifies the exact exported child ID over an independent HTTP/2-only TLS peer.

The independent authenticated CONNECT peer verifies exact trace context on
GET and HEAD over H1/H2, two fresh tunnels for a same-origin receipt redirect,
and refusal to follow a cross-origin redirect.

```sh
python3 -B scripts/load/client_default_loopback.py --filter 'default traceparent reaches verified CONNECT*'
```

The default verified HTTPS client accepts one explicit
`Authorization: Bearer <token>` on its bounded request shapes, including
through configured HTTPS CONNECT. The token must use the bearer ASCII
alphabet with optional trailing `=` padding, at most 4096 characters.
Pass it with `Request::header`; the Client does not keep a credential
setting. HTTP/2 encodes the field as never-indexed. A same-origin redirect
can retain the header; cross-origin redirects strip it. A written request
with bearer authorization is not automatically retried on the negotiated
path. Proxy credentials remain separate and apply only to CONNECT. Plain
forwarding, legacy HTTP/1.1 and explicit one-shot helpers retain their
existing behavior. The buffered-response streaming uploads below also
accept this explicit bounded origin credential on verified HTTPS.

For an action with no uploaded representation, such as starting an export,
use `Client::send(Request::new(verb="POST", url=...))`. The default direct
negotiated path sends an empty body with Content-Length: 0, without inventing
a media type. The independent fixture verifies a 202 receipt on multiplexed
and sequential HTTP/2 and negotiated HTTP/1.1. The request is not retried
automatically; explicit HTTPS/2 helpers and configured CONNECT retain their
existing eligibility rules.

```sh
python3 -B scripts/load/client_default_loopback.py --filter 'default empty POST*'
```

For replacing a resource, the default direct negotiated client also supports
a nonempty buffered PUT (up to 32 KiB, one valid Content-Type, optional
bounded Accept). The Node loopback checks exact JSON bytes, obtains the
replacement receipt, then reads back the saved representation over pooled
and sequential verified HTTP/2 and negotiated HTTP/1.1. Where pooling is
enabled, the follow-up uses the same TLS connection. The negotiated PUT
path does not automatically retry; explicit one-shot and proxy admission
are unchanged.

```sh
python3 -B scripts/load/client_default_loopback.py --filter 'default buffered PUT*'
```

For a versioned catalog update over direct verified HTTPS, read the resource's
strong ETag and set one `If-Match` on the existing bounded buffered PUT or
PATCH. The update accepts one strong tag (no wildcard or list), the usual
Content-Type and optional Accept, plus at most one `X-Request-Id` with the
same bounded grammar as the other default negotiated request shapes. This lets
the application correlate a version-checked write with its receipt. The Node
fixture verifies both PUT and PATCH with and without that ID, including exact
wire metadata, ETag and body readback on the same HTTP/2 or HTTP/1.1 connection.
No other caller header is added. Negotiated conditional writes are not
automatically retried or repeated on a body-preserving redirect, even to the
same target. When an existing
redirect rewrites the request to GET, that GET does not carry `If-Match`.
The configured proxy and legacy request scopes are unchanged.

```sh
python3 -B scripts/load/client_default_loopback.py --filter 'default conditional catalog writes*'
```

The same default direct path supports nonempty buffered PATCH and bodyless
DELETE (optional bounded Accept; no invented representation headers).
The owned Node fixture reads an existing item, patches its title with exact
JSON bytes, reads back the new title and unchanged edition, deletes it with
a bodyless 204, then verifies that the item is absent. It checks the entire
workflow over multiplexed and sequential verified HTTP/2 and negotiated
HTTP/1.1, and uses one connection when pooling is enabled. No new retry,
proxy, streaming, or explicit one-shot admission is added.

```sh
python3 -B scripts/load/client_default_loopback.py --filter 'default catalog PATCH and DELETE*'
```

Without a redirect, a buffered POST can succeed with an empty 204. The
same client can then fetch the receipt on its existing HTTP/2 session.

```sh
python3 -B scripts/load/client_default_loopback.py --filter 'default HTTP/2 POST receives*'
```

A query-only 302 replaces the old query without changing the path. A
focused HTTP/2-only peer verifies the exact new request target, including its
literal colon and percent-encoded space, on the existing verified session.

```sh
python3 -B scripts/load/client_default_loopback.py --filter 'default HTTP/2 GET follows*'
```

To discover a resource's allowed methods, pass a bodyless, headerless
`Request::new(verb="OPTIONS", url="https://catalog.example/books")` to
`Client::send`. Direct verified HTTPS can negotiate HTTP/2 or HTTP/1.1 for
this request. Read the server's `Allow` header from the response. This scope
does not include `OPTIONS *`, CORS preflight headers, proxy OPTIONS, or the
explicit one-shot helpers.

```sh
python3 -B scripts/load/client_default_loopback.py --filter 'default OPTIONS discovery*'
```

### Consume a response without buffering its body

Use `Client::receive_stream(request, on_head~, on_chunk~)` for an ordinary
verified HTTPS GET, direct or through configured CONNECT, or an explicitly
selected trusted-network HTTP GET. The optional
`on_head` sees the final status, headers and URL in a `ResponseStreamHead`
before any body callback, and the method returns that metadata after full
completion. `on_chunk` receives nonempty slices of at most 8 KiB, in order;
the client waits for the callback before delivering more. The existing
`max_body_bytes` and cooperative `timeout_ms` cover the exchange, including
callbacks. A callback may handle cancellation to release application resources,
but it cannot turn an expired Client deadline into normal completion: the
stream stops before further delivery, and no new callback starts. Work the
application already performed is not undone. The returned bytes are the
response payload after HTTP framing, not decompressed content.

The client owns one connection and does not pool, retry, replay, follow
redirects or fall back to a different connection. For verified HTTPS it
accepts an optional bounded Accept and one explicit
`Authorization: Bearer <token>` with the same bounded grammar as
`Client::send`. No other caller headers or cookies are used on that path.
The bearer goes only to the verified HTTPS origin in this request and is
never indexed in HTTP/2. The Client does not store it; configured proxy
credentials apply only to CONNECT. Verified HTTP/1.1 handles fixed-length
and chunked responses and can stream a close-delimited body that ends with
an authenticated TLS close-notify. A plain socket EOF is not completion.
HTTP/2 checks the payload length before delivering each chunk and at END_STREAM,
including when terminal trailers end the stream. Trailers
are consumed for framing but are not returned as metadata. This does not
change buffered `Client::send` or request uploads.

For an explicit direct `http://` destination on a trusted network, the same
method accepts a bodyless GET with one optional bounded Accept. It does not
send origin or proxy credentials, consult either cookie jar, or apply
Set-Cookie to them. The connection is private and closes after the fixed-length
or chunked response; close-delimited cleartext reports are outside this scope.
It never uses direct HTTP as fallback from HTTPS or a configured proxy.
The independent standard-library HTTP/1.1 smoke verifies two exact 20 KiB
reports (fixed and chunked) whose first piece must be consumed before the
peer releases the second. It also checks a 303 returned without follow-up,
unchanged stored cookie preferences, and no pooled connections:

```sh
python3 -B scripts/load/client_direct_http_report_smoke.py
```

The same method can stream a headerless, bodyless GET through an explicitly
configured trusted HTTP forward proxy. The origin URL must be plain HTTP.
Use it only on a trusted network; the proxy can see the report and origin
cookies. No caller Accept, bearer, or other headers are accepted. Configured
Basic credentials belong only to the proxy. If you enabled
`with_scoped_cookies()`, the matching scoped cookies are sent and Set-Cookie
is applied only after a complete response, never on a proxy 407. The legacy
jar remains unused. This path does not redirect, retry, or pool and still
requires a fixed-length or chunked response.

The owned Node fixture sends a 20 KiB report in two pieces. It waits for a
separate receipt GET after the callback consumes the first 10 KiB, before
releasing the second. This verifies early delivery over direct fixed and
chunked H1, direct H1 with authenticated TLS close, direct H2, and
configured CONNECT H1/H2, both for a public
report and for a synthetic bearer-protected report. The separate configured
forward fixture verifies the same early delivery for fixed and chunked
responses and a subsequent scoped cookie readback.

```sh
python3 -B scripts/load/client_default_loopback.py --filter 'default verified HTTPS response stream*'
python3 -B scripts/load/client_default_loopback.py --filter 'configured HTTP forward response stream*'
python3 -B scripts/load/client_default_loopback.py --filter 'verified response stream deadline survives*'
```

The deadline check uses ordinary immediate five-byte responses from independent
H1 and H2 peers. The application's final chunk callback cleans up on
cancellation, the Client reports Timeout rather than successful completion,
and a subsequent explicit request receives the normal report.

For a single byte-range download, use
`Request::header("Range", "bytes=2-4")` on a bodyless GET. The default
negotiated HTTPS path forwards one closed range with ordered decimal
bounds, one open-ended range such as `bytes=4-`, or one positive suffix
range such as `bytes=-4` for the last four bytes (RFC 9110 §14.1.2).
The range unit is ASCII case-insensitive (RFC 9110 §14.1), and the client
forwards the caller's spelling unchanged, including `bYtEs=2-4`.
Each supplied bound or suffix length has at most 18 digits; `Accept` is optional. The server's 206 and
`Content-Range` are forwarded unchanged, and a server can instead return the
whole representation with 200. A range alone does not prove the resource
is unchanged. Check its identity, the status, and the range before appending
to an existing file. To resume a known representation, pair the range with
`Request::header("If-Range", tag)` using one strong ASCII quoted ETag of
up to 256 characters. The peer can respond with the requested 206 if the tag
matches or with the entire current representation (200) if it does not.
The client does not append or replace a file automatically. Date-form or
weak If-Range, other combinations, zero-length suffixes and multiple ranges
remain outside this negotiated shape; explicit one-shot APIs are unchanged.
The independent peer verifies a four-byte suffix at the response cap, the
same suffix with a matching strong tag, and a stale tag returning the full
representation, all on one verified H2 session or negotiated H1 connection.

```sh
python3 -B scripts/load/client_default_loopback.py --filter 'default range GET*'
python3 -B scripts/load/client_default_loopback.py --filter 'default suffix range GET*'
python3 -B scripts/load/client_default_loopback.py --filter 'default mixed-case range GET*'
```

For a bodyless GET or HEAD, set `Request::header("If-None-Match", tag)` to revalidate a
representation. Default negotiated HTTPS accepts one ASCII quoted entity-tag
(up to 256 characters, including an optional `W/` prefix) alongside the optional
`Accept` header. It forwards that tag over HTTP/2 or the negotiated HTTP/1.1
fallback. On GET or HEAD, this tag can accompany the language preference
described below or one canonical HTTP-date validator.
Tag lists, wildcards, and other combinations remain outside the negotiated
shape; the explicit HTTP/2 APIs are unchanged. A 304 carries no body
even when its Content-Length describes the selected representation. Byte
ranges in this bounded request shape still require GET.

```sh
python3 -B scripts/load/client_default_loopback.py --filter 'default conditional GET*'
python3 -B scripts/load/client_default_loopback.py --filter 'default conditional HEAD*'
```

If the origin supplies `Last-Modified`, pass that
canonical HTTP date through `Request::header("If-Modified-Since", date)`
on a bodyless GET or HEAD. The default negotiated path preserves it over HTTP/2
and HTTP/1.1. Use HEAD to check for a newer representation without downloading
it: a matching date produces an empty 304, and an older date can produce 200
with the representation's Content-Length but no body. Only the 29-character
IMF-fixdate form is admitted to this path. On GET or HEAD it may accompany
one `If-None-Match` tag, in either header order, but not a byte range or language
preference. Revalidation precedence belongs to the origin (RFC 9110 §13.2.2).

The independent Node peer checks both validators at once on the default
client: a matching ETag with an older date returns a bodyless 304, while
a stale ETag with the current date returns a bodyless HEAD 200 and the new
representation length. Both responses reuse the initial verified HTTP/2
session or negotiated HTTP/1.1 connection, without falling back to a
second transport.

```sh
python3 -B scripts/load/client_default_loopback.py --filter 'default paired cache validators*'
```

```sh
python3 -B scripts/load/client_default_loopback.py --filter 'default date revalidation*'
python3 -B scripts/load/client_default_loopback.py --filter 'default dated HEAD*'
```

For a localized representation, set
`Request::header("Accept-Language", "fr-CA")` on a bodyless GET or HEAD. The
default negotiated HTTPS path forwards one ASCII tag of up to 35 characters
over HTTP/2 or negotiated HTTP/1.1. Each hyphen-separated part contains one
to eight letters or digits, with letters only in the first part. The origin
decides which language to serve; inspect `Content-Language` on the response.
This preference can accompany `Accept` and one bounded `If-None-Match` tag.
To revalidate the selected representation, send the same language preference
and its ETag together. A matching origin can return an empty 304 without
sending the representation again. Other combinations such as Range with a
language tag are not newly supported. Weighted lists, wildcards, and explicit
one-shot APIs are unchanged. HEAD can request the localized representation's
metadata without downloading its body (RFC 9110 §9.3.2). The independent peer
returns the French catalog's Content-Language, Vary, ETag and representation
length for HEAD, then an empty 304 for its matching language and tag. Both HEADs
keep a zero response-body cap and reuse the original verified connection
on HTTP/2 or negotiated HTTP/1.1.

```sh
python3 -B scripts/load/client_default_loopback.py --filter 'default localized*'
```

### Stream a known-length HTTP upload

`Client::send_upload(request, content_type~, content_length~, next_chunk~)`
streams a POST, PUT, or PATCH. An explicit `http://` URL uses cleartext
HTTP/1.1, directly or through a configured forward proxy. Use these paths
only on a trusted network with a trusted proxy. HTTPS verifies the origin and
supports an explicitly configured CONNECT proxy. Pass a Request with an empty buffered
body, at most one bounded Accept field, and an exact nonnegative
Content-Length. A zero-length upload sends `Content-Length: 0` and does not
invoke the producer.
The producer yields nonempty chunks up to 16 KiB. For HTTPS, ALPN selects
HTTP/1.1 or HTTP/2 before it is called; it is not pulled again after that length is sent.
HTTP/1.1 replies can be fixed-length, chunked, bodyless, or close-delimited.

For a protected upload, `send_upload` and `send_stream` both accept one
explicit `Authorization: Bearer <token>` on verified HTTPS alongside the
optional Accept. The existing bounded bearer grammar applies; no bearer is
stored, sent to the CONNECT proxy, or indexed on HTTP/2. Cleartext and
the explicit H2-only upload API retain their Accept-only request shape.
The independent Node loopback confirms an exact known-length upload on
warmed verified H1/H2 connections, and an unknown-length upload through
authenticated CONNECT over both protocols. A same-origin 303 receipt
over CONNECT is returned to the caller without automatically following
it or replaying the producer. The caller's later GET reads back the exact
saved data without carrying the upload's bearer.

```sh
python3 -B scripts/load/client_default_loopback.py --filter 'default streaming bearer*'
```

An HTTP/1.1 form-save response may return `205 Reset Content` with an
empty chunked message. The default buffered client and buffered-response
streaming upload consume the terminal zero chunk without allowing payload,
even when the caller's configured response cap is larger. The verified
HTTPS/H1 loopback saves one form with a zero response cap, then reads the
saved title on the same connection; the streamed upload pulls exactly the
declared length. Close-delimited 205, the fixed-length planning helpers,
and the separate incremental response consumer scopes are unchanged.

```sh
python3 -B scripts/load/client_default_loopback.py --filter 'chunked 205 form reset*'
```

The Client's cooperative deadline covers the whole exchange, including
producer calls. It uses the existing host cookie jar and updates it from
complete responses. When a final response head is decoded, further pulls stop
and a pending producer is cooperatively cancelled. An ordered TLS write
retry can delay that observation, and already submitted bytes can still
reach the peer. If a TLS write cannot make progress, the deadline bounds the
exchange. An eligible direct H2 upload may take exclusive ownership of an
idle pooled session. Other requests, including a GET made by the producer
using the same Client, cannot borrow that busy session. If a replacement
session is pooled while the upload runs, the upload retires its own session
instead of displacing the replacement. Otherwise a still-usable session can
return to the same pool epoch. On Linux, direct HTTPS/H1 can borrow an
existing negotiated idle lease after a non-consuming check finds no queued
socket data or EOF. If the check is unavailable, the upload takes the
dedicated path. It cannot predict a later peer close. The upload
returns it only after request bytes are acknowledged, the complete response
permits persistence, and the joined workers and TLS input leave no buffered
bytes. On Linux, a cold direct HTTPS upload can also leave its newly opened
H1 or H2 connection in the pool if the full request was sent, the complete
response leaves no pending bytes, and no other request filled the slot.
The fresh connection stays private while the producer runs. A newer pooled
lease or changed pool epoch prevents return. Plain HTTP uploads, CONNECT
tunnels, and close-delimited responses still retire. A forward proxy
receives the absolute-form HTTP target; CONNECT
carries the destination authority and TLS then verifies the origin. Proxy
authentication is sent only on the proxy-facing request. There is no direct
fallback, automatic redirect, or retry.
The producer is never replayed, including for PUT. The H2-only API below remains POST-only.

```sh
python3 -B scripts/load/client_default_loopback.py --filter 'Client send_upload streams*'
```

### Stream a POST and its response on one connection

Use `Client::exchange_stream` when a service consumes the request and then
returns a streamed report. It accepts a bodyless `Request` with method POST
and one optional bounded Accept, a valid `content_type`, and a known
`content_length` of 1–32,768 bytes. The producer supplies nonempty chunks
of at most 16 KiB and is not called again after the declared length. The
final head callback runs before response chunks of at most 8 KiB. Response
limits and the cooperative timeout also apply to user callbacks. Like
`receive_stream`, a response callback may clean up on cancellation, but cannot
resume response delivery or return normal completion after the deadline.

The method uses one private verified HTTPS connection over negotiated H1 or H2,
direct or through explicitly configured HTTPS CONNECT. It verifies the original
HTTPS origin; configured proxy Basic is sent to the proxy only. An early final response stops the producer before
response callbacks; bytes already sent cannot be recalled. It does not
provide duplex callbacks or cookies,
direct fallback from CONNECT, redirects,
automatic retries, replay or pooling. Verified H1 supports fixed, chunked,
and close-delimited responses; the latter completes only at an authenticated
TLS close-notify, never bare TCP EOF. H2 finishes at END_STREAM. Trailers
are consumed for framing, not returned. Existing `send_stream` still buffers
its response, and `receive_stream` remains GET-only.

For a protected report, set one explicit `Authorization: Bearer <token>`
header on the request. It uses the same bounded grammar as verified buffered
HTTPS (1–4096 ASCII token characters, padding only at the end). The origin
Bearer is sent only after TLS verification and is never indexed on HTTP/2.
The client does not save it or send it to the CONNECT proxy.

An explicit direct `http://` URL on a trusted network supports this
known-length POST exchange with one optional bounded Accept. It uses one
private HTTP/1.1 connection, origin-form request target, and fixed-length
or chunked response framing. No origin or proxy credentials or cookie jar
access, redirects, retries, replay, TLS downgrade or proxy fallback are used.
A report response with a Set-Cookie is returned as metadata without changing
either jar. The independent HTTP/1.1 peer verifies the first six upload bytes
before the second producer pull, the first 10 KiB response piece consumed
before release of the final 10 KiB at the exact configured limit, and a 303
returned after its single POST without following it:

```sh
python3 -B scripts/load/client_direct_http_report_smoke.py --exchange
```

On a trusted network, an explicitly configured HTTP forward proxy also
supports this exchange for an `http://` URL. The request must have no
caller headers (including Accept, Authorization and Cookie). The client
sends the absolute target, Host and declared body length, with configured
Basic credentials addressed only to the proxy. It neither reads nor updates
the origin cookie jar. This path uses one private HTTP/1.1 connection; an
already queued write may complete after a final response, but no new producer
pulls start. Its response framing remains fixed-length or chunked. It does
not fall back to a direct connection.

The independent Node peer observes the first six bytes of the POST before
releasing the second six, then waits for the application to consume the
first 10 KiB of a 20 KiB report before sending the rest and its terminal
trailers, on direct H1/H2 and through an independent authenticated CONNECT
proxy on H1/H2. Separate direct and CONNECT verified H1 exchanges complete
that report at the exact configured 20 KiB cap via TLS close-notify instead
of Content-Length or chunked framing.

```sh
python3 -B scripts/load/client_default_loopback.py --filter '*streaming POST exchange*'
```

### Stream an upload whose length is not known

Use `Client::send_stream(request, content_type~, next_chunk~)` for a verified
HTTPS POST, PUT, or PATCH, direct or through an explicitly configured HTTP
CONNECT proxy. The same producer supplies nonempty chunks up to 16 KiB;
return `None` once to finish. H1 uses chunked request framing and sends
the terminal zero chunk. H2 sends no Content-Length and
finishes the stream at producer EOF. H2 may ask for one bounded chunk even
when its send window is exhausted, to distinguish EOF from more data. If it
gets data, it waits for credit before sending or pulling again. Unknown-length
uploads use one private connection and never replay the producer. On Linux, a
direct verified HTTPS/H1 upload can take exclusive ownership of an already
idle clean connection or open a fresh one. It can return the connection only
after the terminal chunk is acknowledged, the response is fully drained, and
the existing clean-lease checks pass. A fresh direct HTTPS/H2 session can
enter the pool after writing END_STREAM, completing the response, and
joining the producer, if the session is quiescent. Direct H2 may also
exclusively borrow an eligible idle session. A producer's nested request
can open an ordinary replacement session; completing the upload will not
displace it. Cleartext and proxy connections retire. CONNECT
retains original-origin TLS verification, sends proxy credentials only in
CONNECT, and never falls back to a direct connection. Explicit cleartext
HTTP/1.1 also supports unknown length using chunked framing, direct or
through a configured HTTP forward proxy. Use it only
on a trusted network. The client uses absolute-form and sends configured
proxy credentials only to that proxy; it never falls back to direct. The
deadline and origin cookie jar apply as above.

Pass `content_length~` to use the existing known-length behavior, or keep
calling `Client::send_upload` with its unchanged required length.

```sh
python3 -B scripts/load/client_default_loopback.py --filter 'Client send_stream streams*'
```

`Client::send_h2_upload` streams a POST body with backpressure: the caller's
`next_chunk` callback is invoked when connection and stream credit permit more
DATA, or to confirm EOF after the declared length has been sent. The final
empty DATA frame uses no flow credit, so a known-empty request can finish
even when the peer advertises a zero initial stream window. Only one caller
chunk is held in memory. A final response received
before the upload finishes cancels a suspended, cancellation-cooperative
callback, returns the complete response, and resets only that request stream.
For uploads that finish normally, `content_length`, when supplied, must match
the bytes produced. Cancellation or timeout resets the stream.
It requires direct verified HTTPS HTTP/2 and performs no proxy, redirect, or
retry.

`Client::proxy_auth(username, password)` configures HTTP Basic credentials for
the selected CONNECT or plain HTTP forwarding proxy. The encoded
`Proxy-Authorization` value is added only to the proxy-facing request (CONNECT
or absolute-form forward request), never to an origin request, never logged,
and rejected on CR/LF/NUL/colon-in-username input. Proxy 407 responses raise a
diagnostic `ClientError::Connect` mentioning 407; wrong credentials never fall
back to direct access. `send_http_via_proxy` on a configured Client uses the
same credentials.

The independent Node.js loopback fixture verifies multiplexed concurrency and
limits, PING, large/flow-controlled responses, buffered and streaming uploads,
RST, GOAWAY, cancellation, disconnect recovery, non-idempotent no-retry, and
both proxy authentication modes:

```sh
python3 -B scripts/load/client_default_loopback.py
```

To verify early rejection separately, run
`python3 -B scripts/load/client_default_loopback.py --early-upload-only`.
The fixture checks the exact 413 response and a later GET on the same
connection, both with and without a concurrent request on that connection.

A focused HEAD/GET check keeps the five-byte representation length on HEAD
without reading a body, then reads that representation on the next stream
of the same verified HTTP/2 connection:

```sh
python3 -B scripts/load/client_default_loopback.py --filter 'default client HEAD*'
```

A separate GET has the peer send 103 Early Hints, then the final response and
trailers. The buffered `Response` exposes only the final response headers.
A follow-up GET verifies the same connection remains usable after the trailers:

```sh
python3 -B scripts/load/client_default_loopback.py --filter 'default client keeps HTTP/2 response sections*'
```

To verify the known-empty upload with a peer that advertises zero credit, run
`python3 -B scripts/load/client_default_loopback.py --filter 'known empty upload*'`.

The explicit one-shot HTTPS/2 and forward-proxy entry points
(`send_https2`, `send_https2_once`, `send_https2_follow_same_origin`,
`http2_get_once*`, `HttpForwardProxy::exchange_once*`, and
`Client::send_http_via_proxy`) remain opt-in lower-level boundaries with their
documented ownership limits; they are not deprecated and are not used by
`Client::send` when the default path applies. See
[Compatibility](../docs/COMPATIBILITY.md#client-transport-boundaries).

## Consume one SSE response

Use `Client::consume_sse` for a direct trusted HTTP or verified HTTPS SSE
response. It accepts the same callback, byte budget and optional last-event
ID as the existing `consume_sse_once` method; HTTP delegates to the frozen
plain entry. HTTPS uses the Client's system roots or explicit PEM trust,
verifies the original DNS hostname with SNI, and negotiates HTTP/2 or
HTTP/1.1 on one fresh connection. An HTTPS peer that omits ALPN is served
as HTTP/1.1 on that same connection. The original input's authority is
checked before dialing. Unverified trust and configured proxies are not
supported; no plaintext fallback, cookie handling, redirect, retry,
connection reuse or automatic reconnect is attempted.

Verified HTTPS/1.1 also accepts a close-delimited event stream with no transfer
coding. Natural `EndOfInput` requires an authenticated TLS close-notify, not
a bare socket EOF. Consumer stop and the caller's byte limit still end
consumption without waiting for the peer to close. The direct Node fixture
checks early event delivery, exact cursor commit, and an explicit resume:

```sh
python3 -B scripts/load/client_default_loopback.py --filter 'verified HTTPS SSE accepts a close-delimited*'
```

An explicit bearer_token on Client::consume_sse adds one Authorization
field to that single direct, verified HTTPS exchange (never indexed over
HTTP/2). The token must use
the bearer ASCII alphabet (letters, digits, -._~+/ and optional trailing
= padding), at most 4096 characters. Plain HTTP and unverified TLS are
not permitted for this option. The Client does not store the token; pass it
again explicitly for a separate call. The plain-only entry does not accept
credentials. An explicit bearer_token on Client::consume_sse_batches
uses the same guard and the same original URL for each confirmed request
in that bounded call. It does not add proxying, redirect forwarding,
fallback or automatic reconnect.

Finite HTTP/1.1 chunked or Content-Length bodies and HTTP/2 bodies complete
at their HTTP framing (END_STREAM for HTTP/2), not socket EOF. HTTP/2
resume cursors are limited to 8 KiB encoded as UTF-8. The local connection is released without a separate TLS
shutdown handshake so the caller can receive a committed cursor even while
the peer keeps TCP open. Early callback stop releases the stream and returns
no cursor. The independent local TLS fixture proves early delivery, fixed
and chunked completion, and explicit resume on the same URL, including two
ordinary CLI invocations using a temporary trusted CA.

```sh
python3 -B client/interop/sse_tls_smoke.py
```

For an explicit later resume, keep the saved cursor separately from the
returned **update**. A complete response with no ID field returns `None`
and does not change the saved cursor. A complete empty ID returns
`Some("")`, explicitly clearing it, even without an application event.
Pass the saved value on the next call to the same URL:

```moonbit nocheck
let mut saved : String? = None // or a cursor saved by your application
let (end, update) = client.consume_sse(
  url,
  max_bytes=8192,
  last_event_id?=saved,
  on_event=event => {
    println(event.data)
    true
  },
)
if end is @sse.EndOfInput && update is Some(id) {
  saved = if id.is_empty() { None } else { Some(id) }
}
// A later explicit call reuses saved; a missing update is not a reset.
```

Callback stop, byte-limit exhaustion and failures do not commit an update
for that response. The event callback may handle cancellation for cleanup, but
cannot turn an elapsed exchange deadline into a normal stop or deliver
later coalesced events after cancellation. Deciding to resume is the application's responsibility;
events may repeat. The [manual resume example](../examples/sse_client/README.md#manual-utf-8-resume)
verifies non-ASCII UTF-8 IDs, no-update retention and an ID-only reset on
four explicit calls per verified HTTP/1.1 and HTTP/2 peer.

### Caller-confirmed finite batches

For an endpoint that defines an exclusive resume checkpoint, use
`Client::consume_sse_batches` with `max_responses` (1–64), a positive
`total_timeout_ms`, per-response `max_bytes`, the normal event callback, and
`confirm_checkpoint`. Returning `ConfirmAndContinue` or `ConfirmAndStop`
says the application knows this fresh nonempty ID covers all accepted
events; persist it in that callback. The former requests another response
if the bound permits, the latter stops with the confirmed cursor. The
coordinator also offers the final allowed response's checkpoint for
confirmation. `DeclineCheckpoint` stops without advancing.

A finite batch applies the same 8 KiB UTF-8 value limit as the verified
HTTP/2 resume path, including when the current exchange uses HTTP/1.1.
An oversized initial ID is rejected before connecting. An oversized ID
in a complete event does not suppress delivery of that event, but the batch
returns `NoProgress` with the prior cursor without calling
`confirm_checkpoint` for that ID. The application must not infer a new
durable position from event delivery alone.

By default, a completed empty SSE ID stops the sequence without clearing the
saved cursor. With `confirm_reset`, the application can persist that clear
and return `true`; the coordinator returns `ConfirmedStop` with no cursor.
Returning `false` keeps the prior cursor and returns `CheckpointDeclined`.
A reset never starts another request automatically.

A bodyless 204 is terminal for `consume_sse_batches`: it counts as a
response and returns `NoProgress` with the last confirmed cursor, without
delivering an event, confirming a checkpoint, or reconnecting. The result does not distinguish a terminal 204 from a
completed 200 with no fresh checkpoint; stop the bounded sequence on
`NoProgress`. The one-response APIs still require a 200.

The result gives the response count, last supplied or confirmed cursor, and
a `SseBatchEnd` reason (response limit, no progress, declined checkpoint, confirmed stop,
consumer stop, or byte limit). Inherited/unchanged, empty, missing or
unrepresentable IDs never trigger another request. A transport error or
deadline raises ClientError, never retries; the application retains any
already persisted checkpoints. This is a caller-controlled finite-batch
sequence, not general reconnect/backoff or exactly-once delivery, and does
not change the one-response API or its 200-only framing rules. If a checkpoint
or reset callback handles cancellation to clean up, its later return does
not publish a normal decision, advance the sequence's cursor or open another
response. A durable checkpoint/reset already written by the application
remains its responsibility; the cancelled call does not roll that write back.

The same HTTPS fixture verifies two exclusive batches and exact cursor confirmation,
a data-only no-progress response, a declined checkpoint and a confirmed stop.

### Bounded reconnecting subscription

Use `Client::subscribe_sse` when the server closes finite responses and
you want the client to reopen the **same URL** without a checkpoint callback.
Set `max_responses` (1–64), a per-response `max_bytes`, and a positive
`total_timeout_ms`. A fixed positive `reconnect_delay_ms` (default 1000 ms)
separates responses and counts against that deadline. A heartbeat-only
response also reconnects. A direct trusted plaintext HTTP/1.1 200 without
Content-Length or Transfer-Encoding can end at ordinary TCP EOF. A
close-delimited body with a transfer coding is not accepted. Plain EOF
cannot distinguish a complete response from a truncation ([RFC 9112 §6.3](https://www.rfc-editor.org/rfc/rfc9112.html#section-6.3)),
so only already completed SSE blocks contribute an observed ID. This is not a durable
checkpoint: the one-response plaintext and caller-confirmed plaintext
batch APIs still require fixed or chunked framing. Verified HTTPS keeps its
authenticated TLS close-notify requirement.

To honor server `retry:` hints, additionally set `max_reconnect_delay_ms`
to a ceiling at least as large as `reconnect_delay_ms`. A complete 200's
last valid hint becomes the delay until changed, including on control-only
responses. The client clamps it between the configured floor and ceiling.
Only ASCII decimal digits are accepted; invalid or unterminated lines
keep the current delay, and `retry: 0` cannot bypass the floor. Omitting
the ceiling keeps the fixed delay regardless of peer input.

On a clean 200 completion the next GET sends the most recent completed ID
as `Last-Event-ID`. No ID update keeps the prior cursor; an explicit empty
ID clears it and omits the header. An ID unrepresentable in a header or
longer than 8 KiB in UTF-8 raises an error instead of issuing another GET.
A callback returning false or the byte limit stops without advancing the
current response's cursor. A bodyless 204 ends the subscription with
`NoProgress`; a clean final 200 returns `ResponseLimit`.

A verified HTTP/2 peer may initially permit zero streams and then gracefully
retire the connection (NO_ERROR, last-stream-ID 0). If only connection control
frames were seen and the first GET was never issued, the subscription can
use **one** remaining connection slot, after the usual delay, with the same
cursor. `max_responses` remains a hard dial cap; `result.responses` counts
actual responses, not this unused connection. A second retirement, or one
without a remaining slot, raises rather than reporting a clean completion.

This is not fault retry: a transport or protocol error, a failed response,
or a deadline raises without another dial. The server must implement resume,
and events may repeat. Direct HTTP or verified HTTPS is supported; a bearer
token requires HTTPS. No redirect, proxy, or cookie forwarding is added.
The [runnable example](../examples/sse_client/README.md#bounded-automatic-reconnect)
checks cursor preservation, reset and terminal 204 against independent
HTTP/1.1 and HTTP/2 peers, including direct trusted plaintext HTTP/1.1
close-delimited responses.

### Frozen plaintext entry

`Client::consume_sse_once` sends an unpooled GET directly to a trusted
`http://` endpoint. It consumes a chunked or fixed-length HTTP/1.1 200 response
with `Content-Type: text/event-stream` and no non-identity content coding. The
callback receives events without waiting for the server to finish. Returning
`false` stops delivery and closes the connection.

`max_bytes` is the decoded SSE byte budget; the Client's `max_body_bytes` also
caps the cumulative declared chunk sizes or the declared Content-Length.
The deadline covers the exchange and the callback. A cursor update is returned only after reading the complete
HTTP body. `Some("")` clears the previous ID; `None` means no update. A
callback stop or exhausted budget returns no cursor, even if HTTP body completion
would have been observed on the next read. Pass a nonempty `last_event_id`
to send it on a later explicit call for the same logical stream. Events without an ID field inherit
that supplied ID until a later ID field changes or clears it. Inheritance
alone does not produce a new cursor update at EOF. A supplied ID beginning or ending with a space or tab is
rejected before connection: HTTP recipients strip that whitespace, so the
original ID would not reach the server intact. The independent HTTP/1.1
fixture checks that one 103 Early Hints response can precede the final
stream without losing its event or cursor. Heartbeat comments between
`data:` lines do not dispatch or split the event. A quiet open subscription
delivers its first event, then ends with `ClientError::Timeout` and closes
without reconnecting. The fixture checks exact UTF-8 header bytes and that a
cleared ID omits the next header. It also keeps the server socket open after
a declared HTTP trailer to verify that terminal chunk framing completes the
finite read. A fixed-length batch also finishes at the declared byte count
without waiting for socket EOF. An unfinished SSE event before HTTP body
completion is not delivered and does not replace the last completed cursor. The SSE decoder
still returns completed IDs exactly as received.

This is a permanent 1.x one-shot, caller-owned boundary: HTTPS and configured
proxies are rejected with explicit errors, there is no fallback, redirect,
cookie handling, retry, automatic reconnect, or connection reuse, and the
caller owns the resume cursor and any reconnect policy. See the
[runnable loopback example](../examples/sse_client/README.md) for passing a
printed cursor to a second invocation on the same URL, and
[Compatibility](../docs/COMPATIBILITY.md#client-transport-boundaries).

## TLS

`https` peers are verified against the system root by default. Two explicit
opt-ins change that:

```moonbit nocheck
///|
let pinned = Client::new().tls_root("/etc/my-ca.pem") // trust only this PEM

///|
let insecure = Client::new().tls_no_verify() // accept any certificate
```

`tls_no_verify` is never the default; a client that silently accepts any
certificate cannot detect an interception. Prefer `tls_root` when the peer uses
a private or self-signed authority.

## Redirects

A redirect that changes scheme, host, or port is **cross-origin**: the
`Authorization`, `Cookie`, and `Proxy-Authorization` headers are stripped before
the request is sent (RFC 9110 §15.4). A cookie set with `Secure` is also
withheld from an `http` request, so a downgrade cannot leak it (RFC 6265 §8.6).
For ordinary ASCII DNS names a change in letter case does not change the
origin ([RFC 9110 §4.3.1](https://www.rfc-editor.org/rfc/rfc9110.html#section-4.3.1)).
For example, a configured forward proxy can follow a redirect from
`catalog.test` to `CATALOG.test` on the same port. A direct verified
HTTP/1.1 or HTTP/2 request can keep its request ID and negotiated connection
on that hop. The wire Host/authority and final URL retain the redirect's
spelling; the existing TLS connection keeps its original verified SNI.
Independent peers check the exact lowercase-to-uppercase redirect receipt
and (for H1) a lowercase follow-up on that same connection. This does not
merge different hosts, ports or trust configurations, or change the legacy
native connection keys or public cookie maps.

The default client uses these redirect method rules: after a `303`, `HEAD` stays a
bodyless `HEAD`; other requests become a bodyless `GET`. A bodyless
`OPTIONS` keeps its method across `301`/`302`, so capability discovery
does not become a retrieval request. The existing `301`/`302` compatibility
policy rewrites other non-`GET`/`HEAD` requests to `GET`, and
`307`/`308` preserve the method and body.

The independent peer confirms two same-origin capability aliases (301 then
302) followed by the ordinary OPTIONS 204 and its exact Allow field, at a
zero response-body cap. The whole discovery reuses the original verified
HTTP/2 session or negotiated HTTP/1.1 connection.

```sh
python3 -B scripts/load/client_default_loopback.py --filter 'default OPTIONS redirect*'
```

A document-metadata lookup using `HEAD` and a zero response-body cap can now
follow a 303 to the document without downloading its representation. The
independent Node peer confirms the final method and Content-Length over
pooled verified HTTP/2, negotiated HTTP/1.1, and an authenticated HTTP
forward proxy. The direct HTTPS connections remain reusable.

```sh
python3 -B scripts/load/client_default_loopback.py --filter 'default HEAD 303*'
```

For example, `POST /temporary` with the body `note` can receive a
`307` with `Location: /notes`. The client then sends `POST /notes` with
the same body, so both handlers receive it. A `308` works the same way.
This is a redirect follow-up, not a transport retry. `Client` does not
expose a public option to disable redirect following.

The client resolves `Location` against the current URL ([RFC 3986 §5.2](https://www.rfc-editor.org/rfc/rfc3986.html#section-5.2)).
Literal `.` and `..` path segments are removed even when the redirect supplies
a full URL or a new authority (`//host/path`). For example,
`//host/v1/../v2/book?ref=../guide#notes` requests
`/v2/book?ref=../guide`: the query is data and the fragment is never sent.
Meaningful empty path segments and encoded text such as `%2e` stay as written.
A query-only reference keeps the current path, and a fragment-only reference
keeps both the path and query.

To check both forms against the raw request targets observed by an independent
HTTP/2 peer:

```sh
python3 -B scripts/load/client_default_loopback.py --filter 'default HTTPS follows both authority redirects*'
python3 -B scripts/load/client_default_loopback.py --filter 'default HTTPS*DNS spelling redirect*'
python3 -B client/interop/forward_smoke.py
```

## Deliberately not here

- **Implicit cleartext HTTP/2.** Cleartext requests through the default Client stay HTTP/1.1.
  The opt-in `http2_get_once` and `http2_head_once` use a fresh, caller-owned
  cleartext prior-knowledge stream. HEAD preserves representation length
  metadata without reading a body. `http2_get_once_with_credit` opts into
  a fixed 1 MiB receive window before writing the GET, with a caller-selected
  body cap at most 1 MiB. It does not replenish credit mid-response.
  `http2_get_once_with_trailers` instead uses the default receive window and
  returns any terminal trailer fields separately from the response head.
  `http2_get_once_detailed` combines this result with an explicit
  `Http2ReceiveWindow` choice.
  The [numeric peer integration](../integrations/http2_cleartext/README.mbt.md)
  opens and closes one TCP connection instead. Neither path uses TLS ALPN,
  upgrades HTTP/1, multiplexes, retries, or reuses the stream. HTTPS is rejected
  rather than downgraded.
- **Implicit forward proxy.** `Client::send` connects directly unless you
  explicitly configure HTTPS CONNECT. `HttpForwardProxy::exchange_once` uses caller-supplied callbacks;
  the [owned transport integration](../integrations/http_forward/README.mbt.md)
  can use an explicitly configured numeric proxy via the server connector.
  The plain HTTP path does not discover a proxy, fall back to a direct request,
  reuse a channel, or support HTTPS tunneling.
- **Automatic retries.** A retry beyond the stale-connection case needs
  idempotency knowledge the client does not have.
- **A full cookie jar.** Cookies are keyed by host and the `Secure` attribute is
  honoured. An explicit `Max-Age=0` removes the named host cookie; `Path`,
  `Domain`, and timed expiry are not modelled.

## URLs

`Url::parse` handles `http` and `https` regardless of scheme case, an optional
port, an optional query, and IPv6 literals. An omitted path becomes `/`, so `http://host?view=compact`
sends `/?view=compact`. A userinfo component is dropped and an empty host is
rejected. A fragment is not part of the request target and is stripped.

## Plain HTTP forward-proxy planning

`HttpForwardProxy::parse` accepts an explicit plain-HTTP authority and an
optional root slash. `HttpForwardProxy::plan` returns an `HttpForwardRoute`
with the proxy authority to dial, the destination's `Host` field value, and
the absolute-form target. For example, planning
`http://catalog.test/items?order=new` with `http://relay.test:3128` keeps
`relay.test:3128` as the proxy authority, `catalog.test` as the Host field
value, and `http://catalog.test/items?order=new` as the request target.

For a bodyless request, `HttpForwardProxy::write_head` accepts a
`HttpForwardReadMethod` (`Get` or `Head`), appends the HTTP/1.1 head to a buffer,
and returns the matching `HttpForwardRoute`. It uses the shared HTTP encoder
and writes one destination Host field. It does not accept extra fields or a
body. Input and head sizes are bounded; a rejected request does not modify
the buffer.

These planning helpers only prepare data and bytes. The plain HTTP path does
not discover a proxy from the environment or change `Client::send`; configured
`Client::http_forward_proxy` plus `Client::proxy_auth` adds proxy
authentication on the default path. HTTPS destinations are not supported by
this plain-forward path.

### Response delivery planning

After decoding a response head with `http.parse_response_head`, use
`plan_http_forward_response` with the original `HttpForwardReadMethod`
and an explicit body limit. The `HttpForwardResponsePlan` either asks for a
final head after an informational one, reports no body to read, or gives the
exact fixed length to read. HEAD and final 204/304 responses do not consume
body bytes. A 205 response must still have supported zero-length framing.

`HttpForwardResponseError` reports unsupported upgrades, invalid framing,
unsupported framing modes and length-limit failures. Chunked and
close-delimited content is not supported by this planner. It never reads a
body, runs a request, or changes direct client behavior.

### Buffered response decoding

`decode_http_forward_response_prefix` combines head decoding and planning
for one already-buffered GET or HEAD response. Its `HttpForwardResponsePrefix`
is `Incomplete` until the final head and its supported body are present, or
`Complete(head, body, consumed)` with a borrowed `BytesView` and the exact
boundary. Keep the entire input when incomplete and retry with a longer
prefix. This stateless decoder can reparse the heads on each call.

Pass a nonnegative `max_body_bytes` that fits the caller's buffer budget.
Each head uses the standard HTTP limits, and at most eight informational
heads are skipped by default. `max_informational_heads` changes that count;
zero rejects informational heads. `HttpForwardResponseDecodeError` distinguishes
head decoding, delivery, and informational-limit failures. The body and all
preceding heads must fit in one byte view.

```mbt check
///|
test "decode already-buffered forward response bytes" {
  let wire = b"HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello"
  guard @client.decode_http_forward_response_prefix(
      @client.Get,
      wire,
      max_body_bytes=64,
    )
    is @client.HttpForwardResponsePrefix::Complete(head, body, consumed) else {
    fail("expected a complete buffered response")
  }
  assert_eq(head.status, 200)
  assert_eq(body, b"hello")
  assert_eq(consumed, wire.length())
}
```

The decoder does not read from a connection, infer EOF, or follow redirects.
The caller must treat EOF while incomplete as a failed read. Chunked and
close-delimited delivery are still unsupported, and an unconsumed suffix does
not imply the connection can be reused.

### Send through a proxy with Client

Pass a parsed `HttpForwardProxy` to
`client.send_http_via_proxy(request, proxy=...)` to send a headerless, bodyless
GET or HEAD to a plain HTTP destination. The Client contacts only the proxy;
the request line uses the absolute destination URL and Host names that
destination. The Client deadline includes connecting to the proxy and
reading the response. The cap counts decoded body bytes. HEAD, bodyless
statuses, fixed-length bodies, and plain chunked bodies are supported. For
a decoded chunked body the Client discards trailers and removes the consumed
`Transfer-Encoding` and `Trailer` headers. Close-delimited bodies and other
transfer codings are outside this method's scope.

The method closes the connection rather than pooling it. It neither sends nor
stores cookies, and does not follow redirects, authenticate to the proxy,
retry or fall back to a direct connection. It leaves `Client::send` unchanged.
Use the callback API below when you need to acquire or own the connection
yourself.

### Exchange on a caller-owned channel

`HttpForwardProxy::exchange_once` runs one GET or HEAD using your callbacks
for the same channel to the configured proxy. `write(route, bytes)` must write
the complete request head; the route identifies the proxy, not the origin the
request names. `read(limit)` must return 1 to `limit` bytes from that channel,
or `None` at EOF. The callback is never asked for more than 8 KiB at once.

Pass an explicit body cap and a positive `timeout_ms`. The deadline covers the
write and all reads together. It is cooperative: callbacks must yield and
respect cancellation. `HttpForwardExchangeError` reports timeout, premature
EOF, and other failures without retrying. A successful
`HttpForwardExchangeResult` contains the final head, owned body, and any
bytes read ahead in `unread`. Only bodyless and fixed-length replies are
supported; the caller still owns the channel, cleanup, and unread bytes.

```mbt check
///|
async test "exchange one forward request with in-memory callbacks" {
  let proxy = @client.HttpForwardProxy::parse("http://relay.test:3128")
  let result = proxy.exchange_once(
    @client.Get,
    "http://catalog.test/items",
    write=(route, _) => assert_eq(route.proxy_authority, "relay.test:3128"),
    read=_ => Some(b"HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello"),
    max_body_bytes=64,
    timeout_ms=1000,
  )
  assert_eq(result.head.status, 200)
  assert_eq(result.body, b"hello")
}
```

This API does not choose or open a connection, switch `Client::send` to a
proxy, or decide whether a channel is reusable. On failure, the caller must
handle a potentially incomplete write or response before using the channel
again.

`follow_http2_same_origin_redirects` optionally coordinates a bounded chain of
one-shot cleartext HTTP/2 GETs. Supply a fresh detailed exchange callback and
an explicit hop cap. It returns the final URL and response, and refuses a
different scheme, host, or port without opening another exchange. The
callback still owns its connection, cleanup, and deadlines.

For a legacy plain proxy that sends neither Content-Length nor
Transfer-Encoding, `HttpForwardProxy::exchange_once_with_eof_body` can read the
response body to EOF under the same deadline and caller-set body cap. It does
not treat other transfer codings as raw bodies. This is opt-in: EOF cannot
distinguish a complete close-delimited response from an early disconnect.
The caller still owns and closes the channel.

`http2_post_once` sends one buffered body of at most 16 KiB over
caller-owned cleartext prior-knowledge HTTP/2 callbacks. Supply the content
type; the client writes the exact Content-Length. The body must fit the peer's
initial stream window and is sent in at most one DATA frame. The detailed result
keeps response trailers separate. It does not stream uploads, follow redirects,
retry the POST, dial, or negotiate TLS.

### Default HTTPS protocol selection

`Client::send` can negotiate HTTP/2 or HTTP/1.1 for native direct, bodyless
GET and HEAD, buffered POST, direct nonempty buffered PUT/PATCH, and
bodyless direct DELETE to a DNS hostname with verified TLS and supported
limits. A buffered upload requires one valid Content-Type and
at most 32 KiB; the same bytes are written with Content-Length on HTTP/1.1.
A direct empty POST sends Content-Length: 0 and needs no Content-Type;
if one is supplied it is validated as before. Direct negotiated HTTP/2
buffered uploads also use flow control when `max_idle_per_host` is zero.
Configured CONNECT uses the same flow-control owner for a buffered upload
on its verified tunnel. In both cases the client completes one exchange on
a private connection without pooling it. The remaining sequential paths and
explicit one-shot helpers require uploads to fit the peer's initial stream
credit. These requests may have one
bounded Accept header; the Client still supplies
Accept-Encoding and applicable cookie-jar entries. Other custom request
headers, unsupported body shapes, other methods, plain HTTP, non-DNS origins,
unsupported provider/options, and requests with an existing legacy H1 idle
connection use the existing HTTP/1.1 path.

The selected verified TLS connection carries the request. HTTP/1.1 keeps
OpenSSL's system TLS defaults and existing hostname compatibility. The
HTTP/2 selection requires TLS 1.2 or 1.3 with an approved AEAD suite and a
matching certificate subjectAltName before sending a request. It also rejects
negotiated TLS compression and disables TLS renegotiation on that connection
before writing any HTTP/2 data. Default
connections use the legacy client's address selection; explicit one-shot
HTTPS/2 still tries only its first resolved address. The Client does
not switch protocols after attempting an application write and never retries
a POST transport failure or a direct negotiated PUT, PATCH or DELETE failure. Negotiated
persistent HTTP/1.1 sockets may be pooled, keyed by origin and TLS trust.
When using the separate sequential HTTP/2 path, eligible direct GET/HEAD
using system trust and a configured deadline of at least 3000 ms can reuse
an exact-origin lease with one active request per lease. On that path,
requests with jar cookies and responses that set cookies are not pooled;
custom roots, shorter deadlines, buffered uploads, CONNECT and explicit
one-shot APIs remain fresh. Multiplexing and streaming are handled by the
separate default mux driver and streaming upload API described above.

The idle HTTP/2 pool holds at most 16 leases across origins and at most one
per origin, within the existing per-origin limit. It checks 30 seconds since
last return and two minutes since TLS establishment when borrowing or
returning a lease. Expiration is lazy, with no autonomous timer; these are
reuse limits, not certificate trust expiration. Close and replace the
Client when system trust changes. An idle probe has a bounded share of the
existing attempt deadline; a failed probe discards the old lease before
application bytes, never replaying a request already attempted on HTTP/2.
Redirects still use the default Client's method and credential rules.
See the [runnable example](../examples/alpn_client/README.md).

### Configure HTTP CONNECT on the default Client

Call `client.https_connect_proxy(HttpForwardProxy::parse(...))`, then use
`Client::send`. It accepts the same bounded verified HTTPS request shapes as
direct negotiation: GET, HEAD, bodyless OPTIONS with supported request
metadata, bodyless DELETE, empty POST, and buffered POST, PUT or PATCH
(up to 32 KiB with Content-Type). Plain
HTTP, non-DNS destinations, unverified trust, and unsupported request shapes
fail rather than connecting directly. Cross-origin redirects fail;
same-origin redirects open a new tunnel, preserving the normal redirect
method rules. A buffered HTTP/2 upload uses origin flow control on that
tunnel; it does not require the entire body to fit the opening window.

```sh
python3 -B scripts/load/client_default_loopback.py --filter 'default CONNECT HTTP2 buffered write*'
```

The CONNECT request targets the origin authority. With
`Client::proxy_auth(user, password)`, Basic credentials are sent only to the
proxy. TLS verification, SNI, application headers and applicable jar cookies
belong to the origin inside the tunnel. There is no automatic discovery,
tunnel pooling or direct fallback after a tunnel, TLS or request failure.
A tunnel request is not automatically retried. The `send_upload` and `send_stream` methods
described above can also use configured CONNECT. To send directly
again, use the client without this configuration.

The independent HTTP/2-only fixture verifies a bounded `If-None-Match` GET
through an authenticated CONNECT tunnel: the origin observes h2 and no proxy
credentials, and the final 304 has no body. A separate same-origin GET
redirect verifies that both hops arrive through distinct authenticated CONNECT
tunnels with fresh HTTP/2 streams, and checks the exact final URL and body.
The same fixture accepts an exact buffered JSON POST, returns 303, and
requires the receipt GET to preserve Accept without resending the upload.
The peer confirms two distinct authenticated tunnels and HTTPS HTTP/2
sessions. A separate check warms a direct HTTP/2 session, sends one GET
through a CONNECT-configured variant, then verifies the original client
reuses its direct session. The peer reports a different session for the
tunnel and verifies the next stream on the original direct session. A second fixture verifies an OPTIONS capability check, empty POST, exact
PATCH, GET readback, DELETE and confirmation GET on six distinct authenticated
tunnels per protocol, for both negotiated HTTP/1.1 and HTTP/2. Reproduce these
checks locally:

```sh
python3 -B scripts/load/client_default_loopback.py --filter 'authenticated CONNECT*'
```

### Configure plain HTTP forwarding on the default Client

Use a plain HTTP proxy you trust with the destination URL and response data:

```moonbit nocheck
///|
let client = @client.Client::new().http_forward_proxy(
  @client.HttpForwardProxy::parse("http://127.0.0.1:3128"),
)

///|
let response = client.send(
  @client.Request::new(verb="GET", url="http://catalog.example.test/books"),
)
```

This configuration sends bodyless GET/HEAD to plain HTTP origins with at
most one bounded `Accept`, using the same grammar as direct negotiated HTTPS.
The client dials the proxy and writes the origin's absolute-form URL (without
its fragment) and Host. It supports bounded fixed-length and chunked responses
and uses the configured timeout per hop. `send` follows only same-origin
redirects, using a fresh proxy connection per hop. Other caller headers and
request bodies remain unsupported by this GET/HEAD path.

Default `Client::send` also accepts a nonempty buffered POST up to 32 KiB
with exactly one valid Content-Type and optional bounded Accept. A same-origin
303 can return a bodyless GET receipt on a fresh proxy connection, preserving
Accept but discarding the request body and its representation headers; 301/302
keep the existing body-discarding rewrite. A 307 or 308 with a redirect target
raises `BadRedirect` rather than resending the POST. There is no automatic
transport retry. Caller Authorization and Cookie headers remain unsupported;
the explicit `send_http_via_proxy` and callback helpers remain headerless
GET/HEAD-only. A local independent proxy verifies one ordinary JSON POST,
one fresh negotiated receipt GET, and one HEAD preserving representation
length at a zero body cap, without forwarding origin credentials.

```sh
python3 -B scripts/load/client_default_loopback.py --filter 'default configured forward Accept*'
```

If you explicitly enable `with_scoped_cookies()`, default `Client::send`
selects matching origin cookies on each hop and applies Set-Cookie from the
origin response. This lets an ordinary GET read back a preference set by a
streamed upload through the same proxy. Without the opt-in, default
forwarded GET/HEAD remains cookie-free; `send_http_via_proxy` always remains
cookie-free. A cleartext proxy can see origin request and response data, so
use it only on a trusted network. `proxy_auth` sends credentials only to
the configured proxy; a 407 does not update the jar.

For either explicitly configured forward or CONNECT proxy, a failed first
DNS-selected TCP connection may try one concrete address in the opposite
IP family on the same port, within the same connection deadline. This happens
before any proxy credentials, HTTP request or TLS handshake bytes are sent;
numeric proxies still use one TCP attempt. A connected proxy is not retried
and the destination is never dialed directly. The explicit one-shot
`send_http_via_proxy` retains its first-address-only dialing boundary. The
independent loopback proof reserves the first localhost family without a
listener, then verifies exact buffered and streamed forward/CONNECT GETs
through an owned proxy listening on the other family (both TLS protocols),
as well as streamed uploads and a forwarded POST/response exchange.

```sh
python3 -B scripts/load/client_proxy_family_smoke.py
```

There is no automatic proxy discovery, pooling, request retry, or direct
fallback in this GET/HEAD path. The last explicit proxy configuration replaces
the previous one: `http_forward_proxy` selects plain HTTP forwarding and
`https_connect_proxy` selects HTTPS CONNECT. Clients without either
configuration retain direct behavior. See the
[runnable example](../examples/alpn_client/README.md).

### Opt-in verified HTTPS HTTP/2 GET, HEAD and POST

Use `Client::send_https2(request)` for a direct request to an HTTPS URL.
It resolves the URL hostname and makes one TCP attempt to the first address
returned by the OS, using the URL's port. The original hostname still supplies
SNI, certificate verification and HTTP/2 authority. One deadline covers
resolution through the response. It never tries another address or falls
back to HTTP/1.1, and does not follow redirects.

`Client::send_https2_once(request, peer=...)` sends one request to a numeric TCP endpoint.
GET and HEAD must be bodyless. All three methods may carry one Accept field of at most 256
printable ASCII bytes, with no surrounding whitespace. No other custom request
headers are accepted for GET or HEAD. HEAD returns an empty body and
preserves representation headers such as Content-Length. POST accepts one
Content-Type header and a buffered body up to 32 KiB in at most two DATA
frames. The entire body must fit the peer’s initial stream credit before the
request head is sent. The URL supplies the DNS hostname and authority; TLS
verifies that hostname, uses configured trusted roots and requires `h2` ALPN.
The per-attempt timeout and response limit apply, up to 1 MiB.
No unverified trust, cookie jar, redirect following, pooling, retry, or
HTTP/1.1 fallback. Response headers remain available in `Response`.
These opt-ins still require `h2`. Reproduce the Node loopback check with
`python3 -B server/tls_client_interop/memory_bio_smoke.py --shanhai`. Add
`--origin` for a direct GET to a resolved localhost URL on the fixture port.
Add `--accept` to verify a standard Accept field.
For the explicit-peer path, add
`--head` to check the empty body and retained Content-Length, or `--post` to
check an ordinary JSON upload. Combine `--origin --post --accept` to verify
that workflow on the resolved-origin path. Add `--large-post` for a
20 KiB binary upload over two DATA frames. For a 70,000-byte GET that exceeds the initial
HTTP/2 receive window, add `--asset exact` to verify it fits its configured
cap, or `--asset one-short` to verify it is rejected at a 69,999-byte cap.


Set `http_connect=true` to use an explicitly configured HTTP/1 proxy as
`peer`, including its numeric address and port. A successful CONNECT is
required before TLS starts, and TLS still verifies the original DNS origin.
Proxy credentials and automatic proxy discovery are not supported. Add
`--proxy` to the loopback check to reproduce the fixed proxy path.

### Opt-in same-origin HTTPS HTTP/2 redirects

Use `Client::send_https2_follow_same_origin(request, peer=..., max_hops=...)`
for a bodyless GET or HEAD when redirects are expected. An optional Accept
field is retained on each same-origin follow-up.
Only 301, 302, 303, 307 and 308 with one nonempty Location are followed.
The method stays GET or HEAD, including for a 303. The final `Response.url`
reflects the resolved path and query.

Every hop uses freshly verified TLS, the original HTTPS authority, and the
same numeric endpoint or explicit CONNECT proxy. If you omit `peer=`, the
first connection resolves the URL hostname; the remaining hops use the
connected numeric address without resolving again. CONNECT still requires
an explicit peer. A different scheme, host or
port is rejected rather than contacted. The response cap applies to each
hop, but `Client::timeout_ms` is one budget for the entire chain. A hop limit of
zero permits the initial request; the maximum is 16. No cookies, pooling,
POST replay, or fallback are added, and `send_https2_once` still does not follow
redirects.

Reproduce a relative redirect over loopback TLS with
`python3 -B server/tls_client_interop/memory_bio_smoke.py --shanhai --redirect get`
or use `--redirect head` for a bodyless 303 follow-up. Add `--origin`
to resolve and pin the first connection instead of supplying a numeric peer.


## Opt into host-only scoped cookies

`Client::new().with_scoped_cookies()` starts a fresh private automatic jar.
Client option variants copied from that result share the jar. The default
Client keeps its legacy behavior: the public `cookies` and `secure_cookies`
maps retain their previous behavior and callers may still edit them. They
are not imported, consulted or updated in scoped mode.

Scoped cookies match only the host that supplied them and a slash-delimited
request path. An absent Path uses the response request's directory. Longer
paths are serialized first; same-name entries at different paths can coexist.
`Max-Age` counts whole seconds from receipt on a monotonic clock; zero and
negative values remove only that host/name/path. Secure cookies are only
accepted and sent over HTTPS. Cookies marked Domain or with only Expires are
not accepted. Use canonical response attributes such as
`Path=/catalog; Max-Age=60`, without spaces around the attribute's `=`.
The standard HTTP transport may parse Set-Cookie before the jar sees it;
the jar normalizes path whitespace that is still available, but cannot
recover a Max-Age value the transport already discarded. Noncanonical
attribute formatting is not guaranteed to behave identically across
transports. This is an in-memory service client, not browser or public
suffix behavior; it does not add cookies to exchanges that previously did
not consult a jar. Storage is capped at 256 entries and headers at 4096
bytes; existing entries can still be updated once the jar is full.

The independent Node fixture verifies default-path and explicit-path
preferences, ordering, expiry and legacy map compatibility over plain HTTP,
verified HTTPS/1.1 and verified HTTP/2:

```sh
python3 -B scripts/load/client_default_loopback.py --filter 'scoped cookie jar selects*'
```
