# https

The same service served over TLS. Certificates are the test fixtures shipped
with `server/tls`; replace them with your own before deploying.

```
moon run examples/https --target native
curl -k https://127.0.0.1:8443/
curl -k https://127.0.0.1:8443/health
```
