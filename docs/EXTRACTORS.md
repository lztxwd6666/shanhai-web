# Handlers and Extractors

actix-web gives handler parameters superpowers through `Handler<Args>`: the
framework picks the right arity-1, arity-2, or arity-3 implementation by looking
at the tuple of extractor types in the function signature. MoonBit cannot express
that — it has no generic trait parameters, no associated types, and no trait impls
for function types — so Shanhai takes a different route and documents exactly
what changes.

## The one handler shape

```moonbit
type Handler = async (Request) -> Response
```

Every route is registered with this shape:

```moonbit
let app = app.get("/users/{id}", req => {
  let id = req.param("id").unwrap_or("")
  @web.Response::json({ "id": id })
}) catch { _ => return }
```

## Extraction

| What | actix-web | Shanhai |
|---|---|---|
| Path parameter | `web::Path<String>` | `req.param("id") : String?` |
| Query string | `web::Query<T>` | `req.query() : @http.Query` |
| JSON body | `web::Json<T>` | `let v : T = req.json()` |
| Raw body | `web::Bytes` | `req.body() : Bytes` |
| Body as UTF-8 | `String` | `let s : String = @web.extract(req)` |
| Header | `web::Header<T>` | `req.header("name")` / `req.require_header("name")` |
| Request itself | `HttpRequest` | the `Request` argument |

The generic forms (`req.json()`, `@web.extract`) are the `Extractor` trait's job:

```moonbit
pub(open) trait Extractor {
  fn extract(req : Request) -> Self raise
}
```

Implement it for your own types to get the same ergonomics:

```moonbit
pub struct Page(Int)

pub impl @web.Extractor for Page with extract(req) {
  match req.query().get("page") {
    Some(t) => Page(@string.parse_int(t) catch { _ => 1 })
    None => Page(1)
  }
}
```

## Why not `Handler<Args>`?

Three concrete MoonBit limitations, each verified against the toolchain:

1. **No associated types.** `trait FromRequest { type Error; type Future }` does
   not parse.
2. **No generic traits.** `trait Container[T]` does not parse; traits take no
   type parameters.
3. **No impls for function types.** `impl Handler for ((Int) -> Int)` fails with
   "Invalid type for self: must be a type constructor".

The tuple-extractor trick in actix depends on all three. Shanhai avoids
compensating hacks (such as a fixed family of `Handler1`/`Handler2` traits with
duplicated bodies) because the explicit-method style is shorter at the call site
and produces better diagnostics.

## Errors

`req.json()` raises `HttpError::BadRequest` for malformed JSON, and
`HttpError::PayloadTooLarge` for a body over the cap. A handler that calls a
raising extractor handles the error with `catch`/`try` (a closure that raises
still satisfies `Handler`, because MoonBit infers the effect), and
`Service::call_or_error` turns any error that does escape into the matching
response.

## Multiple extractors in one handler

Extract them sequentially; each is a cheap accessor on the already-parsed request:

```moonbit
let app = app.post("/users/{id}", req => {
  let id = match req.param("id") {
    Some(v) => v
    None => return @web.Response::text("missing id").status(400)
  }
  let payload : Map[String, @json.Json] = req.json() catch {
    _ => return @web.Response::text("bad json").status(400)
  }
  ignore(payload)
  @web.Response::json({ "id": id })
}) catch { _ => return }
```

A `handler2`-style adapter does not exist and is not planned: MoonBit has no
bound generic function types, so a fixed family of `Handler1`/`Handler2` traits
would duplicate bodies for no call-site gain. Typed path parameters are covered
instead by `Request::param_typed[T]` (`FromParam` for `String`/`Int64`/`Int32`/
`Bool`), which parses and validates a segment in one step and answers `400` on a
bad value. See [ROADMAP.md](ROADMAP.md) Phase 2e.
