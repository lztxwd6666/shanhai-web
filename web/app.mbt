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
}

///|
pub fn Route::new(
  verb : @http.Method,
  pattern : @router.Pattern,
  service : Service,
  guards~ : Array[&Guard] = [],
) -> Route {
  { verb, pattern, service, guards, streaming: service.is_streaming(), }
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
}

///|
pub fn App::new() -> App {
  { routes: [], layers: [], fallback: None, invalid: [], }
}

///|
/// Append a compiled route, copying the table rather than mutating it.
///
/// The one place a route is pushed: `route` and `try_route` differ only in how
/// a pattern failure is handled, so a new registration option is threaded once.
fn App::push_route(
  self : App,
  verb : @http.Method,
  compiled : @router.Pattern,
  service : Service,
  guards : Array[&Guard],
) -> App {
  let routes = self.routes.copy()
  routes.push(Route::new(verb, compiled, service, guards~))
  {
    routes,
    layers: self.layers,
    fallback: self.fallback,
    invalid: self.invalid,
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
      )
    None => {
      let invalid = self.invalid.copy()
      invalid.push(pattern)
      {
        routes: self.routes,
        layers: self.layers,
        fallback: self.fallback,
        invalid,
      }
    }
  }
}

///|
/// Patterns that failed to compile, reported by `check()`.
///
/// Empty for an app built only with `route` (which raises at registration).
pub fn App::invalid_patterns(self : App) -> Array[String] {
  self.invalid
}

///|
/// Fail if any route pattern was invalid. The server calls this before it
/// starts accepting, so a typo is a startup error rather than a silent 404.
pub fn App::check(self : App) -> Unit raise {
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
/// Wrap the app in a middleware layer. Layers are applied outermost-first.
pub fn App::wrap(self : App, layer : Layer) -> App {
  let layers = self.layers.copy()
  layers.push(layer)
  {
    routes: self.routes,
    layers,
    fallback: self.fallback,
    invalid: self.invalid,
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
  }
}

///|
/// Whether a pattern has any dynamic or catch-all segment.
fn pattern_is_dynamic(pattern : @router.Pattern) -> Bool {
  for seg in pattern.segments() {
    match seg {
      @router.Segment::Static(_) => ()
      _ => return true
    }
  }
  false
}

///|
/// How many leading segments are static — the precedence key for dynamic routes.
fn pattern_static_prefix(pattern : @router.Pattern) -> Int32 {
  let mut n = 0
  for seg in pattern.segments() {
    match seg {
      @router.Segment::Static(_) => n = n + 1
      _ => break
    }
  }
  n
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
  let path = req.path()
  // Phase 1: static patterns for this verb, in registration order.
  for route in self.routes {
    if route.verb == verb && !pattern_is_dynamic(route.pattern) {
      match route.pattern.match_path(path, decode=decode_param) {
        Some(params) if route.accepts(req) =>
          return Resolved::Found(route.service, params)
        Some(_) => ()
        None => ()
      }
    }
  }
  // Phase 2: dynamic patterns for this verb, ranked by longest static prefix
  // (stable on registration order). Collect then insertion-sort; candidate
  // lists are small and this runs only after statics miss.
  let candidates = []
  for route in self.routes {
    if route.verb == verb && pattern_is_dynamic(route.pattern) {
      candidates.push(route)
    }
  }
  let n = candidates.length()
  let mut i = 1
  while i < n {
    let cur = candidates[i]
    let mut j = i
    while j > 0 {
      let prev = candidates[j - 1]
      if pattern_static_prefix(prev.pattern) >=
        pattern_static_prefix(cur.pattern) {
        break
      }
      candidates[j] = prev
      j = j - 1
    }
    candidates[j] = cur
    i = i + 1
  }
  for route in candidates {
    match route.pattern.match_path(path, decode=decode_param) {
      Some(params) if route.accepts(req) =>
        return Resolved::Found(route.service, params)
      Some(_) => ()
      None => ()
    }
  }
  // A path that matches some pattern is 405 only for routes whose guards
  // accept; a route the caller is not authorized for must not leak its
  // existence through `Allow` or through a different status.
  let allowed = []
  let mut any_pattern = false
  for route in self.routes {
    match route.pattern.match_path(path, decode=decode_param) {
      Some(_) if route.accepts(req) => {
        any_pattern = true
        let text = route.verb.text()
        let mut seen = false
        for a in allowed {
          if a == text {
            seen = true
          }
        }
        if !seen {
          allowed.push(text)
        }
      }
      Some(_) => ()
      None => ()
    }
  }
  if any_pattern {
    Resolved::MethodNotAllowed(allowed)
  } else {
    Resolved::NotFound
  }
}

///|
fn decode_param(s : String) -> String? {
  let decoded = @percent.decode(s) catch { _ => return None }
  Some(decoded)
}

///|
/// The outcome of route resolution.
pub(all) enum Resolved {
  Found(Service, Array[(String, String)])
  MethodNotAllowed(Array[String])
  NotFound
}

///|
/// Whether the service a lookup found reads its body incrementally.
pub fn Resolved::is_streaming(self : Resolved) -> Bool {
  match self {
    Found(service, _) => service.is_streaming()
    _ => false
  }
}

///|
/// The body cap the matched service declares, if any.
pub fn Resolved::body_limit(self : Resolved) -> Int64? {
  match self {
    Found(service, _) => service.body_limit()
    _ => None
  }
}

///|
/// Dispatch one request through the middleware stack and route table.
///
/// The layer chain is built from the inside out so the first `wrap` call is the
/// outermost, matching actix-web's `App::wrap` semantics.
pub async fn App::handle(self : App, req : Request) -> Response {
  let verb = req.verb()
  match self.lookup(req) {
    Resolved::Found(service, params) => {
      // Attach the captures to *this* request rather than building a new one:
      // a fresh `Request::new` would drop the streamed payload the server
      // supplied and the extensions middleware already populated.
      let req = req.with_params(params)
      let response = run_layer(self.layers, 0, service, req)
      // An automatic OPTIONS answer needs no handler body.
      if verb is @http.Method::Options {
        return response.status(204)
      }
      response
    }
    Resolved::MethodNotAllowed(allowed) => {
      // The automatic answers still go through the middleware stack: CORS
      // preflight needs its headers on the 204, and a logger should see the
      // request.
      let response = if verb is @http.Method::Options {
        let allow = (allowed + ["OPTIONS"]).join(", ")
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
        None => Service::new("not-found", _ => {
          Response::text("not found").status(404)
        })
      }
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
