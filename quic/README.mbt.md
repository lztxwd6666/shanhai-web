# shanhai/quic

QUIC transport and HTTP/3 over libquiche.

```moonbit nocheck
let config = Config::new(cert_path="cert.pem", key_path="key.pem")
let conn = Conn::accept(config, scid~, odcid~,
  local_host="127.0.0.1", local_port=4433,
  peer_host="127.0.0.1", peer_port=50000)
conn.feed(packet, local_host~="127.0.0.1", local_port~=4433,
                  peer_host~="127.0.0.1", peer_port~=50000)
if conn.is_established() {
  conn.enable_h3()
  for event in conn.next_event() { ... }
}
```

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

## Verification

`scripts/load/h3_smoke.py` drives `examples/h3` with **aioquic**, an independent
QUIC + HTTP/3 client, and asserts a plain and a JSON response.
