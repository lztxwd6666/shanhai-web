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
