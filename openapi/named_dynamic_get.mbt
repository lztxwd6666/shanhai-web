///|
/// A path parameter declaration does not describe the named route template.
pub suberror NamedDynamicGetError {
  DuplicateCapture(String)
  DuplicateParameter(String)
  MissingParameter(String)
  UnexpectedParameter(String)
  InvalidParameter(String)
}

///|
/// Document one named dynamic GET with explicit required string parameters
/// and response descriptions. Ordinary captures describe decoded, nonempty
/// single-segment values, excluding dot segments, separators and ASCII controls.
/// Capture-all templates and static routes are
/// excluded. The path literals retain router canonical spelling. This is a
/// single Paths fragment, not aggregation or runtime route validation.
pub fn named_dynamic_get_paths(
  app : @web.App,
  name : String,
  fields : ArrayView[@validation.JsonField],
  responses : ArrayView[ResponseDescription],
) -> @json.Json raise {
  let (path, parameters) = named_dynamic_parameters(app, name, "GET", fields)
  let operation = named_get_fields(app, name, responses)
  operation["parameters"] = @json.Json::array(parameters)
  @json.Json::object(Map([(path, { "get": @json.Json::object(operation) })]))
}

///|
fn named_dynamic_parameters(
  app : @web.App,
  name : String,
  verb : String,
  fields : ArrayView[@validation.JsonField],
) -> (String, Array[@json.Json]) raise {
  guard app.named_route(name) is Some(binding) else {
    raise NamedOperationError::UnknownRouteName(name)
  }
  guard binding.verb == verb else {
    raise NamedPathsError::UnsupportedMethod(binding.verb)
  }
  let pattern = @router.Pattern::compile(binding.pattern) catch {
    _ => raise NamedPathsError::UnsupportedPattern(binding.pattern)
  }
  dynamic_parameters_from_pattern(pattern, fields)
}

///|
fn dynamic_parameters_from_pattern(
  pattern : @router.Pattern,
  fields : ArrayView[@validation.JsonField],
) -> (String, Array[@json.Json]) raise {
  guard pattern.is_dynamic() && !pattern.has_catch_all() else {
    raise NamedPathsError::UnsupportedPattern(pattern.source())
  }
  let declared : Set[String] = Set([])
  for field in fields {
    guard !declared.contains(field.name) else {
      raise NamedDynamicGetError::DuplicateParameter(field.name)
    }
    guard field.required && field.kind is @validation.JsonKind::String else {
      raise InvalidParameter(field.name)
    }
    declared.insert(field.name)
  }
  let path = StringBuilder()
  let used : Set[String] = Set([])
  let parameters = []
  for segment in pattern.segments() {
    path.write_char('/')
    match segment {
      @router.Segment::Static(text) => {
        let literal = "/" + text
        guard @web.canonicalize_path(literal) is Canonical(canonical) &&
          canonical == literal else {
          raise NamedPathsError::UnsupportedPattern(pattern.source())
        }
        path.write_string(text)
      }
      @router.Segment::Dynamic(capture) => {
        guard !used.contains(capture) else { raise DuplicateCapture(capture) }
        guard declared.contains(capture) else {
          raise MissingParameter(capture)
        }
        used.insert(capture)
        path.write_char('{')
        path.write_string(capture)
        path.write_char('}')
        let parameter : @json.Json = {
          "name": @json.Json::string(capture),
          "in": "path",
          "required": true,
          "schema": ordinary_capture_schema(),
        }
        parameters.push(parameter)
      }
      @router.Segment::Constrained(capture, constraint) => {
        guard !used.contains(capture) else { raise DuplicateCapture(capture) }
        guard declared.contains(capture) else {
          raise MissingParameter(capture)
        }
        used.insert(capture)
        path.write_char('{')
        path.write_string(capture)
        path.write_char('}')
        let pattern = match constraint {
          @router.Constraint::Digits => "^[0-9]+$"
          @router.Constraint::Word => "^[A-Za-z0-9_]+$"
        }
        let parameter : @json.Json = {
          "name": @json.Json::string(capture),
          "in": "path",
          "required": true,
          "schema": {
            "type": @json.Json::string("string"),
            "pattern": @json.Json::string(pattern),
          },
        }
        parameters.push(parameter)
      }
      @router.Segment::CatchAll(_) =>
        raise NamedPathsError::UnsupportedPattern(pattern.source())
    }
  }
  for field in fields {
    guard used.contains(field.name) else {
      raise UnexpectedParameter(field.name)
    }
  }
  (path.to_string(), parameters)
}

///|
// This constrains decoded values, not percent escapes in a raw URL.
fn ordinary_capture_schema() -> Json {
  {
    "type": "string",
    "minLength": 1,
    "not": {
      "anyOf": [
        { "enum": [".", ".."] },
        { "pattern": "[/\\\\\\u0000-\\u001F\\u007F]" },
      ],
    },
  }
}
