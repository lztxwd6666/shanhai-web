# h2

Cleartext HTTP/2 (h2c, prior knowledge) served on the same plaintext port as
HTTP/1.1. `/slow` sleeps 200 ms before answering and `/fast` answers at once;
the pair checks multiplexing with a real HTTP/2 client. `POST /echo` waits for
the complete request; `POST /duplex` echoes bytes as they arrive, so an HTTP/2
client can read a response prefix while the request is still open.

```bash
moon run examples/h2 --target native
```

The default port is 8084 (`SHANHAI_PORT` overrides it). The server sniffs the
first bytes on a connection: the HTTP/2 client preface selects the HTTP/2
driver, anything else is served as HTTP/1.x.

## Verify

Verified with `curl --http2-prior-knowledge` and with hyper-h2
(see `scripts/load/http2.sh`).

```console
$ curl --http2-prior-knowledge -i http://127.0.0.1:8084/fast
HTTP/2 200
content-type: text/plain; charset=utf-8
content-length: 4

fast
```

The same port answers HTTP/1.1 today:

```console
$ curl -i http://127.0.0.1:8084/fast
HTTP/1.1 200 OK
...
```

For multiplexing, use the repository's independent-client check, which sends
`/slow` and `/fast` on one connection and asserts that the fast stream is
answered first. It also holds a buffered upload open until a second upload
finishes and a duplex echo returns a prefix, then ends the echo with trailers.
Requires the `h2` Python package:

```bash
moon build examples/h2 --target native --release --target-dir _build/h2conc
python3 scripts/load/h2_concurrency.py
```

TLS + ALPN (`h2` negotiated over HTTPS) is exercised by `examples/https`, which
serves HTTP/2 by default; `scripts/load/http2.sh` checks both paths with
hyper-h2 and `curl --http2`.
