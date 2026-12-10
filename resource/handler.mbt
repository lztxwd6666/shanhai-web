///|
/// Serve an embedded pack as a `web.Handler`.
///
/// The handler mirrors the disk `files()` handler for the requests both define:
/// path sanitizing (403), misses (404), `ETag` from the content digest,
/// `If-Match` (412) and `If-None-Match` (304), a single `Range` (206 plus
/// `Content-Range`), an unsatisfiable range (416), and a stale `If-Range`
/// (full 200). It differs on purpose where compiled bytes have no disk
/// counterpart; see `README.mbt.md`.
///
/// `prefix` is the mount point; the handler is registered on a catch-all such
/// as `/assets/{path:*}` and strips the prefix before lookup. Call sites write
/// `prefix="..."`.
pub fn pack_handler(pack : Pack, prefix~ : String = "/") -> @web.Handler {
  fn(req) {
    match req.verb() {
      @http.Method::Get | @http.Method::Head => ()
      _ =>
        return @web.Response::text("method not allowed")
          .status(405)
          .header("Allow", "GET, HEAD")
    }
    let rel = strip_prefix(req.path(), prefix)
    let safe = match @files.sanitize(rel) {
      Some(p) => p
      None => return @web.Response::text("forbidden").status(403)
    }
    let entry = match pack.get(safe) {
      Some(e) => e
      None => return @web.Response::text("not found").status(404)
    }
    let etag = "\"" + entry.content_digest + "\""
    let base = @web.Response::wrap(
      @http.Response::builder(200)
      .with_header("Content-Type", entry.content_type)
      .with_header("ETag", etag),
    )
    match @files.evaluate_unsafe(req, etag~) {
      @files.Verdict::PreconditionFailed => return strip_body(base.status(412))
      _ => ()
    }
    match @files.evaluate_safe(req, etag~) {
      @files.Verdict::NotModified => return strip_body(base.status(304))
      _ => ()
    }
    let range_allowed = match req.header("if-range") {
      None => true
      Some(value) => value == etag
    }
    if range_allowed {
      if req.header("range") is Some(text) {
        let size = entry.content.length().to_int64()
        match @files.parse(text, size) {
          Some(ranges) =>
            if ranges.length() == 1 {
              let range = ranges[0]
              let slice = entry.content[range.start.to_int():range.end.to_int()].to_owned()
              let ranged = with_bytes(
                base
                .header("Content-Range", @files.content_range(range, size))
                .header("Content-Length", slice.length().to_string())
                .header("Accept-Ranges", "bytes")
                .status(206),
                slice,
              )
              return ranged
            }
          None =>
            return @web.Response::new(416).header(
              "Content-Range",
              "bytes */\{size}",
            )
        }
      }
    }
    with_bytes(base.header("Accept-Ranges", "bytes"), entry.content)
  }
}

///|
/// Replace a fixed response's body while keeping status, headers, and cookies.
fn with_bytes(response : @web.Response, bytes : Bytes) -> @web.Response {
  let inner = @http.Response::builder(response.inner().status().code).with_body(
    bytes,
  )
  let mut acc = inner
  response
  .inner()
  .headers()
  .each(fn(name, value) { acc = acc.with_header(name, value) })
  @web.Response::wrap(acc)
}

///|
/// A status-only copy: keep headers, drop the body a 304/412/416 must not
/// carry.
fn strip_body(response : @web.Response) -> @web.Response {
  @web.Response::wrap(
    @http.Response::builder(response.inner().status().code).with_headers(
      response.inner().headers(),
    ),
  )
}

///|
/// Strip a mount prefix from the request path; always yields a leading `/`.
///
/// This copies the string-prefix semantics of `files()` (a private helper
/// there): `/staticfoo` strips `/static` and leaves `/foo`, and the exact
/// prefix becomes `/`. `parity_test.mbt` pins the two paths together.
fn strip_prefix(path : StringView, prefix : StringView) -> String {
  if prefix == "/" {
    return path.to_owned()
  }
  if path.has_prefix(prefix) {
    let rest = path[prefix.length():]
    if rest.length() == 0 {
      "/"
    } else if rest.has_prefix("/") {
      rest.to_owned()
    } else {
      "/" + rest.to_owned()
    }
  } else {
    path.to_owned()
  }
}
