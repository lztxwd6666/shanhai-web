///|
/// Send a datagram on a socket the caller owns. Returns the bytes sent, or
/// `None` when the send failed.
pub fn send_to(
  fd : UInt64,
  data : BytesView,
  host~ : String,
  port~ : Int32,
) -> Int32? {
  let h = @utf8.encode(host)
  let n = sh_quic_send_to(
    fd,
    data.to_owned(),
    data.length(),
    h,
    h.length(),
    port,
  )
  if n > 0 {
    Some(n)
  } else {
    None
  }
}

///|
#borrow(data, host)
extern "C" fn sh_quic_send_to(
  fd : UInt64,
  data : Bytes,
  len : Int32,
  host : Bytes,
  host_len : Int32,
  port : Int32,
) -> Int32 = "sh_quic_send_to"

///|
/// A UDP socket the QUIC layer owns, so it can both receive and send.
pub struct UdpServer {
  mut handle : Int64
  port : Int32
}

///|
/// Bind a UDP socket on `host:port`. Port 0 asks the OS for one.
pub fn UdpServer::bind(
  host~ : String,
  port~ : Int32,
) -> UdpServer raise QuicError {
  if !available() {
    raise QuicError::Unavailable
  }
  let h = @utf8.encode(host)
  let handle = sh_quic_udp_bind(h, h.length(), port)
  if handle == 0L {
    raise QuicError::Connect(last_error())
  }
  { handle, port: sh_quic_udp_port(handle), }
}

///|
/// The bound port (useful when `bind` was given port 0).
pub fn UdpServer::port(self : UdpServer) -> Int32 {
  self.port
}

///|
/// Receive one datagram. Returns `(bytes, peer_host, peer_port)`.
pub fn UdpServer::recv(
  self : UdpServer,
) -> (Bytes, String, Int32) raise QuicError {
  let buf = Bytes::from_array(FixedArray::make(65535, b'\x00'))
  let host_out = Bytes::from_array(FixedArray::make(64, b'\x00'))
  let peer_port = FixedArray::make(1, 0)
  let n = sh_quic_udp_recv(
    self.handle,
    buf,
    buf.length(),
    host_out,
    64,
    peer_port,
  )
  if n < 0 {
    raise QuicError::Protocol("udp recv failed")
  }
  if n == 0 {
    // Non-blocking socket with nothing waiting. The caller yields and runs QUIC
    // timers rather than blocking the single-threaded runtime.
    return (b"", "", 0)
  }
  (buf[:n].to_owned(), decode_cstr(host_out), peer_port[0])
}

///|
/// Receive one datagram together with the peer's raw `sockaddr` bytes.
///
/// QUIC path matching compares addresses exactly, so the peer address is kept
/// in the same form `accept` used rather than round-tripped through text.
pub fn UdpServer::recv_raw(self : UdpServer) -> (Bytes, Bytes) raise QuicError {
  let buf = Bytes::from_array(FixedArray::make(65535, b'\x00'))
  let peer = Bytes::from_array(FixedArray::make(128, b'\x00'))
  let peer_len = FixedArray::make(1, 0)
  let n = sh_quic_udp_recv_raw(
    self.handle,
    buf,
    buf.length(),
    peer,
    128,
    peer_len,
  )
  if n < 0 {
    raise QuicError::Protocol("udp recv failed")
  }
  if n == 0 {
    return (b"", b"")
  }
  (buf[:n].to_owned(), peer[:peer_len[0]].to_owned())
}

///|
/// Send to a peer given its raw `sockaddr` bytes.
pub fn UdpServer::send_raw(
  self : UdpServer,
  data : BytesView,
  peer : Bytes,
) -> Unit {
  ignore(
    sh_quic_udp_send_raw(
      self.handle,
      data.to_owned(),
      data.length(),
      peer,
      peer.length(),
    ),
  )
}

///|
/// Accept a connection using the server's bound address and the peer's raw
/// `sockaddr` bytes.
pub fn Conn::accept_raw(
  config : Config,
  scid~ : BytesView,
  odcid~ : BytesView,
  server : UdpServer,
  peer : Bytes,
) -> Conn raise QuicError {
  let handle = sh_quic_accept_raw(
    config.handle,
    scid.to_owned(),
    scid.length(),
    odcid.to_owned(),
    odcid.length(),
    server.handle,
    peer,
    peer.length(),
  )
  if handle == 0L {
    raise QuicError::Connect(last_error())
  }
  { handle, h3: 0L, closed: false, }
}

///|
/// Feed a datagram using the server's bound address and the peer's raw
/// `sockaddr` bytes.
pub fn Conn::feed_raw(
  self : Conn,
  data : BytesView,
  server : UdpServer,
  peer : Bytes,
) -> Int32 {
  sh_quic_conn_recv_raw(
    self.handle,
    data.to_owned(),
    data.length(),
    server.handle,
    peer,
    peer.length(),
  )
}

///|
#borrow(buf, peer_out, peer_len_out)
extern "C" fn sh_quic_udp_recv_raw(
  srv : Int64,
  buf : Bytes,
  len : Int32,
  peer_out : Bytes,
  peer_cap : Int32,
  peer_len_out : FixedArray[Int32],
) -> Int32 = "sh_quic_udp_recv_raw"

///|
#borrow(data, peer)
extern "C" fn sh_quic_udp_send_raw(
  srv : Int64,
  data : Bytes,
  len : Int32,
  peer : Bytes,
  peer_len : Int32,
) -> Int32 = "sh_quic_udp_send_raw"

///|
#borrow(scid, odcid, peer)
extern "C" fn sh_quic_accept_raw(
  config : Int64,
  scid : Bytes,
  scid_len : Int32,
  odcid : Bytes,
  odcid_len : Int32,
  srv : Int64,
  peer : Bytes,
  peer_len : Int32,
) -> Int64 = "sh_quic_accept_raw"

///|
#borrow(data, peer)
extern "C" fn sh_quic_conn_recv_raw(
  conn : Int64,
  data : Bytes,
  len : Int32,
  srv : Int64,
  peer : Bytes,
  peer_len : Int32,
) -> Int32 = "sh_quic_conn_recv_raw"

///|
/// Send one datagram to a peer.
pub fn UdpServer::send(
  self : UdpServer,
  data : BytesView,
  host~ : String,
  port~ : Int32,
) -> Unit raise QuicError {
  let h = @utf8.encode(host)
  let n = sh_quic_udp_send(
    self.handle,
    data.to_owned(),
    data.length(),
    h,
    h.length(),
    port,
  )
  if n < 0 {
    raise QuicError::Protocol("udp send failed")
  }
}

///|
pub fn UdpServer::close(self : UdpServer) -> Unit {
  if self.handle != 0L {
    sh_quic_udp_close(self.handle)
    self.handle = 0L
  }
}

///|
fn decode_cstr(buf : Bytes) -> String {
  let mut i = 0
  while i < buf.length() && buf[i] != b'\x00' {
    i = i + 1
  }
  @utf8.decode_lossy(buf[:i])
}

///|
/// Bind and receive/send signatures.
#borrow(host)
extern "C" fn sh_quic_udp_bind(
  host : Bytes,
  host_len : Int32,
  port : Int32,
) -> Int64 = "sh_quic_udp_bind"

///|
extern "C" fn sh_quic_udp_port(srv : Int64) -> Int32 = "sh_quic_udp_port"

///|
#borrow(buf, host_out, peer_port)
extern "C" fn sh_quic_udp_recv(
  srv : Int64,
  buf : Bytes,
  len : Int32,
  host_out : Bytes,
  host_cap : Int32,
  peer_port : FixedArray[Int32],
) -> Int32 = "sh_quic_udp_recv"

///|
#borrow(data, host)
extern "C" fn sh_quic_udp_send(
  srv : Int64,
  data : Bytes,
  len : Int32,
  host : Bytes,
  host_len : Int32,
  port : Int32,
) -> Int32 = "sh_quic_udp_send"

///|
extern "C" fn sh_quic_udp_close(srv : Int64) -> Unit = "sh_quic_udp_close"
