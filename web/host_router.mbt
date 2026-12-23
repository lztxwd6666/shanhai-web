///|
/// A registration failure for a host-specific application.
#derive(Debug)
pub(all) suberror HostRouteError {
  InvalidHost(String)
  DuplicateHost(String)
}

///|
/// An in-process dispatcher for independent applications keyed by exact host
/// identity or an explicitly registered one-label DNS wildcard. This registry does not configure a listener or TLS.
pub struct HostRouter {
  priv default_app : App
  priv hosts : Map[String, App]
  priv wildcard_suffixes : Map[String, App]
}

///|
/// Create a registry with an explicit default app for missing or unregistered
/// host identities.
pub fn HostRouter::new(default_app : App) -> HostRouter {
  { default_app, hosts: Map([]), wildcard_suffixes: Map([]), }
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
/// Register an explicit one-label DNS wildcard such as `*.example.test`.
/// The registry folds ASCII case and a trailing root dot. Exact hosts win.
pub fn HostRouter::with_wildcard_host(
  self : HostRouter,
  pattern : String,
  app : App,
) -> HostRouter raise HostRouteError {
  guard pattern.has_prefix("*.") else {
    raise HostRouteError::InvalidHost(pattern)
  }
  let raw = pattern[2:]
  guard !raw.contains(":") &&
    @http.normalize_host(raw) is Some(suffix) &&
    dns_wildcard_suffix(suffix) else {
    raise HostRouteError::InvalidHost(pattern)
  }
  if self.wildcard_suffixes.contains(suffix) {
    raise HostRouteError::DuplicateHost("*." + suffix)
  }
  let wildcard_suffixes = self.wildcard_suffixes.copy()
  wildcard_suffixes[suffix] = app
  { ..self, wildcard_suffixes, }
}

///|
fn dns_label(label : StringView) -> Bool {
  label.length() > 0 &&
  label.length() <= 63 &&
  !label.has_prefix("-") &&
  !label.has_suffix("-") &&
  label
  .iter()
  .all(ch => ('a' <= ch && ch <= 'z') || ('0' <= ch && ch <= '9') || ch == '-')
}

///|
fn dns_wildcard_suffix(suffix : String) -> Bool {
  // Reserve space for at least one label and its separating dot.
  if suffix.length() > 251 {
    return false
  }
  let mut final_label : StringView = ""
  let mut count = 0
  for label in suffix.split(".") {
    if !dns_label(label) {
      return false
    }
    final_label = label
    count += 1
  }
  count >= 2 && final_label.iter().any(ch => 'a' <= ch && ch <= 'z')
}

///|
/// Select the app before performing path or method lookup. A route miss in a
/// registered app does not fall back to the default app.
pub fn HostRouter::app_for(self : HostRouter, req : Request) -> App {
  guard req.host() is Some(host) else { return self.default_app }
  if self.hosts.get(host) is Some(app) {
    return app
  }
  if !self.wildcard_suffixes.is_empty() &&
    host.length() <= 253 &&
    host.split_once(".") is Some((label, suffix)) &&
    dns_label(label) &&
    self.wildcard_suffixes.get(suffix.to_owned()) is Some(app) {
    return app
  }
  self.default_app
}

///|
/// Dispatch an in-process request through its selected app.
pub async fn HostRouter::handle(self : HostRouter, req : Request) -> Response {
  self.app_for(req).handle(req)
}

///|
/// Check the default app and every registered app before serving. The first
/// failure identifies the default or normalized registered host and keeps
/// the route diagnostic.
pub fn HostRouter::check(self : HostRouter) -> Unit raise HttpError {
  check_host_app(self.default_app, "default app")
  let hosts : Array[String] = []
  for host, _ in self.hosts {
    hosts.push(host)
  }
  hosts.sort()
  for host in hosts {
    if self.hosts.get(host) is Some(app) {
      check_host_app(app, "host " + host)
    }
  }
  let suffixes : Array[String] = []
  for suffix, _ in self.wildcard_suffixes {
    suffixes.push(suffix)
  }
  suffixes.sort()
  for suffix in suffixes {
    if self.wildcard_suffixes.get(suffix) is Some(app) {
      check_host_app(app, "host *." + suffix)
    }
  }
}

///|
fn check_host_app(app : App, label : String) -> Unit raise HttpError {
  app.check() catch {
    RouteError::BadPattern(_) =>
      raise HttpError::Internal(
        label + ": invalid route patterns: " + app.invalid_patterns().join(", "),
      )
    HttpError::Internal(message) =>
      raise HttpError::Internal(label + ": " + message)
    err => raise HttpError::Internal(label + ": " + err.to_string())
  }
}
