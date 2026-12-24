///|
/// A route group: a path prefix, middleware, and guards shared by every route
/// registered through it.
///
/// The group is a registration-time construct. `get`/`post`/... append the
/// prefix to the pattern and attach the group's layers and guards to the
/// route; nothing about matching changes, so the resolve path costs the same
/// as before and a group's middleware is the only per-request addition.
///
/// ```moonbit nocheck
/// let app = @web.App::new()
///
/// let api = app.group("/api", layers=[cors_layer])
///
/// let app = api.get("/notes", list_notes).post("/notes", create_note).done()
/// ```
pub struct RouteGroup {
  /// The app being built, with every route registered so far.
  app : App
  /// The group's prefix, already normalized (no trailing slash).
  prefix : String
  /// Layers shared by the group's routes, outermost first.
  layers : Array[Layer]
  /// Guards every route in the group must pass.
  guards : Array[&Guard]
}

///|
/// Start a route group under `prefix`.
///
/// `prefix` is joined to each route pattern; `""` means no prefix. An empty
/// route pattern serves the group index: `"/"` at the root, or the prefix
/// itself in a nonempty group. There, `"/"` adds a trailing slash. Group
/// middleware runs inside the app-wide layers and outside the handler, so a
/// request that reaches a route in the group is processed by both. The group
/// copies the supplied layer and guard lists, so callers can reuse those lists
/// without changing earlier groups.
///
/// **Limit:** a request under the prefix that matches *no* route is a 404
/// answered by the app-wide stack, without the group's layers. Per-prefix
/// 404 middleware would need a prefix scan on every resolve; register the
/// behavior globally (or a group fallback route) when the 404 body matters.
pub fn App::group(
  self : App,
  prefix : String,
  layers~ : Array[Layer] = [],
  guards~ : Array[&Guard] = [],
) -> RouteGroup {
  {
    app: self,
    prefix: normalize_group_prefix(prefix),
    layers: layers.copy(),
    guards: guards.copy(),
  }
}

///|
/// Join a group prefix to a route pattern, without doubling or dropping a
/// slash.
fn join_group_path(prefix : String, pattern : String) -> String {
  if pattern.is_empty() {
    return prefix
  }
  if pattern.has_prefix("/") {
    return prefix + pattern
  }
  prefix + "/" + pattern
}

///|
/// Whether a group prefix can be a path: empty, or starting with `/` and free
/// of a query or fragment. Exposed so the rejection is assertable in a test,
/// since the abort the registration path takes cannot be caught in-process.
pub fn is_valid_group_prefix(prefix : String) -> Bool {
  if prefix.length() == 0 {
    return true
  }
  prefix.has_prefix("/") && !prefix.contains("?") && !prefix.contains("#")
}

///|
/// Trim a trailing slash from a prefix so `"/api/"` and `"/api"` group the
/// same way, and reject a prefix that cannot be a path.
///
/// A prefix must start with `/` and must not carry a query or fragment; `api`
/// and `/api?x=1` both used to register without error and then never match any
/// request. The check aborts: a bad prefix is a programming error in the
/// registration, not peer input.
fn normalize_group_prefix(prefix : String) -> String {
  if prefix.length() > 0 {
    if !prefix.has_prefix("/") {
      abort("route group prefix must start with '/': \{prefix}")
    }
    if prefix.contains("?") || prefix.contains("#") {
      abort(
        "route group prefix must not contain a query or fragment: \{prefix}",
      )
    }
  }
  let mut out = prefix
  while out.length() > 1 && out.has_suffix("/") {
    out = out[:out.length() - 1].to_owned()
  }
  if out == "/" {
    ""
  } else {
    out
  }
}

///|
/// Return the full pattern this group would register for a relative route.
/// Use it to validate guards that refer to prefix captures or to name the
/// route after calling done. Does not compile or register the pattern.
pub fn RouteGroup::route_pattern(self : RouteGroup, pattern : String) -> String {
  // A group prefix may be empty, but a registered route path may not.
  // Keep the prefix empty when nesting; materialize "/" only at a route.
  if self.prefix.is_empty() && pattern.is_empty() {
    "/"
  } else {
    join_group_path(self.prefix, pattern)
  }
}

///|
/// Bind an application-wide name to a registered method and group-relative
/// pattern. Returns a new group for further registrations; the same errors as
/// App::name_route apply, using the full joined pattern.
pub fn RouteGroup::name_route(
  self : RouteGroup,
  name : String,
  verb : @http.Method,
  pattern : String,
) -> RouteGroup raise NamedRouteError {
  let app = self.app.name_route(name, verb, self.route_pattern(pattern))
  { ..self, app, }
}

///|
/// Register a route in this group.
pub fn RouteGroup::route(
  self : RouteGroup,
  verb : @http.Method,
  pattern : String,
  handler : Handler,
  guards~ : Array[&Guard] = [],
  streaming~ : Bool = false,
  body_limit? : Int64,
  json_limit? : Int64,
  layers~ : Array[Layer] = [],
) -> RouteGroup raise {
  let full_pattern = self.route_pattern(pattern)
  let compiled = @router.Pattern::compile(full_pattern) catch {
    _ => raise RouteError::BadPattern(pattern=full_pattern)
  }
  check_body_limit(body_limit)
  check_json_limit(json_limit)
  let all_guards : Array[&Guard] = []
  for g in self.guards {
    all_guards.push(g)
  }
  for g in guards {
    all_guards.push(g)
  }
  let all_layers : Array[Layer] = []
  for l in self.layers {
    all_layers.push(l)
  }
  for l in layers {
    all_layers.push(l)
  }
  {
    ..self,
    app: self.app.push_route(
      verb,
      compiled,
      Service::new(pattern, handler, streaming~, body_limit?, json_limit?),
      all_guards,
      all_layers,
    ),
  }
}

///|
/// Register a route in this group without a `catch` at the call site.
pub fn RouteGroup::try_route(
  self : RouteGroup,
  verb : @http.Method,
  pattern : String,
  handler : Handler,
  guards~ : Array[&Guard] = [],
  streaming~ : Bool = false,
  body_limit? : Int64,
  json_limit? : Int64,
  layers~ : Array[Layer] = [],
) -> RouteGroup {
  let full_pattern = self.route_pattern(pattern)
  let compiled : @router.Pattern? = Some(@router.Pattern::compile(full_pattern)) catch {
    _ => None
  }
  check_body_limit(body_limit)
  check_json_limit(json_limit)
  let all_guards : Array[&Guard] = []
  for g in self.guards {
    all_guards.push(g)
  }
  for g in guards {
    all_guards.push(g)
  }
  let all_layers : Array[Layer] = []
  for l in self.layers {
    all_layers.push(l)
  }
  for l in layers {
    all_layers.push(l)
  }
  match compiled {
    Some(ok) =>
      {
        ..self,
        app: self.app.push_route(
          verb,
          ok,
          Service::new(pattern, handler, streaming~, body_limit?, json_limit?),
          all_guards,
          all_layers,
        ),
      }
    None => {
      let invalid = self.app.invalid.copy()
      invalid.push(full_pattern)
      { ..self, app: { ..self.app, invalid, }, }
    }
  }
}

///|
pub fn RouteGroup::get(
  self : RouteGroup,
  pattern : String,
  handler : Handler,
  guards~ : Array[&Guard] = [],
  streaming~ : Bool = false,
  body_limit? : Int64,
  json_limit? : Int64,
  layers~ : Array[Layer] = [],
) -> RouteGroup raise {
  self.route(
    Get,
    pattern,
    handler,
    guards~,
    streaming~,
    body_limit?,
    json_limit?,
    layers~,
  )
}

///|
pub fn RouteGroup::post(
  self : RouteGroup,
  pattern : String,
  handler : Handler,
  guards~ : Array[&Guard] = [],
  streaming~ : Bool = false,
  body_limit? : Int64,
  json_limit? : Int64,
  layers~ : Array[Layer] = [],
) -> RouteGroup raise {
  self.route(
    Post,
    pattern,
    handler,
    guards~,
    streaming~,
    body_limit?,
    json_limit?,
    layers~,
  )
}

///|
pub fn RouteGroup::put(
  self : RouteGroup,
  pattern : String,
  handler : Handler,
  guards~ : Array[&Guard] = [],
  streaming~ : Bool = false,
  body_limit? : Int64,
  json_limit? : Int64,
  layers~ : Array[Layer] = [],
) -> RouteGroup raise {
  self.route(
    Put,
    pattern,
    handler,
    guards~,
    streaming~,
    body_limit?,
    json_limit?,
    layers~,
  )
}

///|
pub fn RouteGroup::delete(
  self : RouteGroup,
  pattern : String,
  handler : Handler,
  guards~ : Array[&Guard] = [],
  streaming~ : Bool = false,
  body_limit? : Int64,
  json_limit? : Int64,
  layers~ : Array[Layer] = [],
) -> RouteGroup raise {
  self.route(
    Delete,
    pattern,
    handler,
    guards~,
    streaming~,
    body_limit?,
    json_limit?,
    layers~,
  )
}

///|
/// Register a GET route in this group without a `catch` at the call site.
pub fn RouteGroup::try_get(
  self : RouteGroup,
  pattern : String,
  handler : Handler,
  guards~ : Array[&Guard] = [],
  streaming~ : Bool = false,
  body_limit? : Int64,
  json_limit? : Int64,
  layers~ : Array[Layer] = [],
) -> RouteGroup {
  self.try_route(
    Get,
    pattern,
    handler,
    guards~,
    streaming~,
    body_limit?,
    json_limit?,
    layers~,
  )
}

///|
/// Register a POST route in this group without a `catch` at the call site.
pub fn RouteGroup::try_post(
  self : RouteGroup,
  pattern : String,
  handler : Handler,
  guards~ : Array[&Guard] = [],
  streaming~ : Bool = false,
  body_limit? : Int64,
  json_limit? : Int64,
  layers~ : Array[Layer] = [],
) -> RouteGroup {
  self.try_route(
    Post,
    pattern,
    handler,
    guards~,
    streaming~,
    body_limit?,
    json_limit?,
    layers~,
  )
}

///|
/// Register a PUT route in this group without a `catch` at the call site.
pub fn RouteGroup::try_put(
  self : RouteGroup,
  pattern : String,
  handler : Handler,
  guards~ : Array[&Guard] = [],
  streaming~ : Bool = false,
  body_limit? : Int64,
  json_limit? : Int64,
  layers~ : Array[Layer] = [],
) -> RouteGroup {
  self.try_route(
    Put,
    pattern,
    handler,
    guards~,
    streaming~,
    body_limit?,
    json_limit?,
    layers~,
  )
}

///|
/// Register a DELETE route in this group without a `catch` at the call site.
pub fn RouteGroup::try_delete(
  self : RouteGroup,
  pattern : String,
  handler : Handler,
  guards~ : Array[&Guard] = [],
  streaming~ : Bool = false,
  body_limit? : Int64,
  json_limit? : Int64,
  layers~ : Array[Layer] = [],
) -> RouteGroup {
  self.try_route(
    Delete,
    pattern,
    handler,
    guards~,
    streaming~,
    body_limit?,
    json_limit?,
    layers~,
  )
}

///|
/// Register a PATCH route in this group without a `catch` at the call site.
pub fn RouteGroup::try_patch(
  self : RouteGroup,
  pattern : String,
  handler : Handler,
  guards~ : Array[&Guard] = [],
  streaming~ : Bool = false,
  body_limit? : Int64,
  json_limit? : Int64,
  layers~ : Array[Layer] = [],
) -> RouteGroup {
  self.try_route(
    Patch,
    pattern,
    handler,
    guards~,
    streaming~,
    body_limit?,
    json_limit?,
    layers~,
  )
}

///|
pub fn RouteGroup::patch(
  self : RouteGroup,
  pattern : String,
  handler : Handler,
  guards~ : Array[&Guard] = [],
  streaming~ : Bool = false,
  body_limit? : Int64,
  json_limit? : Int64,
  layers~ : Array[Layer] = [],
) -> RouteGroup raise {
  self.route(
    Patch,
    pattern,
    handler,
    guards~,
    streaming~,
    body_limit?,
    json_limit?,
    layers~,
  )
}

///|
/// Nest a group under this one: the prefixes join and the layers stack, outer
/// first. An empty or slash-only prefix adds no path segments.
pub fn RouteGroup::group(
  self : RouteGroup,
  prefix : String,
  layers~ : Array[Layer] = [],
  guards~ : Array[&Guard] = [],
) -> RouteGroup {
  let all_layers : Array[Layer] = []
  for l in self.layers {
    all_layers.push(l)
  }
  for l in layers {
    all_layers.push(l)
  }
  let all_guards : Array[&Guard] = []
  for g in self.guards {
    all_guards.push(g)
  }
  for g in guards {
    all_guards.push(g)
  }
  {
    app: self.app,
    prefix: join_group_path(self.prefix, normalize_group_prefix(prefix)),
    layers: all_layers,
    guards: all_guards,
  }
}

///|
/// Finish the group and get the app back.
pub fn RouteGroup::done(self : RouteGroup) -> App {
  self.app
}
