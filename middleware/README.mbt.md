# shanhai/middleware

Batteries for common service concerns.

| Middleware | Purpose |
|---|---|
| `logger` | one access-log line per request |
| `cors` | preflight, allow-origin, credentials, `Vary` |
| `compress` | `Accept-Encoding` negotiation and gzip |
| `session` | signed session cookies |

```moonbit nocheck
///|
let app = app
  .wrap(logger())
  .wrap(cors(config=CorsConfig::permissive()))
  .wrap(compress())
  .wrap(session(config=SessionConfig::new(secret~)))
```

Wrap order is outermost-first.

Session cookies are **signed, not encrypted**: the payload is visible to the
client, so store only an identifier or non-sensitive state.
