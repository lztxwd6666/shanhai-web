///|
/// Strip a mount prefix from a request path; always yields a leading `/`.
///
/// This is the prefix rule both static handlers use: a request for
/// `/static/a.css` under `/static` becomes `/a.css`, the bare prefix becomes
/// `/`, and a path that does not start with the prefix is returned unchanged
/// (`/a.css` under `/static` stays `/a.css`). A prefix of `/` is the identity.
/// If a matching prefix ends in a slash, that slash leads the returned path.
pub fn strip_mount_prefix(path : StringView, prefix : StringView) -> String {
  if prefix == "/" {
    return path.to_owned()
  }
  // Segment boundary: `/staticfoo` is a sibling of `/static`, not a child.
  // Stripping on any string prefix served it as `/static/foo`.
  if path.length() == prefix.length() && path == prefix {
    return "/"
  }
  if path.has_prefix(prefix) && path.length() > prefix.length() {
    // The configured prefix already contains the separating slash.
    if prefix.has_suffix("/") {
      return path[prefix.length() - 1:].to_owned()
    }
    let rest = path[prefix.length():]
    if rest.has_prefix("/") {
      rest.to_owned()
    } else {
      path.to_owned()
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
  // A prefix matches only at a segment boundary: `/staticfoo` is a sibling of
  // `/static`, and stripping it would serve one mount's sibling as its child.
  assert_eq(strip_mount_prefix("/staticfoo", "/static"), "/staticfoo")
  assert_eq(strip_mount_prefix("/staff", "/static"), "/staff")
}

///|
test "strip a slash-terminated mount without losing the separator" {
  assert_eq(
    strip_mount_prefix("/assets/styles/app.css", "/assets/"),
    "/styles/app.css",
  )
  assert_eq(strip_mount_prefix("/assets/", "/assets/"), "/")
  assert_eq(strip_mount_prefix("/assets", "/assets/"), "/assets")
  assert_eq(
    strip_mount_prefix("/images/logo.png", "/assets/"),
    "/images/logo.png",
  )
  assert_eq(strip_mount_prefix("/images/logo.png", "/"), "/images/logo.png")
  assert_eq(
    strip_mount_prefix("/assets-old/logo.png", "/assets/"),
    "/assets-old/logo.png",
  )
}
