///|
/// A route registration error.
///
/// Registration happens at startup, before any request exists, so a bad
/// pattern is not an HTTP response — reusing `HttpError::Internal` for it meant
/// a startup failure carried a type whose only purpose is to become a 500.
/// CONVENTIONS.md §5 asks for one suberror per boundary; this is that boundary.
#derive(Debug)
pub(all) suberror RouteError {
  /// A pattern that does not compile as a route.
  BadPattern(pattern~ : String)
}

///|
/// A route registration: method + pattern + service.
pub struct Route {
  verb : @http.Method
  pattern : @router.Pattern
  service : Service
  /// Extra predicates that must accept before the route is eligible.
  guards : Array[&Guard]
  /// Whether the handler reads its body incrementally.
  streaming : Bool
  /// Middleware attached by the route group and this route's registration.
  ///
  /// This runs inside the app-wide layers and outside the handler, outermost
  /// first. Group layers precede route layers.
  layers : Array[Layer]
}

///|
/// The guard list is copied at registration. Guard objects themselves stay
/// shared, so their application-owned state is not reset or cloned.
pub fn Route::new(
  verb : @http.Method,
  pattern : @router.Pattern,
  service : Service,
  guards~ : Array[&Guard] = [],
  layers~ : Array[Layer] = [],
) -> Route {
  {
    verb,
    pattern,
    service,
    guards: guards.copy(),
    streaming: service.is_streaming(),
    layers,
  }
}

///|
/// Whether every guard on this route accepts the request.
fn Route::accepts(self : Route, req : Request) -> Bool {
  self.accepts_with(req, [])
}

///|
/// Whether every guard accepts a request that matched this route with `params`.
///
/// The captures are attached before the guards run, so a guard that has to
/// check "only the owner of this resource" can read `req.param("id")`. They
/// used to run during `resolve`, before `with_params`, so the handler saw the
/// captures and the guard did not — a per-resource guard could not be written.
fn Route::accepts_with(
  self : Route,
  req : Request,
  params : Array[(String, String)],
) -> Bool {
  let guarded = if params.is_empty() { req } else { req.with_params(params) }
  for g in self.guards {
    if !g.check(guarded) {
      return false
    }
  }
  true
}

///|
/// A middleware layer: given a request and the next service, produce a response.
pub type Middleware = async (Request, Service) -> Response

///|
/// One wrapped middleware.
pub struct Layer {
  name : String
  func : Middleware
}

///|
pub fn Layer::new(name : String, func : Middleware) -> Layer {
  { name, func, }
}

///|
/// The application: a route table plus middleware layers and shared state.
pub struct App {
  routes : Array[Route]
  layers : Array[Layer]
  fallback : Service?
  /// Patterns registered with `try_route` that failed to compile.
  invalid : Array[String]
  /// Static routes keyed by exact pattern text.
  ///
  /// A static route can only match the one path it spells, so an exact lookup
  /// replaces scanning every static route on every request. The bucket holds
  /// every registration for that spelling across all verbs, in registration
  /// order: resolution filters by verb, and 405 detection needs every verb at
  /// once. One hash of the path serves both; keying by (verb, path) made 405
  /// detection hash the path once per verb.
  static_paths : Map[String, Array[Route]]
  /// Dynamic routes per verb, in registration order.
  ///
  /// Registration only appends; the buckets are ranked on first use
  /// (`ensure_ranked`). Rebuilding and re-sorting every bucket on every
  /// registration made startup quadratic: 550 routes took 105-176 ms, and
  /// 2000 routes were projected at multiple seconds.
  dynamic_index : Map[Int32, Array[Route]]
  /// Whether every `dynamic_index` bucket is ranked.
  mut dynamic_ranked : Bool
  priv named_routes : Map[String, (@http.Method, @router.Pattern)]
  priv trailing_slash_redirect : Bool
  /// Optional application-scoped error formatter. `None` keeps the framework
  /// and process-global fallback behavior.
  priv error_handler : ErrorFormatter?
}

///|
pub fn App::new() -> App {
  {
    routes: [],
    layers: [],
    fallback: None,
    invalid: [],
    static_paths: Map([]),
    dynamic_index: Map([]),
    dynamic_ranked: true,
    named_routes: Map([]),
    trailing_slash_redirect: false,
    error_handler: None,
  }
}

///|
/// A hashable key for a method.
///
/// `Method` is not `Hash` (its `Extension` variant holds arbitrary text), but
/// the nine registered methods get a dense key. Extensions all share one bucket
/// and are separated by the pattern match itself.
fn verb_key(verb : @http.Method) -> Int32 {
  match verb {
    Get => 0
    Head => 1
    Post => 2
    Put => 3
    Delete => 4
    Connect => 5
    Options => 6
    Trace => 7
    Patch => 8
    Extension(_) => 9
  }
}

///|
/// Rank every dynamic bucket once, after registration has finished.
///
/// `App` is immutable from the server's point of view, so this runs on the
/// first lookup and then never again. `check()` calls it too, so a router that
/// is never served still has its final shape.
fn App::ensure_ranked(self : App) -> Unit {
  if self.dynamic_ranked {
    return
  }
  for pair in self.dynamic_index.to_array() {
    let (verb, bucket) = pair
    self.dynamic_index[verb] = rank_routes(bucket)
  }
  self.dynamic_ranked = true
}

///|
/// Order dynamic routes: more leading static segments first, then registration.
///
/// The comparator is `router.rank_by_static_prefix`, the one implementation of
/// the precedence rule; this wrapper only supplies the accessor.
fn rank_routes(routes : Array[Route]) -> Array[Route] {
  @router.rank_by_static_prefix(routes, prefix_of=route => {
    route.pattern.static_prefix_len()
  })
}

///|
/// Append a compiled route, copying the table rather than mutating it.
///
/// The one place a route is pushed: `route` and `try_route` differ only in how
/// a pattern failure is handled, so a new registration option is threaded once.
///
/// Every field the new `App` exposes is rebuilt, not shared. A MoonBit struct
/// assignment copies references, so pushing into a bucket taken out of
/// `self.dynamic_index` would append to the array that a *previous* `App`
/// (or a sibling built from the same base) still holds — two forks of one `App`
/// would then route each other's paths. Rebuilding the index maps makes the
/// value genuinely immutable: a fork sees only what it registered.
fn App::push_route(
  self : App,
  verb : @http.Method,
  compiled : @router.Pattern,
  service : Service,
  guards : Array[&Guard],
  layers : Array[Layer],
) -> App {
  let route = Route::new(
    verb,
    compiled,
    { ..service, matched_route_pattern: Some(compiled.source()), },
    guards~,
    layers~,
  )
  let routes = self.routes.copy()
  routes.push(route)
  // Incremental index update: O(buckets) per registration, no rebuild of the
  // per-bucket arrays, which are copied only when a route lands in one.
  let static_paths = self.static_paths.copy()
  let dynamic_index = self.dynamic_index.copy()
  let mut dynamic_ranked = self.dynamic_ranked
  if route.pattern.is_dynamic() {
    let key = verb_key(verb)
    let bucket = match dynamic_index.get(key) {
      Some(b) => b.copy()
      None => []
    }
    bucket.push(route)
    dynamic_index[key] = bucket
    // A new dynamic route may outrank an existing one, so every dynamic
    // bucket is now unranked until the next resolve/check re-sorts it.
    dynamic_ranked = false
  } else {
    let path = route.pattern.canonical_source()
    let bucket = match static_paths.get(path) {
      Some(b) => b.copy()
      None => []
    }
    bucket.push(route)
    static_paths[path] = bucket
  }
  {
    routes,
    layers: self.layers,
    fallback: self.fallback,
    invalid: self.invalid,
    static_paths,
    dynamic_index,
    dynamic_ranked,
    named_routes: self.named_routes,
    trailing_slash_redirect: self.trailing_slash_redirect,
    error_handler: self.error_handler,
  }
}

///|
/// Register a route with an explicit verb and pattern.
pub fn App::route(
  self : App,
  verb : @http.Method,
  pattern : String,
  handler : Handler,
  guards~ : Array[&Guard] = [],
  streaming~ : Bool = false,
  body_limit? : Int64,
  json_limit? : Int64,
  layers~ : Array[Layer] = [],
) -> App raise {
  let compiled = @router.Pattern::compile(pattern) catch {
    _ => raise RouteError::BadPattern(pattern~)
  }
  check_body_limit(body_limit)
  check_json_limit(json_limit)
  self.push_route(
    verb,
    compiled,
    Service::new(pattern, handler, streaming~, body_limit?, json_limit?),
    guards,
    layers,
  )
}

///|
/// Register a route without a `catch` at the call site.
///
/// A pattern is a compile-time mistake when it is a literal, but the language
/// has no macro to check it, so the failure is deferred: an invalid pattern is
/// recorded and reported by `check()` (or by the server, which calls it before
/// accepting connections). This keeps a 20-route app readable.
pub fn App::try_route(
  self : App,
  verb : @http.Method,
  pattern : String,
  handler : Handler,
  guards~ : Array[&Guard] = [],
  streaming~ : Bool = false,
  body_limit? : Int64,
  json_limit? : Int64,
  layers~ : Array[Layer] = [],
) -> App {
  let compiled : @router.Pattern? = Some(@router.Pattern::compile(pattern)) catch {
    _ => None
  }
  check_body_limit(body_limit)
  check_json_limit(json_limit)
  match compiled {
    Some(pattern_ok) =>
      self.push_route(
        verb,
        pattern_ok,
        Service::new(pattern, handler, streaming~, body_limit?, json_limit?),
        guards,
        layers,
      )
    None => {
      let invalid = self.invalid.copy()
      invalid.push(pattern)
      {
        routes: self.routes,
        layers: self.layers,
        fallback: self.fallback,
        invalid,
        static_paths: self.static_paths,
        dynamic_index: self.dynamic_index,
        dynamic_ranked: self.dynamic_ranked,
        named_routes: self.named_routes,
        trailing_slash_redirect: self.trailing_slash_redirect,
        error_handler: self.error_handler,
      }
    }
  }
}

///|
/// Patterns that failed to compile, reported by `check()`.
///
/// Empty for an app built only with `route` (which raises at registration).
/// Returns a copy: an `Array` is mutable and shared by reference, so handing
/// out the internal one would let a caller erase a registration error before
/// the server's startup check sees it.
pub fn App::invalid_patterns(self : App) -> Array[String] {
  self.invalid.copy()
}

///|
/// Fail if any route registration is invalid or provably unreachable. The
/// server calls this before it starts accepting, so a routing mistake is a
/// startup error rather than a silent 404.
pub fn App::check(self : App) -> Unit raise {
  // Registration ends here for a server; rank once so the first request does
  // not pay for it and a check-only caller sees the final shape.
  self.ensure_ranked()
  if !self.invalid.is_empty() {
    // Report the first bad pattern; the full list is in invalid_patterns().
    raise RouteError::BadPattern(pattern=self.invalid[0])
  }
  match self.shadowed_message() {
    Some(message) => raise HttpError::Internal(message)
    None => ()
  }
}

///|
/// Convenience registrations.
pub fn App::get(
  self : App,
  pattern : String,
  handler : Handler,
  guards~ : Array[&Guard] = [],
  streaming~ : Bool = false,
  body_limit? : Int64,
  json_limit? : Int64,
  layers~ : Array[Layer] = [],
) -> App raise {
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
pub fn App::post(
  self : App,
  pattern : String,
  handler : Handler,
  guards~ : Array[&Guard] = [],
  streaming~ : Bool = false,
  body_limit? : Int64,
  json_limit? : Int64,
  layers~ : Array[Layer] = [],
) -> App raise {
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
pub fn App::put(
  self : App,
  pattern : String,
  handler : Handler,
  guards~ : Array[&Guard] = [],
  streaming~ : Bool = false,
  body_limit? : Int64,
  json_limit? : Int64,
  layers~ : Array[Layer] = [],
) -> App raise {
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
pub fn App::delete(
  self : App,
  pattern : String,
  handler : Handler,
  guards~ : Array[&Guard] = [],
  streaming~ : Bool = false,
  body_limit? : Int64,
  json_limit? : Int64,
  layers~ : Array[Layer] = [],
) -> App raise {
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
pub fn App::patch(
  self : App,
  pattern : String,
  handler : Handler,
  guards~ : Array[&Guard] = [],
  streaming~ : Bool = false,
  body_limit? : Int64,
  json_limit? : Int64,
  layers~ : Array[Layer] = [],
) -> App raise {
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
/// Register a GET route without a `catch` at the call site.
pub fn App::try_get(
  self : App,
  pattern : String,
  handler : Handler,
  guards~ : Array[&Guard] = [],
  streaming~ : Bool = false,
  body_limit? : Int64,
  json_limit? : Int64,
  layers~ : Array[Layer] = [],
) -> App {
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
/// Register a POST route without a `catch` at the call site.
pub fn App::try_post(
  self : App,
  pattern : String,
  handler : Handler,
  guards~ : Array[&Guard] = [],
  streaming~ : Bool = false,
  body_limit? : Int64,
  json_limit? : Int64,
  layers~ : Array[Layer] = [],
) -> App {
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
/// Register a PUT route without a `catch` at the call site.
pub fn App::try_put(
  self : App,
  pattern : String,
  handler : Handler,
  guards~ : Array[&Guard] = [],
  streaming~ : Bool = false,
  body_limit? : Int64,
  json_limit? : Int64,
  layers~ : Array[Layer] = [],
) -> App {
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
/// Register a DELETE route without a `catch` at the call site.
pub fn App::try_delete(
  self : App,
  pattern : String,
  handler : Handler,
  guards~ : Array[&Guard] = [],
  streaming~ : Bool = false,
  body_limit? : Int64,
  json_limit? : Int64,
  layers~ : Array[Layer] = [],
) -> App {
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
/// Register a PATCH route without a `catch` at the call site.
pub fn App::try_patch(
  self : App,
  pattern : String,
  handler : Handler,
  guards~ : Array[&Guard] = [],
  streaming~ : Bool = false,
  body_limit? : Int64,
  json_limit? : Int64,
  layers~ : Array[Layer] = [],
) -> App {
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
/// Install an application-scoped error formatter.
///
/// The formatter receives the request and the raised error. Returning
/// `Some(response)` turns that error into the given response (any status,
/// JSON envelope, headers); returning `None` falls through to the built-in
/// mapping and then the process-global `register_error_mapper` fallback.
///
/// The formatter covers errors raised by handlers, middleware and route
/// layers of this app. Framework-generated 404/405/OPTIONS responses are
/// ordinary responses, not errors, and do not pass through it.
///
/// If the formatter itself raises, the client gets a safe 500 and the request
/// extension `ERROR_DETAIL_KEY` keeps a log-only detail containing both the
/// original failure and the formatter failure. `HttpError::Internal` detail is
/// never written to the response.
pub fn App::on_error(self : App, handler : ErrorFormatter) -> App {
  { ..self, error_handler: Some(handler), }
}

///|
/// Wrap the app in a middleware layer.
///
/// The **first** `wrap` is the outermost layer: registration order is
/// execution order. The ordering is pinned by `web/coverage2_test.mbt`
/// (`a-in, b-in, handler, b-out, a-out`).
pub fn App::wrap(self : App, layer : Layer) -> App {
  let layers = self.layers.copy()
  layers.push(layer)
  {
    routes: self.routes,
    layers,
    fallback: self.fallback,
    invalid: self.invalid,
    static_paths: self.static_paths,
    dynamic_index: self.dynamic_index,
    dynamic_ranked: self.dynamic_ranked,
    named_routes: self.named_routes,
    trailing_slash_redirect: self.trailing_slash_redirect,
    error_handler: self.error_handler,
  }
}

///|
/// Set the service used when no route matches.
pub fn App::fallback(self : App, service : Service) -> App {
  {
    routes: self.routes,
    layers: self.layers,
    fallback: Some(service),
    invalid: self.invalid,
    static_paths: self.static_paths,
    dynamic_index: self.dynamic_index,
    dynamic_ranked: self.dynamic_ranked,
    named_routes: self.named_routes,
    trailing_slash_redirect: self.trailing_slash_redirect,
    error_handler: self.error_handler,
  }
}

///|
/// Resolve a request against the routes for one method.
pub fn App::resolve(self : App, req : Request, verb : @http.Method) -> Resolved {
  self.resolve_verbs(req, [verb])
}

///|
/// Resolve a request against several acceptable methods, in preference order.
/// Repeated methods are considered only at their first occurrence.
///
/// This is one pass over the indexes for the whole list. HEAD uses it to search
/// its own routes and the GET fallback (RFC 9110 §9.3.2) without a second
/// canonicalization, a second scan of every dynamic bucket, or a second run of
/// a route's guards — the old `resolve(Head)` then `resolve(Get)` did all three
/// on a miss.
///
/// Try static routes before dynamic routes, using `verbs` order within
/// each phase. Within a method's dynamic routes, the longest leading static
/// prefix wins, with registration order breaking ties.
///
/// A matching static GET route can therefore answer HEAD ahead of a dynamic
/// HEAD route. If only dynamic routes match, an explicit HEAD route comes
/// first even when a GET route has a longer static prefix.
///
/// A path that matches one or more routes but none for an acceptable method
/// yields 405 with an `Allow` header.
pub fn App::resolve_verbs(
  self : App,
  req : Request,
  verbs : Array[@http.Method],
) -> Resolved {
  // RFC 9110 §9.3.7: OPTIONS * probes the server, not the "/" resource.
  // Check the original target before path lookup. The synthetic service
  // keeps app middleware, without running root guards or inventing a
  // resource-specific Allow list.
  if req.verb() is @http.Method::Options &&
    req.inner().target() == "*" &&
    is_acceptable(verbs, @http.Method::Options) {
    return Resolved::Found(
      Service::new("server-options", _ => Response::no_content()),
      [],
      [],
    )
  }
  // Registration appends to the dynamic buckets; rank them once, on first use.
  self.ensure_ranked()
  let path = match req.canonical_path_result() {
    Canonical(path) => path
    Malformed => return Resolved::BadRequest
  }
  // Count the path's segments once. A pattern without a catch-all can only
  // match one shape, so every candidate with a different count is rejected in
  // O(1) instead of walking the path itself.
  let segment_count = @router.count_segments(path)
  // A static route matches exactly one path, so an exact lookup is enough and
  // costs one hash probe instead of a scan. The bucket holds every
  // registration for that spelling, across verbs; the verb filter below is
  // what decides.
  let static_bucket : Array[Route] = match self.static_paths.get(path) {
    Some(bucket) => bucket
    None => []
  }
  for i, verb in verbs {
    if verbs[:i].contains(verb) {
      continue
    }
    for route in static_bucket {
      if route.verb != verb {
        // Every `Extension` method shares one `verb_key`, so the bucket can
        // hold another custom method's route. The key is only a bucket; the
        // verb equality is what decides.
        continue
      }
      // The bucket is keyed by the canonical spelling, so the pattern
      // necessarily matches; only captures (none, for a static route) and
      // guards remain.
      if route.accepts(req) {
        return Resolved::Found(route.service, [], route.layers)
      }
    }
  }
  // Dynamic routes, pre-ranked by longest static prefix.
  for i, verb in verbs {
    if verbs[:i].contains(verb) {
      continue
    }
    match self.dynamic_index.get(verb_key(verb)) {
      Some(bucket) =>
        for route in bucket {
          if route.verb != verb {
            continue
          }
          if !route.pattern.has_catch_all() &&
            route.pattern.segment_count() != segment_count {
            continue
          }
          match route.pattern.match_path(path, decode=decode_param) {
            Some(params) if route.accepts_with(req, params) =>
              if captures_are_valid(route, params) {
                return Resolved::Found(route.service, params, route.layers)
              } else {
                // A capture that decodes to a separator or control character
                // is not a route miss: the target named no single segment.
                // Answering 404 would silently hide a malformed (or hostile)
                // target.
                return Resolved::BadRequest
              }
            _ => ()
          }
        }
      None => ()
    }
  }
  // A path that matches some pattern is 405 only for routes whose guards
  // accept; a route the caller is not authorized for must not leak its
  // existence through `Allow` or through a different status.
  //
  // Everything for the acceptable methods was already candidate-tested above:
  // static routes by `accepts`, dynamic routes by `match_path` plus
  // `accepts_with`. Reaching this point means all of them were rejected, so
  // they can contribute neither an `Allow` entry nor a second guard call —
  // re-running them was what doubled a rate-limit guard's accounting on every
  // 404/405. Only the other verbs' buckets still need a match and one guard
  // check each.
  let allowed = []
  let mut any_pattern = false
  // Reuse the bucket the lookup already fetched: hashing the path again would
  // cost a second full scan of a long target on every 404/405.
  for route in static_bucket {
    if is_acceptable(verbs, route.verb) {
      continue
    }
    if route.accepts(req) {
      any_pattern = true
      add_allow(allowed, route.verb.text())
    }
  }
  for key_index in 0..<=9 {
    match self.dynamic_index.get(key_index) {
      Some(bucket) =>
        for route in bucket {
          if is_acceptable(verbs, route.verb) {
            // Evaluated in the resolve pass; a rejection there is final.
            continue
          }
          if !route.pattern.has_catch_all() &&
            route.pattern.segment_count() != segment_count {
            continue
          }
          match route.pattern.match_path(path, decode=decode_param) {
            Some(params) if route.accepts_with(req, params) => {
              any_pattern = true
              add_allow(allowed, route.verb.text())
            }
            _ => ()
          }
        }
      None => ()
    }
  }
  if any_pattern {
    Resolved::MethodNotAllowed(complete_allow(allowed))
  } else {
    Resolved::NotFound
  }
}

///|
/// Whether `verb` is one of the methods this resolve pass may answer.
fn is_acceptable(verbs : Array[@http.Method], verb : @http.Method) -> Bool {
  for v in verbs {
    if v == verb {
      return true
    }
  }
  false
}

///|
/// Append a verb to an `Allow` list unless it is already listed.
fn add_allow(allowed : Array[String], verb : String) -> Unit {
  for existing in allowed {
    if existing == verb {
      return
    }
  }
  allowed.push(verb)
}

///|
/// Complete the `Allow` list with the methods the server implicitly supports.
///
/// A GET route also answers HEAD (RFC 9110 §9.3.2) and every path that has a
/// route answers OPTIONS automatically, so listing only the registered verbs
/// under-reports the resource's capabilities (RFC 9110 §10.2.1).
fn complete_allow(allowed : Array[String]) -> Array[String] {
  let out = allowed.copy()
  let mut has_get = false
  let mut has_head = false
  let mut has_options = false
  for verb in out {
    if verb == "GET" {
      has_get = true
    } else if verb == "HEAD" {
      has_head = true
    } else if verb == "OPTIONS" {
      has_options = true
    }
  }
  if has_get && !has_head {
    out.push("HEAD")
  }
  if !has_options {
    out.push("OPTIONS")
  }
  out
}

///|
fn decode_param(s : String) -> String? {
  let decoded = @percent.decode(s) catch { _ => return None }
  Some(decoded)
}

///|
/// Validate captures against what a single segment may name.
///
/// A `Dynamic` capture is one segment, so its decoded value must not contain a
/// path separator or a NUL/control character: a handler that trusts it (to
/// build a filesystem path, a log line, or a header) would otherwise receive a
/// value the router can never have matched literally. A `CatchAll` is allowed
/// separators by definition; controls are still rejected.
///
/// Walks the segments and the captures side by side instead of materializing
/// the capturing segments: this runs on every dynamic match.
fn captures_are_valid(route : Route, params : Array[(String, String)]) -> Bool {
  let segments = route.pattern.segments()
  let mut captured = 0
  for segment in segments {
    let allows_separator = match segment {
      @router.Segment::Static(_) => continue
      @router.Segment::CatchAll(_) => true
      @router.Segment::Dynamic(_) => false
      @router.Segment::Constrained(_, _) => false
    }
    if captured >= params.length() {
      return false
    }
    let (_, value) = params[captured]
    captured = captured + 1
    for byte in @utf8.encode(value) {
      if byte < 0x20 || byte == 0x7F {
        return false
      }
      if !allows_separator && (byte == b'/' || byte == b'\\') {
        return false
      }
    }
  }
  captured == params.length()
}

///|
/// The outcome of route resolution.
pub(all) enum Resolved {
  /// The matched service, its path captures, and the group and route layers that wrap it.
  Found(Service, Array[(String, String)], Array[Layer])
  MethodNotAllowed(Array[String])
  NotFound
  /// The request target could not be canonicalized (malformed escape, invalid
  /// UTF-8, dot segment, or control character). A client error, not a miss.
  BadRequest
}

///|
/// Whether the service a lookup found reads its body incrementally.
pub fn Resolved::is_streaming(self : Resolved) -> Bool {
  match self {
    Found(service, _, _) => service.is_streaming()
    _ => false
  }
}

///|
/// The body cap the matched service declares, if any.
pub fn Resolved::body_limit(self : Resolved) -> Int64? {
  match self {
    Found(service, _, _) => service.body_limit()
    _ => None
  }
}

///|
/// The JSON cap the matched service declares, if any.
pub fn Resolved::json_limit(self : Resolved) -> Int64? {
  match self {
    Found(service, _, _) => service.json_limit()
    _ => None
  }
}

///|
/// The registered route pattern for a matched service, if any. Used by
/// request-outcome observers; 404/405/OPTIONS and parse failures have none.
pub fn Resolved::route_pattern(self : Resolved) -> String? {
  match self {
    Found(service, _, _) => service.matched_route_pattern
    _ => None
  }
}

///|
/// The effective JSON decoding cap: the route's declared `json_limit` (or the
/// 2 MiB default), bounded by the route's buffered body cap when declared.
fn effective_json_limit(service : Service) -> Int64 {
  let json = match service.json_limit() {
    Some(n) => n
    None => default_json_limit
  }
  match service.body_limit() {
    Some(body) => if body < json { body } else { json }
    None => json
  }
}

///|
/// Dispatch one request through the middleware stack and route table.
///
/// The layer chain is built from the inside out so the first `wrap` call is the
/// outermost.
pub async fn App::handle(self : App, req : Request) -> Response {
  self.handle_resolved(req, self.lookup(req))
}

///|
/// Dispatch a request whose route was already resolved.
///
/// The server resolves before reading the body (to learn the cap and whether the
/// handler streams), then used to resolve again inside `handle`. That ran every
/// guard twice per request: a guard that does rate-limit accounting or I/O
/// fired two times, and the work was pure duplication. Routing a pre-resolved
/// decision through here keeps guards single-shot.
pub async fn App::handle_resolved(
  self : App,
  req : Request,
  resolved : Resolved,
) -> Response {
  let verb = req.verb()
  let matched_route_pattern = match resolved {
    Resolved::Found(service, _, _) => service.matched_route_pattern
    _ => None
  }
  let req = { ..req, matched_route_pattern, }
  match resolved {
    Resolved::Found(service, params, route_layers) => {
      let service = self.attach_error_handler(service)
      // Attach the captures to *this* request rather than building a new one:
      // a fresh `Request::new` would drop the streamed payload the server
      // supplied and the extensions middleware already populated.
      let req = req
        .with_json_limit(effective_json_limit(service))
        .with_params(params)
      // Group and route middleware run inside the app-wide layers and outside
      // the handler, in that order. Wrapping the service (rather than
      // concatenating the arrays) keeps the app layers unaware of the route,
      // and a route with no group or route layers keeps the exact old path:
      // `run_layer(layers, 0, service, req)`.
      let terminal = if route_layers.is_empty() {
        service
      } else {
        {
          ..service,
          handler: async fn(r) { run_layer(route_layers, 0, service, r) },
        }
      }
      run_layer(self.layers, 0, terminal, req)
    }
    Resolved::MethodNotAllowed(allowed) => {
      // The automatic answers still go through the middleware stack: CORS
      // preflight needs its headers on the 204, and a logger should see the
      // request.
      let response = if verb is @http.Method::Options {
        let allow = allowed.join(", ")
        Response::new(204).header("Allow", allow)
      } else {
        let allow = allowed.join(", ")
        Response::text("method not allowed").status(405).header("Allow", allow)
      }
      let synthetic = self.attach_error_handler(
        Service::new("auto", _ => response),
      )
      run_layer(self.layers, 0, synthetic, req)
    }
    Resolved::NotFound => {
      // The not-found answer still goes through the middleware stack: a logger
      // must see the request, CORS headers belong on it, and a metrics counter
      // must tally 404s. A configured fallback is the terminal service; without
      // one, a synthetic 404 service plays that role.
      let terminal = match self.fallback {
        Some(fallback) => fallback
        None =>
          match self.trailing_slash_location(req) {
            Some(location) =>
              Service::new("trailing-slash-redirect", _ => {
                Response::new(308).header("Location", location)
              })
            None =>
              Service::new("not-found", _ => {
                Response::text("not found").status(404)
              })
          }
      }
      let terminal = self.attach_error_handler(terminal)
      run_layer(self.layers, 0, terminal, req)
    }
    Resolved::BadRequest => {
      // Same reasoning as 404: a malformed target is a real request the
      // middleware stack should see, and the answer is a plain 400 rather than
      // a body that repeats the bad input back.
      let terminal = self.attach_error_handler(
        Service::new("bad-request", _ => {
          Response::text("bad request").status(400)
        }),
      )
      run_layer(self.layers, 0, terminal, req)
    }
  }
}

///|
/// Attach this app's error formatter to a terminal service so every inner and
/// outer layer boundary uses the same application-scoped precedence.
fn App::attach_error_handler(self : App, service : Service) -> Service {
  { ..service, error_handler: self.error_handler, }
}

///|
/// Resolve a request to the route that should answer it.
///
/// Separate from `handle` because the driver needs the decision *before* it
/// reads the body: a route that streams its input must not be handed a buffered
/// body first. HEAD searches its own routes and the GET fallback in one pass
/// (RFC 9110 §9.3.2); a malformed target is malformed for every method, so it
/// is returned rather than retried.
pub fn App::lookup(self : App, req : Request) -> Resolved {
  match req.verb() {
    @http.Method::Head =>
      self.resolve_verbs(req, [@http.Method::Head, @http.Method::Get])
    v => self.resolve(req, v)
  }
}

///|
/// Run the middleware stack from the outside in.
///
/// Recursion (rather than a chain of captured mutable closures) keeps the
/// ordering obvious: layer `i` receives a `Service` whose handler recurses to
/// `i + 1`. A mutable `current` captured by closures would make each layer call
/// the final chain — itself — and recurse forever.
async fn run_layer(
  layers : Array[Layer],
  index : Int32,
  terminal : Service,
  req : Request,
) -> Response {
  if index >= layers.length() {
    return terminal.call_or_error(req)
  }
  let layer = layers[index]
  let next_service = {
    ..terminal,
    name: next_name(layer),
    handler: async fn(next_req) {
      run_layer(layers, index + 1, terminal, next_req)
    },
  }
  let wrapped = {
    ..Service::new(layer.name, async fn(r) { (layer.func)(r, next_service) }),
    error_handler: terminal.error_handler,
  }
  wrapped.call_or_error(req)
}

///|
fn next_name(layer : Layer) -> String {
  "next(" + layer.name + ")"
}

///|
/// One registered route, as reported by `App::routes`.
#derive(Eq, Debug)
pub(all) struct RouteInfo {
  verb : String
  pattern : String
  /// Names of the guards attached, for diagnostics.
  guard_count : Int32
}

///|
/// Reject a route body cap that cannot be buffered.
///
/// A buffered body is one `FixedArray[Byte]` sized by `Int32`, so a cap past
/// `Int32::max` can never be honored: `read_body` would truncate the declared
/// length and read the wrong number of bytes. Failing at registration keeps it
/// a startup mistake rather than a mysterious short read.
fn check_body_limit(body_limit : Int64?) -> Unit {
  match body_limit {
    Some(n) =>
      if n > 2147483647L {
        abort(
          "route body_limit \{n.to_string()} exceeds the largest bufferable body (2147483647)",
        )
      }
    None => ()
  }
}

///|
/// Whether a route's explicit JSON decoding limit is valid.
///
/// A JSON body can be at most one bufferable body (`Int32::max`), and a
/// non-positive cap would reject every non-empty JSON payload.
pub fn is_valid_json_limit(limit : Int64) -> Bool {
  limit > 0L && limit <= 2147483647L
}

///|
/// Reject an invalid route JSON decoding limit at registration.
fn check_json_limit(json_limit : Int64?) -> Unit {
  match json_limit {
    Some(n) =>
      if !is_valid_json_limit(n) {
        abort(
          "route json_limit \{n.to_string()} must be between 1 and 2147483647",
        )
      }
    None => ()
  }
}

///|
/// Every registered route, in registration order.
///
/// This is what a startup log, an API-schema generator, or a `shanhai routes`
/// command needs; it deliberately reports only what registration knows (method,
/// pattern, guard count) and does not claim to describe handler behavior.
pub fn App::routes(self : App) -> Array[RouteInfo] {
  self.routes.map(route => route.info())
}

///|
fn Route::info(self : Route) -> RouteInfo {
  {
    verb: self.verb.text(),
    pattern: self.pattern.source(),
    guard_count: self.guards.length(),
  }
}

///|
/// A registration and its declared request-body options.
#derive(Eq, Debug)
pub(all) struct RouteDetails {
  route : RouteInfo
  streaming : Bool
  /// Explicit byte limit, or `None` to use the server default.
  body_limit : Int64?
  /// Explicit JSON decoding limit, or `None` for the 2 MiB default.
  json_limit : Int64?
}

///|
/// Route details in registration order, without resolving a request or running
/// guards. Use `routes()` if only the basic route information is needed.
pub fn App::route_details(self : App) -> Array[RouteDetails] {
  self.routes.map(route => {
    route: route.info(),
    streaming: route.service.is_streaming(),
    body_limit: route.service.body_limit(),
    json_limit: route.service.json_limit(),
  })
}

///|
/// The number of registered routes.
pub fn App::route_count(self : App) -> Int32 {
  self.routes.length()
}

///|
test "routes reports registrations in order" {
  let app = App::new()
  let app = app.get("/a", _ => Response::text("a")) catch { _ => fail("a") }
  let app = app.post("/b/{id}", _ => Response::text("b")) catch {
    _ => fail("b")
  }
  let info = app.routes()
  assert_eq(info.length(), 2)
  assert_eq(info[0].verb, "GET")
  assert_eq(info[0].pattern, "/a")
  assert_eq(info[1].verb, "POST")
  assert_eq(info[1].pattern, "/b/{id}")
  assert_eq(app.route_count(), 2)
}
