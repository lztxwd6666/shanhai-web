///|
/// A registration failure for a host-specific application.
#derive(Debug)
pub(all) suberror HostRouteError {
  InvalidHost(String)
  DuplicateHost(String)
}

///|
/// An in-process dispatcher for independent applications keyed by exact host
/// identity. This registry does not configure a listener or TLS.
pub struct HostRouter {
  priv default_app : App
  priv hosts : Map[String, App]
}

///|
/// Create a registry with an explicit default app for missing or unregistered
/// host identities.
pub fn HostRouter::new(default_app : App) -> HostRouter {
  { default_app, hosts: Map([]), }
}

///|
/// Return a new registry with this host registered. Ports do not distinguish
/// host identities. Duplicate normalized names are rejected, not replaced.
pub fn HostRouter::with_host(
  self : HostRouter,
  host : String,
  app : App,
) -> HostRouter raise HostRouteError {
  guard @http.normalize_host(host) is Some(identity) else {
    raise HostRouteError::InvalidHost(host)
  }
  if self.hosts.contains(identity) {
    raise HostRouteError::DuplicateHost(identity)
  }
  let hosts = self.hosts.copy()
  hosts[identity] = app
  { ..self, hosts, }
}

///|
/// Select the app before performing path or method lookup. A route miss in a
/// registered app does not fall back to the default app.
pub fn HostRouter::app_for(self : HostRouter, req : Request) -> App {
  if req.host() is Some(host) && self.hosts.get(host) is Some(app) {
    app
  } else {
    self.default_app
  }
}

///|
/// Dispatch an in-process request through its selected app.
pub async fn HostRouter::handle(self : HostRouter, req : Request) -> Response {
  self.app_for(req).handle(req)
}
