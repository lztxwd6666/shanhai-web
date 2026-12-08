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
  /// Middleware attached by the route group this route was registered in.
  ///
  /// These run inside the app-wide layers and outside the handler, outermost
  /// first. Empty for a route registered directly on the app.
  layers : Array[Layer]
}

///|
pub fn Route::new(
  verb : @http.Method,
  pattern : @router.Pattern,
  service : Service,
  guards~ : Array[&Guard] = [],
  layers~ : Array[Layer] = [],
) -> Route {
  { verb, pattern, service, guards, streaming: service.is_streaming(), layers, }
}

///|
/// Whether every guard on this route accepts the request.
fn Route::accepts(self : Route, req : Request) -> Bool {
  for g in self.guards {
    if !g.check(req) {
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
fn rank_routes(routes : Array[Route]) -> Array[Route] {
  let items = routes.copy()
  let n = items.length()
  let mut i = 1
  while i < n {
    let cur = items[i]
    let mut j = i
    while j > 0 {
      let prev = items[j - 1]
      let a = prev.pattern.static_prefix_len()
      let b = cur.pattern.static_prefix_len()
      // `prev` always precedes `cur` in registration order on this pass, so
      // `a >= b` breaks on equal prefixes and keeps the sort stable. Breaking
      // only on `a > b` reversed tied routes, which let a later public route
      // shadow an earlier guarded one of the same shape and skip its guard.
      if a >= b {
        break
      }
      items[j] = prev
      j = j - 1
    }
    items[j] = cur
    i = i + 1
  }
  items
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
  let route = Route::new(verb, compiled, service, guards~, layers~)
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
) -> App raise {
  let compiled = @router.Pattern::compile(pattern) catch {
    _ => raise HttpError::Internal("invalid route pattern: \{pattern}")
  }
  self.push_route(
    verb,
    compiled,
    Service::new(pattern, handler, streaming~, body_limit?),
    guards,
    [],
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
) -> App {
  let compiled : @router.Pattern? = Some(@router.Pattern::compile(pattern)) catch {
    _ => None
  }
  match compiled {
    Some(pattern_ok) =>
      self.push_route(
        verb,
        pattern_ok,
        Service::new(pattern, handler, streaming~, body_limit?),
        guards,
        [],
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
/// Fail if any route pattern was invalid. The server calls this before it
/// starts accepting, so a typo is a startup error rather than a silent 404.
pub fn App::check(self : App) -> Unit raise {
  // Registration ends here for a server; rank once so the first request does
  // not pay for it and a check-only caller sees the final shape.
  self.ensure_ranked()
  if !self.invalid.is_empty() {
    raise HttpError::Internal(
      "invalid route patterns: " + self.invalid.join(", "),
    )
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
) -> App raise {
  self.route(Get, pattern, handler, guards~, streaming~, body_limit?)
}

///|
pub fn App::post(
  self : App,
  pattern : String,
  handler : Handler,
  guards~ : Array[&Guard] = [],
  streaming~ : Bool = false,
  body_limit? : Int64,
) -> App raise {
  self.route(Post, pattern, handler, guards~, streaming~, body_limit?)
}

///|
pub fn App::put(
  self : App,
  pattern : String,
  handler : Handler,
  guards~ : Array[&Guard] = [],
  streaming~ : Bool = false,
  body_limit? : Int64,
) -> App raise {
  self.route(Put, pattern, handler, guards~, streaming~, body_limit?)
}

///|
pub fn App::delete(
  self : App,
  pattern : String,
  handler : Handler,
  guards~ : Array[&Guard] = [],
  streaming~ : Bool = false,
  body_limit? : Int64,
) -> App raise {
  self.route(Delete, pattern, handler, guards~, streaming~, body_limit?)
}

///|
pub fn App::patch(
  self : App,
  pattern : String,
  handler : Handler,
  guards~ : Array[&Guard] = [],
  streaming~ : Bool = false,
  body_limit? : Int64,
) -> App raise {
  self.route(Patch, pattern, handler, guards~, streaming~, body_limit?)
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
) -> App {
  self.try_route(Get, pattern, handler, guards~, streaming~, body_limit?)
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
) -> App {
  self.try_route(Post, pattern, handler, guards~, streaming~, body_limit?)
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
) -> App {
  self.try_route(Put, pattern, handler, guards~, streaming~, body_limit?)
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
) -> App {
  self.try_route(Delete, pattern, handler, guards~, streaming~, body_limit?)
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
) -> App {
  self.try_route(Patch, pattern, handler, guards~, streaming~, body_limit?)
}

///|
/// Wrap the app in a middleware layer. Layers are applied outermost-first.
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
  }
}

///|
/// Resolve a request against the routes.
///
/// Precedence follows actix-web: static-only patterns match first (in
/// registration order), then dynamic patterns ranked by longest static prefix
/// and then registration order. A route whose guards reject falls through to the
/// next candidate, so a `/users/me` static route is never shadowed by an earlier
/// `/users/{id}`. A path that matches one or more routes but none for the
/// request's method yields 405 with an `Allow` header.
pub fn App::resolve(self : App, req : Request, verb : @http.Method) -> Resolved {
  // Registration appends to the dynamic buckets; rank them once, on first use.
  self.ensure_ranked()
  let path = match req.canonical_path_result() {
    Canonical(path) => path
    Malformed => return Resolved::BadRequest
  }
  let key = verb_key(verb)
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
  for route in static_bucket {
    if route.verb != verb {
      // Every `Extension` method shares one `verb_key`, so the bucket can hold
      // another custom method's route. The key is only a bucket; the verb
      // equality is what decides.
      continue
    }
    // The bucket is keyed by the canonical spelling, so the pattern necessarily
    // matches; only captures (none, for a static route) and guards remain.
    if route.accepts(req) {
      return Resolved::Found(route.service, [], route.layers)
    }
  }
  // Dynamic routes for this verb, pre-ranked by longest static prefix.
  match self.dynamic_index.get(key) {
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
          Some(params) if route.accepts(req) =>
            if captures_are_valid(route, params) {
              return Resolved::Found(route.service, params, route.layers)
            } else {
              // A capture that decodes to a separator or control character is
              // not a route miss: the target named no single segment. Answering
              // 404 would silently hide a malformed (or hostile) target.
              return Resolved::BadRequest
            }
          _ => ()
        }
      }
    None => ()
  }
  // A path that matches some pattern is 405 only for routes whose guards
  // accept; a route the caller is not authorized for must not leak its
  // existence through `Allow` or through a different status.
  //
  // Use the indexes instead of scanning every route: the static bucket for
  // this exact path already holds the only static routes that can match, and a
  // dynamic candidate is filtered by the shape count before it is tried.
  let allowed = []
  let mut any_pattern = false
  // Reuse the bucket the lookup already fetched: hashing the path again would
  // cost a second full scan of a long target on every 404/405.
  for route in static_bucket {
    if route.accepts(req) {
      any_pattern = true
      add_allow(allowed, route.verb.text())
    }
  }
  for key_index in 0..<=9 {
    match self.dynamic_index.get(key_index) {
      Some(bucket) =>
        for route in bucket {
          if !route.pattern.has_catch_all() &&
            route.pattern.segment_count() != segment_count {
            continue
          }
          match route.pattern.match_path(path, decode=decode_param) {
            Some(_) if route.accepts(req) => {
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
  /// The matched service, its path captures, and the group layers that wrap it.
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
/// Dispatch one request through the middleware stack and route table.
///
/// The layer chain is built from the inside out so the first `wrap` call is the
/// outermost, matching actix-web's `App::wrap` semantics.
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
  match resolved {
    Resolved::Found(service, params, group_layers) => {
      // Attach the captures to *this* request rather than building a new one:
      // a fresh `Request::new` would drop the streamed payload the server
      // supplied and the extensions middleware already populated.
      let req = req.with_params(params)
      // A group's middleware runs inside the app-wide layers and outside the
      // handler. Wrapping the service (rather than concatenating the two layer
      // arrays) keeps the app layers unaware of the group, and a route with no
      // group keeps the exact old path: `run_layer(layers, 0, service, req)`.
      let terminal = if group_layers.is_empty() {
        service
      } else {
        Service::new(service.name, async fn(r) {
          run_layer(group_layers, 0, service, r)
        })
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
      let synthetic = Service::new("auto", _ => response)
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
          Service::new("not-found", _ => Response::text("not found").status(404))
      }
      run_layer(self.layers, 0, terminal, req)
    }
    Resolved::BadRequest => {
      // Same reasoning as 404: a malformed target is a real request the
      // middleware stack should see, and the answer is a plain 400 rather than
      // a body that repeats the bad input back.
      let terminal = Service::new("bad-request", _ => {
        Response::text("bad request").status(400)
      })
      run_layer(self.layers, 0, terminal, req)
    }
  }
}

///|
/// Resolve a request to the route that should answer it.
///
/// Separate from `handle` because the driver needs the decision *before* it
/// reads the body: a route that streams its input must not be handed a buffered
/// body first. An explicit HEAD route wins, otherwise HEAD falls back to GET
/// (RFC 9110 §9.3.2).
pub fn App::lookup(self : App, req : Request) -> Resolved {
  match req.verb() {
    @http.Method::Head =>
      match self.resolve(req, @http.Method::Head) {
        // A malformed target is malformed for every method: do not retry it as
        // GET, which would only re-canonicalize the same bad input.
        Resolved::BadRequest => Resolved::BadRequest
        Resolved::NotFound | Resolved::MethodNotAllowed(_) =>
          self.resolve(req, @http.Method::Get)
        found => found
      }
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
  let next_service = Service::new(next_name(layer), async fn(next_req) {
    run_layer(layers, index + 1, terminal, next_req)
  })
  let wrapped = Service::new(layer.name, async fn(r) {
    (layer.func)(r, next_service)
  })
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
/// Every registered route, in registration order.
///
/// This is what a startup log, an API-schema generator, or a `shanhai routes`
/// command needs; it deliberately reports only what registration knows (method,
/// pattern, guard count) and does not claim to describe handler behavior.
pub fn App::routes(self : App) -> Array[RouteInfo] {
  let out = []
  for route in self.routes {
    out.push({
      verb: route.verb.text(),
      pattern: route.pattern.source(),
      guard_count: route.guards.length(),
    })
  }
  out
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
/// `prefix` is joined to each route pattern; `""` means no prefix. A group's
/// middleware runs inside the app-wide layers and outside the handler, so a
/// request that reaches a route in the group is processed by both.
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
  { app: self, prefix: normalize_group_prefix(prefix), layers, guards, }
}

///|
/// Join a group prefix to a route pattern, without doubling or dropping a
/// slash.
fn join_group_path(prefix : String, pattern : String) -> String {
  if prefix.length() == 0 {
    return pattern
  }
  if pattern == "/" {
    return prefix + "/"
  }
  if pattern.has_prefix("/") {
    return prefix + pattern
  }
  prefix + "/" + pattern
}

///|
/// Trim a trailing slash from a prefix so `"/api/"` and `"/api"` group the
/// same way. A prefix of `"/"` becomes `""` (the root).
fn normalize_group_prefix(prefix : String) -> String {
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
/// Register a route in this group.
pub fn RouteGroup::route(
  self : RouteGroup,
  verb : @http.Method,
  pattern : String,
  handler : Handler,
  guards~ : Array[&Guard] = [],
  streaming~ : Bool = false,
  body_limit? : Int64,
) -> RouteGroup raise {
  let compiled = @router.Pattern::compile(join_group_path(self.prefix, pattern)) catch {
    _ => raise HttpError::Internal("invalid route pattern: \{pattern}")
  }
  let all_guards : Array[&Guard] = []
  for g in self.guards {
    all_guards.push(g)
  }
  for g in guards {
    all_guards.push(g)
  }
  {
    ..self,
    app: self.app.push_route(
      verb,
      compiled,
      Service::new(pattern, handler, streaming~, body_limit?),
      all_guards,
      self.layers,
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
) -> RouteGroup {
  let compiled : @router.Pattern? = Some(
    @router.Pattern::compile(join_group_path(self.prefix, pattern)),
  ) catch {
    _ => None
  }
  let all_guards : Array[&Guard] = []
  for g in self.guards {
    all_guards.push(g)
  }
  for g in guards {
    all_guards.push(g)
  }
  match compiled {
    Some(ok) =>
      {
        ..self,
        app: self.app.push_route(
          verb,
          ok,
          Service::new(pattern, handler, streaming~, body_limit?),
          all_guards,
          self.layers,
        ),
      }
    None => {
      let invalid = self.app.invalid.copy()
      invalid.push(pattern)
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
) -> RouteGroup raise {
  self.route(Get, pattern, handler, guards~, streaming~, body_limit?)
}

///|
pub fn RouteGroup::post(
  self : RouteGroup,
  pattern : String,
  handler : Handler,
  guards~ : Array[&Guard] = [],
  streaming~ : Bool = false,
  body_limit? : Int64,
) -> RouteGroup raise {
  self.route(Post, pattern, handler, guards~, streaming~, body_limit?)
}

///|
pub fn RouteGroup::put(
  self : RouteGroup,
  pattern : String,
  handler : Handler,
  guards~ : Array[&Guard] = [],
  streaming~ : Bool = false,
  body_limit? : Int64,
) -> RouteGroup raise {
  self.route(Put, pattern, handler, guards~, streaming~, body_limit?)
}

///|
pub fn RouteGroup::delete(
  self : RouteGroup,
  pattern : String,
  handler : Handler,
  guards~ : Array[&Guard] = [],
  streaming~ : Bool = false,
  body_limit? : Int64,
) -> RouteGroup raise {
  self.route(Delete, pattern, handler, guards~, streaming~, body_limit?)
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
) -> RouteGroup {
  self.try_route(Get, pattern, handler, guards~, streaming~, body_limit?)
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
) -> RouteGroup {
  self.try_route(Post, pattern, handler, guards~, streaming~, body_limit?)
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
) -> RouteGroup {
  self.try_route(Put, pattern, handler, guards~, streaming~, body_limit?)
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
) -> RouteGroup {
  self.try_route(Delete, pattern, handler, guards~, streaming~, body_limit?)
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
) -> RouteGroup {
  self.try_route(Patch, pattern, handler, guards~, streaming~, body_limit?)
}

///|
pub fn RouteGroup::patch(
  self : RouteGroup,
  pattern : String,
  handler : Handler,
  guards~ : Array[&Guard] = [],
  streaming~ : Bool = false,
  body_limit? : Int64,
) -> RouteGroup raise {
  self.route(Patch, pattern, handler, guards~, streaming~, body_limit?)
}

///|
/// Nest a group under this one: the prefixes join and the layers stack, outer
/// first.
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
    prefix: join_group_path(self.prefix, prefix),
    layers: all_layers,
    guards: all_guards,
  }
}

///|
/// Finish the group and get the app back.
pub fn RouteGroup::done(self : RouteGroup) -> App {
  self.app
}
