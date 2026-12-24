# shanhai/http2

The HTTP/2 wire protocol (RFC 9113), implemented directly on Shanhai's own
codecs. No third-party library, no C binding: HPACK, framing, and flow control
are plain MoonBit and run on native, linear Wasm and Wasm-GC. The
[nghttp2 comparison](../docs/PERFORMANCE.md#valid-hpack-header-block-interoperability)
can run the Wasm-GC header codec under `moonrun`. This does not provide an
HTTP/2 client connection or server listener inside the guest.

This in-process example reads the first request head from a sequence of
incoming bytes. Keep the same connection state between reads. For this
head-only inspection, it skips other events and returns `None` when no
request head is ready. A full driver must handle data and control events.

```mbt check
///|
fn read_request_line(
  conn : @http2.Http2Conn,
  raw_bytes : BytesView,
) -> String? raise @http2.Http2Error {
  conn.feed(raw_bytes)
  for ;; {
    match conn.next() {
      Some(@http2.Event::Headers(req)) =>
        return Some(req.verb + " " + req.target)
      Some(_) => continue
      None => return None
    }
  }
}

///|
test "read a request line after the rest of its bytes arrive" {
  let out = @buffer.Buffer()
  out.write_bytesview(@http2.client_preface())
  @http2.encode_frame(
    out,
    @http2.FrameType::Settings,
    0,
    0,
    @http2.encode_settings([]),
  )
  let fields = @http2.encode_fields([
    { name: ":method", value: "GET", },
    { name: ":scheme", value: "http", },
    { name: ":authority", value: "localhost", },
    { name: ":path", value: "/greet?name=ada", },
  ])
  @http2.encode_frame(
    out,
    @http2.FrameType::Headers,
    @http2.flag_end_headers() | @http2.flag_end_stream(),
    1,
    fields,
  )
  let wire = out.to_bytes()
  let conn = @http2.Http2Conn::new()
  let split = wire.length() - 1
  assert_eq(read_request_line(conn, wire[:split]), None)
  assert_eq(read_request_line(conn, wire[split:]), Some("GET /greet?name=ada"))
}
```

## What is here

| File | Contents |
|---|---|
| `frame.mbt` | frame header, all frame types, `SETTINGS`, `GOAWAY`, error codes |
| `hpack.mbt` | HPACK integer and string primitives, Huffman decision |
| `huffman.mbt` | the RFC 7541 Appendix B codec, verified against the RFC vectors |
| `static_table.mbt` | the 61-entry static table |
| `hpack_block.mbt` | header-block decode (with a dynamic table) and encode |
| `conn.mbt` | per-connection state machine: streams and flow control |
| `request_fields.mbt` | request head and trailer field handling |
| `settings.mbt` | server settings and peer setting changes |
| `send.mbt` | response framing: `HEADERS`, `DATA`, `WINDOW_UPDATE`, `GOAWAY` |

## Design

- **Receive is a pure state machine.** `feed` appends bytes; `next` returns one
  `Event` or `None`. Nothing in `http2` opens a socket, so a test can interleave
  frames for several streams and assert the exact event order.
- **One ACK per SETTINGS frame.** After each `next`, drain
  `take_settings_to_ack()` in a loop. One transport read can carry several
  settings changes. Pass each DATA event's application byte count and stream
  ID to `consume_received`, including zero for padding-only DATA. Its returned
  window increments include padding, which does not enter the request body.
- **Request trailers end the body.** A final HEADERS block, including any
  CONTINUATION frames, updates the HPACK table and produces an empty
  `Data(end=true)` event. Trailer values are discarded, not merged with
  the initial request fields or exposed to handlers.
- **The encoder never indexes.** `encode_fields` uses the static table and
  literals only. A response encoder that adds nothing to the dynamic table is in
  sync with every client's decoder by construction, which removes the entire
  class of table-desync bugs. The decoder supports the full dynamic table, so a
  client that indexes (every browser) is decoded correctly.
- **Receive-side limits are enforced, not negotiated away.** A header block is
  capped at 64 KiB before it is decoded — on both the single-frame
  `HEADERS`+`END_HEADERS` path and the `CONTINUATION` path, through one check in
  `decode_headers` — the decoded field list is capped at 32 KiB, and an inbound
  frame is capped at the `SETTINGS_MAX_FRAME_SIZE` *we* advertised, not the
  peer's value for frames it wants us to send.

## Connection driver

`server/h2.mbt` wires the state machine to `App`. The plaintext listener sniffs
the first bytes of a connection: the HTTP/2 preface (`PRI * HTTP/2.0…`) selects
the HTTP/2 driver, anything else is HTTP/1.x. Over TLS, ALPN selects the driver
the same way. One port serves both protocols in both cases.

## Status

HTTP/2 over TLS (ALPN `h2`) and cleartext with prior knowledge are verified end
to end against `curl --http2` and the `h2` (hyper-h2) Python client. See
`scripts/load/http2.sh`.

Each stream is dispatched to its own task (`server/h2.mbt`), so a slow handler
does not delay another stream on the same connection: the reader keeps protocol
state serial and each task writes its frame sequence under a connection mutex.
The reader resolves each head once. Buffered handlers receive their own
stream's body only at END_STREAM; `streaming=true` handlers can read DATA as
it arrives via `body_stream()`. An interrupted upload is not a successful
shorter body. The reader can queue up to the route cap per active upload
(2 MiB by default), so streaming does not imply a zero-copy or fixed-memory
transport. The idle timeout covers the connection, not each stream separately.

`scripts/load/h2_concurrency.py` checks handler ordering, independently
completed uploads, a duplex echo before END_STREAM and request trailers
against the native `examples/h2` server. See that example's README for commands.

For pre-collected frames, `Decoder::decode_client_buffered_response_with_trailers`
accepts one terminal trailer section and retains its fields separately from
the response head. It applies the same body, frame, and Content-Length limits
as the original buffered decoder. The original decoder and default one-shot GET still do not accept trailers.
The client package exposes a separate opt-in one-shot GET for them.

The client request-head and response-sequence helpers also accept bodyless DELETE and buffered
PUT or PATCH with matching Content-Length. As with buffered POST, a
nonempty request body is transmitted separately as DATA; the explicit one-shot client methods
retain their own method admission.
