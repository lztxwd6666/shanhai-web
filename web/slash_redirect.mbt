///|
/// Opt in to a 308 for GET/HEAD misses with an unguarded static route at the
/// one-slash alternative. Preserve the query and leave exact routes, method
/// errors, guarded or dynamic targets, and custom fallbacks unchanged.
pub fn App::with_trailing_slash_redirect(self : App) -> App {
  { ..self, trailing_slash_redirect: true, }
}

///|
fn App::trailing_slash_location(self : App, req : Request) -> String? {
  guard self.trailing_slash_redirect else { return None }
  let verb = req.verb()
  guard verb is (@http.Get | @http.Head) else { return None }
  guard req.canonical_path_result() is Canonical(path) && path != "/" else {
    return None
  }
  let alternate = if path.has_suffix("/") {
    path[:path.length() - 1].to_owned()
  } else {
    path + "/"
  }
  guard self.static_paths.get(alternate) is Some(bucket) else { return None }
  let mut eligible = false
  for route in bucket {
    if route.verb == @http.Get ||
      (verb is @http.Head && route.verb == @http.Head) {
      if !route.guards.is_empty() {
        return None
      }
      eligible = true
    }
  }
  guard eligible else { return None }
  // A guard rejection is not an invitation to try another spelling.
  // Inspect only registered path shapes; never invoke a guard a second time.
  if self.routes.any(route => route.pattern.matches(path)) {
    return None
  }
  // The parsed query intentionally treats a bare '?' as absent. Append the
  // original query suffix instead, retaining any empty delimiter or escapes.
  let target = req.inner().target()
  let without_fragment = match target.find("#") {
    Some(i) => target[:i]
    None => target[:]
  }
  let location = match without_fragment.find("?") {
    Some(i) => alternate + without_fragment[i:].to_owned()
    None => alternate
  }
  if valid_trailing_slash_location(location[:]) {
    Some(location)
  } else {
    None
  }
}

///|
// Location is an origin-relative URI reference, not merely a legal header.
// The query may additionally contain unescaped '?', which doubles as its
// delimiter. Preserve valid percent escapes verbatim.
fn valid_trailing_slash_location(location : StringView) -> Bool {
  guard location.has_prefix("/") && !location.has_prefix("//") else {
    return false
  }
  guard @http.valid_field_value(location) else { return false }
  let mut i = 0
  while i < location.length() {
    match location[i] {
      'a'..<='z'
      | 'A'..<='Z'
      | '0'..<='9'
      | '-'
      | '.'
      | '_'
      | '~'
      | '!'
      | '$'
      | '&'
      | '\''
      | '('
      | ')'
      | '*'
      | '+'
      | ','
      | ';'
      | '='
      | ':'
      | '@'
      | '/'
      | '?' => i += 1
      '%' => {
        guard i + 2 < location.length() &&
          slash_location_hex(location[i + 1]) &&
          slash_location_hex(location[i + 2]) else {
          return false
        }
        i += 3
      }
      _ => return false
    }
  }
  true
}

///|
fn slash_location_hex(c : UInt16) -> Bool {
  c is ('0'..<='9' | 'a'..<='f' | 'A'..<='F')
}
