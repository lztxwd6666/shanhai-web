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
  self.name_route_impl(name, verb, pattern, allow_tail=false)
}

///|
/// Bind a name for segment-list reverse routing. Unlike name_route, this
/// permits a registered terminal catch-all. Existing matching is unchanged.
pub fn App::name_route_with_tail(
  self : App,
  name : String,
  verb : @http.Method,
  pattern : String,
) -> App raise NamedRouteError {
  self.name_route_impl(name, verb, pattern, allow_tail=true)
}

///|
fn App::name_route_impl(
  self : App,
  name : String,
  verb : @http.Method,
  pattern : String,
  allow_tail~ : Bool,
) -> App raise NamedRouteError {
  if name.is_empty() {
    raise NamedRouteError::EmptyName
  }
  if self.named_routes.contains(name) {
    raise NamedRouteError::DuplicateName(name)
  }
  for route in self.routes {
    if route.verb == verb && route.pattern.source() == pattern {
      if route.pattern.has_catch_all() && !allow_tail {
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
  self.named_routes.get(name).map(named_route_info)
}

///|
/// Snapshot the application's name bindings in lexicographic name order.
/// Aliases appear separately and unnamed routes are omitted. Each entry
/// keeps the full pattern as registered. This does not resolve a request,
/// run guards, or invoke handlers.
pub fn App::named_routes(self : App) -> Array[(String, NamedRouteInfo)] {
  let entries : Array[(String, NamedRouteInfo)] = []
  for name, binding in self.named_routes {
    entries.push((name, named_route_info(binding)))
  }
  entries.sort_by((left, right) => left.0.lexical_compare(right.0))
  entries
}

///|
fn named_route_info(
  binding : (@http.Method, @router.Pattern),
) -> NamedRouteInfo {
  let (verb, pattern) = binding
  { verb: verb.text(), pattern: pattern.source(), }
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
  self.url_for_impl(name, params, None)
}

///|
/// Generate a canonical path using decoded, individual catch-all segments.
/// An empty tail emits the catch-all's trailing separator. Use params for
/// ordinary captures; passing a tail on a route without a catch-all is an
/// unexpected tail parameter. url_for still rejects catch-all reversal.
pub fn App::url_for_with_tail(
  self : App,
  name : String,
  tail~ : Array[String],
  params~ : Map[String, String] = Map([]),
) -> String raise NamedRouteError {
  self.url_for_impl(name, params, Some(tail))
}

///|
fn App::url_for_impl(
  self : App,
  name : String,
  params : Map[String, String],
  tail : Array[String]?,
) -> String raise NamedRouteError {
  guard self.named_routes.get(name) is Some((_, pattern)) else {
    raise NamedRouteError::UnknownName(name)
  }
  if tail is Some(_) && !pattern.has_catch_all() {
    raise NamedRouteError::UnexpectedParameter("tail")
  }
  let out = @buffer.Buffer()
  let used : Set[String] = Set([])
  for segment in pattern.segments() {
    out.write_byte(b'/')
    match segment {
      @router.Segment::Static(text) => out.write_string_utf8(text)
      @router.Segment::Dynamic(parameter) =>
        append_named_parameter(out, params, used, parameter, None)
      @router.Segment::Constrained(parameter, constraint) =>
        append_named_parameter(out, params, used, parameter, Some(constraint))
      @router.Segment::CatchAll(parameter) => {
        guard tail is Some(values) else {
          raise NamedRouteError::UnsupportedCatchAll(name)
        }
        for index, value in values {
          guard valid_url_segment(value) else {
            raise NamedRouteError::InvalidParameter(parameter)
          }
          if index > 0 {
            out.write_byte(b'/')
          }
          out.write_string_utf8(@percent.encode(value))
        }
      }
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
fn append_named_parameter(
  out : @buffer.Buffer,
  params : Map[String, String],
  used : Set[String],
  parameter : String,
  constraint : @router.Constraint?,
) -> Unit raise NamedRouteError {
  guard params.get(parameter) is Some(value) else {
    raise NamedRouteError::MissingParameter(parameter)
  }
  let conforms = match constraint {
    Some(constraint) => constraint.matches(value)
    None => true
  }
  guard valid_url_segment(value) && conforms else {
    raise NamedRouteError::InvalidParameter(parameter)
  }
  used.insert(parameter)
  out.write_string_utf8(@percent.encode(value))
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
