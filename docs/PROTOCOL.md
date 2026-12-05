# Protocol behavior

This document records the exact protocol behavior Shanhai implements, version by
version, so a change in behavior is a change in this file.

## Versions

| Version | State |
|---|---|
| HTTP/1.0 | supported: parsed, keep-alive defaults off, no chunked framing emitted (close-delimited), `Transfer-Encoding` stripped from responses |
| HTTP/1.1 | supported: chunked, keep-alive, pipelining |
| HTTP/2 | planned — Phase 5c |
| HTTP/3 (QUIC) | planned — Phase 5e |

A version is only marked supported when it has a test against a real client.

## Request head

- Request line: `METHOD SP request-target SP HTTP-version CRLF`.
- Accepted versions: `HTTP/1.0`, `HTTP/1.1`. Anything else is a `505`.
- The keep-alive default is version-based: persistent for 1.1, non-persistent
  for 1.0 unless `Connection: keep-alive` is present.
- `request-target` is split at the first `?`; a fragment is discarded. The path
  and raw query are preserved separately.
- Every byte of the method, target, and version is checked to be ASCII; a
  non-ASCII byte is rejected as malformed rather than decoded.
- Header names must match the RFC 9110 token grammar. Header values may not
  contain CR, LF, or NUL.

### Limits

| Limit | Default | Exceeded by |
|---|---|---|
| head bytes | 16 KiB | `431` |
| header fields | 100 | `431` |
| header line | 8 KiB | `431` |

The parser is a pull parser over a byte prefix. It returns `Incomplete` until a
complete head is present, so the server can feed arbitrary chunks without
tracking a state machine.

## Body framing

- `Content-Length` and `Transfer-Encoding` together are **rejected**. This is
  the request-smuggling ambiguity, not a compatibility case.
- `Transfer-Encoding: chunked` is decoded; any other transfer coding is
  `501`-class (reported as a framing conflict for requests).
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
- 1xx, 204, and 304 responses never carry a body.

## Dates

- Always written as IMF-fixdate (`Sun, 06 Nov 1994 08:49:37 GMT`).
- Parsed from IMF-fixdate, RFC 850, and asctime.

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
- Control frames must be unfragmented and ≤125 bytes.
- Ping is answered with a Pong carrying the same payload.
- A fragmented message is assembled across `Continuation` frames.

## TLS

- TLS is terminated by Shanhai's binding; the HTTP layer is unchanged above it.
- The handshake is pumped from the async loop; the record layer never blocks.
- The certificate and key are PEM files loaded by OpenSSL; a mismatched pair is
  rejected at startup.
