///|
/// Strip a mount prefix from a request path; always yields a leading `/`.
///
/// This is the prefix rule both static handlers use: a request for
/// `/static/a.css` under `/static` becomes `/a.css`, the bare prefix becomes
/// `/`, and a path that does not start with the prefix is returned unchanged
/// (`/a.css` under `/static` stays `/a.css`). A prefix of `/` is the identity.
pub fn strip_mount_prefix(path : StringView, prefix : StringView) -> String {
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

///|
test "strip_mount_prefix holds the mount rule" {
  assert_eq(strip_mount_prefix("/static/a.css", "/static"), "/a.css")
  assert_eq(strip_mount_prefix("/static", "/static"), "/")
  assert_eq(strip_mount_prefix("/a.css", "/"), "/a.css")
  assert_eq(strip_mount_prefix("/a.css", "/static"), "/a.css")
  // A prefix that ends mid-segment still strips: the handler mounts on a path
  // boundary, so this only matters for the parity test.
  assert_eq(strip_mount_prefix("/staticfoo", "/static"), "/foo")
}
