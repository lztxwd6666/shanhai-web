///|
fn version_code(version : @http.Version) -> Int32 {
  match version {
    @http.Http10 => 10
    @http.Http11 => 11
  }
}

///|
fn ordered_fields(headers : @http.Headers) -> Json {
  let fields : Array[(String, String)] = []
  headers.each((name, value) => fields.push((name.to_lower(), value)))
  @json.to_json(fields)
}

///|
fn request_rows(wires : ArrayView[String]) -> Unit raise {
  for wire in wires {
    guard @http.parse_head(@utf8.encode(wire)[:], limits=@http.default_limits)
      is Complete(head, used) else {
      abort("fixture request head was incomplete")
    }
    let row : Json = {
      "version": @json.to_json(version_code(head.version())),
      "method": @json.Json::string(head.verb().text()),
      "target": @json.Json::string(head.target()),
      "fields": ordered_fields(head.headers()),
      "used": @json.to_json(used),
    }
    println(row.stringify())
  }
}

///|
fn main {
  let args = @env.args()
  if args.get(1) is Some("--request") {
    request_rows(args[2:])
    return
  }
  for wire in args[1:] {
    guard @http.parse_response_head(@utf8.encode(wire)[:])
      is Complete(head, used) else {
      abort("fixture response head was incomplete")
    }
    let row : Json = {
      "version": @json.to_json(version_code(head.version)),
      "status": @json.to_json(head.status),
      "fields": ordered_fields(head.headers),
      "used": @json.to_json(used),
    }
    println(row.stringify())
  }
}
