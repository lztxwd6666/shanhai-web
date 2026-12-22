///|
/// A server response did not complete an extension-free WebSocket handshake.
#derive(Debug, Eq)
pub(all) suberror ClientHandshakeError {
  HttpStatus(Int32)
  HttpVersion
  MissingUpgrade
  MissingConnectionUpgrade
  AcceptMismatch
  UnsupportedExtensions
  UnofferedSubprotocol
}

///|
/// Validate a parsed HTTP/1.1 WebSocket upgrade response (RFC 6455 §4.1).
/// Supply the exact nonce and subprotocols from the original request. This
/// helper assumes the request offered no extensions. It performs no I/O and
/// does not create a WebSocket connection. None means no subprotocol selected.
pub fn validate_client_handshake(
  head : @http.ResponseHead,
  client_key : StringView,
  offered_protocols~ : Array[String] = [],
) -> String? raise ClientHandshakeError {
  validate_opening_mode(head, client_key, offered_protocols, compressed=false)
}

///|
fn validate_opening_mode(
  head : @http.ResponseHead,
  client_key : StringView,
  offered_protocols : Array[String],
  compressed~ : Bool,
) -> String? raise ClientHandshakeError {
  guard head.status == 101 else { raise HttpStatus(head.status) }
  guard head.version is Http11 else { raise HttpVersion }
  guard ws_client_header_lists(head.headers, "upgrade", "websocket") else {
    raise MissingUpgrade
  }
  guard ws_client_header_lists(head.headers, "connection", "upgrade") else {
    raise MissingConnectionUpgrade
  }
  guard head.headers.get_all("sec-websocket-accept") is [value] &&
    value == accept_key(client_key) else {
    raise AcceptMismatch
  }
  let extensions = head.headers.get_all("sec-websocket-extensions")
  guard (if compressed {
    selected_stateless_deflate(extensions)
  } else {
    extensions.is_empty()
  }) else {
    raise UnsupportedExtensions
  }
  match head.headers.get_all("sec-websocket-protocol") {
    [] => None
    [selected] if @http.is_token(selected) &&
      offered_protocols.contains(selected) => Some(selected)
    _ => raise UnofferedSubprotocol
  }
}

///|
fn ws_client_header_lists(
  headers : @http.Headers,
  name : StringView,
  token : String,
) -> Bool {
  for value in headers.get_all(name) {
    for item in @http.split_list(value) {
      if @util.eq_ignore_case(item, token) {
        return true
      }
    }
  }
  false
}

///|
/// The owned compressed session offers and requires exactly one stateless
/// response, with both no-context-takeover parameters and default windows.
fn selected_stateless_deflate(values : Array[String]) -> Bool {
  guard values is [value] else { return false }
  let parts = value.split(";").collect()
  guard parts.length() == 3 && parts[0].trim() == "permessage-deflate" else {
    return false
  }
  let first = parts[1].trim()
  let second = parts[2].trim()
  (
    first == "server_no_context_takeover" &&
    second == "client_no_context_takeover"
  ) ||
  (
    first == "client_no_context_takeover" &&
    second == "server_no_context_takeover"
  )
}
