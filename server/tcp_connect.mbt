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
  /// Address resolution or the allowed connection attempt(s) failed.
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
/// address once by default. With `fallback_other_family=true`, a failed
/// connect to a DNS result can try at most one opposite-family address.
/// Numeric peers still get one attempt. The optional DNS selection refuses
/// unspecified/mapped-unspecified candidates; mapped IPv6 results cannot
/// trigger or satisfy an alternate-family attempt.
/// Both attempts share a single deadline and no application bytes are sent.
/// The caller owns the returned transport and its subsequent I/O.
pub async fn TcpTransport::connect_host_once(
  host : StringView,
  port~ : UInt16,
  timeout_ms~ : Int32,
  fallback_other_family~ : Bool = false,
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
    connect_concrete_candidates(
      peer,
      fallback=fallback_other_family && !numeric_tcp_host(host),
      protocol => @socket.Addr::resolve(host, port~, protocol~),
      candidate => @socket.Tcp::connect(candidate),
    )
  })
}

///|
fn numeric_tcp_host(host : StringView) -> Bool {
  try {
    ignore(@socket.IpAddr::parse(host))
    true
  } catch {
    _ => false
  }
}

///|
fn tcp_ipv4_mapped(ip : @socket.IpAddr) -> Bool {
  match ip {
    @socket.IpAddr::Ipv4(_) => false
    @socket.IpAddr::Ipv6(bytes, ..) =>
      bytes.length() == 16 &&
      bytes[:12] == b"\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\xff\xff"
  }
}

///|
fn require_concrete_peer(
  peer : @socket.Addr,
  strict_dns~ : Bool,
) -> Unit raise TcpConnectError {
  // Preserve the existing one-address guard exactly for default and literal
  // callers. The new DNS selection additionally rejects scoped and mapped
  // unspecified addresses before dialing either candidate.
  guard peer.ip != @socket.IpAddr::v4(0) &&
    peer.ip != @socket.IpAddr::v6(Bytes::make(16, 0)) else {
    raise BadEndpoint
  }
  if strict_dns && peer.ip is @socket.IpAddr::Ipv6(bytes, ..) {
    guard bytes != Bytes::make(16, 0) &&
      !(tcp_ipv4_mapped(peer.ip) && bytes[12:] == b"\x00\x00\x00\x00") else {
      raise BadEndpoint
    }
  }
}

///|
fn tcp_alternate_family(ip : @socket.IpAddr) -> @socket.IpProtocolPreference {
  match ip {
    @socket.IpAddr::Ipv4(_) => OnlyV6
    @socket.IpAddr::Ipv6(_, ..) => OnlyV4
  }
}

///|
/// Internal selection shared by the opt-in and existing one-address path.
/// Only a failed concrete TCP connect can resolve an alternate. The outer
/// connect_tcp_once owns one deadline across both resolutions and connects.
async fn[T] connect_concrete_candidates(
  first : @socket.Addr,
  fallback~ : Bool,
  resolve_other : async (@socket.IpProtocolPreference) -> @socket.Addr,
  connect : async (@socket.Addr) -> T,
) -> T {
  require_concrete_peer(first, strict_dns=fallback)
  if @async.is_being_cancelled() {
    @async.pause()
  }
  connect(first) catch {
    err => {
      // IPv4-mapped IPv6 is an effective IPv4 peer, not an independent
      // family. Keep a successful first result, but never redial it through
      // a differently represented alternate.
      guard fallback && !tcp_ipv4_mapped(first.ip) else { raise err }
      if @async.is_being_cancelled() {
        @async.pause()
      }
      let protocol = tcp_alternate_family(first.ip)
      let other = resolve_other(protocol)
      require_concrete_peer(other, strict_dns=true)
      // A resolver must supply the requested alternate family, never repeat
      // the original candidate (including a literal ignoring preference).
      let opposite = match (protocol, other.ip) {
        (OnlyV4, @socket.IpAddr::Ipv4(_))
        | (OnlyV6, @socket.IpAddr::Ipv6(_, ..)) => true
        _ => false
      }
      guard opposite && other.port == first.port && !tcp_ipv4_mapped(other.ip) else {
        raise err
      }
      if @async.is_being_cancelled() {
        @async.pause()
      }
      connect(other)
    }
  }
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
