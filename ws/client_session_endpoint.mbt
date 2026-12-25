///|
/// Keep the original Host spelling and require a separate port. Only the
/// plaintext entry opts into bracketed numeric IPv6; IPvFuture, zone IDs,
/// unbracketed literals and authorities with an embedded port are excluded.
fn client_session_authority(
  host : StringView,
  port : UInt16,
  allow_ipv6 : Bool,
) -> String raise ClientSessionError {
  guard port != 0 && @http.normalize_host(host) is Some(_) else {
    raise InvalidEndpoint
  }
  if host.has_prefix("[") {
    guard allow_ipv6 &&
      host.has_suffix("]") &&
      host.contains(":") &&
      !host.has_prefix("[v") &&
      !host.has_prefix("[V") else {
      raise InvalidEndpoint
    }
  } else {
    guard !host.contains(":") else { raise InvalidEndpoint }
  }
  "\{host}:\{port}"
}

///|
/// IPv6 literals go directly to the existing numeric single-attempt transport,
/// never DNS resolution. The other plaintext entry may try one alternate DNS
/// family before returning a TCP transport. The opening is still sent once.
async fn dial_ws_plain(
  host : StringView,
  port : UInt16,
  timeout_ms : Int32,
) -> (&@server.Transport, (async () -> Unit)?) raise ClientSessionError {
  let tcp = try {
    if host.has_prefix("[") {
      @server.TcpTransport::connect_numeric(
        host,
        default_port=port,
        timeout_ms~,
      )
    } else {
      @server.TcpTransport::connect_host_once(
        host,
        port~,
        timeout_ms~,
        fallback_other_family=true,
      )
    }
  } catch {
    @server.TcpConnectError::Timeout => raise ClientSessionError::Timeout
    err => raise ClientSessionError::Connect(err)
  }
  (tcp, None)
}
