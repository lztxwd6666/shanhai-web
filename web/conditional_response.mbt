///|
/// Apply If-None-Match to an already selected, buffered 200 GET/HEAD response
/// carrying one valid ETag. The UTF-8 header representation supports opaque
/// Unicode tags without normalization, except the ambiguous replacement
/// character from lossy field decoding. No tag or cache policy is generated. This does
/// not evaluate other preconditions, ranges, or streamed responses; requests
/// with If-Match or If-Unmodified-Since are left for the handler to evaluate.
pub fn Response::revalidate_etag(self : Response, req : Request) -> Response {
  guard self.can_revalidate(req) &&
    self.inner.headers().get_all("etag") is [current] &&
    etag_opaque(current[:]) is Some(entity) &&
    etag_condition_matches(
      req.inner().headers().get_all("if-none-match"),
      entity,
    ) else {
    return self
  }
  self.not_modified()
}

///|
/// Revalidate a selected, buffered 200 GET/HEAD response without generating
/// validators or changing cache policy. If-None-Match takes precedence:
/// a singleton wildcard matches the selected response even without an ETag;
/// other values use revalidate_etag. Otherwise a single If-Modified-Since
/// and a single Last-Modified are compared at HTTP-date (seconds) precision.
/// Other preconditions and range processing remain caller-owned.
pub fn Response::revalidate_freshness(
  self : Response,
  req : Request,
) -> Response {
  let request_headers = req.inner().headers()
  let tags = request_headers.get_all("if-none-match")
  if !tags.is_empty() {
    if etag_wildcard(tags) && self.can_revalidate(req) {
      return self.not_modified()
    }
    return self.revalidate_etag(req)
  }
  guard self.can_revalidate(req) &&
    request_headers.get_all("if-modified-since") is [since] &&
    self.inner.headers().get_all("last-modified") is [modified] &&
    @http.parse_http_date(@http.trim_field_ows(since)) is Some(since_s) &&
    @http.parse_http_date(@http.trim_field_ows(modified)) is Some(modified_s) &&
    modified_s <= since_s else {
    return self
  }
  self.not_modified()
}

///|
fn Response::can_revalidate(self : Response, req : Request) -> Bool {
  (req.verb() is @http.Get || req.verb() is @http.Head) &&
  self.inner.status().code == 200 &&
  self.stream is None &&
  self.upgrade is None &&
  req.header("if-match") is None &&
  req.header("if-unmodified-since") is None
}

///|
fn Response::not_modified(self : Response) -> Response {
  let headers = self.inner.headers().copy()
  for name in ["content-length", "transfer-encoding", "trailer"] {
    ignore(headers.remove(name))
  }
  { ..self, inner: @http.Response::builder(304).with_headers(headers), }
}

///|
fn etag_opaque(value : StringView) -> StringView? {
  let tag = if value.has_prefix("W/") { value[2:] } else { value }
  guard tag.length() >= 2 && tag.has_prefix("\"") && tag.has_suffix("\"") else {
    return None
  }
  let entity = tag[1:tag.length() - 1]
  // etagc is defined over bytes (RFC 9110 §8.8.3). In the header's
  // UTF-8 representation every byte of a non-ASCII scalar is obs-text.
  // Validate UTF-16 pairs without allocating or normalizing the opaque tag.
  // The header parser decodes lossily; a replacement character cannot prove
  // exact wire identity, so keep that formerly unsupported value rejected.
  let mut i = 0
  while i < entity.length() {
    let unit = entity.unsafe_get(i)
    guard unit != 0xfffd &&
      (unit == 33 || (unit >= 35 && unit <= 126) || unit >= 128) else {
      return None
    }
    if unit >= 0xd800 && unit <= 0xdbff {
      guard i + 1 < entity.length() &&
        entity.unsafe_get(i + 1) >= 0xdc00 &&
        entity.unsafe_get(i + 1) <= 0xdfff else {
        return None
      }
      i += 1
    } else if unit >= 0xdc00 && unit <= 0xdfff {
      return None
    }
    i += 1
  }
  Some(entity)
}

///|
fn etag_wildcard(lines : Array[String]) -> Bool {
  lines is [line] && @http.trim_field_ows(line) == "*"
}

///|
fn etag_condition_matches(lines : Array[String], entity : StringView) -> Bool {
  if etag_wildcard(lines) {
    return true
  }
  let mut matched = false
  for line in lines {
    let mut start = 0
    let mut quoted = false
    for i in 0..<=line.length() {
      if i == line.length() || (!quoted && line.unsafe_get(i) == 44) {
        let item = @http.trim_field_ows(line[start:i])
        if !item.is_empty() {
          guard etag_opaque(item) is Some(tag) else { return false }
          if tag == entity {
            matched = true
          }
        }
        start = i + 1
      } else if line.unsafe_get(i) == 34 {
        quoted = !quoted
      }
    }
  }
  matched
}

///|
test "weak ETag comparison keeps quoted commas and scans repeated fields" {
  assert_true(
    etag_condition_matches(["\"other\"", "W/\"books,42\""], "books,42"),
  )
  assert_true(etag_condition_matches(["*"], "books,42"))
  assert_false(etag_condition_matches(["\"elsewhere\""], "books,42"))
}

///|
test "handler-owned revalidation retains cache metadata and original response" {
  let headers = @http.Headers::new()
  headers.add("If-None-Match", "W/\"preview-v1\"")
  let req = Request::new(
    @http.Request::new(
      verb=@http.Get,
      target="/preview",
      version=@http.Http11,
      headers~,
      body=b"",
    ),
    [],
  )
  let original = Response::text("preview")
    .header("ETag", "\"preview-v1\"")
    .header("Cache-Control", "private, max-age=0")
    .vary("Accept")
  let result = original.revalidate_etag(req)
  assert_eq(result.inner().status().code, 304)
  assert_eq(result.inner().body().bytes_of(), b"")
  assert_eq(
    result.inner().headers().get("Cache-Control"),
    Some("private, max-age=0"),
  )
  assert_eq(result.inner().headers().get("Vary"), Some("Accept"))
  assert_eq(original.inner().body().bytes_of(), b"preview")
}

///|
test "date freshness checks seconds and defers to an entity tag" {
  let last = "Sat, 19 Dec 2026 12:00:00 GMT"
  let response = Response::text("catalog")
    .header("Last-Modified", last)
    .header("ETag", "\"edition-current\"")
  for
    (date, entity, status) in [
      (last, None, 304),
      ("Sat, 19 Dec 2026 11:59:59 GMT", None, 200),
      (last, Some("\"edition-old\""), 200),
      ("Sat, 19 Dec 2026 11:59:59 GMT", Some("W/\"edition-current\""), 304),
    ] {
    let headers = @http.Headers::new()
    headers.add("If-Modified-Since", date)
    if entity is Some(tag) {
      headers.add("If-None-Match", tag)
    }
    let req = Request::new(
      @http.Request::new(
        verb=@http.Head,
        target="/catalog",
        version=@http.Http11,
        headers~,
        body=b"",
      ),
      [],
    )
    let output = response.revalidate_freshness(req)
    assert_eq(output.inner().status().code, status)
    assert_eq(output.inner().headers().get("last-modified"), Some(last))
  }
}

///|
test "freshness honors wildcard on an existing date-only response" {
  let last = "Sat, 19 Dec 2026 12:00:00 GMT"
  let original = Response::text("catalog")
    .header("Last-Modified", last)
    .header("Cache-Control", "public, max-age=0")
  for verb in [@http.Get, @http.Head] {
    let headers = @http.Headers::new()
    headers.add("If-None-Match", "*")
    headers.add("If-Modified-Since", "Sat, 19 Dec 2026 11:59:59 GMT")
    let req = Request::new(
      @http.Request::new(
        verb~,
        target="/catalog/specials",
        version=Http11,
        headers~,
        body=b"",
      ),
      [],
    )
    assert_eq(original.revalidate_etag(req).inner().status().code, 200)
    let fresh = original.revalidate_freshness(req).inner()
    assert_eq(fresh.status().code, 304)
    assert_eq(fresh.body().bytes_of(), b"")
    assert_eq(fresh.headers().get("Last-Modified"), Some(last))
    assert_eq(fresh.headers().get("Cache-Control"), Some("public, max-age=0"))
    assert_eq(fresh.headers().get("ETag"), None)
  }
}

///|
test "well-formed UTF-8 opaque ETag values revalidate exactly" {
  let tag = "\"catalog-Café-書架-🌿\""
  let response = Response::text("catalog").header("ETag", tag)
  for verb in [@http.Get, @http.Head] {
    for
      (condition, expected) in [
        (tag, 304),
        ("W/" + tag, 304),
        ("\"catalog-Cafe\u{301}-書架-🌿\"", 200),
      ] {
      let headers = @http.Headers::new()
      headers.add("If-None-Match", condition)
      let req = Request::new(
        @http.Request::new(
          verb~,
          target="/catalog",
          version=@http.Http11,
          headers~,
          body=b"",
        ),
        [],
      )
      let output = response.revalidate_etag(req).inner()
      assert_eq(output.status().code, expected)
      assert_eq(
        output.body().bytes_of(),
        if expected == 304 {
          b""
        } else {
          b"catalog"
        },
      )
      assert_eq(output.headers().get("ETag"), Some(tag))
    }
  }
}

///|
test "replacement characters cannot establish an opaque tag match" {
  let tag = "\"edition-\u{fffd}\""
  // The wire header reader's lossy decode cannot distinguish a literal
  // replacement character from an invalid byte sequence.
  assert_true(etag_opaque(tag) is None)
}
