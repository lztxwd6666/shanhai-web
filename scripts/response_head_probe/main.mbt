///|
fn main {
  for wire in @env.args()[1:] {
    guard @http.parse_response_head(@utf8.encode(wire)[:])
      is Complete(head, used) else {
      abort("fixture response head was incomplete")
    }
    let fields : Array[(String, String)] = []
    head.headers.each((name, value) => fields.push((name.to_lower(), value)))
    let version = match head.version {
      @http.Http10 => 10
      @http.Http11 => 11
    }
    let row : Json = {
      "version": @json.to_json(version),
      "status": @json.to_json(head.status),
      "fields": @json.to_json(fields),
      "used": @json.to_json(used),
    }
    println(row.stringify())
  }
}
