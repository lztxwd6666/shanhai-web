///|
/// The wire head and the fresh key needed to validate its matching response.
pub struct ClientOpening {
  wire : Bytes
  key : String
}

///|
/// Failure to prepare an extension-free WebSocket opening request.
#derive(Debug, Eq)
pub(all) suberror ClientOpeningError {
  InvalidAuthority
  InvalidTarget
  EntropyUnavailable
}

///|
/// Build one HTTP/1.1 WebSocket GET, offering no extensions or subprotocols.
/// Supply the origin's host (optionally with port) and an already encoded
/// path/query. Keep this key for validation of this request's response only.
/// The caller chooses the transport; no connection or downgrade occurs here.
pub fn build_client_opening(
  authority~ : StringView,
  target~ : StringView,
) -> ClientOpening raise ClientOpeningError {
  build_opening_mode(authority, target, compressed=false)
}

///|
fn build_opening_mode(
  authority : StringView,
  target : StringView,
  compressed~ : Bool,
  protocols~ : Array[String] = [],
  authorization? : String,
) -> ClientOpening raise ClientOpeningError {
  guard @http.normalize_host(authority) is Some(_) else {
    raise InvalidAuthority
  }
  guard valid_client_opening_target(target) else { raise InvalidTarget }
  guard generate_client_key() is Some(key) else { raise EntropyUnavailable }
  let headers = @http.Headers::from_array([
    ("Host", authority.to_owned()),
    ("Upgrade", "websocket"),
    ("Connection", "Upgrade"),
    ("Sec-WebSocket-Key", key),
    ("Sec-WebSocket-Version", "13"),
  ])
  if authorization is Some(value) {
    headers.add("Authorization", value)
  }
  if !protocols.is_empty() {
    headers.add("Sec-WebSocket-Protocol", protocols.join(", "))
  }
  if compressed {
    headers.add(
      "Sec-WebSocket-Extensions",
      accept_header({ server_no_context_takeover: true, }),
    )
  }
  let out = @buffer.Buffer()
  @http.encode_request_head(out, Get, target, Http11, headers)
  { wire: out.to_bytes(), key, }
}

///|
fn valid_client_opening_target(target : StringView) -> Bool {
  guard target.has_prefix("/") else { return false }
  let mut i = 0
  while i < target.length() {
    match target[i] {
      'a'..<='z'
      | 'A'..<='Z'
      | '0'..<='9'
      | '-'
      | '.'
      | '_'
      | '~'
      | '!'
      | '$'
      | '&'
      | '\''
      | '('
      | ')'
      | '*'
      | '+'
      | ','
      | ';'
      | '='
      | ':'
      | '@'
      | '/'
      | '?' => i += 1
      '%' => {
        guard i + 2 < target.length() &&
          @http.parse_hex(target[i + 1:i + 3]) is Some(_) else {
          return false
        }
        i += 3
      }
      _ => return false
    }
  }
  true
}
