///|
/// Normalize only path parameters, before query and header fields are attached.
/// The canonical spelling is from the first declaration, not registration order.
fn selected_contract_path(
  paths : Map[String, @json.Json],
  shapes : Map[String, String],
  path : String,
  verb : String,
  parameters : Array[@json.Json],
) -> String raise {
  guard shapes.get(dynamic_template_shape(path)) is Some(first) && first != path else {
    return path
  }
  guard paths.get(first) is Some(@json.Object(methods)) &&
    !methods.contains(verb.to_lower()) else {
    raise NamedMixedDocumentError::EquivalentDynamicPaths(first, path)
  }
  let fields = parameters.iter()
  for part in first.split("/") {
    if part.has_prefix("{") && part.has_suffix("}") {
      guard fields.next() is Some(@json.Object(field)) else {
        raise NamedPathsError::UnsupportedPattern(path)
      }
      field["name"] = @json.Json::string(part[1:part.length() - 1].to_owned())
    }
  }
  first
}
