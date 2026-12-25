///|
/// Invalid JSON string rule configuration.
#derive(Debug, Eq)
pub suberror JsonStringRuleError {
  NegativeBound(Int32)
  InvertedBounds(min~ : Int32, max~ : Int32)
  EmptyEnum
}

///|
/// Inclusive Unicode length bounds and an optional exact string enum.
pub(all) struct JsonStringRule {
  priv min : Int32?
  priv max : Int32?
  priv allowed : Array[String]?
}

///|
/// Check string length/enum configuration once before validation or schema.
pub fn JsonStringRule::new(
  min? : Int32,
  max? : Int32,
  one_of? : Array[String],
) -> JsonStringRule raise JsonStringRuleError {
  if min is Some(bound) && bound < 0 {
    raise NegativeBound(bound)
  }
  if max is Some(bound) && bound < 0 {
    raise NegativeBound(bound)
  }
  if min is Some(lo) && max is Some(hi) && lo > hi {
    raise InvertedBounds(min=lo, max=hi)
  }
  if one_of is Some(values) && values.is_empty() {
    raise EmptyEnum
  }
  {
    min,
    max,
    allowed: match one_of {
      Some(values) => Some(values.copy())
      None => None
    },
  }
}

///|
/// Validate a present JSON value against the declaration. Non-strings report
/// the existing type violation; strings collect length then enum violations in
/// declaration order.
pub fn JsonStringRule::validate(
  self : JsonStringRule,
  path : Array[String],
  value : @json.Json,
) -> Array[Violation] {
  let issues = []
  match value {
    @json.String(text) => {
      match string_length(path, text, min?=self.min, max?=self.max) {
        Some(issue) => issues.push(issue)
        None => ()
      }
      match self.allowed {
        Some(allowed) =>
          match one_of(path, text, allowed) {
            Some(issue) => issues.push(issue)
            None => ()
          }
        None => ()
      }
    }
    _ =>
      match json_type(path, Some(value), expected=String) {
        Some(issue) => issues.push(issue)
        None => ()
      }
  }
  issues
}

///|
/// Render the matching string schema fragment (`type`, length bounds, `enum`).
/// Enum values occur once, in first-declaration order. Runtime validation
/// and its allowed-choice diagnostics retain the original inputs.
pub fn JsonStringRule::schema(self : JsonStringRule) -> @json.Json {
  let result : Map[String, @json.Json] = { "type": "string" }
  if self.min is Some(bound) {
    result["minLength"] = int64_arg(bound.to_int64())
  }
  if self.max is Some(bound) {
    result["maxLength"] = int64_arg(bound.to_int64())
  }
  if self.allowed is Some(allowed) {
    let seen : Set[String] = Set([])
    let choices = []
    for value in allowed {
      if !seen.contains(value) {
        seen.insert(value)
        choices.push(value)
      }
    }
    result["enum"] = @json.to_json(choices)
  }
  @json.Json::object(result)
}

///|
/// Invalid numeric range configuration.
pub suberror JsonNumberRuleError {
  NonFiniteBound(String)
  InvertedBounds(min~ : Double, max~ : Double)
}

///|
/// Inclusive numeric bounds; `integer` additionally requires an integral JSON
/// number and emits `"type": "integer"` in the schema.
pub(all) struct JsonNumberRule {
  priv min : Double?
  priv max : Double?
  priv integer : Bool
}

///|
/// Validate numeric bounds before using them for validation or schema.
pub fn JsonNumberRule::new(
  min? : Double,
  max? : Double,
  integer~ : Bool = false,
) -> JsonNumberRule raise JsonNumberRuleError {
  if min is Some(value) && !value.is_finite() {
    raise NonFiniteBound("min")
  }
  if max is Some(value) && !value.is_finite() {
    raise NonFiniteBound("max")
  }
  if min is Some(lo) && max is Some(hi) && lo > hi {
    raise InvertedBounds(min=lo, max=hi)
  }
  { min, max, integer, }
}

///|
fn json_type_name_violation(
  path : Array[String],
  expected : String,
  actual : String,
) -> Violation {
  {
    path: path.copy(),
    code: "type",
    args: {
      "expected": @json.Json::string(expected),
      "actual": @json.Json::string(actual),
    },
  }
}

///|
/// Validate a present JSON value against numeric bounds. A non-number reports
/// `type`; an integer rule rejects fractional or non-finite numbers as
/// `expected: "integer", actual: "number"` before checking the range.
/// When available, original number text determines integrality; bounds
/// still use the decoded Double value.
pub fn JsonNumberRule::validate(
  self : JsonNumberRule,
  path : Array[String],
  value : @json.Json,
) -> Array[Violation] {
  match value {
    @json.Number(number, repr~) => {
      if self.integer &&
        (
          !number.is_finite() ||
          number.trunc() != number ||
          !(match repr {
            Some(text) => decimal_is_integer(text)
            None => true
          })
        ) {
        return [json_type_name_violation(path, "integer", "number")]
      }
      match number_range(path, number, min?=self.min, max?=self.max) {
        Some(issue) => [issue]
        None => []
      }
    }
    _ => {
      let expected = if self.integer { "integer" } else { "number" }
      [json_type_name_violation(path, expected, json_kind(value).wire_name())]
    }
  }
}

///|
/// Render the matching numeric schema fragment with minimum/maximum bounds.
pub fn JsonNumberRule::schema(self : JsonNumberRule) -> @json.Json {
  let result : Map[String, @json.Json] = {
    "type": if self.integer {
      "integer"
    } else {
      "number"
    },
  }
  if self.min is Some(bound) {
    result["minimum"] = @json.Json::number(bound)
  }
  if self.max is Some(bound) {
    result["maximum"] = @json.Json::number(bound)
  }
  @json.Json::object(result)
}

///|
/// Invalid array rule configuration.
#derive(Debug, Eq)
pub suberror JsonArrayRuleError {
  NegativeBound(Int32)
  InvertedBounds(min~ : Int32, max~ : Int32)
  UnsupportedNullItem
}

///|
/// Inclusive array length bounds and an optional item rule.
pub(all) struct JsonArrayRule {
  priv min_items : Int32?
  priv max_items : Int32?
  priv items : JsonFieldRule?
}

///|
/// Check array length/item configuration once before validation or schema.
pub fn JsonArrayRule::new(
  min? : Int32,
  max? : Int32,
  items? : JsonFieldRule,
) -> JsonArrayRule raise JsonArrayRuleError {
  if min is Some(bound) && bound < 0 {
    raise NegativeBound(bound)
  }
  if max is Some(bound) && bound < 0 {
    raise NegativeBound(bound)
  }
  if min is Some(lo) && max is Some(hi) && lo > hi {
    raise InvertedBounds(min=lo, max=hi)
  }
  if items is Some(JsonFieldRule::Kind(JsonKind::Null)) {
    raise UnsupportedNullItem
  }
  { min_items: min, max_items: max, items, }
}

///|
/// Validate an array's length and each item in index order with the item rule.
pub fn JsonArrayRule::validate(
  self : JsonArrayRule,
  path : Array[String],
  value : @json.Json,
) -> Array[Violation] {
  match value {
    @json.Array(values) => {
      let issues = []
      match
        array_length(path, values, min?=self.min_items, max?=self.max_items) {
        Some(issue) => issues.push(issue)
        None => ()
      }
      match self.items {
        Some(rule) =>
          for index, item in values {
            let child_path = path.copy()
            child_path.push(index.to_string())
            for issue in rule.validate(child_path, item) {
              issues.push(issue)
            }
          }
        None => ()
      }
      issues
    }
    _ =>
      match json_type(path, Some(value), expected=Array) {
        Some(issue) => [issue]
        None => []
      }
  }
}

///|
/// Render the matching array schema with minItems/maxItems and item schema.
pub fn JsonArrayRule::schema(
  self : JsonArrayRule,
) -> @json.Json raise JsonObjectSchemaError {
  let result : Map[String, @json.Json] = {
    "type": "array",
    "items": match self.items {
      Some(rule) => rule.schema()
      None => @json.Json::object(Map([]))
    },
  }
  if self.min_items is Some(bound) {
    result["minItems"] = int64_arg(bound.to_int64())
  }
  if self.max_items is Some(bound) {
    result["maxItems"] = int64_arg(bound.to_int64())
  }
  @json.Json::object(result)
}

///|
/// One field constraint shared by validation and OpenAPI schema rendering.
/// Integer always requires integrality. Number honors the supplied rule flag.
pub(all) enum JsonFieldRule {
  String(JsonStringRule)
  Integer(JsonNumberRule)
  Number(JsonNumberRule)
  Array(JsonArrayRule)
  Object(JsonObjectContract)
  Kind(JsonKind)
}

///|
/// Validate a present field value against this rule. Violation paths include
/// the field path plus any nested array indices/property paths.
pub fn JsonFieldRule::validate(
  self : JsonFieldRule,
  path : Array[String],
  value : @json.Json,
) -> Array[Violation] {
  match self {
    String(rule) => rule.validate(path, value)
    Integer(rule) => { ..rule, integer: true, }.validate(path, value)
    Number(rule) => rule.validate(path, value)
    Array(rule) => rule.validate(path, value)
    Object(contract) =>
      contract
      .validate(value)
      .map(fn(issue) {
        let full = path.copy()
        full.append(issue.path[:])
        { ..issue, path: full, }
      })
    Kind(kind) =>
      if json_kind(value) == kind {
        []
      } else {
        match json_type(path, Some(value), expected=kind) {
          Some(issue) => [issue]
          None => []
        }
      }
  }
}

///|
/// Render the schema fragment for this rule.
pub fn JsonFieldRule::schema(
  self : JsonFieldRule,
) -> @json.Json raise JsonObjectSchemaError {
  match self {
    String(rule) => rule.schema()
    Integer(rule) => { ..rule, integer: true, }.schema()
    Number(rule) => rule.schema()
    Array(rule) => rule.schema()
    Object(contract) => contract.schema()
    Kind(kind) =>
      match kind {
        Null => raise UnsupportedNullProperty("array-item")
        Array => { "type": "array", "items": {} }
        _ => { "type": @json.Json::string(kind.wire_name()) }
      }
  }
}
