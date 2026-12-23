///|
fn text(value : String?) -> Json {
  match value {
    Some(value) => @json.Json::string(value)
    None => @json.to_json(value)
  }
}

///|
fn main {
  for wire in @env.args()[1:] {
    let cookie = @http.parse_set_cookie(wire)
    let fields : Json = {
      "name": @json.Json::string(cookie.name),
      "value": @json.Json::string(cookie.value),
      "path": text(cookie.path),
      "domain": text(cookie.domain),
      "expires": text(cookie.expires),
      "max_age": text(cookie.max_age.map(seconds => seconds.to_string())),
      "secure": @json.to_json(cookie.secure),
      "http_only": @json.to_json(cookie.http_only),
      "same_site": text(cookie.same_site),
    }
    let row : Json = {
      "fields": fields,
      "serialized": @json.Json::string(cookie.to_set_cookie()),
    }
    println(row.stringify())
  }
}
