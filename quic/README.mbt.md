# shanhai/quic

QUIC transport and HTTP/3 over libquiche.

For an established connection on which HTTP/3 has already been enabled,
`next_event()` polls for one event. Call it again after each event and stop
when it returns `None`, which means no event is ready now.

```mbt check
///|
pub fn drain_ready_events(
  conn : @quic.Conn,
  on_event : (@quic.Event) -> Unit,
) -> Unit raise @quic.QuicError {
  while conn.next_event() is Some(event) {
    on_event(event)
  }
}
```

This helper only drains ready events. It does not drive the QUIC connection;
the server driver handles transport I/O and timers.

## What this package owns, and what it does not

QUIC is a transport: TLS 1.3 carried inside QUIC, packet number spaces, loss
recovery, congestion control, connection migration. It does not exist in
`moonbitlang/core`, and reimplementing it would be a protocol stack of its own.

This package therefore **binds libquiche**, which provides the QUIC transport
and an HTTP/3 layer that owns QPACK. The split is the same as TLS: OpenSSL owns
the record layer, Shanhai owns the driver.

Shanhai owns:

| Piece | File |
|---|---|
| the binding surface: config, accept, feed, send, connection ids, HTTP/3 events | `lib.mbt`, `quiche_adapter.c` |
| a self-contained UDP socket (bind, receive with peer address, send) | `udp.mbt`, `quiche_adapter.c` |
| the HTTP/3 server loop and request mapping | `../server/h3.mbt` |
| response mapping, streaming and flow control | `../server/h3_response.mbt` |

## Runtime dependency

`libquiche` is resolved with `dlopen` at first use:

1. `$SHANHAI_QUICHE_LIB`, when set (an absolute path);
2. `libquiche.so`, `libquiche.so.0`, `libquiche.dylib` or `quiche.dll`
   on the loader path.

A host without it still serves HTTP/1.x and HTTP/2; `server.run_h3` reports a
clear `StartError` instead of silently narrowing the protocol set. `available()`
and `version()` say whether the library loaded.

## Why the UDP socket lives here

The standard library's `UdpServer` exposes receive but not `sendto`, and an
HTTP/3 server must do both on one socket. The binding owns a socket for exactly
this reason; it is a few lines of `bind`/`recvfrom`/`sendto`.

One listener owns the bound UDP endpoint. It advertises only `h3` on QUIC
([RFC 9114 §3.2](https://www.rfc-editor.org/rfc/rfc9114#section-3.2)).
The server counts a connection once towards `Config::max_connections`,
even while an Initial retransmission can use the original destination ID.
Each connection gets one transport timer. Closing or timing out drops both
IDs and frees the native state ([RFC 9000 §10](https://www.rfc-editor.org/rfc/rfc9000#section-10)).
Cancellation releases the remaining connections, listener and configuration.

## HTTP/3 stream behavior

Handlers and producers run per stream. Each response write flushes pending
datagrams; waiting for [QUIC credit](https://www.rfc-editor.org/rfc/rfc9000#section-4)
does not hold the UDP receive loop. The driver retries blocked [response
headers](https://docs.quic.tech/quiche/h3/struct.Connection.html#method.send_response)
and retains the unaccepted suffix of [partial body writes](https://docs.quic.tech/quiche/h3/struct.Connection.html#method.send_body).
A failed producer resets only its response stream instead of sending a
successful FIN ([RFC 9114 §8.1](https://www.rfc-editor.org/rfc/rfc9114#section-8.1)).

Ordinary routes buffer request bodies up to the matched limit. A streaming
route with no Content-Length or one valid length within that limit can read
through a single outstanding demand to the UDP loop. A provider Done is not
EOF: the driver waits for Finished and checks the declared count if present. If the handler has
already made its decision, the loop can stop only the request direction and
leave its response running. Request trailers are ignored, not reinterpreted
as new requests ([RFC 9114 §4.1](https://www.rfc-editor.org/rfc/rfc9114#section-4.1)).
Split Cookie fields are rejoined before application dispatch
([§4.2.1](https://www.rfc-editor.org/rfc/rfc9114#section-4.2.1)).
Other incremental request shapes and upgrades remain unsupported; streaming
responses such as SSE remain available.

## Verification

[Run the HTTP/3 example check](../examples/h3/README.md#verify) to exercise
the native driver with **aioquic**, an independent QUIC + HTTP/3 client.
The check covers simultaneous SSE/JSON streams, body flow control, upload
limits and reconnect. It is not a connection migration or loss-recovery test.
