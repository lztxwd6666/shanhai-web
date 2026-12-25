///|
/// Explicit metadata for an operation selected by its App route name.
/// A body, when supplied, contains the contract and whether the body is required.
pub(all) struct NamedRouteContract {
  name : String
  body : (@validation.JsonObjectContract, Bool)?
  responses : Array[ResponseDescription]
}

///|
/// The selected method does not match the supplied request-body metadata.
pub suberror NamedRouteContractError {
  UnexpectedBody(String)
  MissingBody(String)
}

///|
/// Aggregate caller-selected named GET, HEAD, POST, PUT, PATCH, bodyless
/// DELETE and explicit OPTIONS routes. Methods, canonical paths and string
/// path captures come from App
/// bindings. Body contracts and responses remain explicit. Other methods and
/// catch-all routes are rejected. Optional response contracts add JSON
/// object schemas to explicit operation IDs and declared response statuses.
/// HEAD accepts descriptions only and is emitted only when explicitly named
/// and selected, never from GET fallback.
/// Optional query fields declare strings or Booleans on selected GET routes.
/// Query contracts preserve explicit string property constraints on any
/// supported operation. Only
/// individual declared fields are expressed; the caller decodes query input.
/// optional header fields declare string header parameters on any selected
/// operation. Header contracts preserve string property constraints as well.
/// Parameters coexist with path captures. No handler reflection or
/// runtime validation occurs here.
pub fn named_contract_routes_document(
  app : @web.App,
  declarations : ArrayView[NamedRouteContract],
  response_contracts~ : Map[String, Map[Int32, @validation.JsonObjectContract]] = Map([],
  ),
  query_contracts~ : Map[String, @validation.JsonObjectContract] = Map([]),
  query_fields~ : Map[String, Array[@validation.JsonField]] = Map([]),
  header_contracts~ : Map[String, @validation.JsonObjectContract] = Map([]),
  header_fields~ : Map[String, Array[@validation.JsonField]] = Map([]),
  title~ : String,
  version~ : String,
) -> @json.Json raise {
  named_route_document(
    app,
    declarations,
    response_contracts~,
    query_contracts~,
    query_fields~,
    header_contracts~,
    header_fields~,
    title~,
    version~,
  )
}

///|
/// Aggregate named routes with explicit Schema Objects or References keyed by
/// media type. The method support and validation of route bindings and
/// descriptions are the same as named_contract_routes_document. An explicit
/// request replaces the object body slot, which must be None in that case.
/// Response media belongs to a selected operation and declared status; it
/// cannot replace a response_contracts entry. No schema or media is inferred,
/// and the application remains responsible for decoding and validation.
pub fn named_contract_media_document(
  app : @web.App,
  declarations : ArrayView[NamedRouteContract],
  media : Map[String, NamedOperationMedia],
  response_contracts~ : Map[String, Map[Int32, @validation.JsonObjectContract]] = Map([],
  ),
  query_contracts~ : Map[String, @validation.JsonObjectContract] = Map([]),
  query_fields~ : Map[String, Array[@validation.JsonField]] = Map([]),
  header_contracts~ : Map[String, @validation.JsonObjectContract] = Map([]),
  header_fields~ : Map[String, Array[@validation.JsonField]] = Map([]),
  title~ : String,
  version~ : String,
) -> @json.Json raise {
  named_route_document(
    app,
    declarations,
    media~,
    response_contracts~,
    query_contracts~,
    query_fields~,
    header_contracts~,
    header_fields~,
    title~,
    version~,
  )
}

///|
/// Assemble selected named App routes with explicit request and response
/// metadata. Response headers are supplied by operation ID and declared
/// status as OpenAPI Header Objects. `bodyless_operations` explicitly selects
/// POST, PUT or PATCH operations with no request body metadata. No runtime
/// behavior is inferred. Optional schema components are emitted under
/// components.schemas for explicit local references. Response links may
/// target another selected operation by its operation ID. When different methods
/// share a template shape, the first selected declaration supplies the public
/// capture names; each operation retains its own capture constraints.
pub fn named_route_document(
  app : @web.App,
  declarations : ArrayView[NamedRouteContract],
  media~ : Map[String, NamedOperationMedia] = Map([]),
  bodyless_operations~ : Set[String] = Set([]),
  schema_components~ : Map[String, @json.Json] = Map([]),
  response_headers~ : Map[String, Map[Int32, Map[String, @json.Json]]] = Map([]),
  response_links~ : Map[String, Map[Int32, Map[String, NamedResponseLink]]] = Map([],
  ),
  response_contracts~ : Map[String, Map[Int32, @validation.JsonObjectContract]] = Map([],
  ),
  query_contracts~ : Map[String, @validation.JsonObjectContract] = Map([]),
  query_fields~ : Map[String, Array[@validation.JsonField]] = Map([]),
  header_contracts~ : Map[String, @validation.JsonObjectContract] = Map([]),
  header_fields~ : Map[String, Array[@validation.JsonField]] = Map([]),
  title~ : String,
  version~ : String,
) -> @json.Json raise {
  named_document_envelope(title, version, schema_components~, () => {
    let paths : Map[String, @json.Json] = Map([])
    let shapes : Map[String, String] = Map([])
    let names : Set[String] = Set([])
    for declaration in declarations {
      let name = declaration.name
      guard !names.contains(name) else {
        raise NamedPathsError::DuplicateOperationId(name)
      }
      guard app.named_route(name) is Some(binding) else {
        raise NamedOperationError::UnknownRouteName(name)
      }
      let verb = binding.verb
      let request_media = media.get(name).bind(value => value.request)
      if verb == "HEAD" &&
        media.get(name) is Some(value) &&
        !value.responses.is_empty() {
        raise NamedPathsError::UnsupportedMethod(verb)
      }
      let pattern = @router.Pattern::compile(binding.pattern) catch {
        _ => raise NamedPathsError::UnsupportedPattern(binding.pattern)
      }
      guard !pattern.has_catch_all() else {
        raise NamedPathsError::UnsupportedPattern(binding.pattern)
      }
      let bodyless = bodyless_operations.contains(name)
      if bodyless {
        guard verb == "POST" || verb == "PUT" || verb == "PATCH" else {
          raise NamedPathsError::UnsupportedMethod(verb)
        }
        guard declaration.body is None && request_media is None else {
          raise NamedRouteContractError::UnexpectedBody(name)
        }
      }
      let operation = match verb {
        "GET" | "HEAD" | "DELETE" | "OPTIONS" => {
          if verb == "HEAD" &&
            response_contracts.get(name) is Some(contracts) &&
            !contracts.is_empty() {
            raise NamedPathsError::UnsupportedMethod(verb)
          }
          guard declaration.body is None && request_media is None else {
            raise NamedRouteContractError::UnexpectedBody(name)
          }
          named_get_fields(app, name, declaration.responses[:])
        }
        "POST" | "PUT" | "PATCH" if bodyless =>
          named_get_fields(app, name, declaration.responses[:])
        "POST" | "PUT" | "PATCH" => {
          let fields = match (declaration.body, request_media) {
            (Some(_), Some(_)) =>
              raise NamedOperationMediaError::RequestContentAlreadyDeclared(
                name,
              )
            (Some((body, needed)), None) =>
              named_json_schema_fields(app, name, needed, () => body.schema())
            (None, Some((schemas, needed))) =>
              named_body_content_fields(app, name, needed, () => {
                render_operation_media(schemas)
              })
            (None, None) => raise NamedRouteContractError::MissingBody(name)
          }
          fields["responses"] = response_descriptions(declaration.responses[:])
          fields
        }
        _ => raise NamedPathsError::UnsupportedMethod(verb)
      }
      let path = if pattern.is_dynamic() {
        let (path, parameters) = contract_dynamic_parameters(pattern)
        let selected = selected_contract_path(
          paths, shapes, path, verb, parameters,
        )
        operation["parameters"] = @json.Json::array(parameters)
        selected
      } else {
        app.url_for(name)
      }
      if query_contracts.get(name) is Some(contract) {
        guard verb == "GET" || !query_fields.contains(name) else {
          raise NamedPathsError::UnsupportedMethod(verb)
        }
        let fields = query_fields.get(name).unwrap_or([])
        attach_query_contract(operation, fields[:], contract)
      } else if query_fields.get(name) is Some(fields) {
        guard verb == "GET" else {
          raise NamedPathsError::UnsupportedMethod(verb)
        }
        attach_query_parameters(
          operation,
          fields[:],
          allow_explicit_boolean=true,
        )
      }
      if header_contracts.get(name) is Some(contract) {
        let fields = header_fields.get(name).unwrap_or([])
        attach_header_contract(operation, fields[:], contract)
      } else if header_fields.get(name) is Some(fields) {
        attach_header_parameters(operation, fields[:])
      }
      if response_headers.get(name) is Some(headers) {
        attach_named_response_headers(name, operation, headers)
      }
      if response_links.get(name) is Some(links) {
        attach_named_response_links(name, operation, links)
      }
      insert_dynamic_operation(
        paths,
        shapes,
        path,
        verb.to_lower(),
        @json.Json::object(operation),
      )
      names.insert(name)
    }
    validate_named_response_links(names, response_links)
    for name in bodyless_operations {
      guard names.contains(name) else {
        raise NamedOperationError::UnknownRouteName(name)
      }
    }
    for name, _ in query_contracts {
      guard names.contains(name) else {
        raise NamedOperationError::UnknownRouteName(name)
      }
    }
    for name, _ in query_fields {
      guard names.contains(name) else {
        raise NamedOperationError::UnknownRouteName(name)
      }
    }
    for name, _ in header_contracts {
      guard names.contains(name) else {
        raise NamedOperationError::UnknownRouteName(name)
      }
    }
    for name, _ in header_fields {
      guard names.contains(name) else {
        raise NamedOperationError::UnknownRouteName(name)
      }
    }
    attach_mixed_response_content(paths, response_contracts, body => {
      body.schema()
    })
    for name, _ in response_headers {
      guard names.contains(name) else {
        raise NamedMixedResponseError::UnknownResponseOperation(name)
      }
    }
    let response_media = Map([])
    for name, value in media {
      guard names.contains(name) else {
        raise NamedOperationError::UnknownRouteName(name)
      }
      if !value.responses.is_empty() {
        response_media[name] = value.responses
      }
    }
    attach_mixed_content(
      paths,
      response_media,
      (status, schemas) => {
        require_response_content_status(status)
        render_operation_media(schemas)
      },
      merge_disjoint=true,
    )
    @json.Json::object(paths)
  })
}

///|
fn contract_dynamic_parameters(
  pattern : @router.Pattern,
) -> (String, Array[@json.Json]) raise {
  let fields : Array[@validation.JsonField] = []
  for segment in pattern.segments() {
    if segment is @router.Segment::Dynamic(capture) {
      fields.push({ name: capture, kind: String, required: true, })
    } else if segment is @router.Segment::Constrained(capture, _) {
      fields.push({ name: capture, kind: String, required: true, })
    }
  }
  dynamic_parameters_from_pattern(pattern, fields[:])
}
