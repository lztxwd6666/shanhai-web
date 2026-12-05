///|
/// A route registration: method + pattern + service.
pub struct Route {
  verb : @http.Method
  pattern : @router.Pattern
  service : Service
}

///|
pub fn Route::new(
  verb : @http.Method,
  pattern : @router.Pattern,
  service : Service,
) -> Route {
  { verb, pattern, service, }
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
}

///|
pub fn App::new() -> App {
  { routes: [], layers: [], fallback: None, }
}

///|
/// Register a route with an explicit verb and pattern.
pub fn App::route(
  self : App,
  verb : @http.Method,
  pattern : String,
  handler : Handler,
) -> App raise {
  let compiled = @router.Pattern::compile(pattern) catch {
    _ => raise HttpError::Internal("invalid route pattern: \{pattern}")
  }
  let routes = self.routes.copy()
  routes.push(Route::new(verb, compiled, Service::new(pattern, handler)))
  { routes, layers: self.layers, fallback: self.fallback, }
}

///|
/// Convenience registrations.
pub fn App::get(self : App, pattern : String, handler : Handler) -> App raise {
  self.route(Get, pattern, handler)
}

///|
pub fn App::post(self : App, pattern : String, handler : Handler) -> App raise {
  self.route(Post, pattern, handler)
}

///|
pub fn App::put(self : App, pattern : String, handler : Handler) -> App raise {
  self.route(Put, pattern, handler)
}

///|
pub fn App::delete(
  self : App,
  pattern : String,
  handler : Handler,
) -> App raise {
  self.route(Delete, pattern, handler)
}

///|
pub fn App::patch(self : App, pattern : String, handler : Handler) -> App raise {
  self.route(Patch, pattern, handler)
}

///|
/// Wrap the app in a middleware layer. Layers are applied outermost-first.
pub fn App::wrap(self : App, layer : Layer) -> App {
  let layers = self.layers.copy()
  layers.push(layer)
  { routes: self.routes, layers, fallback: self.fallback, }
}

///|
/// Set the service used when no route matches.
pub fn App::fallback(self : App, service : Service) -> App {
  { routes: self.routes, layers: self.layers, fallback: Some(service), }
}

///|
/// Resolve a request against the routes.
///
/// Route resolution follows the router's precedence: static patterns first,
/// then dynamic ones by longest static prefix. A path that matches one or more
/// routes but none for the request's method yields 405 with an `Allow` header.
pub fn App::resolve(
  self : App,
  verb : @http.Method,
  path : StringView,
) -> Resolved {
  // Exact (verb, pattern) matches first.
  for route in self.routes {
    if route.verb == verb {
      match route.pattern.match_path(path, decode=decode_param) {
        Some(params) => return Resolved::Found(route.service, params)
        None => ()
      }
    }
  }
  // Any route on this path but another verb -> 405.
  let allowed = []
  let mut any_pattern = false
  for route in self.routes {
    match route.pattern.match_path(path, decode=decode_param) {
      Some(_) => {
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
/// Dispatch one request through the middleware stack and route table.
///
/// The layer chain is built from the inside out so the first `wrap` call is the
/// outermost, matching actix-web's `App::wrap` semantics.
pub async fn App::handle(self : App, req : Request) -> Response {
  match self.resolve(req.verb(), req.path()) {
    Resolved::Found(service, params) => {
      let req = Request::new(req.inner(), params)
      run_layer(self.layers, 0, service, req)
    }
    Resolved::MethodNotAllowed(allowed) => {
      let allow = allowed.join(", ")
      Response::text("method not allowed").status(405).header("Allow", allow)
    }
    Resolved::NotFound =>
      match self.fallback {
        Some(fallback) => fallback.call_or_error(req)
        None => Response::text("not found").status(404)
      }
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
