///|
/// One parsed path segment of a route pattern.
#derive(Eq, Debug)
pub(all) enum Segment {
  /// A literal segment that must match exactly.
  Static(String)
  /// A `{name}` segment that captures one path segment.
  Dynamic(String)
  /// A `{name:*}` segment that captures the remainder of the path.
  CatchAll(String)
}

///|
/// A compiled route pattern.
pub struct Pattern {
  /// The raw pattern text, e.g. `/users/{id}`.
  source : String
  /// The parsed segments, excluding the leading slash.
  segments : Array[Segment]
  /// Whether the pattern ends with a catch-all segment.
  has_catch_all : Bool
}

///|
/// Errors from compiling a pattern.
#derive(Debug, Eq)
pub suberror PatternError {
  /// The pattern does not start with `/`.
  MissingLeadingSlash(String)
  /// A `{...}` section was malformed.
  BadParameter(String)
  /// A catch-all was not the last segment.
  CatchAllNotLast(String)
  /// The pattern was empty.
  Empty
}

///|
/// Compile a route pattern.
///
/// Syntax mirrors actix-web's `ResourceDef`:
/// - `/users` matches only `/users`;
/// - `/users/{id}` captures one non-empty segment;
/// - `/users/{id}/profile` matches three segments;
/// - `/files/{path:*}` captures everything after `/files/`;
/// - a trailing slash is significant (`/users/` differs from `/users`).
pub fn Pattern::compile(source : String) -> Pattern raise PatternError {
  if source.length() == 0 {
    raise Empty
  }
  if !source.has_prefix("/") {
    raise MissingLeadingSlash(source)
  }
  let segments = []
  let parts = source[1:].split("/").collect()
  let count = parts.length()
  let mut index = 0
  for part in parts {
    if part.length() == 0 {
      // Empty segment: only legal as the final one (trailing slash).
      if index + 1 < count {
        raise BadParameter(source)
      }
      segments.push(Segment::Static(""))
      index = index + 1
      continue
    }
    if part.has_prefix("{") {
      if !part.has_suffix("}") {
        raise BadParameter(part.to_owned())
      }
      let inner = part[1:part.length() - 1]
      if inner.length() == 0 {
        raise BadParameter(part.to_owned())
      }
      if inner.has_suffix(":*") {
        let name = inner[:inner.length() - 2]
        if !valid_name(name) {
          raise BadParameter(part.to_owned())
        }
        if index + 1 < count {
          raise CatchAllNotLast(source)
        }
        segments.push(Segment::CatchAll(name.to_owned()))
      } else {
        if !valid_name(inner) {
          raise BadParameter(part.to_owned())
        }
        segments.push(Segment::Dynamic(inner.to_owned()))
      }
    } else {
      if part.contains("{") || part.contains("}") {
        raise BadParameter(part.to_owned())
      }
      segments.push(Segment::Static(part.to_owned()))
    }
    index = index + 1
  }
  let has_catch_all = match segments.get(segments.length() - 1) {
    Some(Segment::CatchAll(_)) => true
    _ => false
  }
  { source, segments, has_catch_all, }
}

///|
fn valid_name(name : StringView) -> Bool {
  if name.length() == 0 {
    return false
  }
  for c in name {
    match c {
      'a'..<='z' | 'A'..<='Z' | '_' | '0'..<='9' => ()
      _ => return false
    }
  }
  true
}

///|
/// The raw pattern text.
pub fn Pattern::source(self : Pattern) -> String {
  self.source
}

///|
/// The pattern's segments.
pub fn Pattern::segments(self : Pattern) -> Array[Segment] {
  self.segments
}

///|
/// Whether the pattern ends with a catch-all.
pub fn Pattern::has_catch_all(self : Pattern) -> Bool {
  self.has_catch_all
}

///|
/// Match this pattern against a request path.
///
/// Returns the captured parameters (name -> value) when the path matches.
pub fn Pattern::match_path(
  self : Pattern,
  path : StringView,
  decode~ : (String) -> String? = s => Some(s),
) -> Array[(String, String)]? {
  if !path.has_prefix("/") {
    return None
  }
  let rest = path[1:]
  let parts = rest.split("/").collect()
  let params = []
  let mut path_index = 0
  for seg in self.segments {
    match seg {
      Static(literal) => {
        let actual = match parts.get(path_index) {
          Some(v) => v
          None => return None
        }
        if actual != literal {
          return None
        }
        path_index = path_index + 1
      }
      Dynamic(name) => {
        let actual = match parts.get(path_index) {
          Some(v) => v
          None => return None
        }
        if actual.length() == 0 {
          return None
        }
        let decoded = match decode(actual.to_owned()) {
          Some(v) => v
          None => return None
        }
        params.push((name, decoded))
        path_index = path_index + 1
      }
      CatchAll(name) => {
        let mut remainder = ""
        for i in path_index..<parts.length() {
          if i > path_index {
            remainder = remainder + "/"
          }
          remainder = remainder + parts[i].to_owned()
        }
        let decoded = match decode(remainder) {
          Some(v) => v
          None => return None
        }
        params.push((name, decoded))
        path_index = parts.length()
      }
    }
  }
  if path_index != parts.length() {
    return None
  }
  Some(params)
}

///|
/// Convenience for a plain, undecoded match.
pub fn Pattern::matches(self : Pattern, path : StringView) -> Bool {
  self.match_path(path) is Some(_)
}

///|
test "static match" {
  let p = Pattern::compile("/users") catch { _ => fail("compile") }
  assert_true(p.matches("/users"))
  assert_false(p.matches("/users/"))
  assert_false(p.matches("/users/1"))
}

///|
test "dynamic match" {
  let p = Pattern::compile("/users/{id}") catch { _ => fail("compile") }
  assert_eq(p.match_path("/users/42"), Some([("id", "42")]))
  assert_eq(p.match_path("/users"), None)
  assert_eq(p.match_path("/users/"), None)
  assert_eq(p.match_path("/users/1/2"), None)
}

///|
test "catch all" {
  let p = Pattern::compile("/files/{path:*}") catch { _ => fail("compile") }
  assert_eq(p.match_path("/files/a/b/c"), Some([("path", "a/b/c")]))
  assert_eq(p.match_path("/files/"), Some([("path", "")]))
}

///|
test "trailing slash significant" {
  let p = Pattern::compile("/a/") catch { _ => fail("compile") }
  assert_true(p.matches("/a/"))
  assert_false(p.matches("/a"))
}

///|
test "pattern errors" {
  for bad in ["", "users", "/a/{}", "/a/{x:*}/b", "/a/{x"] {
    let r = Ok(Pattern::compile(bad)) catch { _ => Err(()) }
    assert_true(
      match r {
        Err(_) => true
        Ok(_) => false
      },
      msg=bad,
    )
  }
}

///|
test "decode hook" {
  let p = Pattern::compile("/a/{x}") catch { _ => fail("compile") }
  let dec = fn(s : String) { Some(s.to_upper()) }
  assert_eq(p.match_path("/a/b", decode=dec), Some([("x", "B")]))
}

///|
test "segments introspection" {
  let p = Pattern::compile("/a/{b}/c/{d:*}") catch { _ => fail("compile") }
  assert_eq(p.segments(), [
    Static("a"),
    Dynamic("b"),
    Static("c"),
    CatchAll("d"),
  ])
}
