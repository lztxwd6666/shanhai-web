///|
/// Apply If-None-Match to an already selected, buffered 200 GET/HEAD response
/// carrying one valid ETag. No tag or cache policy is generated. This does
/// not evaluate other preconditions, ranges, or streamed responses; requests
/// with If-Match or If-Unmodified-Since are left for the handler to evaluate.
pub fn Response::revalidate_etag(self : Response, req : Request) -> Response {
  guard (req.verb() is @http.Get || req.verb() is @http.Head) &&
    self.inner.status().code == 200 &&
    self.stream is None &&
    self.upgrade is None &&
    req.header("if-match") is None &&
    req.header("if-unmodified-since") is None &&
    self.inner.headers().get_all("etag") is [current] &&
    etag_opaque(current[:]) is Some(entity) &&
    etag_condition_matches(
      req.inner().headers().get_all("if-none-match"),
      entity,
    ) else {
    return self
  }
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
  for i in 0..<entity.length() {
    let unit = entity.unsafe_get(i)
    guard unit == 33 ||
      (unit >= 35 && unit <= 126) ||
      (unit >= 128 && unit <= 255) else {
      return None
    }
  }
  Some(entity)
}

///|
fn etag_condition_matches(lines : Array[String], entity : StringView) -> Bool {
  if lines is [line] && @http.trim_field_ows(line) == "*" {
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
