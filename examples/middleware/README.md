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

## Inspect other responses

The example's terminal shows access logs. You can also inspect the CORS headers
or fetch metrics without requesting compression:

```sh
curl -i -H 'Origin: https://example.com' http://127.0.0.1:8081/
curl -fsS http://127.0.0.1:8081/metrics
```
