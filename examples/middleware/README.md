# middleware

A service with the full middleware stack: access logging, CORS, compression,
signed sessions, and metrics.

```
moon run examples/middleware --target native
curl -H 'Accept-Encoding: gzip' -i localhost:8081/
curl -H 'Origin: https://example.com' -i localhost:8081/
curl -fsS localhost:8081/metrics
```
