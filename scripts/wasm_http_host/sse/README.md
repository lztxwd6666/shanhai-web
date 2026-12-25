# Consume real SSE in a socket-free linear-Wasm guest

This standalone MoonBit application imports Shanhai's portable `sse` package.
An independent Node HTTP/1.1 peer serves finite event streams, and Python
owns the real localhost HTTP connections, response framing and explicit
resume requests. The guest runs under `moonrun --policy no-net.json`,
receives only bounded body chunks over stdin, and returns event receipts and
the cursor update. It does not connect or reconnect to anything.

From the repository root on Linux, with the MoonBit toolchain (including
`moonrun --policy`), Python 3 and Node.js installed:

```sh
python3 -B scripts/wasm_http_host/sse/verify.py
```

The verifier builds the [separate application workspace](moon.work) against
the checkout, with no registry fetch and one compiler job. To build the
guest alone:

```sh
cd scripts/wasm_http_host/sse
moon build . --target wasm --release --frozen --deny-warn -j 1
```

The verifier uses the artifact from that build and starts one guest per
explicit finite response. Its [Node peer](peer.mjs) checks exactly four GETs
to the same local URL and the original UTF-8 header bytes:

| Host request | Guest result | Host's next cursor |
|---|---|---|
| Missing Last-Event-ID | Catalog event, `café\n茶`, ID `edition-書架-🍵`; trailing unfinished ID ignored | `edition-書架-🍵` |
| That exact ID | Data-only event inherits it, no cursor update | Keep the old ID |
| Same ID | Empty ID-only block, no application event | Clear the ID |
| Missing Last-Event-ID | Fresh data-only event, empty ID | Remains absent |

## Adapt the host-to-guest boundary

Both offsets and lengths in this simple pipe protocol count **bytes**.
The first record is a two-byte big-endian length and the UTF-8 initial ID
(0–64 bytes; zero means no previous ID). Each subsequent record has the
same length prefix and 1–16 body bytes; the host here reads one byte
first, then up to three at a time. This splits the initial BOM and can
divide UTF-8 characters and line endings across records.
A zero-length body record reports complete HTTP body framing. Python
checks the 200, `text/event-stream` media type and exact Content-Length
before giving the guest that end marker. It keeps each body below 256
bytes so the decoder can observe EOF within its 256-byte budget.

[The guest](main.mbt) passes the records to
`consume_client_events_with_cursor` sequentially. Its one JSON line
contains `events` and `update`: null means no new cursor, the empty string
means clear, and a nonempty string is the next ID. Only the host applies
that update to its own saved state and chooses whether another GET is
appropriate.

This is a finite **linear Wasm** consumer example using MoonBit's runtime,
not a socket-based Wasm web server or native Client port. HTTP/TLS and
connection deadlines remain the host's responsibility. It does not claim
Wasm-GC async, browser or WASI support, durable checkpoints, automatic
reconnect or exactly-once delivery.
