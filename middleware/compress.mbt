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
    if chosen == "identity" || is_skip || body.length() < config.min_size {
      // Still advertise that the response varies by encoding.
      return response.header("Vary", "Accept-Encoding")
    }
    let compressed = @gzip.compress(body)
    let out = @web.Response::wrap(
      @http.Response::builder(response.inner().status().code).with_body(
        compressed,
      ),
    )
    // Carry headers across.
    let mut acc = out
    response
    .inner()
    .headers()
    .each(fn(name, value) { acc = acc.header(name, value) })
    acc
    .header("Content-Encoding", "gzip")
    .header("Vary", "Accept-Encoding")
    .header("Content-Length", compressed.length().to_string())
  })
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
