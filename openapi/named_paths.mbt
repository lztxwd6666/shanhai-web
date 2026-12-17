///|
/// One explicit request-body declaration attached to an existing route name.
pub(all) struct NamedJsonBody {
  name : String
  fields : Array[@validation.JsonField]
  body_required : Bool
}

///|
/// A named declaration not supported by the assembled paths fragment.
pub suberror NamedPathsError {
  UnsupportedPattern(String)
  UnsupportedMethod(String)
  DuplicateOperationId(String)
  DuplicatePathMethod(path~ : String, verb~ : String)
}

///|
/// Group explicit JSON body fragments by canonical static path and verb.
/// POST, PUT and PATCH declarations are supported. Route matching, handler
/// behavior, path parameters and responses are not inferred. The returned
/// Paths fragment is incomplete until the caller supplies response metadata.
pub fn named_json_body_paths(
  app : @web.App,
  declarations : ArrayView[NamedJsonBody],
) -> @json.Json raise {
  assemble_named_paths(app, declarations, d => d.name, declaration => {
    named_json_body_fragment(
      app,
      declaration.name,
      declaration.fields[:],
      body_required=declaration.body_required,
    )
  })
}

///|
fn[T] assemble_named_paths(
  app : @web.App,
  declarations : ArrayView[T],
  route_name : (T) -> String,
  operation : (T) -> @json.Json raise,
  get_only~ : (T) -> Bool = _ => false,
) -> @json.Json raise {
  let paths : Map[String, Map[String, @json.Json]] = Map([])
  let names : Set[String] = Set([])
  for declaration in declarations {
    let name = route_name(declaration)
    guard !names.contains(name) else { raise DuplicateOperationId(name) }
    guard app.named_route(name) is Some(binding) else {
      raise NamedOperationError::UnknownRouteName(name)
    }
    guard !binding.pattern.contains("{") else {
      raise UnsupportedPattern(binding.pattern)
    }
    let verb = if get_only(declaration) {
      guard binding.verb == "GET" else { raise UnsupportedMethod(binding.verb) }
      "get"
    } else {
      match binding.verb {
        "POST" => "post"
        "PUT" => "put"
        "PATCH" => "patch"
        other => raise UnsupportedMethod(other)
      }
    }
    let path = app.url_for(name)
    let operations = match paths.get(path) {
      Some(value) => value
      None => {
        let value : Map[String, @json.Json] = Map([])
        paths[path] = value
        value
      }
    }
    guard !operations.contains(verb) else {
      raise DuplicatePathMethod(path~, verb~)
    }
    operations[verb] = operation(declaration)
    names.insert(name)
  }
  @json.Json::object(
    paths.map((_, operations) => @json.Json::object(operations)),
  )
}
