///|
/// A flat JSON object declaration with optional field constraints.
pub struct JsonObjectContract {
  priv fields : Array[JsonField]
  priv lengths : Map[String, JsonStringLength]
  priv rules : Map[String, JsonFieldRule]
  priv nullable_strings : Set[String]
  priv reject_unknown : Bool
}

///|
/// A string length was assigned to a missing or non-string property.
pub suberror JsonObjectContractError {
  NotStringProperty(String)
}

///|
/// Invalid field-rule configuration.
#derive(Debug, Eq)
pub suberror JsonObjectRuleError {
  UnknownProperty(String)
  KindMismatch(name~ : String, expected~ : String)
  DuplicateConstraint(String)
}

///|
fn rule_matches_kind(rule : JsonFieldRule, kind : JsonKind) -> Bool {
  match rule {
    JsonFieldRule::String(_) => kind is JsonKind::String
    JsonFieldRule::Integer(_) | JsonFieldRule::Number(_) =>
      kind is JsonKind::Number
    JsonFieldRule::Array(_) => kind is JsonKind::Array
    JsonFieldRule::Object(_) => kind is JsonKind::Object
    JsonFieldRule::Kind(expected) => expected == kind
  }
}

///|
/// Snapshot the fields and optional length/rule assignments. Duplicate or
/// null-only fields are rejected by the shared schema rules. Length keys must
/// name declared string properties; rule keys must name declared properties
/// with a compatible kind and cannot overlap lengths. Nullable strings are
/// declared explicitly: null is a present JSON value, not an omitted field.
/// No rules are inferred from a handler.
pub fn JsonObjectContract::new(
  fields : ArrayView[JsonField],
  lengths~ : Map[String, JsonStringLength] = Map([]),
  rules~ : Map[String, JsonFieldRule] = Map([]),
  nullable_strings~ : ArrayView[String] = [],
) -> JsonObjectContract raise {
  ignore(json_object_schema(fields))
  for name, _ in lengths {
    guard fields.iter().any(field => field.name == name && field.kind is String) else {
      raise NotStringProperty(name)
    }
  }
  let nullable : Set[String] = Set([])
  for name in nullable_strings {
    guard fields.iter().any(field => field.name == name && field.kind is String) else {
      raise NotStringProperty(name)
    }
    nullable.insert(name)
  }
  for name, rule in rules {
    guard !lengths.contains(name) else {
      raise JsonObjectRuleError::DuplicateConstraint(name)
    }
    let mut matched : JsonKind? = None
    for field in fields {
      if field.name == name {
        matched = Some(field.kind)
      }
    }
    guard matched is Some(kind) else {
      raise JsonObjectRuleError::UnknownProperty(name)
    }
    guard rule_matches_kind(rule, kind) else {
      raise JsonObjectRuleError::KindMismatch(name~, expected=kind.wire_name())
    }
  }
  {
    fields: fields.to_owned(),
    lengths: lengths.copy(),
    rules: rules.copy(),
    nullable_strings: nullable,
    reject_unknown: false,
  }
}

///|
/// Return a closed version of the contract. Undeclared properties produce
/// an `unknown_property` violation and the same schema declares
/// `additionalProperties: false`. The original contract remains open.
pub fn JsonObjectContract::closed(
  self : JsonObjectContract,
) -> JsonObjectContract {
  { ..self, reject_unknown: true, }
}

///|
/// Validate a decoded object, preserving existing optional and required rules.
pub fn JsonObjectContract::validate(
  self : JsonObjectContract,
  body : @json.Json,
) -> Array[Violation] {
  guard body is @json.Object(properties) else {
    return match json_type([], Some(body), expected=Object) {
      Some(issue) => [issue]
      None => []
    }
  }
  let issues = []
  for field in self.fields {
    let issue_list = match properties.get(field.name) {
      Some(@json.Null) if self.nullable_strings.contains(field.name) => []
      Some(value) =>
        match self.rules.get(field.name) {
          Some(rule) => rule.validate([field.name], value)
          None =>
            match self.lengths.get(field.name) {
              Some(bounds) =>
                match bounds.validate([field.name], value) {
                  Some(issue) => [issue]
                  None => []
                }
              None =>
                match
                  json_type([field.name], Some(value), expected=field.kind) {
                  Some(issue) => [issue]
                  None => []
                }
            }
        }
      None if field.required =>
        match required([field.name], (None : @json.Json?)) {
          Some(issue) => [issue]
          None => []
        }
      None => []
    }
    for issue in issue_list {
      issues.push(issue)
    }
  }
  if self.reject_unknown {
    for issue in self.unknown_issues(properties) {
      issues.push(issue)
    }
  }
  issues
}

///|
fn JsonObjectContract::unknown_issues(
  self : JsonObjectContract,
  properties : Map[String, @json.Json],
) -> Array[Violation] {
  let declared : Map[String, Bool] = Map([])
  for field in self.fields {
    declared[field.name] = true
  }
  let extras = []
  for name, _ in properties {
    if !declared.contains(name) {
      extras.push(name)
    }
  }
  extras.sort_by((left, right) => left.lexical_compare(right))
  extras.map(name => { path: [name], code: "unknown_property", args: Map([]), })
}

///|
/// Render a fresh schema fragment with the same declared constraints.
pub fn JsonObjectContract::schema(
  self : JsonObjectContract,
) -> @json.Json raise JsonObjectSchemaError {
  render_json_object_schema(
    self.fields[:],
    field => {
      let schema = match self.rules.get(field.name) {
        Some(rule) => rule.schema()
        None =>
          match self.lengths.get(field.name) {
            Some(bounds) => bounds.schema()
            None => json_schema_for_field(field)
          }
      }
      if self.nullable_strings.contains(field.name) &&
        schema is @json.Object(shape) {
        shape["nullable"] = @json.Json::boolean(true)
        if shape.get("enum") is Some(@json.Array(allowed)) {
          let values = allowed.copy()
          values.push(@json.Json::null())
          shape["enum"] = @json.Json::array(values)
        }
      }
      schema
    },
    closed=self.reject_unknown,
  )
}
