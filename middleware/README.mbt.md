# shanhai/middleware

The middleware a service needs on day one.

| Middleware | Purpose |
|---|---|
| `logger` | one access log line, text or JSON (`LoggerConfig::json()`) |
| `cors` | preflight, allow-origin, credentials, `Vary` |
| `compress` | `Accept-Encoding` negotiation and gzip |
| `session` | signed session cookies (state on the client) |
| `session_store` | server-side sessions over any `cache.Cache` (state on the server) |
| `security_headers` | CSP, HSTS, `X-Content-Type-Options`, `X-Frame-Options`, `Referrer-Policy`, `Permissions-Policy` |
| `csrf` | double-submit CSRF token |
| `bearer` | bearer-token authentication into `req.extensions()` |

```moonbit nocheck
///|
let app = app
  .wrap(logger(config=LoggerConfig::default().json()))
  .wrap(security_headers())
  .wrap(csrf())
  .wrap(cors(config=CorsConfig::permissive()))
  .wrap(compress())
  .wrap(session(config=SessionConfig::new(secret~)))
```

Wrap order is outermost-first: the first `wrap` is the layer a request enters
first.

## Notes

- **Security headers** default to the strict values; `SecurityHeaders::plaintext()`
  omits HSTS for a service behind a TLS terminator.
- **CSRF** reads the token from a header only. A form field would mean reading
  the body before the check, and every modern client can set a header.
- **Bearer** verifies the token and writes an identity into the request
  extensions; authorization policy is the application's decision.
