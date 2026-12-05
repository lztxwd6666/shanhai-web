---
name: shanhai-web-framework
description: Build web services with the Shanhai MoonBit framework. Use when the user asks to create a MoonBit HTTP server, add routes, middleware, extractors, static files, WebSockets, SSE, sessions, CORS, TLS/HTTPS, or observability, or to port an actix-web service to MoonBit.
---

# Shanhai Web Framework

Shanhai (山海) is a batteries-included web framework for MoonBit, modeled on
actix-web. It runs on the native backend (`linux`, `macos`) over
`moonbitlang/core/async`.

Repository layout:

```
http/          wire types + pure codecs (method, status, headers, URI, body, date)
router/        pattern compiler and precedence table
util/          clock, random tokens, SHA-1, HMAC, extensions
web/           App, Route, Service, Layer, extractors, guards, HttpError
server/        async TCP accept loop + HTTP driver
server/tls/    server-side TLS (own OpenSSL binding, memory BIOs)
files/         static files: ranges, ETags, conditionals, listings
ws/            WebSocket frames, handshake, message assembly
sse/           Server-Sent Events
middleware/    logger, CORS, compression, sessions
observe/       metrics registry + Prometheus text
```

## Quick start

```moonbit
async fn main {
  let app = @web.App::new()
  let app = app.get("/", _req => @web.Response::text("hello, 山海")) catch { _ => return }
  let app = app.get("/users/{id}", req => {
    @web.Response::json({ "id": req.param("id").unwrap_or("") })
  }) catch { _ => return }
  @server.run(app, config=@server.Config::new(host="127.0.0.1", port=8080)) catch {
    err => eprintln("server error: \{err}")
  }
}
```

`moon.pkg`:

```moonbit
import {
  "shanhai/shanhai/server",
  "shanhai/shanhai/web",
}
pkgtype(kind: "executable")
```

## Core model

- One handler shape everywhere: `async (Request) -> Response raise`.
- There is no `Handler<Args>` type class: MoonBit has no associated types, no
  generic traits, and no impls for function types. Extract with methods on
  `Request` instead (see `docs/EXTRACTORS.md` in the repo).
- `App` holds routes and middleware layers; registration is immutable
  (`let app = app.get(...)`).
- Errors are `HttpError` and map to responses automatically.

## Extractors

```moonbit
req.param("id")                    // String?   path capture
req.query()                        // @http.Query
req.json()                         // typed JSON, raises 400 on bad input
req.body()                         // Bytes
req.header("Authorization")        // String?
req.require_header("Authorization") // String, raises 400 when absent
@web.extract(req)                  // generic Extractor
```

## Middleware

```moonbit
let app = app
  .wrap(@middleware.logger())
  .wrap(@middleware.cors(config=@middleware.CorsConfig::permissive()))
  .wrap(@middleware.compress())
  .wrap(@middleware.session(config=session_config))
  .wrap(@observe.metrics(registry))
```

First `wrap` call is the outermost layer, as in actix-web.

## TLS

```moonbit
@server.run_tls(app, "cert.pem", "key.pem", config=@server.Config::new(port=8443))
```

Certificates and keys are PEM files. OpenSSL is resolved at first use with
`dlopen`; nothing is linked at build time.

## Static files

```moonbit
let app = app.get("/static/{path:*}", @files.files(
  @files.FilesConfig::new("/srv/www"),
  prefix="/static",
)) catch { _ => return }
```

Range requests, ETags, `Last-Modified`, `304` conditionals, directory listings,
and traversal protection are included.

## Do and don't

- Do read `CONVENTIONS.md` before changing defaults or limits.
- Do add a byte-exact test for every parser change, and a driver test for every
  protocol change.
- Don't add third-party MoonBit packages. Shanhai implements its own codecs.
- Don't call `panic()` on peer input; return a typed `HttpError`.
- Don't allocate per request in the HTTP hot path without a benchmark.

## Verification

```bash
moon fmt --check
moon check --target native --deny-warn
moon test  --target native
moon test  --target native --release
```
