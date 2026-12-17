///|
/// One HTTP/2 response field section. Repeated regular fields remain separate
/// and ordered. A connection can receive informational sections before a
/// final response.
pub struct ClientResponseHead {
  status : Int32
  fields : Array[Field]
}

///|
/// Interpret one complete HPACK-decoded response head (RFC 9113 §8.3.2).
/// This handles informational and final heads, not trailers. The connection
/// driver owns HEADERS/CONTINUATION assembly and stream sequencing.
pub fn parse_client_response_head(fields : Array[Field]) -> ClientResponseHead? {
  guard fields.get(0) is Some(first) && first.name == ":status" else {
    return None
  }
  let value = first.value
  guard value.length() == 3 else { return None }
  let mut status = 0
  for c in value {
    guard c is ('0'..<='9') else { return None }
    status = status * 10 + c.to_int() - '0'.to_int()
  }
  guard status >= 100 && status <= 599 && status != 101 else { return None }
  let regular = []
  for i in 1..<fields.length() {
    let field = fields[i]
    let name = field.name
    guard @http.valid_field_name(name) &&
      @http.valid_field_value(field.value) &&
      @http.trim_field_ows(field.value).length() == field.value.length() &&
      @util.to_lower(name) == name else {
      return None
    }
    match name {
      "connection"
      | "keep-alive"
      | "proxy-connection"
      | "transfer-encoding"
      | "upgrade"
      | "te" => return None
      _ => regular.push(field)
    }
  }
  Some({ status, fields: regular, })
}
