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
- `App::check` / `App::invalid_patterns` — the startup check that rejects an
  unreachable or shadowed registration before the server binds, so a typo in a
  route pattern fails at boot rather than at the first request.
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

## Response length

`response.content_length()` reports the byte length of a buffered body or
the declared length of a stream. An unsized stream returns `None`, not zero.
Reading the length does not run the producer, including on a HEAD request.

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
layers, outer first. Use `outer.group("")` or `outer.group("/")` to attach layers
or guards without adding a path segment. A group's layers run inside the
app-wide layers and outside the handler. If a grouped route fails to compile,
the registration error reports the full pattern, including all group prefixes.

For a group under `/catalog`, register the route pattern `""` to serve exactly
`/catalog` with its group middleware. Register `"/"` to serve `/catalog/`
instead. These are distinct paths and can have separate handlers.

**Migrating:** If a grouped route used `""` and relied on the former trailing
slash, change its route pattern to `"/"` and leave the group prefix unchanged.

**Limit:** a request under the prefix that matches no route is a 404 answered by
the app-wide stack, without the group's layers. Per-prefix 404 middleware would
need a prefix scan on every resolve; register that behavior globally instead.

## Virtual hosts

One listener can serve several hosts. A `HostGuard` on a route group answers
only the requests that name that host; every other host gets a 404 from the
group's routes and reaches the rest of the app.

```moonbit nocheck
///|
let app = App::new()

///|
let shop = app.group("", guards=[HostGuard::{ host: "shop.example", }])

///|
let shop = shop.get("/catalog", catalog) catch { ... }

///|
let blog = shop.done().group("", guards=[HostGuard::{ host: "blog.example", }])

///|
let blog = blog.get("/posts", posts) catch { ... }

///|
let app = blog.done()
```

The guard compares host identities, not the raw `Host` field: the case, the
port, and one trailing dot do not matter, so `Shop.Example:8443` and
`shop.example.` reach the same group. An IPv6 literal keeps its brackets, so
the guard is `[::1]`.

A handler reads the host it was routed by with `Request::host()`, which returns
the same identity (`shop.example`), or `None` when the request names no usable
host.

**Limit:** a request for a host that is not served is a 404, not a 421, and the
host is not part of the route key: every host's routes are scanned in
registration order. A deployment that needs a different certificate per host
registers the certificates with `tls.Context::add_host` and starts the server
with `server.run_tls_with_context`.
