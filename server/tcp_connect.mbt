///|
/// A failure to open one selected TCP peer.
#derive(Debug, Eq)
pub(all) suberror TcpConnectError {
  /// The endpoint is not valid for the selected numeric or hostname API.
  BadEndpoint
  /// The connection deadline must be positive.
  InvalidTimeout(Int32)
  /// The connection deadline elapsed.
  Timeout
  /// Address resolution or the single connection attempt failed.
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
  connect_tcp_once(timeout_ms, () => @socket.Tcp::connect(peer))
}

///|
/// Resolve one hostname to its first OS-selected address, then attempt that
/// address once. This does not race addresses or fall back to another result.
/// A single deadline covers resolution and connection. The caller owns the
/// returned transport and its subsequent I/O.
pub async fn TcpTransport::connect_host_once(
  host : StringView,
  port~ : UInt16,
  timeout_ms~ : Int32,
) -> TcpTransport raise TcpConnectError {
  guard timeout_ms > 0 else { raise InvalidTimeout(timeout_ms) }
  guard port != 0 &&
    host.length() <= 254 &&
    !host.contains(":") &&
    !host.contains("%") &&
    !host.has_prefix("[") &&
    @http.normalize_host(host) is Some(_) else {
    raise BadEndpoint
  }
  connect_tcp_once(timeout_ms, async fn() {
    let peer = @socket.Addr::resolve(host, port~)
    guard peer.ip != @socket.IpAddr::v4(0) &&
      peer.ip != @socket.IpAddr::v6(Bytes::make(16, 0)) else {
      raise TcpConnectError::BadEndpoint
    }
    // Do not start a connection if cancellation arrived during resolution.
    if @async.is_being_cancelled() {
      @async.pause()
    }
    @socket.Tcp::connect(peer)
  })
}

///|
/// Connect using the standard HTTP client's hostname/address selection.
/// Only TCP candidates are tried; TLS and application exchanges are owned by
/// the caller and are never retried here. The positive deadline bounds DNS
/// and all attempts together.
pub async fn TcpTransport::connect_host(
  host : StringView,
  port~ : UInt16,
  timeout_ms~ : Int32,
) -> TcpTransport raise TcpConnectError {
  guard timeout_ms > 0 else { raise InvalidTimeout(timeout_ms) }
  guard !host.is_empty() && port != 0 else { raise BadEndpoint }
  connect_tcp_once(timeout_ms, () => @socket.Tcp::connect_to_host(host, port~))
}

///|
async fn connect_tcp_once(
  timeout_ms : Int32,
  open : async () -> @socket.Tcp,
) -> TcpTransport raise TcpConnectError {
  let mut owned : @socket.Tcp? = None
  defer (if owned is Some(tcp) { tcp.close() })
  let tcp = @async.with_timeout(
    timeout_ms,
    async fn() {
      let tcp = open()
      owned = Some(tcp)
      if @async.is_being_cancelled() {
        @async.pause()
      }
      tcp
    },
    error=TcpConnectError::Timeout,
  ) catch {
    TcpConnectError::_ as err => raise err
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
