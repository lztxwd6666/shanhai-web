# shanhai/ws

WebSocket framing and handshake (RFC 6455).

```moonbit nocheck
let key = validate(req) catch { _ => return Response::text("bad").status(400) }
upgrade_response(req, key)               // 101 with Sec-WebSocket-Accept
```

- `encode` / `decode` are byte-array functions, usable over any transport.
- Masking rules are enforced by direction: clients mask, servers must not.
- Reserved bits, control-frame size, and fragmentation are validated.
- `Conn` assembles fragmented messages, answers pings, and handles close.

## Serving a WebSocket

Use the app returned by `with_echo`. The echo keeps the message type:
text is sent as text, and binary payloads are sent back unchanged.

```mbt check
///|
pub fn with_echo(app : @web.App) -> @web.App {
  app.try_get("/chat", req => {
    let key = @ws.validate(req) catch {
      _ => return @web.Response::text("bad").status(400)
    }
    let deflate = @ws.negotiate(req)
    @ws.accept(req, key, deflate?, async fn(conn) {
      while conn.recv() is Some(message) {
        match message.opcode {
          @ws.Opcode::Text =>
            conn.send_text(@utf8.decode_lossy(message.payload))
          @ws.Opcode::Binary => conn.send_binary(message.payload)
          _ => ()
        }
      }
    })
  })
}
```

`accept` builds the 101 response, includes the negotiated extension when
provided, and runs the loop over the upgraded connection. The callback
owns the connection's reader and writer until it returns; stop or join
its tasks before returning. On ordinary return, the takeover sends
Close 1000 if still open and allows a **single 1000 ms cooperative grace**
for the Close write and peer reply together. If the application already
sent Close, the takeover waits without sending another. Any already
in-flight application messages during closing are discarded; owed Pong
and Close frames still work. A healthy peer response or EOF completes the
wait promptly. A quiet peer or stalled cooperative write ends at the
grace instead. A handler error keeps the previous best-effort Close 1000
if still open (or leaves an already-started Close alone), without waiting
for a peer reply; its write is also bounded. The takeover then retires
the connection and the HTTP driver releases its transport.

Cancellation during the application handler attempts one best-effort
Close 1001 if still open, with its own 1000 ms bound on that write and no
reply wait. Cancellation during ordinary finalization does not replace an
already-started normal Close with 1001. The server's configured process
drain deadline remains independent; the WebSocket grace is not a new
idle timeout or a guarantee that an uncooperative callback will yield.

The server sends text, binary and compressed-capable messages in frames
of at most 64 KiB. A message within an owned client's existing 4 MiB
message cap can span multiple frames without relaxing its frame limit. Continuation frames
preserve the complete byte sequence, including a UTF-8 scalar split across
frames. For compressed messages only the first frame carries RSV1. The
existing write lock owns the whole message, preventing data interleaving;
control and close writes use that same lock. A failed fragmented send
reports `Disconnected` and retires the connection rather than allowing
new messages or queued control frames to follow a partial one. A local Close
waiting for the writer has not begun the handshake; cancelling that wait
does not claim that a Close was sent. If the peer initiates Close while
the local request is still unsent, the server echoes the peer's payload
once. If the local Close already owns the writer, a healthy peer reply
waits for that actual write, and a failed or cancelled write retires the
connection before releasing its mutex. Application Pings are refused once
Closing begins; an owed Pong to a Ping before the peer Close is still sent.
If the receiver is cancelled while its peer-initiated Close echo or
completion of an in-flight local Close waits for a busy writer, it retires
the connection without claiming a completed handshake. Cancellation propagates to that receiver. A transport callback
already in flight may finish, but the sender reports `Disconnected`
and starts no next fragment, and queued data/control writes remain refused.
No write is shielded indefinitely merely to deliver an abandoned echo.
The default inbound frame and message limits
remain unchanged; there is no new outbound message-size restriction.
For a custom `Conn::new(max_message=...)`, the configured receive cap
applies to the complete uncompressed message regardless of fragmentation.
A valid text or binary message exactly at that byte cap is accepted; one
above it fails with Close 1009 even if it fits a single allowed frame.
The per-frame and compressed-message limits are otherwise unchanged.

On normal server-initiated closure, `Conn::close()` sends Close 1000 and
`Conn::recv()` finishes the handshake when the peer replies, without
echoing a second Close. When the peer initiates closure, `recv()` echoes
the validated Close once. This follows [RFC 6455 §5.5.1](https://www.rfc-editor.org/rfc/rfc6455.html#section-5.5.1).

Run `Conn::keepalive(interval_ms=...)` alongside the receiving task when
an idle connection needs periodic liveness checks. A responsive peer gets
one Ping per interval. When the reply is late, the same Ping remains
outstanding for a second interval; an unrelated Pong does not satisfy it.
Only after both intervals pass without the matching reply does keepalive
send Close 1001. The loop exits when closing begins. An independent
Python loopback checks a matching Pong after the first 300 ms interval,
then a normal catalog request, exact receipt and Close 1000:

```sh
moon run server/ws_protocol_interop --target native --frozen --deny-warn -- --delayed-pong
```

## permessage-deflate

`negotiate(req)` picks the first supported offer across all
`Sec-WebSocket-Extensions` fields. It declines unsupported or repeated
parameters, including `server_max_window_bits` (the encoder has a fixed
window), and returns `None` without zlib. The connection still works
without compression.

Each direction starts with a fresh window per message. The response includes
both `server_no_context_takeover` and `client_no_context_takeover`; otherwise a
client can refer to earlier messages that the one-shot inflater no longer has.
See [RFC 7692 §§7.1–7.2](https://www.rfc-editor.org/rfc/rfc7692#section-7.1)
and [RFC 6455 §11.3.2](https://www.rfc-editor.org/rfc/rfc6455#section-11.3.2).

`send_text_compressed` compresses a message when that makes it smaller and sets
RSV1; `recv` decompresses a message whose first frame had RSV1. Decompression is
capped at the connection's `max_message`, so a small compressed frame cannot
expand without bound.

The frame codec preserves RSV1 and rejects RSV2/RSV3: RSV1 belongs to this
extension, and an unknown reserved bit is a protocol error.

## Owned WebSocket client

`ClientSession::connect("localhost", port=8080, target="/chat")` opens one
native direct trusted `ws://` connection and owns its handshake, TCP and
remaining opening bytes. Plaintext modes also accept a bracketed numeric
IPv6 host, for example `ClientSession::connect("[::1]", port=8080)`,
with the port supplied separately. The opening keeps the exact bracketed
Host header and makes one numeric connection attempt without DNS or
fallback. Unbracketed literals, embedded ports, zone IDs and IPvFuture
are not supported. Verified WSS still requires a DNS hostname; this
does not widen TLS or plaintext bearer credentials.

For direct plaintext DNS endpoints, a failed TCP connection may try one
opposite-family DNS address, using the same opening deadline and original
Host and port. Both candidate addresses must be concrete, and IPv4-mapped
IPv6 representations cannot trigger or satisfy an alternate family attempt.
A numeric peer is still attempted once; no opening bytes are sent until the TCP transport
is selected. The client never repeats the Upgrade after it is sent.
This is not an automatic session reconnect or full all-address failover.
An independent [IPv4-only localhost peer](../examples/ws_client_probe/README.md#direct-trusted-dns-loopback)
checks one opening, greeting, exact receipt and normal Close.

It accepts up to eight bodyless HTTP/1.1 informational
responses before the final response. For example, a `103 Early Hints` is
skipped without fetching its links, repeating the request, or extending the
original deadline. The final `101` still has to pass WebSocket validation.
The frozen caller-owned `exchange_client_opening` still checks the first head only.

The [IPv6 owned-session example](../examples/ws_client_probe/README.md#direct-trusted-ipv6-loopback)
checks one IPv6-only opening, exact Host, greeting, text receipt and normal
Close in each of the ordinary plaintext, required subprotocol and opt-in
stateless compression modes against an independent Python standard-library peer.

```moonbit nocheck
let client = @ws.ClientSession::connect("localhost", port=8080, target="/chat")
defer client.abort()
client.send_text("hello")
if client.recv() is Some(reply) {
  println(reply.text())
}
client.close()
```

Send a complete text or binary message with `send_text` or `send_binary`;
each outgoing message is bounded to 4 MiB and fragmented when needed
into frames of at most 64 KiB, using one operation deadline for the entire
message. The session aborts rather than replaying if a send fails. `recv` returns a complete
uncompressed `Message`, handling fragments up to 4 MiB and 1024 data
frames per message, including across Ping operations. Each receive processes
at most 1024 frames. It answers Ping with matching Pong while receiving, validates UTF-8
after text reassembly, echoes an observed peer Close and returns None.
An unexpected transport EOF is an error, not a normal Close. Each outgoing
frame uses a fresh platform-generated mask. `close` sends normal status 1000
and waits for the peer within the operation deadline. `abort()` stops without
sending a Close or waiting for a reply. It releases the connection and wakes a pending
`recv()` with `Disconnected`; it does not wait for silence to time out,
invent a peer Close, or reconnect. A failed I/O operation releases the session, and a concurrent
operation is refused; this is a single-owner session, not a background
reader or keepalive engine.

Call `ping()` to send one Ping and wait for the matching Pong within the
operation deadline. It does not run in the background. Messages that arrive
first are delivered by `recv()` in order, up to eight messages and 4 MiB
combined; exceeding either limit aborts the session with `MessageLimit`.
An unfinished message remains available to the next receive. If the peer
closes normally before answering, `ping()` returns `false` and already
queued messages remain readable. Once drained, a further receive reports
`Disconnected`; explicit abort discards queued messages. An already-cancelled
task cannot take a queued message before starting any I/O; the queue stays
available to the next owner, even after an observed peer Close. Cancellation
during an active I/O receive still releases the transport.

The native coverage harness includes a fixed independent standard-library
Python loopback peer for FIFO text after a cancelled queued receive,
a fragment spanning Pong, and normal Close 1000 followed by transport EOF. Run only that instrumented case with
`python3 -B scripts/load/client_default_loopback.py --ws-owned-ping-only`.
To exercise local abort, run `python3 -B scripts/load/client_default_loopback.py --ws-owned-abort-only`
for plaintext or `--ws-owned-abort-tls-only` for WSS with a temporary CA and verified
`localhost` hostname. The Python peer sees a matching Pong during the pending receive,
then no WebSocket Close or second connection as the owner aborts. The client gets
`Disconnected` and records no peer Close. The plaintext command also checks a
different point in the handshake: the peer receives the client's masked Close
1000 with reason `done`, then the owner aborts before the peer replies.
`close_with()` raises `Disconnected`, `peer_close()` stays `None`, and the
peer sees transport EOF without a second Close or redial. The WSS case does
not assert a particular TLS shutdown alert.
The same independent peer sends a `103`, a valid `101` and a greeting in one
write, then checks a binary round-trip and a peer-initiated Unicode Close 1000: `python3 -B scripts/load/client_default_loopback.py --ws-owned-binary-only`.
A third independent test uses an isolated temporary CA to verify an authenticated
WSS opening, ordered subprotocol offers, selected receipt and normal TLS shutdown:
`python3 -B scripts/load/client_default_loopback.py --ws-owned-auth-tls-only`.
The separate Python websockets interoperability probe remains available.

For an endpoint that requires an application subprotocol, use
`ClientSession::connect_protocol(host, protocol="catalog.v2", port=..., secure=...)`.
The peer must select that exact token before the session can send messages.
Pass `compressed=true` to require stateless permessage-deflate with both
no-context-takeover flags in addition to that token. The default is uncompressed. Use verified TLS for endpoints outside trusted
plaintext environments.

For a rolling upgrade, `ClientSession::connect_tls_protocols` opens one
verified direct WSS connection, offering one to eight distinct HTTP tokens
(up to 256 bytes each). It returns the owned session and the selected token;
the peer must select one of the offers. This constructor does not negotiate
compression or redial. Use the returned token to choose the application
message format. A protected rolling upgrade can provide an explicit
`bearer_token` to this same factory. It uses the same verified-opening
bearer grammar as `connect_tls` and does not store the token or forward it
beyond the opening request.

For verified direct WSS, use
`ClientSession::connect_tls("localhost", port=8443, target="/chat", ca_file="ca.pem")`.
Omit `ca_file` for system trust. This uses the existing native async TLS
client with the original DNS hostname and SNI, no ALPN offer, and a single
deadline covering TCP, TLS and WebSocket opening. Normal Close also runs TLS
shutdown under that deadline before releasing the transport; abort is an
immediate release. The owned TLS loopback verifies the temporary CA, original
SNI, HTTP/1 upgrade with no ALPN selected, both close directions and the same
message exchange without plaintext fallback.

For an owned compression session, opt in explicitly with
`ClientSession::connect_deflate("localhost", port=8443, secure=true, ca_file="ca.pem")`
(or `secure=false` only for a trusted plaintext peer). This mode requires
the existing deflate provider and a selected `permessage-deflate` extension
with exactly both no-context-takeover flags and default windows. Missing or
different negotiation is an opening error, never a silent extension-policy
fallback. The original constructors and pure opening helpers remain
extension-free. Each compression stream resets per message; messages are
compressed only when the result is smaller, then fragmented as needed.
Incoming compressed fragments are assembled within the wire bound, inflated
after FIN with the existing decoded-size cap, and then validated as UTF-8
for text. Control frames never use compression. The independent Python
peer records both directions' actual RSV1 use and verifies a compressed,
fragmented message with interleaved Ping; it exercises this opt-in over
ordinary WS and verified WSS.

This owned slice is experimental: plaintext DNS/IPv4 or verified TLS DNS
only. It supports one required application subprotocol, optionally combined with
stateless compression. Proxies, redirects, automatic reconnect and simultaneous
operations are not provided. Other compression negotiation modes remain unsupported.
The independent [loopback probe](../examples/ws_client_probe/README.md)
verifies multiple messages on one connection, incoming UTF-8 fragmentation
with a matching Pong before the last fragment, binary echo, and outgoing
~70 KiB UTF-8 documents and exact two-frame 128 KiB binary attachments on
both plaintext and verified TLS. Both normal close directions are checked.

### Authorize a verified opening

The existing `ClientSession::connect_tls` accepts an explicit
`bearer_token` for a single direct WSS Upgrade. It is validated before
dialing and sent only after the peer's TLS certificate is verified.
The token is limited to 4096 ASCII bearer characters (letters, digits,
`-._~+/`, and optional trailing `=` padding); invalid input raises
`InvalidEndpoint` without echoing the token.

The same option is available on `connect_protocol` with `secure=true`,
including when `compressed=true`. This allows a gateway to require
authorization, an application subprotocol, and stateless compression on
one opening. Supplying a bearer token with `secure=false` is rejected
before dialing. The standalone compression, multiple-offer, and raw
opening helpers have not changed.

The session does not store the credential, send it to a proxy, forward it
through redirects or replay it on reconnect. These restrictions refer only
to this per-opening credential, not application messages.

### Send an application Close

`session.close()` sends code 1000 with no reason. When the client and peer
agree on an application completion signal, use
`session.close_with(code=4001, reason="catalog complete: 書架")`.
The allowed codes are 1000 (normal), 1001 (going away), 3000–4999, and the
following choices after receiving a valid message:

- **1003:** unsupported type, such as a binary notice in a text-only feed.
- **1008:** an application policy, such as receiving the wrong topic, when
  no more specific code fits or the client chooses not to disclose details.
- **1009:** the delivered message exceeds what the application can process.

The reason may contain up to 123 UTF-8 bytes. These choices do not make
`recv()` enforce application rules or change the session's transport limits.
See [RFC 6455 §7.4.1](https://www.rfc-editor.org/rfc/rfc6455.html#section-7.4.1).

Invalid input raises `InvalidClose` before writing a frame
or closing the live session. The operation uses the same masking, deadline
and closing handshake as `close()`. The peer may send a different reply:
`session.peer_close()` is the exact validated peer payload, not a copy of the
local arguments.

### Read the peer's Close

After a normal `recv()` returns `None` or `close()` / `close_with()` completes, call
`session.peer_close()` to read the last validated peer Close. It contains
an optional numeric code and an exact UTF-8 reason. A valid empty Close
returns an observation with no code and an empty reason; no observed Close
returns `None`. A local abort alone does not record a Close. Observed
metadata remains available after the transport is released and does not
certify transport or TLS shutdown. The automatic echo and the return
values of `recv()` and `close()` are unchanged.

### Prepare an opening request and check the response

Use `build_client_opening` with a host authority and an encoded path and query
to build an HTTP/1.1 WebSocket opening head without extensions or subprotocols.
Send its `wire` on the caller-selected transport and retain its `key` for
validating that response. The builder does not open a connection.

When assembling a request yourself, generate a fresh `Sec-WebSocket-Key` with `generate_client_key` before
each opening request. If platform entropy is unavailable, stop rather than
reusing or inventing a key.

For an extension-free opening handshake, pass the parsed HTTP response head
to `validate_client_handshake` with the nonce and exact subprotocol offers
that were sent. A successful result contains the selected subprotocol, if
any. A non-101 HTTP response is not a WebSocket upgrade. The helper does not
send a request, negotiate extensions, or open a connection.

Use `exchange_client_opening` to write and check the opening over
caller-owned byte callbacks. It bounds the response head with the HTTP parser
limits and applies a cooperative deadline. After success, process the returned
`unread` bytes before reading again: a peer's first message can arrive with the
upgrade head. The function does not close the channel or exchange frames.

Use `decode_client_text` for a complete, uncompressed server text frame. It
returns the decoded text and the number of bytes consumed, or `None` if the
caller needs to read more. It does not receive fragmented messages or handle
control frames; keep any unconsumed bytes for the next read.
A single opening read can contain a complete frame and the start of the next
one. Remove only the bytes counted as consumed. If the remaining bytes decode
to `None`, append the next caller-owned chunk before decoding again.

The [native loopback probe](../examples/ws_client_probe/README.md) demonstrates
caller-owned TCP with a verified opening, matching Ping/Pong, and normal
Close initiated by either side against an independent peer. It does not provide a general client
session API.


## Client boundary in 1.x

The `ws` client surface is intentionally a set of lower-level, caller-owned
primitives: `generate_client_key`, `build_client_opening`,
`validate_client_handshake`, `exchange_client_opening`, `decode_client_text`,
and `encode_client_text`. They perform no dialing, TLS integration, reusable
session management, reconnection/cancellation loops, message fragmentation
assembly, or permessage-deflate negotiation. Server-side `Conn`/`accept`
provide the full frame and compression surface; a high-level client session is
not promised by this package in 1.x. The
[loopback probe](../examples/ws_client_probe/README.md) demonstrates verified opening,
Ping/Pong, and normal Close in both directions using these primitives.
`ws/client_boundary_test.mbt` locks the complete-frame, extension-free limits.

### Select an application subprotocol on the server

After `validate(req)`, call
`accept_with_protocols(req, key, supported=["catalog.v1"], on_open)`.
The caller's ordered list defines server preference. Selection is case-sensitive
and emits only one token from the client's offers. The callback receives the
selected token, or `None` when there is no overlap; the handshake still
succeeds in that case and omits the protocol header. Use `accept` to leave
subprotocol negotiation disabled. The optional `deflate` argument behaves as
it does for `accept`.

Run the independent plaintext loopback example with Python's `websockets` 16.0
already available:

```sh
moon run server/ws_protocol_interop --target native --frozen --deny-warn
```

The peer offers `catalog.v2, catalog.v1`. It checks that the Shanhai server
selects only `catalog.v1`, uses that protocol for an exact stock exchange, and
closes normally with code 1000.

To verify a server-initiated normal close after the final application
message, this mode uses only the Python standard library:

```sh
moon run server/ws_protocol_interop --target native --frozen --deny-warn -- --server-close
```

The handler sends the receipt, calls `Conn::close()`, then keeps reading with
`Conn::recv()` until the peer replies. The independent raw-socket Python
peer verifies the final text receipt, exactly one server Close 1000,
its own masked Close reply, and transport EOF with no further frame.
This exercises explicit handler-driven closure, not shutdown or the
default close written when a handler returns.


Verify one ordinary binary attachment with an independent Python standard-library
peer that sends 65,536 bytes plus an eight-byte tail across two masked frames:

```sh
moon run server/ws_protocol_interop --target native --frozen --deny-warn -- --fragmented-echo
```

The server echoes the same 65,544 bytes in a nonfinal binary frame and a final
continuation, both unmasked and within the default frame limit. The peer then
completes the single-Close handshake and observes transport EOF.


The default handler-return path (without calling `close()` or `recv()`
again inside the application) is independently checked with a healthy
peer and a quiet peer that never replies to Close:

```sh
moon run server/ws_protocol_interop --target native --frozen --deny-warn -- --handler-return
moon run server/ws_protocol_interop --target native --frozen --deny-warn -- --handler-return-no-reply
```

Both peers receive the final catalog text and only one server Close 1000.
The healthy peer delays its reply briefly, observes the connection still
open, replies, and promptly sees TCP EOF. The quiet peer sees EOF after
the bounded grace instead.
