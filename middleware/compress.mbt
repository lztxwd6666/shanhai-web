///|
/// Content-encoding negotiation and compression middleware.
///
/// The standard library handles gzip. This layer owns selection, response
/// metadata and rules for bodies that must pass through unchanged.
pub struct CompressConfig {
  /// Whether gzip is offered.
  gzip : Bool
  /// Minimum body size before compressing. Smaller responses usually grow.
  min_size : Int32
  /// Content types that are already compressed and should not be re-encoded.
  skip_types : Array[String]
}

///|
pub fn CompressConfig::default() -> CompressConfig {
  {
    gzip: true,
    min_size: 512,
    skip_types: [
      "image/png", "image/jpeg", "image/gif", "image/webp", "video/mp4", "audio/mpeg",
      "application/zip", "application/gzip",
    ],
  }
}

///|
/// Pick gzip or identity from an Accept-Encoding list. An explicit coding
/// takes precedence over the wildcard. Gzip wins ties; identity remains the
/// fallback if no supported coding is acceptable (this layer never emits 406).
pub fn negotiate(accept : StringView) -> String {
  let mut gzip_q = None
  let mut wildcard_q = None
  let mut identity_q = None
  for part in accept.split(",") {
    let (name, q) = match part.split_once(";") {
      Some((coding, parameter)) =>
        (@http.trim_field_ows(coding), parse_q(parameter))
      None => (@http.trim_field_ows(part), 1000)
    }
    if @http.ascii_eq_ignore_case(name, "gzip") ||
      @http.ascii_eq_ignore_case(name, "x-gzip") {
      gzip_q = Some(combine_quality(gzip_q, q))
    } else if name == "*" {
      wildcard_q = Some(combine_quality(wildcard_q, q))
    } else if @http.ascii_eq_ignore_case(name, "identity") {
      identity_q = Some(combine_quality(identity_q, q))
    }
  }
  let quality = gzip_q.unwrap_or(wildcard_q.unwrap_or(0))
  if quality > 0 && quality >= identity_q.unwrap_or(0) {
    "gzip"
  } else {
    "identity"
  }
}

///|
/// Repeated tokens (including aliases) are order-independent. An explicit
/// refusal wins; otherwise use the highest positive weight offered.
fn combine_quality(previous : Int32?, q : Int32) -> Int32 {
  match previous {
    None => q
    Some(old) if old == 0 || q == 0 => 0
    Some(old) => if old > q { old } else { q }
  }
}

///|
/// A malformed weight must not silently opt the client into compression.
fn parse_q(rest : StringView) -> Int32 {
  match @http.trim_field_ows(rest).split_once("=") {
    Some((name, value)) if @http.ascii_eq_ignore_case(name, "q") =>
      @util.parse_qvalue(value).unwrap_or(0)
    _ => 0
  }
}

///|
/// Build the compression middleware.
pub fn compress(
  config~ : CompressConfig = CompressConfig::default(),
) -> @web.Layer {
  @web.Layer::new("compress", (req, next) => {
    let response = next.call_or_error(req).vary("Accept-Encoding")
    let inner = response.inner()
    let status = inner.status()
    let headers = inner.headers()
    // Do not buffer streams or replace a connection takeover. Check the body
    // and status before paying for negotiation or inspecting media types.
    if !config.gzip ||
      response.is_streaming() ||
      response.take_upgrade() is Some(_) ||
      !status.allows_body() ||
      status.code == 206 ||
      inner.body().bytes_of().length() < config.min_size {
      return response
    }
    let accept = req.inner().headers().get_all("Accept-Encoding").join(", ")
    if negotiate(accept) != "gzip" ||
      headers.contains("Content-Encoding") ||
      headers.contains("Content-Range") ||
      has_no_transform(headers) ||
      has_integrity_metadata(headers) ||
      skip_media_type(headers, config.skip_types) {
      return response
    }
    let compressed = @gzip.compress(inner.body().bytes_of())
    // Copy once: appending one header at a time would repeatedly copy the
    // entire list. The compressed bytes determine their own framing.
    let out = @http.Headers::new()
    headers.each(fn(name, value) {
      if @http.ascii_eq_ignore_case(name, "Content-Length") ||
        @http.ascii_eq_ignore_case(name, "Transfer-Encoding") {
        return
      }
      // Ranges are offsets in the selected representation (RFC 9110 §14.1.2).
      // A newly encoded full response cannot advertise the handler's identity ranges.
      if status.code == 200 && @http.ascii_eq_ignore_case(name, "Accept-Ranges") {
        return
      }
      // An encoded representation cannot reuse the original strong ETag
      // (RFC 9110 §8.8.3.3). Preserve weak comparison for revalidation.
      if @http.ascii_eq_ignore_case(name, "ETag") &&
        @http.trim_field_ows(value).has_prefix("\"") {
        out.add(name, "W/" + @http.trim_field_ows(value).to_owned())
      } else {
        out.add(name, value)
      }
    })
    out.add("Content-Encoding", "gzip")
    out.add("Content-Length", compressed.length().to_string())
    let mut result = @web.Response::wrap(
      inner.with_headers(out).with_body(compressed),
    )
    for cookie in response.cookies() {
      result = result.set_cookie(cookie)
    }
    result
  })
}

///|
/// A digest or a message signature belongs to the bytes the handler signed.
/// Pass them through rather than emitting stale integrity metadata.
fn has_integrity_metadata(headers : @http.Headers) -> Bool {
  headers.contains("Content-Digest") ||
  headers.contains("Repr-Digest") ||
  headers.contains("Content-MD5") ||
  headers.contains("Digest") ||
  headers.contains("Signature") ||
  headers.contains("Signature-Input")
}

///|
fn skip_media_type(headers : @http.Headers, skip : Array[String]) -> Bool {
  guard headers.get("Content-Type") is Some(value) else { return false }
  let media = match value.split_once(";") {
    Some((name, _)) => @http.trim_field_ows(name)
    None => @http.trim_field_ows(value)
  }
  for excluded in skip {
    if @http.ascii_eq_ignore_case(media, excluded) {
      return true
    }
  }
  false
}

///|
/// Whether `Cache-Control` carries the `no-transform` directive.
fn has_no_transform(headers : @http.Headers) -> Bool {
  for value in headers.get_all("Cache-Control") {
    if field_has_no_transform(value) {
      return true
    }
  }
  false
}

///|
/// Cache directive arguments can be quoted strings (RFC 9111 §5.2).
/// A comma in a quoted argument is not a directive separator.
fn field_has_no_transform(value : StringView) -> Bool {
  let mut start = 0
  let mut quoted = false
  let mut escaped = false
  for i in 0..<value.length() {
    if escaped {
      escaped = false
      continue
    }
    match value.code_unit_at(i) {
      0x5C if quoted => escaped = true
      0x22 => quoted = !quoted
      0x2C if !quoted => {
        if is_no_transform_directive(value[start:i]) {
          return true
        }
        start = i + 1
      }
      _ => ()
    }
  }
  !quoted && is_no_transform_directive(value[start:])
}

///|
fn is_no_transform_directive(value : StringView) -> Bool {
  @http.ascii_eq_ignore_case(value.trim(), "no-transform")
}

///|
test "negotiate gzip" {
  assert_eq(negotiate("gzip, deflate, br"), "gzip")
  assert_eq(negotiate("deflate"), "identity")
  assert_eq(negotiate(""), "identity")
  assert_eq(negotiate("gzip;q=0"), "identity")
  assert_eq(negotiate("gzip;q=0.5"), "gzip")
}

///|
test "q parsing" {
  assert_eq(parse_q("q=0.5"), 500)
  assert_eq(parse_q("q=0.001"), 1)
  assert_eq(parse_q("q=1"), 1000)
}

///|
/// A cookie must survive compression. The compressed path rebuilds the
/// response from `inner()`, which does not carry the wrapper's cookies, so a
/// login reply large enough to gzip would otherwise lose its session cookie.
async test "gzip keeps Set-Cookie" {
  let layer = compress(config=CompressConfig::default())
  let h = @http.Headers::new()
  h.add("Accept-Encoding", "gzip")
  let req = @web.Request::new(
    @http.Request::new(
      verb=@http.Get,
      target="/login",
      version=@http.Http11,
      headers=h,
      body=b"",
    ),
    [],
  )
  let big = "x".repeat(2000)
  let next = @web.Service::new("login", _r => {
    @web.Response::text(big)
    .header("Content-Type", "text/plain")
    .set_cookie("sid=abc; Path=/; HttpOnly")
  })
  let res = (layer.func)(req, next)
  assert_eq(res.inner().headers().get("Content-Encoding"), Some("gzip"))
  assert_eq(res.cookies().length(), 1)
  assert_true(res.cookies()[0].contains("sid=abc"))
}

///|
/// An already-encoded body is not re-gzipped.
async test "existing Content-Encoding is not recompressed" {
  let layer = compress(config=CompressConfig::default())
  let h = @http.Headers::new()
  h.add("Accept-Encoding", "gzip")
  let req = @web.Request::new(
    @http.Request::new(
      verb=@http.Get,
      target="/asset",
      version=@http.Http11,
      headers=h,
      body=b"",
    ),
    [],
  )
  let next = @web.Service::new("asset", _r => {
    @web.Response::text("x".repeat(2000))
    .header("Content-Type", "text/plain")
    .header("Content-Encoding", "br")
  })
  let res = (layer.func)(req, next)
  assert_eq(res.inner().headers().get("Content-Encoding"), Some("br"))
  assert_false(res.is_streaming())
}

///|
/// Compressing a response that already had a Content-Length (e.g. a static
/// file) must yield exactly one Content-Length — the compressed length — not
/// two conflicting ones.
async test "compression emits a single Content-Length" {
  let layer = compress(config=CompressConfig::default())
  let h = @http.Headers::new()
  h.add("Accept-Encoding", "gzip")
  let req = @web.Request::new(
    @http.Request::new(
      verb=@http.Get,
      target="/file",
      version=@http.Http11,
      headers=h,
      body=b"",
    ),
    [],
  )
  let big = "y".repeat(3000)
  let next = @web.Service::new("file", _r => {
    @web.Response::text(big)
    .header("Content-Type", "text/plain")
    .header("Content-Length", big.length().to_string())
  })
  let res = (layer.func)(req, next)
  assert_eq(res.inner().headers().get_all("Content-Length").length(), 1)
  assert_eq(
    res.inner().headers().get("Content-Length"),
    Some(res.inner().body().bytes_of().length().to_string()),
  )
}
