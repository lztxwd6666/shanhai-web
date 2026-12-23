///|
fn main {
  for wire in @env.args()[1:] {
    guard @http.decode_chunked(@utf8.encode(wire)[:], max_body=256L)
      is Done(body, used) else {
      abort("valid fixture chunked body was incomplete")
    }
    let row : Json = {
      "body": @json.Json::string(@utf8.decode(body[:])),
      "used": @json.to_json(used),
    }
    println(row.stringify())
  }
}
