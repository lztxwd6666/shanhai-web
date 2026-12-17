///|
/// A failure to open one explicit numeric TCP peer.
#derive(Debug, Eq)
pub(all) suberror TcpConnectError {
  /// The endpoint must be a numeric IPv4 or bracketed IPv6 authority.
  BadEndpoint
  /// The connection deadline must be positive.
  InvalidTimeout(Int32)
  /// The connection deadline elapsed.
  Timeout
  /// The single connection attempt failed.
  ConnectFailed
}

///|
/// Open one numeric TCP peer and return the buffer-preserving transport.
/// If no port is present, `default_port` must be supplied and nonzero.
/// Only this address is attempted; there is no DNS, discovery, or fallback.
/// The caller owns the returned transport. The deadline covers connection
/// establishment only, not reads or writes on that transport.
pub async fn TcpTransport::connect_numeric(
  authority : StringView,
  timeout_ms~ : Int32,
  default_port~ : UInt16 = 0,
) -> TcpTransport raise TcpConnectError {
  guard timeout_ms > 0 else { raise InvalidTimeout(timeout_ms) }
  let peer = parse_numeric_tcp_peer(authority, default_port~)
  let mut owned : @socket.Tcp? = None
  defer (if owned is Some(tcp) { tcp.close() })
  let tcp = @async.with_timeout(
    timeout_ms,
    async fn() {
      let tcp = @socket.Tcp::connect(peer)
      owned = Some(tcp)
      if @async.is_being_cancelled() {
        @async.pause()
      }
      tcp
    },
    error=TcpConnectError::Timeout,
  ) catch {
    TcpConnectError::Timeout => raise Timeout
    _ => raise ConnectFailed
  }
  owned = None
  TcpTransport::new(tcp)
}

///|
fn parse_numeric_tcp_peer(
  authority : StringView,
  default_port~ : UInt16,
) -> @socket.Addr raise TcpConnectError {
  // All supported numeric authorities, including bracketed IPv6 and port,
  // fit comfortably within this limit.
  guard authority.length() <= 64 && @http.normalize_host(authority) is Some(_) else {
    raise BadEndpoint
  }
  let with_port = if authority.has_suffix("]") || !authority.contains(":") {
    guard default_port != 0 else { raise BadEndpoint }
    "\{authority}:\{default_port}"
  } else {
    authority.to_owned()
  }
  let peer = @socket.Addr::parse(with_port) catch { _ => raise BadEndpoint }
  guard peer.port != 0 &&
    peer.ip != @socket.IpAddr::v4(0) &&
    peer.ip != @socket.IpAddr::v6(Bytes::make(16, 0)) else {
    raise BadEndpoint
  }
  peer
}
