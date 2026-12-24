# Dispatch a real HTTP request through a linear-Wasm App

Run one Shanhai App in a WebAssembly guest. A Python HTTP server owns a
loopback socket and forwards the method, request target, content type and body
to the guest. The guest owns the routes, note state and responses. Unlike the
[Node route example](../README.md), the host neither chooses an application
status nor synthesizes the note body.

From the repository root, on Linux with Python 3 and a configured MoonBit
toolchain (`moon` and `moonrun` on PATH, including `moonrun --policy`):

```sh
python3 -B scripts/wasm_http_host/app/verify.py
```

The verifier builds this [standalone workspace](moon.work) from the checkout
with one compiler job and no registry access. It launches one `moonrun` with
an [empty network policy](no-net.json), starts the host on an OS-assigned
loopback port, and checks the following with Python’s HTTP client:

| Request | What the compiled App must produce |
|---|---|
| POST with a non-binary media type | 415; the note slot remains empty |
| POST a 4 KiB note containing NUL, UTF-8 and a non-UTF-8 byte | 201 with `Location: /notes/1` |
| POST a different note to the same instance | 409; the original is not replaced |
| GET and HEAD /notes/1 | Exact stored bytes on GET; representation length and no body on HEAD |
| OPTIONS and DELETE /notes/1 | Framework-generated 204 and 405 with the supported methods in `Allow` |
| GET /missing | Framework-generated 404 |

[The guest](main.mbt) calls the ordinary `TestRequest.send(app)` with its
default async deadline and a 4 KiB response cap. A two-byte length caps each
incoming pipe frame at 8 KiB before decoding it. The fixture forwards only
`Content-Type`, `Location`, `Allow` and the HEAD length; the host writes the
HTTP framing. Closing the pipe must let the guest exit successfully.

This is a serial, buffered interoperability example for the **linear Wasm**
backend and MoonBit’s runtime, not a production HTTP adapter. It does not
implement a guest socket listener, streaming proxy, browser or WASI runtime,
or Wasm-GC async dispatch.
