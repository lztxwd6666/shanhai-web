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
/// Aggregate caller-selected named GET, HEAD, POST, PUT, PATCH and bodyless DELETE routes into a
/// document. Methods, canonical paths and string path captures come from App
/// bindings. Body contracts and responses remain explicit. Other methods and
/// catch-all routes are rejected. Optional response contracts add JSON
/// object schemas to explicit operation IDs and declared response statuses.
/// HEAD accepts descriptions only and is emitted only when explicitly named
/// and selected, never from GET fallback.
/// Optional query fields declare string parameters on selected GET routes.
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
  named_document_envelope(title, version, () => {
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
      let pattern = @router.Pattern::compile(binding.pattern) catch {
        _ => raise NamedPathsError::UnsupportedPattern(binding.pattern)
      }
      guard !pattern.has_catch_all() else {
        raise NamedPathsError::UnsupportedPattern(binding.pattern)
      }
      let operation = match verb {
        "GET" | "HEAD" | "DELETE" => {
          if verb == "HEAD" &&
            response_contracts.get(name) is Some(contracts) &&
            !contracts.is_empty() {
            raise NamedPathsError::UnsupportedMethod(verb)
          }
          guard declaration.body is None else {
            raise NamedRouteContractError::UnexpectedBody(name)
          }
          named_get_fields(app, name, declaration.responses[:])
        }
        "POST" | "PUT" | "PATCH" => {
          guard declaration.body is Some((body, needed)) else {
            raise NamedRouteContractError::MissingBody(name)
          }
          let fields = named_json_schema_fields(app, name, needed, () => {
            body.schema()
          })
          fields["responses"] = response_descriptions(declaration.responses[:])
          fields
        }
        _ => raise NamedPathsError::UnsupportedMethod(verb)
      }
      let path = if pattern.is_dynamic() {
        let fields : Array[@validation.JsonField] = []
        for segment in pattern.segments() {
          if segment is @router.Segment::Dynamic(capture) {
            fields.push({ name: capture, kind: String, required: true, })
          } else if segment is @router.Segment::Constrained(capture, _) {
            fields.push({ name: capture, kind: String, required: true, })
          }
        }
        let (path, parameters) = named_dynamic_parameters(
          app,
          name,
          verb,
          fields[:],
        )
        operation["parameters"] = @json.Json::array(parameters)
        path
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
        attach_query_parameters(operation, fields[:])
      }
      if header_contracts.get(name) is Some(contract) {
        let fields = header_fields.get(name).unwrap_or([])
        attach_header_contract(operation, fields[:], contract)
      } else if header_fields.get(name) is Some(fields) {
        attach_header_parameters(operation, fields[:])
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
    @json.Json::object(paths)
  })
}
