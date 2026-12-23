///|
fn main {
  for encoded in @env.args()[1:] {
    let query = @http.Query::parse(encoded)
    let form = @http.Form::parse(@utf8.encode(encoded)[:])
    let row : Json = {
      "query": @json.to_json(query.pairs()),
      "form": @json.to_json(form.fields()),
      "reverse": @json.Json::string(query.to_string()),
    }
    println(row.stringify())
  }
}
