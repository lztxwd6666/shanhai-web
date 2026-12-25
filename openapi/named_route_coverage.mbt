///|
/// A route or operation requiring attention in a named document audit.
/// Excluded records an intentional omission; every other case is a finding.
#derive(Debug, Eq)
pub(all) enum NamedRouteCoverage {
  UnmatchedRoute(verb~ : String, pattern~ : String)
  UnsupportedRoute(verb~ : String, pattern~ : String)
  AmbiguousRoute(verb~ : String, pattern~ : String)
  Excluded(verb~ : String, pattern~ : String)
  InvalidExclusion(verb~ : String, pattern~ : String)
  UnmatchedOperation(verb~ : String, path~ : String, operation_id~ : String?)
  InvalidPaths
}

///|
/// Audit an explicitly generated named document against this App's registered
/// method/pattern pairs. A covering operation must have a bound operationId
/// whose registration and verb agree. When two methods use different local
/// capture names, their shared Path Item must be anchored by another bound
/// operation whose canonical path matches it exactly. Aliases
/// do not add registrations; unnamed routes still need attention or explicit
/// exclusion by (uppercase verb, original registration pattern).
///
/// Exclusions only account for omitted, uniquely registered routes. An unregistered or already
/// documented exclusion is invalid. A clean result is empty or contains only
/// Excluded entries. The audit does not validate the OpenAPI schema or infer
/// handler behavior; implicit HEAD/OPTIONS responses are not registrations.
pub fn audit_named_route_document(
  app : @web.App,
  document : @json.Json,
  excluded~ : ArrayView[(String, String)] = [],
) -> Array[NamedRouteCoverage] {
  guard document is @json.Object(envelope) &&
    envelope.get("paths") is Some(@json.Object(paths)) else {
    return [InvalidPaths]
  }
  let registered : Map[(String, String), Int32] = Map([])
  for route in app.routes() {
    let key = (route.verb, route.pattern)
    registered[key] = registered.get(key).unwrap_or(0) + 1
  }
  let result : Array[NamedRouteCoverage] = []
  let covered : Set[(String, String)] = Set([])
  for path, item in paths {
    guard item is @json.Object(operations) else {
      result.push(InvalidPaths)
      continue
    }
    let aliases : Array[(String, String, String)] = []
    let mut anchored = false
    let shape = dynamic_template_shape(path)
    for verb_key, operation in operations {
      let verb = match verb_key {
        "get"
        | "put"
        | "post"
        | "delete"
        | "options"
        | "head"
        | "patch"
        | "trace" => verb_key.to_upper()
        _ => continue
      }
      let operation_id = match operation {
        @json.Object(fields) =>
          match fields.get("operationId") {
            Some(@json.String(name)) => Some(name)
            _ => None
          }
        _ => None
      }
      if operation_id is Some(name) &&
        app.named_route(name) is Some(route) &&
        route.verb == verb &&
        registered.get((verb, route.pattern)) == Some(1) &&
        contract_audit_path(verb, route.pattern) is Some(actual) {
        if actual == path {
          anchored = true
          covered.insert((verb, route.pattern))
          continue
        }
        if dynamic_template_shape(actual) == shape {
          aliases.push((verb, route.pattern, name))
          continue
        }
      }
      result.push(UnmatchedOperation(verb~, path~, operation_id~))
    }
    for (verb, original, name) in aliases {
      if anchored {
        covered.insert((verb, original))
      } else {
        result.push(UnmatchedOperation(verb~, path~, operation_id=Some(name)))
      }
    }
  }
  let accepted_exclusions : Set[(String, String)] = Set([])
  for (verb, pattern) in excluded {
    let key = (verb, pattern)
    if registered.get(key) != Some(1) ||
      covered.contains(key) ||
      accepted_exclusions.contains(key) {
      result.push(InvalidExclusion(verb~, pattern~))
    } else {
      accepted_exclusions.insert(key)
    }
  }
  for key, count in registered {
    let (verb, pattern) = key
    if accepted_exclusions.contains(key) {
      result.push(Excluded(verb~, pattern~))
    } else if count > 1 {
      result.push(AmbiguousRoute(verb~, pattern~))
    } else if !covered.contains(key) {
      if contract_audit_path(verb, pattern) is None {
        result.push(UnsupportedRoute(verb~, pattern~))
      } else {
        result.push(UnmatchedRoute(verb~, pattern~))
      }
    }
  }
  result
}

///|
fn contract_audit_path(verb : String, source : String) -> String? {
  guard verb
    is ("GET" | "HEAD" | "POST" | "PUT" | "PATCH" | "DELETE" | "OPTIONS") else {
    return None
  }
  try {
    let pattern = @router.Pattern::compile(source)
    guard !pattern.has_catch_all() else { return None }
    if pattern.is_dynamic() {
      let (path, _) = contract_dynamic_parameters(pattern)
      Some(path)
    } else {
      match @web.canonicalize_path(pattern.canonical_source()) {
        Canonical(path) => Some(path)
        Malformed => None
      }
    }
  } catch {
    _ => None
  }
}
