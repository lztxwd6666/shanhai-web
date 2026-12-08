///|
/// Content-encoding negotiation and compression middleware.
///
/// Shanhai owns its gzip implementation (`@gzip` in the standard library is
/// available, but Shanhai's `compress` package wraps it behind the negotiation
/// rules a server actually needs: which encodings are acceptable, when not to
/// compress, and how to set `Vary`).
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
/// Pick the encoding to use from an `Accept-Encoding` value.
///
/// Returns `"gzip"` when acceptable, otherwise `"identity"`. `q=0` is honoured
/// as a refusal.
pub fn negotiate(accept : StringView) -> String {
  let mut gzip_q : Int32? = None
  for part in accept.split(",") {
    let token = part.trim()
    if token.length() == 0 {
      continue
    }
    let (name, q) = match token.find(";") {
      Some(i) => (token[:i].trim(), parse_q(token[i + 1:]))
      None => (token, 1000)
    }
    if name == "gzip" || name == "x-gzip" {
      gzip_q = Some(q)
    }
  }
  match gzip_q {
    Some(q) if q > 0 => "gzip".to_string()
    _ => "identity".to_string()
  }
}

///|
/// Parse a `q=` parameter into per-mille (1000 = 1.0).
fn parse_q(rest : StringView) -> Int32 {
  let mut text = rest.trim()
  if text.has_prefix("q=") {
    text = text[2:]
  }
  // "0.5" -> 500.
  let parts = text.split(".").collect()
  if parts.length() == 2 {
    let whole = @string.parse_int(parts[0]) catch { _ => 1000 }
    let frac_text = parts[1]
    let frac = if frac_text.length() >= 3 {
      @string.parse_int(frac_text[:3]) catch {
        _ => 0
      }
    } else {
      let padded = frac_text + "0".repeat(3 - frac_text.length())
      @string.parse_int(padded) catch {
        _ => 0
      }
    }
    whole * 1000 + frac
  } else {
    let whole = @string.parse_int(text) catch { _ => 1 }
    whole * 1000
  }
}

///|
/// Build the compression middleware.
pub fn compress(
  config~ : CompressConfig = CompressConfig::default(),
) -> @web.Layer {
  @web.Layer::new("compress", (req, next) => {
    let response = next.call_or_error(req)
    let accept = req.header("accept-encoding").unwrap_or("")
    let chosen = if config.gzip {
      negotiate(accept)
    } else {
      "identity".to_string()
    }
    let is_skip = match response.inner().headers().get("content-type") {
      Some(ct) => {
        let mut skip = false
        for t in config.skip_types {
          if ct.has_prefix(t) {
            skip = true
          }
        }
        skip
      }
      None => false
    }
    // A streaming body is passed through untouched: compressing it would
    // require buffering the whole thing, which defeats streaming.
    if response.is_streaming() {
      return response.header("Vary", "Accept-Encoding")
    }
    let body = response.inner().body().bytes_of()
    // Do not re-encode an already-encoded body: overwriting Content-Encoding
    // with "gzip" on top of an existing coding mislabels the bytes.
    let already_encoded = response
      .inner()
      .headers()
      .contains("Content-Encoding")
    // A partial response describes the selected bytes in Content-Range; a
    // content coding would make that description false (RFC 9110 §14.4). A
    // `no-transform` directive forbids the transformation outright (§7.6).
    let status = response.inner().status()
    let is_partial = status.code == 206
    let no_transform = has_no_transform(response.inner().headers())
    if chosen == "identity" ||
      is_skip ||
      already_encoded ||
      is_partial ||
      no_transform ||
      !status.allows_body() ||
      body.length() < config.min_size {
      // Still advertise that the response varies by encoding.
      return response.header("Vary", "Accept-Encoding")
    }
    let compressed = @gzip.compress(body)
    let out = @web.Response::wrap(
      @http.Response::builder(status.code).with_body(compressed),
    )
    // Carry headers across, except the ones the compression itself derives.
    // `with_header` appends rather than replaces, so carrying the original
    // Content-Length would emit two of them: one for the uncompressed body and
    // one for the compressed body. That is a framing desync (RFC 9110 §8.6).
    let mut acc = out
    response
    .inner()
    .headers()
    .each(fn(name, value) {
      let lower = @util.to_lower(name)
      if lower != "content-length" &&
        lower != "content-encoding" &&
        lower != "vary" &&
        lower != "transfer-encoding" {
        acc = acc.header(name, value)
      }
    })
    // Carry Set-Cookie across too: cookies live on the wrapper, not in the
    // inner headers, so rebuilding from `inner()` drops them. A login response
    // that is compressed would otherwise lose its session cookie.
    for cookie in response.cookies() {
      acc = acc.set_cookie(cookie)
    }
    acc
    .header("Content-Encoding", "gzip")
    .header("Vary", "Accept-Encoding")
    .header("Content-Length", compressed.length().to_string())
  })
}

///|
/// Whether `Cache-Control` carries the `no-transform` directive.
fn has_no_transform(headers : @http.Headers) -> Bool {
  for value in headers.get_all("Cache-Control") {
    for part in value.split(",") {
      if @http.ascii_eq_ignore_case(part.trim(), "no-transform") {
        return true
      }
    }
  }
  false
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
