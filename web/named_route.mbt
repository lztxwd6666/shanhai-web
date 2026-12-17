///|
/// An error binding or generating a path from a registered route name.
#derive(Debug)
pub(all) suberror NamedRouteError {
  EmptyName
  DuplicateName(String)
  UnregisteredRoute(verb~ : String, pattern~ : String)
  UnsupportedCatchAll(String)
  UnknownName(String)
  MissingParameter(String)
  UnexpectedParameter(String)
  InvalidParameter(String)
  InvalidPath(String)
}

///|
/// Bind a unique name to an existing route declaration, returning a new App.
/// Match the registered method and exact pattern, including any group prefix.
/// This does not change route priority, guards, or matching. Catch-alls are
/// not supported by reverse routing.
pub fn App::name_route(
  self : App,
  name : String,
  verb : @http.Method,
  pattern : String,
) -> App raise NamedRouteError {
  if name.is_empty() {
    raise NamedRouteError::EmptyName
  }
  if self.named_routes.contains(name) {
    raise NamedRouteError::DuplicateName(name)
  }
  for route in self.routes {
    if route.verb == verb && route.pattern.source() == pattern {
      if route.pattern.has_catch_all() {
        raise NamedRouteError::UnsupportedCatchAll(name)
      }
      let named_routes = self.named_routes.copy()
      named_routes[name] = (route.verb, route.pattern)
      return { ..self, named_routes, }
    }
  }
  raise NamedRouteError::UnregisteredRoute(verb=verb.text(), pattern~)
}

///|
/// The declared method and pattern bound to an application route name.
#derive(Debug, Eq)
pub(all) struct NamedRouteInfo {
  verb : String
  pattern : String
}

///|
/// Inspect a name binding without matching a request or running the handler.
/// An unknown name returns None. Patterns retain their registration syntax.
pub fn App::named_route(self : App, name : String) -> NamedRouteInfo? {
  self.named_routes
  .get(name)
  .map(fn(binding) {
    let (verb, pattern) = binding
    { verb: verb.text(), pattern: pattern.source(), }
  })
}

///|
/// Generate an absolute path within this application, without a query or
/// origin. Supply decoded single-segment values; they are percent-encoded
/// once. Missing, unexpected, and invalid parameters are reported explicitly.
pub fn App::url_for(
  self : App,
  name : String,
  params~ : Map[String, String] = Map([]),
) -> String raise NamedRouteError {
  guard self.named_routes.get(name) is Some((_, pattern)) else {
    raise NamedRouteError::UnknownName(name)
  }
  let out = @buffer.Buffer()
  let used : Set[String] = Set([])
  for segment in pattern.segments() {
    out.write_byte(b'/')
    match segment {
      @router.Segment::Static(text) => out.write_string_utf8(text)
      @router.Segment::Dynamic(parameter) => {
        guard params.get(parameter) is Some(value) else {
          raise NamedRouteError::MissingParameter(parameter)
        }
        guard valid_url_segment(value) else {
          raise NamedRouteError::InvalidParameter(parameter)
        }
        used.insert(parameter)
        out.write_string_utf8(@percent.encode(value))
      }
      @router.Segment::CatchAll(_) =>
        raise NamedRouteError::UnsupportedCatchAll(name)
    }
  }
  for parameter, _ in params {
    if !used.contains(parameter) {
      raise NamedRouteError::UnexpectedParameter(parameter)
    }
  }
  let path = @utf8.decode_lossy(out.to_bytes())
  match canonicalize_path(path) {
    Canonical(path) => path
    Malformed => raise NamedRouteError::InvalidPath(name)
  }
}

///|
fn valid_url_segment(value : String) -> Bool {
  if value.is_empty() || value == "." || value == ".." {
    return false
  }
  for byte in @utf8.encode(value) {
    if byte < 0x20 || byte == 0x7F || byte == b'/' || byte == b'\\' {
      return false
    }
  }
  true
}
