///|
/// Typed extraction from a request.
///
/// A generic `Handler<Args>` extractor API would need generic trait parameters
/// and associated types. MoonBit has neither, so Shanhai uses two mechanisms:
///
/// 1. methods on `Request` that raise `HttpError` (`req.json()`, `req.query()`);
/// 2. `Extractor[T]` values you pass explicitly, for extractors a user supplies.
///
/// Both produce the same thing: either the value or a 4xx error, and the error
/// becomes a response through `Service::call_or_error`.

///|
/// A parsed JSON body.
pub(all) struct Json[T](T)

///|
/// The decoded value.
pub fn[T] Json::value(self : Json[T]) -> T {
  self.0
}

///|
/// The raw request body.
pub(all) struct Body(Bytes)

///|
/// The raw bytes.
pub fn Body::bytes(self : Body) -> Bytes {
  self.0
}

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
  let body = req.body()
  @utf8.decode(body) catch {
    _ => raise HttpError::BadRequest("body is not valid UTF-8")
  }
}

///|
pub impl[T : @json.FromJson] Extractor for Json[T] with fn extract(
  req : Request,
) {
  let value : T = req.json()
  Json(value)
}

///|
/// Run an extractor. `HttpError` failures keep their status/message; any other
/// error is treated as an internal failure (`500 internal server error` with
/// the error text only in the log-only `ERROR_DETAIL_KEY` extension), never
/// copied into the response body.
pub fn[T : Extractor] extract(req : Request) -> T raise {
  T::extract(req) catch {
    HttpError::_ as e => raise e
    err => raise HttpError::Internal(err.to_string())
  }
}

///|
/// The default JSON decoding cap (2 MiB) used when a route declares no
/// `json_limit`.
pub let default_json_limit : Int64 = 2L * 1024L * 1024L

///|
/// JSON body extraction with a size cap. The cap is the route's effective
/// `json_limit` (bounded by its body cap), or 2 MiB when none is declared.
pub fn[T : @json.FromJson] Request::json(self : Request) -> T raise {
  let parsed = self.checked_json_value(preserve_number_repr=false)
  @json.from_json(parsed) catch {
    _ => raise HttpError::BadRequest("body does not match the expected shape")
  }
}

///|
/// Decode a JSON value while retaining original number text in Number.repr.
/// The numeric value remains a Double. UTF-8, JSON errors, and the effective
/// JSON limit are the same as Request::json; Content-Type is not checked.
pub fn Request::json_value_with_number_repr(self : Request) -> @json.Json raise {
  self.checked_json_value(preserve_number_repr=true)
}

///|
fn Request::checked_json_value(
  self : Request,
  preserve_number_repr~ : Bool,
) -> @json.Json raise {
  decode_bounded_json(
    self.body(),
    limit=self.json_limit.unwrap_or(default_json_limit),
    preserve_number_repr~,
  )
}

///|
fn decode_bounded_json(
  body : Bytes,
  limit~ : Int64,
  preserve_number_repr~ : Bool,
) -> @json.Json raise {
  if body.length().to_int64() > limit {
    raise HttpError::PayloadTooLarge(limit~, got=body.length().to_int64())
  }
  let text = @utf8.decode(body) catch {
    _ => raise HttpError::BadRequest("body is not valid UTF-8")
  }
  @json.parse(text, preserve_number_repr~) catch {
    _ => raise HttpError::BadRequest("body is not valid JSON")
  }
}

///|
/// Parse a `multipart/form-data` body.
///
/// The boundary comes from the request's content type; the limits are the
/// caller's, because a service that accepts uploads chooses its own budget.
pub fn Request::multipart(
  self : Request,
  limits~ : @http.MultipartLimits = @http.default_multipart_limits,
) -> Array[@http.Part] raise {
  let ct = self.multipart_content_type()
  let body = self.body()
  @http.parse(body, ct, limits~) catch {
    err => raise multipart_http_error(err)
  }
}

///|
fn Request::multipart_content_type(self : Request) -> String raise HttpError {
  match self.header("content-type") {
    Some(value) => value
    None =>
      raise HttpError::Status(
        code=415,
        message="missing content-type for multipart body",
      )
  }
}

///|
fn multipart_http_error(err : @http.MultipartError) -> HttpError {
  match err {
    @http.MultipartError::NotMultipart =>
      HttpError::Status(code=415, message="not multipart/form-data")
    @http.MultipartError::MissingBoundary =>
      HttpError::BadRequest("multipart body has no boundary")
    @http.MultipartError::TooLarge(message) =>
      HttpError::Status(code=413, message~)
    @http.MultipartError::Malformed(message)
    | @http.MultipartError::BadPartHeader(message) =>
      HttpError::BadRequest(message)
  }
}

///|
fn Request::require_form_media(self : Request) -> Unit raise {
  match self.header("content-type") {
    Some(ct) =>
      if !@http.ascii_eq_ignore_case(
          ct.split(";").next().unwrap_or("").trim(),
          "application/x-www-form-urlencoded",
        ) {
        raise HttpError::Status(
          code=415,
          message="expected application/x-www-form-urlencoded",
        )
      }
    None =>
      raise HttpError::Status(
        code=415,
        message="missing content-type for form body",
      )
  }
}

///|
fn decode_form(raw : Bytes) -> @http.Form raise {
  let parsed = @http.Form::parse(raw) catch {
    @http.UriError::BadEscape(_) =>
      raise HttpError::BadRequest("malformed form escape")
    @http.UriError::BadUtf8 =>
      raise HttpError::BadRequest("form body is not valid UTF-8")
  }
  parsed
}

///|
/// Parse an `application/x-www-form-urlencoded` body already buffered by
/// the server. For a streaming route use `form_stream`.
pub fn Request::form(self : Request) -> @http.Form raise {
  self.require_form_media()
  decode_form(self.body())
}

///|
/// Collect at most `limit` body bytes for a URL-encoded form before decoding.
/// This consumes the request payload on streaming routes and also accepts a
/// buffered body, with the same media and decoding checks as `form`.
pub async fn Request::form_stream(self : Request, limit~ : Int64) -> @http.Form {
  self.require_form_media()
  let raw = match self.body_stream() {
    Some(payload) => payload.read_all(limit~)
    None => self.body()
  }
  if raw.length().to_int64() > limit {
    raise HttpError::PayloadTooLarge(limit~, got=raw.length().to_int64())
  }
  decode_form(raw)
}

///|
async test "streamed form consumes a complete bounded payload" {
  let headers = @http.Headers::new()
  headers.add("Content-Type", "application/x-www-form-urlencoded")
  let inner = @http.Request::new(
    verb=Post,
    target="/suggestions/preview",
    version=Http11,
    headers~,
    body=b"",
  )
  let pieces = [b"title=Caf%C", b"3%A9+%26+Tea"].iter()
  let payload = Payload::new(read=_ => pieces.next())
  let form = Request::new(inner, [])
    .with_payload(payload)
    .form_stream(limit=64L)
  assert_eq(form.get("title"), Some("Café & Tea"))
  assert_true(payload.is_exhausted())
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

///|
async test "form extraction checks the content type" {
  let h = @http.Headers::new()
  h.add("Content-Type", "application/x-www-form-urlencoded")
  let req = Request::new(
    @http.Request::new(
      verb=Post,
      target="/",
      version=Http11,
      headers=h,
      body=b"name=ada+lovelace&lang=mo",
    ),
    [],
  )
  let form = req.form() catch { _ => fail("form") }
  assert_eq(form.get("name"), Some("ada lovelace"))
  assert_eq(form.get("lang"), Some("mo"))
}

///|
async test "form on a json body is 415" {
  let h = @http.Headers::new()
  h.add("Content-Type", "application/json")
  let req = Request::new(
    @http.Request::new(
      verb=Post,
      target="/",
      version=Http11,
      headers=h,
      body=b"{}",
    ),
    [],
  )
  let code = try {
    ignore(req.form())
    0
  } catch {
    HttpError::Status(code~, ..) => code
    _ => -1
  }
  assert_eq(code, 415)
}

///|
async test "multipart extraction over a request" {
  let h = @http.Headers::new()
  h.add("Content-Type", "multipart/form-data; boundary=B")
  let req = Request::new(
    @http.Request::new(
      verb=Post,
      target="/upload",
      version=Http11,
      headers=h,
      body=b"--B\r\nContent-Disposition: form-data; name=\"note\"\r\n\r\nhi\r\n--B--\r\n",
    ),
    [],
  )
  let parts = req.multipart() catch { _ => fail("multipart") }
  assert_eq(parts.length(), 1)
  assert_eq(parts[0].name, "note")
  assert_eq(parts[0].data, b"hi")
}

///|
async test "multipart with a json body is 415" {
  let h = @http.Headers::new()
  h.add("Content-Type", "application/json")
  let req = Request::new(
    @http.Request::new(
      verb=Post,
      target="/",
      version=Http11,
      headers=h,
      body=b"{}",
    ),
    [],
  )
  let code = try {
    ignore(req.multipart())
    0
  } catch {
    HttpError::Status(code~, ..) => code
    _ => -1
  }
  assert_eq(code, 415)
}

// ---------------------------------------------------------------------------
// Typed path parameters
// ---------------------------------------------------------------------------

///|
/// A route parameter that can be parsed from its string form.
///
/// MoonBit's trait system has no associated types, so this uses `Self` the same
/// way `Extractor` does: implement it for `Int64`, `Int32`, `Bool`, or your own
/// ID type and `Request::param_typed` will parse and validate in one step.
pub(open) trait FromParam {
  /// Parse the raw path segment. `None` means "not this type", which the
  /// framework turns into a 400.
  fn from_param(raw : String) -> Self?
}

///|
pub impl FromParam for String with fn from_param(raw) {
  Some(raw)
}

///|
pub impl FromParam for Int64 with fn from_param(raw) {
  Some(@string.parse_int64(raw)) catch {
    _ => None
  }
}

///|
pub impl FromParam for Int32 with fn from_param(raw) {
  Some(@string.parse_int(raw)) catch {
    _ => None
  }
}

///|
pub impl FromParam for Bool with fn from_param(raw) {
  match raw {
    "true" | "1" => Some(true)
    "false" | "0" => Some(false)
    _ => None
  }
}

///|
/// A path parameter parsed into `T`. A missing parameter is a 400; a value that
/// does not parse is a 400, not a 404: the route matched, the input was wrong.
pub fn[T : FromParam] Request::param_typed(
  self : Request,
  name : String,
) -> T raise {
  let raw = match self.param(name) {
    Some(v) => v
    None => raise HttpError::BadRequest("missing path parameter: " + name)
  }
  match FromParam::from_param(raw) {
    Some(value) => value
    None => raise HttpError::BadRequest("bad path parameter: " + name)
  }
}

///|
/// Parse one required query field using the same explicit contract as
/// `param_typed`. Missing, repeated and unparseable fields return 400.
/// Deliberately repeated query fields still use `query().get_all`.
pub fn[T : FromParam] Request::query_typed(
  self : Request,
  name : String,
) -> T raise {
  required_typed_parameter(self.query().get_all(name), "query", name)
}

///|
/// Parse one required URL-encoded form field using the same `FromParam`
/// rules as typed path and query fields. Media/decoding errors use `form()`.
pub fn[T : FromParam] Request::form_typed(
  self : Request,
  name : String,
) -> T raise {
  required_typed_parameter(self.form().get_all(name), "form", name)
}

///|
fn[T : FromParam] required_typed_parameter(
  values : Array[String],
  source : String,
  name : String,
) -> T raise {
  let raw = match values {
    [value] => value
    [] =>
      raise HttpError::BadRequest("missing " + source + " parameter: " + name)
    _ =>
      raise HttpError::BadRequest("repeated " + source + " parameter: " + name)
  }
  match FromParam::from_param(raw) {
    Some(value) => value
    None => raise HttpError::BadRequest("bad " + source + " parameter: " + name)
  }
}

///|
test "required typed form reuses numeric and boolean conversion" {
  let headers = @http.Headers::new()
  headers.add("Content-Type", "application/x-www-form-urlencoded")
  let inner = @http.Request::new(
    verb=Post,
    target="/reservations",
    version=Http11,
    headers~,
    body=b"quantity=3&gift_wrap=1",
  )
  let req = Request::new(inner, [])
  let quantity : Int32 = req.form_typed("quantity")
  let gift_wrap : Bool = req.form_typed("gift_wrap")
  assert_eq(quantity, 3)
  assert_true(gift_wrap)
}

///|
test "required typed query preserves numeric and boolean types" {
  let inner = @http.Request::new(
    verb=Get,
    target="/catalog?limit=12&available=true",
    version=Http11,
    headers=@http.Headers::new(),
    body=b"",
  )
  let req = Request::new(inner, [])
  let limit : Int32 = req.query_typed("limit")
  let available : Bool = req.query_typed("available")
  assert_eq(limit, 12)
  assert_true(available)
}

///|
test "typed path parameter parses an id" {
  let h = @http.Headers::new()
  let inner = @http.Request::new(
    verb=Get,
    target="/u/42",
    version=Http11,
    headers=h,
    body=b"",
  )
  let req = Request::new(inner, [("id", "42")])
  let id : Int64 = req.param_typed("id") catch { _ => fail("typed") }
  assert_eq(id, 42L)
}

///|
test "a bad typed path parameter is 400" {
  let h = @http.Headers::new()
  let inner = @http.Request::new(
    verb=Get,
    target="/u/x",
    version=Http11,
    headers=h,
    body=b"",
  )
  let req = Request::new(inner, [("id", "not-a-number")])
  let code = try {
    let _ : Int64 = req.param_typed("id")
    0
  } catch {
    HttpError::BadRequest(_) => 400
    _ => -1
  }
  assert_eq(code, 400)
}
