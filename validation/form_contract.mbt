///|
/// A declared property cannot be represented by the supported form contract.
pub suberror FormContractError {
  UnsupportedField(String)
}

///|
/// Project decoded URL-encoded form pairs into an object and validate it.
/// Declared strings must occur at most once. Declared arrays must have a
/// string item rule and retain every occurrence in submission order, even
/// when only one value was submitted. Nullable JSON strings are unsupported.
/// No scalar coercion is performed.
/// Unknown fields use strings for one occurrence and string arrays for
/// multiple occurrences; the object contract controls whether to reject them.
pub fn JsonObjectContract::validate_form_pairs(
  self : JsonObjectContract,
  pairs : ArrayView[(String, String)],
) -> (@json.Json, Array[Violation]) raise FormContractError {
  let declared : Map[String, Bool] = Map([])
  for field in self.fields {
    guard !self.nullable_strings.contains(field.name) else {
      raise UnsupportedField(field.name)
    }
    match field.kind {
      String => declared[field.name] = false
      Array =>
        match self.rules.get(field.name) {
          Some(Array(rule)) if rule.items is Some(Kind(String) | String(_)) =>
            declared[field.name] = true
          _ => raise UnsupportedField(field.name)
        }
      _ => raise UnsupportedField(field.name)
    }
  }
  let values : Map[String, Array[@json.Json]] = Map([])
  for (name, value) in pairs {
    let string = @json.Json::string(value)
    match values.get(name) {
      Some(items) => items.push(string)
      None => values[name] = [string]
    }
  }
  let properties = Map([])
  let issues : Array[Violation] = []
  for name, items in values {
    match declared.get(name) {
      Some(false) if items.length() > 1 =>
        issues.push({ path: [name], code: "duplicate_field", args: Map([]), })
      Some(true) => properties[name] = @json.Json::array(items)
      _ =>
        properties[name] = if items.length() > 1 {
          @json.Json::array(items)
        } else {
          items[0]
        }
    }
  }
  let body = @json.Json::object(properties)
  if issues.is_empty() {
    (body, self.validate(body))
  } else {
    (body, issues)
  }
}
