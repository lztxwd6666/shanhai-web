///|
/// Static file serving over a directory root.
///
/// Path handling is the security boundary: the request path is percent-decoded,
/// rejected when it contains `.` segments after normalization, and then joined
/// to the root. Containment is verified on the resolved components, not on
/// string prefixes (a prefix check passes `/root-evil` for root `/root`).
pub(all) struct FilesConfig {
  /// The directory to serve from.
  root : String
  /// Exact file names tried when the request is a directory.
  index : Array[String]
  /// Whether to list directory contents when no index file exists.
  listing : Bool
  /// Whether to honour `Range` on GET requests.
  /// When false, full file responses advertise `Accept-Ranges: none`.
  ranges : Bool
  /// Whether to emit `ETag`.
  etags : Bool
  /// Whether to emit `Last-Modified`.
  last_modified : Bool
  /// The largest body that is buffered in memory.
  ///
  /// A body longer than this is streamed: the file is read in chunks and
  /// written to the peer as it arrives, so the memory one request holds does
  /// not grow with the size of the file. A body of exactly this size is still
  /// buffered: the threshold is the largest body that is buffered, and one
  /// byte more is the first that streams.
  ///
  /// Zero streams every non-empty body. Raising it keeps small files in
  /// memory, which is what a compressible text resource wants: a streamed
  /// response is sent as it is, without a per-request gzip.
  stream_threshold : Int64
}

///|
/// The default streaming threshold: one mebibyte.
const DEFAULT_STREAM_THRESHOLD : Int64 = 1048576L

///|
/// The number of bytes a streamed file is read in at a time.
///
/// 64 KiB keeps the memory one request holds small while the syscall count
/// stays low.
const CHUNK_SIZE : Int64 = 65536L

///|
pub fn FilesConfig::new(root : String) -> FilesConfig {
  {
    root,
    index: ["index.html", "index.htm"],
    listing: false,
    ranges: true,
    etags: true,
    last_modified: true,
    stream_threshold: DEFAULT_STREAM_THRESHOLD,
  }
}

///|
/// Build the static-file handler for a mount prefix.
///
/// The handler is registered with the catch-all pattern `/prefix/{path:*}`;
/// the prefix is stripped before resolution.
pub fn files(config : FilesConfig, prefix~ : String = "/") -> @web.Handler {
  async fn(req) {
    let path = req.path()
    let rel = @util.strip_mount_prefix(path, prefix)
    let safe = match sanitize(rel) {
      Some(p) => p
      None => return @web.Response::text("forbidden").status(403)
    }
    let full = join_path(config.root, safe)
    // `sanitize` is lexical; a symlink inside the root can still resolve
    // outside it. Verify the resolved path before touching it: an escape is
    // forbidden, and a path that cannot be resolved (a dangling link, a
    // permission failure) is not served at all — never handed to the OS on the
    // strength of an unverifiable path.
    match contained_in(config.root, full) {
      Inside => ()
      Outside => return @web.Response::text("forbidden").status(403)
      Unresolvable => return @web.Response::text("not found").status(404)
    }
    let kind = @fs.kind(full) catch {
      _ => return @web.Response::text("not found").status(404)
    }
    match kind {
      @fs.FileKind::Directory => {
        // Try index files.
        for name in config.index {
          let candidate = join_path(full, name)
          let exists = @fs.exists(candidate) catch { _ => false }
          if exists {
            match contained_in(config.root, candidate) {
              Inside => ()
              Outside => return @web.Response::text("forbidden").status(403)
              Unresolvable =>
                return @web.Response::text("not found").status(404)
            }
            return serve_file(config, candidate, req)
          }
        }
        if config.listing {
          directory_listing(config.root, full)
        } else {
          @web.Response::text("not found").status(404)
        }
      }
      @fs.FileKind::Regular => serve_file(config, full, req)
      _ => @web.Response::text("forbidden").status(403)
    }
  }
}

///|
/// The containment verdict for a resolved path.
priv enum Containment {
  /// The path resolves inside the root (or is the root).
  Inside
  /// The path resolves outside the root: a symlink escape. Forbidden.
  Outside
  /// The path cannot be resolved at all (dangling link, permission error).
  /// It is not served; the caller answers 404 because there is nothing there.
  Unresolvable
}

///|
/// Whether `path` resolves to the root itself or a path beneath it.
///
/// Both sides are resolved with `realpath`, so a symbolic link inside the root
/// that points outside it is rejected. The three verdicts are distinct on
/// purpose: a real escape is a security event (403), while a path that cannot
/// be resolved is not served at all (404). The old check returned `true` on a
/// resolution failure, which was fail-open.
async fn contained_in(root : String, path : String) -> Containment {
  let root_real = @fs.realpath(root) catch { _ => return Unresolvable }
  let path_real = @fs.realpath(path) catch { _ => return Unresolvable }
  if path_real == root_real {
    return Inside
  }
  let prefix = if root_real.has_suffix("/") {
    root_real
  } else {
    root_real + "/"
  }
  if path_real.has_prefix(prefix) {
    Inside
  } else {
    Outside
  }
}

///|
/// Last-Modified has HTTP-date precision; the metadata tag uses the full
/// modification timestamp available from the same stat.
fn file_validators(
  config : FilesConfig,
  size : Int64,
  mtime : (Int64, Int32)?,
) -> (String?, Int64?) {
  let etag = if config.etags {
    match mtime {
      Some((sec, nanos)) => Some("\"\{sec}-\{nanos}-\{size}\"")
      None => Some("\"\{size}\"")
    }
  } else {
    None
  }
  let last_modified = if config.last_modified {
    mtime.map(time => time.0)
  } else {
    None
  }
  (etag, last_modified)
}

///|
async fn serve_file(
  config : FilesConfig,
  path : String,
  req : @web.Request,
) -> @web.Response {
  let size = @fs.file_size(path) catch {
    _ => return @web.Response::text("not found").status(404)
  }
  let mtime = try {
    let time = @fs.mtime(path)
    Some((time.sec(), time.subsec_nanos()))
  } catch {
    _ => None
  }
  let (etag, last_modified) = file_validators(config, size, mtime)
  let mut response = @web.Response::wrap(
    @http.Response::builder(200).with_header("Content-Type", guess_type(path)),
  )
  // Attach the validators before evaluating conditionals: a 304 must carry the
  // ETag/Last-Modified that identified the representation (RFC 9110 §15.4.5).
  match etag {
    Some(tag) => response = response.header("ETag", tag)
    None => ()
  }
  match last_modified {
    Some(sec) =>
      response = response.header("Last-Modified", @http.format_http_date(sec))
    None => ()
  }
  // RFC 9110 §13.2: preconditions are evaluated in order — If-Match, then
  // If-Unmodified-Since, then If-None-Match, then If-Modified-Since (the last
  // is ignored when If-None-Match is present, which `evaluate_safe` enforces).
  match evaluate_unsafe(req, etag?, last_modified?) {
    Verdict::PreconditionFailed => return response.status(412)
    _ => ()
  }
  match evaluate_safe(req, etag?, last_modified?) {
    Verdict::NotModified => return response.status(304)
    _ => ()
  }
  // RFC 9110 §13.1.5: with If-Range, a Range is honoured only while the
  // validator still matches; otherwise the full representation is sent.
  let range_allowed = match req.header("if-range") {
    None => true
    Some(v) =>
      match etag {
        // Compare the current metadata tag exactly; a weak W/ value
        // is not valid for If-Range.
        Some(tag) => v == tag
        None =>
          match last_modified {
            Some(sec) =>
              match @http.parse_http_date(v) {
                Some(date) => sec <= date
                None => false
              }
            None => false
          }
      }
  }
  // RFC 9110 §14.2 defines Range only for GET. HEAD keeps full metadata.
  if config.ranges && req.verb() is @http.Method::Get && range_allowed {
    if req.header("range") is Some(range_text) {
      match parse(range_text, size) {
        Some(ranges) =>
          if ranges.length() == 1 {
            let range = ranges[0]
            let length = range.end - range.start
            if length > config.stream_threshold {
              // A range longer than the threshold is streamed, so the file is
              // read in chunks instead of being held in memory.
              return stream_range(response, path, range, size)
            }
            let data = read_slice(path, range.start, range.end) catch {
              _ => return @web.Response::text("read error").status(500)
            }
            let ranged = response
              .status(206)
              .header("Content-Range", content_range(range, size))
              .header("Accept-Ranges", "bytes")
              .header("Content-Length", data.length().to_string())
            return with_body(ranged, data)
          } else if ranges.length() > 1 {
            let length = total_length(ranges)
            if length <= config.stream_threshold {
              // Multiple ranges: answer `multipart/byteranges` (RFC 9110 §14.6)
              // rather than silently downgrading to the whole file, which would
              // waste the bandwidth the client asked to save.
              let built = multipart_byteranges(path, ranges, size) catch {
                _ => return @web.Response::text("read error").status(500)
              }
              let (body, boundary) = built
              // Drop the file's own Content-Type first: `with_body` appends, and
              // `Headers::get` returns the first match, so leaving it would make
              // the response claim `text/plain`.
              let ranged = response.status(206)
              let ranged = @web.Response::wrap(
                ranged
                .inner()
                .with_headers(
                  drop_headers(ranged.inner().headers(), ["content-type"]),
                ),
              )
              let ranged = ranged
                .header(
                  "Content-Type",
                  "multipart/byteranges; boundary=" + boundary,
                )
                .header("Accept-Ranges", "bytes")
                .header("Content-Length", body.length().to_string())
              return with_body(ranged, body)
            }
            // The requested parts together are longer than the threshold.
            // Streaming them would need the multipart boundary before the
            // first byte, so the whole representation is sent instead — a
            // server may ignore a Range (RFC 9110 §14.2). The full file is
            // streamed too when it is over the threshold.
          }
        None =>
          return @web.Response::new(416).header(
            "Content-Range",
            "bytes */\{size.to_string()}",
          )
      }
    }
  }
  let range_unit = if config.ranges { "bytes" } else { "none" }
  let full = response.header("Accept-Ranges", range_unit)
  if size > config.stream_threshold {
    return stream_file(full, path, 0L, size)
  }
  let bytes = @fs.read_binary(path) catch {
    _ => return @web.Response::text("read error").status(500)
  }
  with_body(full, bytes)
}

///|
/// The number of bytes the given ranges cover in total.
fn total_length(ranges : Array[ByteRange]) -> Int64 {
  let mut total = 0L
  for range in ranges {
    total = total + (range.end - range.start)
  }
  total
}

///|
/// One range of a file, streamed in chunks.
fn stream_range(
  response : @web.Response,
  path : String,
  range : ByteRange,
  size : Int64,
) -> @web.Response {
  stream_file(response, path, range.start, range.end - range.start)
  .status(206)
  .header("Content-Range", content_range(range, size))
  .header("Accept-Ranges", "bytes")
}

///|
/// A response that streams `[start, start + length)` of a file.
///
/// The producer opens the file itself and closes it on every exit. A handle
/// opened by the handler would have to outlive the handler, and then every
/// path that abandons the response — a cancellation, a dropped response, a
/// HEAD — would have to close it. A leaked handle is invisible until the
/// process runs out of them.
///
/// The length travels in the response, not in a header: the driver
/// synthesizes `Content-Length` from it, and a header of its own would put
/// two lengths on the wire.
fn stream_file(
  response : @web.Response,
  path : String,
  start : Int64,
  length : Int64,
) -> @web.Response {
  let producer = async fn(sink) {
    let file = @fs.open(path, mode=@fs.ReadOnly) catch { _ => return }
    defer file.close()
    let view = file.at(start)
    let mut remaining = length
    while remaining > 0 {
      let want = if remaining < CHUNK_SIZE { remaining } else { CHUNK_SIZE }
      // A file that was truncated or replaced since the size was taken makes
      // the read fail. The body then comes up short of its declared length,
      // and the driver closes the connection.
      let chunk = view.read_exactly(want.to_int()) catch { _ => break }
      @web.BodySink::write(sink, chunk)
      remaining = remaining - chunk.length().to_int64()
    }
    @web.BodySink::end(sink)
  }
  let mut out = @web.Response::stream(producer, length~)
  response
  .inner()
  .headers()
  .each(fn(name, value) { out = out.header(name, value) })
  out
}

///|
/// Replace a response's body while preserving status, headers, and cookies.
fn with_body(response : @web.Response, data : Bytes) -> @web.Response {
  let inner = @http.Response::builder(response.inner().status().code).with_body(
    data,
  )
  let mut acc = inner
  response
  .inner()
  .headers()
  .each(fn(name, value) { acc = acc.with_header(name, value) })
  let mut out = @web.Response::wrap(acc)
  for cookie in response.cookies() {
    out = out.set_cookie(cookie)
  }
  out
}

///|
/// Reject any path that could escape the root.
///
/// Rules: no `..` segments, no backslashes, no NUL bytes, and no absolute paths
/// after the mount prefix is stripped.
pub fn sanitize(rel : StringView) -> String? {
  let decoded = @percent.decode(rel) catch { _ => return None }
  if decoded.contains("\\") || decoded.contains("\u{0}") {
    return None
  }
  for seg in decoded.split("/") {
    if seg == ".." {
      return None
    }
  }
  let trimmed = if decoded.has_prefix("/") { decoded[1:] } else { decoded }
  Some(trimmed.to_owned())
}

///|
fn join_path(root : String, rel : String) -> String {
  if root.has_suffix("/") {
    root + rel
  } else if rel.length() == 0 {
    root
  } else {
    root + "/" + rel
  }
}

///|

///|
/// Read `[start, end)` from a file without loading the whole thing.
///
/// `File::at` positions a view at an offset, so a `bytes=0-1023` request on a
/// 1 GB file reads 1 KiB, not 1 GB.
async fn read_slice(path : String, start : Int64, end : Int64) -> Bytes {
  if end <= start {
    return b""
  }
  let file = @fs.open(path, mode=@fs.ReadOnly)
  defer file.close()
  let length = (end - start).to_int()
  let view = file.at(start)
  view.read_exactly(length)
}

///|
async fn directory_listing(_root : String, dir : String) -> @web.Response {
  let entries = @fs.readdir(dir, sort=true) catch {
    _ => return @web.Response::text("not found").status(404)
  }
  let out = @buffer.Buffer()
  out.write_string_utf8(
    "<!doctype html><meta charset=utf-8><title>index</title><ul>",
  )
  for name in entries {
    out.write_string_utf8("<li><a href=\"")
    out.write_string_utf8(@percent.encode(name))
    out.write_string_utf8("\">")
    out.write_string_utf8(@util.escape_html(name))
    out.write_string_utf8("</a></li>")
  }
  out.write_string_utf8("</ul>")
  @web.Response::html(@utf8.decode_lossy(out.to_bytes()))
}

///|
test "sanitize rejects traversal" {
  assert_eq(sanitize("/../etc/passwd"), None)
  assert_eq(sanitize("/a/../b"), None)
  assert_eq(sanitize("/%2e%2e/etc"), None)
  assert_eq(sanitize("/a\\b"), None)
}

///|
test "sanitize accepts normal" {
  assert_eq(sanitize("/css/app.css"), Some("css/app.css"))
  assert_eq(sanitize("index.html"), Some("index.html"))
}

///|
test "join path" {
  assert_eq(join_path("/srv/www", "a/b"), "/srv/www/a/b")
  assert_eq(join_path("/srv/www/", "a"), "/srv/www/a")
  assert_eq(join_path("/srv/www", ""), "/srv/www")
}

///|
/// Build a `multipart/byteranges` body.
///
/// Each part carries its own `Content-Range`, and the boundary is a fixed token
/// derived from the length: a random boundary would need the random source, and
/// a boundary is only required to not appear in the payload, which is checked
/// here.
async fn multipart_byteranges(
  path : String,
  ranges : Array[ByteRange],
  size : Int64,
) -> (Bytes, String) {
  let parts = []
  for range in ranges {
    let data = read_slice(path, range.start, range.end) catch {
      _ => raise Failure("read failed")
    }
    parts.push((range, data))
  }
  let boundary = choose_boundary(parts)
  let content_type = guess_type(path)
  let out = @buffer.Buffer()
  for pair in parts {
    let (range, data) = pair
    out.write_string_utf8("--")
    out.write_string_utf8(boundary)
    out.write_string_utf8("\r\n")
    out.write_string_utf8("Content-Type: " + content_type + "\r\n")
    out.write_string_utf8("Content-Range: ")
    out.write_string_utf8(content_range(range, size))
    out.write_string_utf8("\r\n\r\n")
    out.write_bytesview(data)
    out.write_string_utf8("\r\n")
  }
  out.write_string_utf8("--")
  out.write_string_utf8(boundary)
  out.write_string_utf8("--\r\n")
  (out.to_bytes(), boundary)
}

///|
/// A boundary that does not occur in any part's payload.
///
/// Starts from a fixed token and appends a counter until it is unique, which for
/// deterministic payloads keeps the output reproducible.
fn choose_boundary(parts : Array[(ByteRange, Bytes)]) -> String {
  let mut candidate = "shanhai-byteranges"
  let mut n = 0
  for ;; {
    let needle = @utf8.encode(candidate)
    let mut clashes = false
    for pair in parts {
      let (_, data) = pair
      if find_bytes(data, needle) is Some(_) {
        clashes = true
      }
    }
    if !clashes {
      return candidate
    }
    n = n + 1
    candidate = "shanhai-byteranges-" + n.to_string()
  }
}

///|
fn find_bytes(haystack : Bytes, needle : BytesView) -> Int32? {
  if needle.length() == 0 || haystack.length() < needle.length() {
    return None
  }
  let mut i = 0
  while i + needle.length() <= haystack.length() {
    let mut j = 0
    while j < needle.length() && haystack[i + j] == needle[j] {
      j = j + 1
    }
    if j == needle.length() {
      return Some(i)
    }
    i = i + 1
  }
  None
}

///|
/// Remove named fields, keeping the rest in order.
fn drop_headers(
  headers : @http.Headers,
  names : Array[String],
) -> @http.Headers {
  let kept = []
  headers.each(fn(name, value) {
    let mut drop = false
    for n in names {
      if @http.ascii_eq_ignore_case(name, n) {
        drop = true
      }
    }
    if !drop {
      kept.push((name, value))
    }
  })
  @http.Headers::from_array(kept)
}
