# shanhai/web

The framework layer. This is the package applications import.

- `App` — routes, middleware layers, and a fallback service.
- `Route` / `Service` — a method + pattern + handler.
- `Layer` — middleware: `async (Request, Service) -> Response`.
- `Request` — path, query, headers, body, route params, extensions.
- `Response` — text, html, json, bytes, status and header mutation, cookies.
- `HttpError` — the single error type, mapped to responses.
- Extractors and guards.
- `Request::json`, `Request::form`, `Request::multipart` — body decoders that
  raise the right status (`400` malformed, `413` too large, `415` wrong type).
- `App::routes` — registered method/pattern pairs for startup logs and schema
  generation.
- `App::group` / `RouteGroup` — a path prefix, middleware, and guards shared by
  the routes registered through it.

```moonbit nocheck
///|
let app = App::new()

///|
let app = app.get("/users/{id}", req => {
  Response::json({ "id": req.param("id").unwrap_or("") })
}) catch {
  ...
}

///|
let app = app.wrap(
  Layer::new("log", (req, next) => {
    let res = next.call_or_error(req)
    println(res.inner().status().code.to_string())
    res
  }),
)
```

## Route groups

A group is a registration-time construct: it joins a prefix to each pattern and
attaches its layers and guards to the routes registered through it. Matching is
unchanged, so grouping costs nothing per request beyond the layers themselves.

```moonbit nocheck
///|
let app = App::new()

///|
// CORS and auth only where they belong, not on every route in the process.
let api = app.group("/api", layers=[cors_layer])

///|
let api = api.get("/notes", list_notes) catch { ... }

///|
let api = api.post("/notes", create_note) catch { ... }

///|
let app = api.done()

///|
let admin = app.group("/admin", guards=[AdminOnly::new()], layers=[audit_layer])

///|
let admin = admin.get("/users", list_users) catch { ... }

///|
let app = admin.done()
```

Groups nest: `outer.group("/v2")` joins the prefixes (`/api/v2`) and stacks the
layers, outer first. A group's layers run inside the app-wide layers and
outside the handler.

**Limit:** a request under the prefix that matches no route is a 404 answered by
the app-wide stack, without the group's layers. Per-prefix 404 middleware would
need a prefix scan on every resolve; register that behavior globally instead.

