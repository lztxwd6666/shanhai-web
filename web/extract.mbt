///|
/// Typed extraction from a request.
///
/// actix-web gets its extractor ergonomics from a generic `Handler<Args>` plus
/// associated types. MoonBit has neither, so Shanhai uses two mechanisms:
///
/// 1. methods on `Request` that raise `HttpError` (`req.json()`, `req.query()`);
/// 2. `Extractor[T]` values you pass explicitly, for extractors a user supplies.
///
/// Both produce the same thing: either the value or a 4xx error, and the error
/// becomes a response through `Service::call_or_error`.
///
/// The typed wrapper types below exist so a handler parameter is visible in its
/// signature: `fn handle(id: Path[Int])` reads better than `fn handle(id: Int)`.

///|
/// One path parameter, typed.
pub struct Path[T](T)

///|
/// A parsed query string.
pub struct QueryArg(@http.Query)

///|
/// A parsed JSON body.
pub struct Json[T](T)

///|
/// The raw request body.
pub struct Body(Bytes)

///|
/// A single header value.
pub struct HeaderArg(String)

///|
/// Anything that can be extracted from a request.
pub(open) trait Extractor {
  fn extract(req : Request) -> Self raise
}

///|
pub impl Extractor for @http.Query with fn extract(req : Request) {
  req.query()
}

///|
pub impl Extractor for Bytes with fn extract(req : Request) {
  req.body()
}

///|
pub impl Extractor for String with fn extract(req : Request) {
  @utf8.decode(req.body()) catch {
    _ => raise HttpError::BadRequest("body is not valid UTF-8")
  }
}

///|
pub impl[T : @json.FromJson] Extractor for Json[T] with fn extract(
  req : Request,
) {
  let text = @utf8.decode(req.body()) catch {
    _ => raise HttpError::BadRequest("body is not valid UTF-8")
  }
  let parsed = @json.parse(text) catch {
    _ => raise HttpError::BadRequest("body is not valid JSON")
  }
  Json(
    @json.from_json(parsed) catch {
      _ => raise HttpError::BadRequest("body does not match the expected shape")
    },
  )
}

///|
/// Run an extractor, converting any non-HTTP error into a 400.
pub fn[T : Extractor] extract(req : Request) -> T raise {
  T::extract(req) catch {
    HttpError::_ as e => raise e
    err => raise HttpError::BadRequest(err.to_string())
  }
}

///|
/// JSON body extraction with a size cap.
pub fn[T : @json.FromJson] Request::json(self : Request) -> T raise {
  let body = self.body()
  if body.length() > 2 * 1024 * 1024 {
    raise HttpError::PayloadTooLarge(
      limit=2L * 1024L * 1024L,
      got=body.length().to_int64(),
    )
  }
  let text = @utf8.decode(body) catch {
    _ => raise HttpError::BadRequest("body is not valid UTF-8")
  }
  let parsed = @json.parse(text) catch {
    _ => raise HttpError::BadRequest("body is not valid JSON")
  }
  @json.from_json(parsed) catch {
    _ => raise HttpError::BadRequest("body does not match the expected shape")
  }
}

///|
/// Typed path parameter extraction.
pub fn Request::path_param(self : Request, name : StringView) -> String raise {
  match self.param(name) {
    Some(v) => v
    None => raise HttpError::BadRequest("missing path parameter: \{name}")
  }
}

///|
/// Header extraction, raising 400 when absent.
pub fn Request::require_header(
  self : Request,
  name : StringView,
) -> String raise {
  match self.header(name) {
    Some(v) => v
    None => raise HttpError::BadRequest("missing header: \{name}")
  }
}

///|
async test "json extraction" {
  let h = @http.Headers::new()
  h.add("Content-Type", "application/json")
  let inner = @http.Request::new(
    verb=Post,
    target="/",
    version=Http11,
    headers=h,
    body=@utf8.encode("{\"id\":7}"),
  )
  let req = Request::new(inner, [])
  let parsed : Map[String, @json.Json] = req.json()
  assert_eq(parsed.get("id"), Some(@json.Json::number(7.0)))
}

///|
async test "missing header raises" {
  let h = @http.Headers::new()
  let inner = @http.Request::new(
    verb=Get,
    target="/",
    version=Http11,
    headers=h,
    body=b"",
  )
  let req = Request::new(inner, [])
  let r = Ok(req.require_header("authorization")) catch {
    HttpError::BadRequest(_) => Err(())
    _ => fail("wrong error")
  }
  assert_true(
    match r {
      Err(_) => true
      Ok(_) => false
    },
  )
}
