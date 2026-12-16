///|
/// Media type lookup by file extension.
///
/// This table is deliberately curated rather than exhaustive: it covers the
/// types a web server actually serves, and a miss returns
/// `application/octet-stream` so browsers download rather than guess.
pub fn guess_type(path : StringView) -> String {
  let ext = extension_of(path)
  match ext {
    "html" | "htm" => "text/html; charset=utf-8"
    "css" => "text/css; charset=utf-8"
    "js" | "mjs" => "text/javascript; charset=utf-8"
    "json" => "application/json"
    "csv" => "text/csv"
    "map" => "application/json"
    "txt" | "text" => "text/plain; charset=utf-8"
    "md" => "text/markdown; charset=utf-8"
    "xml" => "application/xml"
    "svg" => "image/svg+xml"
    "png" => "image/png"
    "jpg" | "jpeg" => "image/jpeg"
    "gif" => "image/gif"
    "webp" => "image/webp"
    "avif" => "image/avif"
    "ico" => "image/x-icon"
    "woff" => "font/woff"
    "woff2" => "font/woff2"
    "ttf" => "font/ttf"
    "otf" => "font/otf"
    "pdf" => "application/pdf"
    "zip" => "application/zip"
    "gz" => "application/gzip"
    "wasm" => "application/wasm"
    "mp4" => "video/mp4"
    "vtt" => "text/vtt"
    "webm" => "video/webm"
    "mp3" => "audio/mpeg"
    "wav" => "audio/wav"
    "ogg" => "audio/ogg"
    _ => "application/octet-stream"
  }
}

///|
/// The lower-case extension of a path without its leading dot, or "".
pub fn extension_of(path : StringView) -> String {
  let base = match rfind(path, "/") {
    Some(i) => path[i + 1:]
    None => path
  }
  let dot = match rfind(base, ".") {
    Some(i) => i
    None => return ""
  }
  if dot == 0 || dot + 1 >= base.length() {
    return ""
  }
  @util.to_lower(base[dot + 1:])
}

///|
/// Find the last occurrence of `needle` in `haystack`, scanning backwards.
fn rfind(haystack : StringView, needle : StringView) -> Int32? {
  if needle.length() == 0 || haystack.length() < needle.length() {
    return None
  }
  let mut i = haystack.length() - needle.length()
  while i >= 0 {
    if haystack[i:i + needle.length()] == needle {
      return Some(i)
    }
    i = i - 1
  }
  None
}

///|
test "rfind" {
  assert_eq(rfind("a/b/c", "/"), Some(3))
  assert_eq(rfind("a.b.c", "."), Some(3))
  assert_eq(rfind("abc", "z"), None)
}

///|
test "extension lookup" {
  assert_eq(guess_type("/css/app.css"), "text/css; charset=utf-8")
  assert_eq(guess_type("index.html"), "text/html; charset=utf-8")
  assert_eq(guess_type("photo.JPEG"), "image/jpeg")
  assert_eq(guess_type("archive.tar.unknown"), "application/octet-stream")
  assert_eq(guess_type("noext"), "application/octet-stream")
  assert_eq(guess_type(".hidden"), "application/octet-stream")
}

///|
test "extension" {
  assert_eq(extension_of("/a/b/c.tar.gz"), "gz")
  assert_eq(extension_of("x"), "")
  assert_eq(extension_of(".gitignore"), "")
}

///|
test "WebVTT caption files use their registered media type" {
  assert_eq(guess_type("captions/english.vtt"), "text/vtt")
  assert_eq(guess_type("captions/FRENCH.VTT"), "text/vtt")
}
