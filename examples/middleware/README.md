# middleware

A service with access logging, CORS, compression, signed sessions, and metrics.

## Run

From the repository root:

```sh
moon run examples/middleware --target native
```

## Verify compression

In another terminal, send these two requests in order:

```sh
curl -fsSi -H 'Accept-Encoding: gzip' http://127.0.0.1:8081/
curl -fsSi --compressed -H 'Accept-Encoding: gzip' http://127.0.0.1:8081/metrics
```

The greeting is smaller than the default 512-byte threshold, so it has no
`Content-Encoding` header. After that request has been recorded, the metrics
response is large enough to compress. It shows `Content-Encoding: gzip` and
contains metrics such as `shanhai_requests_total`. Curl's `--compressed`
option decodes the body for display without hiding the wire encoding header.

### Repeatable wire check

```sh
moon build examples/middleware --target native --frozen --deny-warn
python3 -B examples/middleware/check_compression.py \
  _build/native/debug/build/examples/middleware/middleware.exe
```

The standard-library client starts the demo on an ephemeral IPv4 loopback
port and fetches its fixed `/catalog` representation with `identity` and
`gzip`. It verifies the exact text bytes (decompressing the gzip body
independently), a single matching Content-Length, and Vary in both cases.
The example's strong ETag is retained for identity and weakened for the gzip
representation. No compression ratio or capacity is measured.

## Inspect other responses

The example's terminal shows access logs. You can also inspect the CORS headers
or fetch metrics without requesting compression:

```sh
curl -i -H 'Origin: https://example.com' http://127.0.0.1:8081/
curl -fsS http://127.0.0.1:8081/metrics
```
