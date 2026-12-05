///|
/// QUIC transport and HTTP/3 framing over libquiche.
///
/// The transport — TLS 1.3 carried inside QUIC, packet number spaces, loss
/// recovery, congestion control — is quiche's; Shanhai owns the HTTP/3 request
/// and response mapping and the server integration. This is the same split as
/// TLS: OpenSSL handles the record layer, Shanhai owns the driver.
///
/// libquiche is resolved with `dlopen` at first use, so a host without it still
/// serves HTTP/1.x and HTTP/2, and the build needs no quiche headers.
pub fn available() -> Bool {
  sh_quic_available() == 1
}

///|
/// The last error from the binding.
pub fn last_error() -> String {
  let buf = Bytes::from_array(FixedArray::make(256, b'\x00'))
  let n = sh_quic_last_error(buf, 256)
  if n <= 0 {
    ""
  } else {
    @utf8.decode_lossy(buf[:n])
  }
}

///|
/// The linked quiche version.
pub fn version() -> String {
  let buf = Bytes::from_array(FixedArray::make(64, b'\x00'))
  let n = sh_quic_version(buf, 64)
  if n <= 0 {
    "unknown"
  } else {
    @utf8.decode_lossy(buf[:n])
  }
}

///|
/// QUIC errors.
#derive(Debug)
pub(all) suberror QuicError {
  /// libquiche could not be loaded.
  Unavailable
  /// The server config could not be built (certificate or key rejected).
  Config(String)
  /// A connection could not be created.
  Connect(String)
  /// The protocol layer failed.
  Protocol(String)
}

///|
/// A QUIC server config: certificates plus transport parameters.
pub struct Config {
  mut handle : Int64
}

///|
/// Build a server config from PEM files.
pub fn Config::new(
  cert_path~ : String,
  key_path~ : String,
  idle_ms~ : Int32 = 30_000,
  max_data~ : Int64 = 10L * 1024L * 1024L,
  max_streams~ : Int32 = 100,
) -> Config raise QuicError {
  if !available() {
    raise QuicError::Unavailable
  }
  let cert = @utf8.encode(cert_path)
  let key = @utf8.encode(key_path)
  let handle = sh_quic_config_new(
    cert,
    cert.length(),
    key,
    key.length(),
    idle_ms,
    max_data,
    max_streams,
  )
  if handle == 0L {
    raise QuicError::Config(last_error())
  }
  { handle, }
}

///|
pub fn Config::close(self : Config) -> Unit {
  if self.handle != 0L {
    sh_quic_config_free(self.handle)
    self.handle = 0L
  }
}

///|
/// A QUIC connection: one per peer.
pub struct Conn {
  mut handle : Int64
  /// The HTTP/3 layer, created once the handshake completes.
  mut h3 : Int64
  mut closed : Bool
}

///|
/// Accept a connection from its first packet.
///
/// `scid` is the connection id the server assigns (any unique bytes),
/// `odcid` the one the client used. `local`/`peer` are the UDP endpoints.
pub fn Conn::accept(
  config : Config,
  scid~ : BytesView,
  odcid~ : BytesView,
  local_host~ : String,
  local_port~ : Int32,
  peer_host~ : String,
  peer_port~ : Int32,
) -> Conn raise QuicError {
  let lh = @utf8.encode(local_host)
  let ph = @utf8.encode(peer_host)
  let handle = sh_quic_accept(
    config.handle,
    scid.to_owned(),
    scid.length(),
    odcid.to_owned(),
    odcid.length(),
    lh,
    lh.length(),
    local_port,
    ph,
    ph.length(),
    peer_port,
  )
  if handle == 0L {
    raise QuicError::Connect(last_error())
  }
  { handle, h3: 0L, closed: false, }
}

///|
/// Whether the HTTP/3 layer has been created.
pub fn Conn::h3_ready(self : Conn) -> Bool {
  self.h3 != 0L
}

///|
/// Create the HTTP/3 layer. Call after the handshake is established.
pub fn Conn::enable_h3(self : Conn) -> Unit raise QuicError {
  if self.h3 != 0L {
    return
  }
  let h3 = sh_h3_new(self.handle)
  if h3 == 0L {
    raise QuicError::Protocol(last_error())
  }
  self.h3 = h3
}

///|
pub fn Conn::is_established(self : Conn) -> Bool {
  sh_quic_conn_is_established(self.handle) == 1
}

///|
pub fn Conn::is_closed(self : Conn) -> Bool {
  sh_quic_conn_is_closed(self.handle) == 1
}

///|
pub fn Conn::is_timed_out(self : Conn) -> Bool {
  sh_quic_conn_is_timed_out(self.handle) == 1
}

///|
pub fn Conn::close(self : Conn) -> Unit {
  if self.closed {
    return
  }
  self.closed = true
  if self.h3 != 0L {
    sh_h3_free(self.h3)
    self.h3 = 0L
  }
  if self.handle != 0L {
    ignore(sh_quic_conn_close(self.handle, 1, 0L))
    sh_quic_conn_free(self.handle)
    self.handle = 0L
  }
}

///|
/// Feed one received UDP datagram. Returns the bytes consumed, or an error.
pub fn Conn::feed(
  self : Conn,
  data : BytesView,
  local_host~ : String,
  local_port~ : Int32,
  peer_host~ : String,
  peer_port~ : Int32,
) -> Unit raise QuicError {
  let lh = @utf8.encode(local_host)
  let ph = @utf8.encode(peer_host)
  let rc = sh_quic_conn_recv(
    self.handle,
    data.to_owned(),
    data.length(),
    lh,
    lh.length(),
    local_port,
    ph,
    ph.length(),
    peer_port,
  )
  if rc < 0 && rc != -1 && rc != -2 {
    // -1/-2 are DONE/BUFFER_TOO_SHORT and are not fatal for a UDP datagram that
    // belongs to another connection; anything else is a protocol failure.
    raise QuicError::Protocol(last_error())
  }
}

///|
/// Write one outgoing QUIC packet into `out`. Returns its length, or `None`
/// when there is nothing to send.
pub fn Conn::send_packet(self : Conn, out : Bytes) -> Int32? {
  let n = sh_quic_conn_send(self.handle, out, out.length())
  if n <= 0 {
    None
  } else {
    Some(n)
  }
}

///|
/// Nanoseconds until the next timer event, or `None` when there is no timer.
pub fn Conn::timeout_nanos(self : Conn) -> Int64? {
  let n = sh_quic_conn_timeout(self.handle)
  if n < 0L {
    None
  } else {
    Some(n)
  }
}

///|
/// Run the timer that expired.
pub fn Conn::on_timeout(self : Conn) -> Unit {
  sh_quic_conn_on_timeout(self.handle)
}

///|
/// One HTTP/3 event.
pub(all) enum Event {
  /// Request headers. `headers` are `(name, value)` pairs including the
  /// pseudo-headers (`:method`, `:path`, `:scheme`, `:authority`).
  Headers(stream_id~ : Int64, headers~ : Array[(String, String)])
  /// The stream has no more request body.
  Finished(stream_id~ : Int64)
  /// Body bytes are available; `read_body` returns them.
  Data(stream_id~ : Int64)
  /// The peer reset the stream.
  Reset(stream_id~ : Int64)
  /// The peer sent GOAWAY.
  Goaway(stream_id~ : Int64)
}

///|
/// Poll the next HTTP/3 event, or `None` when there is none.
pub fn Conn::next_event(self : Conn) -> Event? raise QuicError {
  if self.h3 == 0L {
    return None
  }
  let stream_out = FixedArray::make(1, 0UL)
  let headers_out = Bytes::from_array(FixedArray::make(65536, b'\x00'))
  let out_len = FixedArray::make(1, 0)
  let kind = sh_h3_poll(
    self.h3,
    self.handle,
    stream_out,
    headers_out,
    headers_out.length(),
    out_len,
  )
  if kind < 0 {
    if kind == -1 {
      return None
    }
    raise QuicError::Protocol(last_error())
  }
  let stream_id = stream_out[0].reinterpret_as_int64()
  let event = match kind {
    0 => {
      let headers = parse_flat_headers(headers_out[:out_len[0]])
      Event::Headers(stream_id~, headers~)
    }
    1 => Event::Data(stream_id~)
    2 => Event::Finished(stream_id~)
    4 => Event::Reset(stream_id~)
    _ => Event::Goaway(stream_id~)
  }
  Some(event)
}

///|
/// Read available request body bytes for a stream. `None` when none is ready.
pub fn Conn::read_body(self : Conn, stream_id : Int64) -> Bytes? {
  let out = Bytes::from_array(FixedArray::make(65536, b'\x00'))
  let n = sh_h3_recv_body(
    self.h3,
    self.handle,
    stream_id.reinterpret_as_uint64(),
    out,
    out.length(),
  )
  if n <= 0 {
    None
  } else {
    Some(out[:n].to_owned())
  }
}

///|
/// Send a response's headers. A body, if any, follows with `send_body`.
pub fn Conn::send_response(
  self : Conn,
  stream_id : Int64,
  headers : Array[(String, String)],
  fin~ : Bool,
) -> Unit raise QuicError {
  let flat = flatten_headers(headers)
  let rc = sh_h3_send_response(
    self.h3,
    self.handle,
    stream_id.reinterpret_as_uint64(),
    flat,
    flat.length(),
    fin,
  )
  if rc < 0 {
    raise QuicError::Protocol("send_response failed")
  }
}

///|
/// Send response body bytes. The last call passes `fin=true`.
pub fn Conn::send_body(
  self : Conn,
  stream_id : Int64,
  data : BytesView,
  fin~ : Bool,
) -> Unit raise QuicError {
  let rc = sh_h3_send_body(
    self.h3,
    self.handle,
    stream_id.reinterpret_as_uint64(),
    data.to_owned(),
    data.length(),
    fin,
  )
  if rc < 0 {
    raise QuicError::Protocol("send_body failed")
  }
}

///|
/// Parse `name\0value\0...` into pairs.
fn parse_flat_headers(flat : BytesView) -> Array[(String, String)] {
  let parts = []
  let mut start = 0
  let mut i = 0
  while i < flat.length() {
    if flat[i] == b'\x00' {
      parts.push(@utf8.decode_lossy(flat[start:i]))
      start = i + 1
    }
    i = i + 1
  }
  let out = []
  let mut j = 0
  while j + 1 < parts.length() {
    out.push((parts[j], parts[j + 1]))
    j = j + 2
  }
  out
}

///|
/// Flatten `(name, value)` pairs into `name\0value\0...`.
fn flatten_headers(headers : Array[(String, String)]) -> Bytes {
  let out = @buffer.Buffer()
  for pair in headers {
    let (name, value) = pair
    out.write_string_utf8(name)
    out.write_byte(0)
    out.write_string_utf8(value)
    out.write_byte(0)
  }
  out.to_bytes()
}

///|
/// A random connection id of `n` bytes.
pub fn random_cid(n : Int32) -> Bytes {
  match util_random(n) {
    Some(b) => b
    None => Bytes::from_array(FixedArray::make(n, b'\x00'))
  }
}

///|
/// Random bytes, or `None` when the platform cannot provide them. Wrapped so
/// this package does not import `util` for one call.
fn util_random(n : Int32) -> Bytes? {
  let out = Bytes::from_array(FixedArray::make(n, b'\x00'))
  if sh_quic_random_raw(out, n) == n {
    Some(out)
  } else {
    None
  }
}

///|

///|
/// Turn on quiche's internal logging (to stderr). Diagnostics only.
pub fn enable_debug_logging() -> Unit {
  sh_quic_enable_debug()
}

///|
extern "C" fn sh_quic_available() -> Int32 = "sh_quic_available"

///|
extern "C" fn sh_quic_enable_debug() -> Unit = "sh_quic_enable_debug"

///|
#borrow(buf)
extern "C" fn sh_quic_last_error(buf : Bytes, len : Int32) -> Int32 = "sh_quic_last_error"

///|
#borrow(buf)
extern "C" fn sh_quic_version(buf : Bytes, len : Int32) -> Int32 = "sh_quic_version"

///|
#borrow(out)
extern "C" fn sh_quic_random_raw(out : Bytes, n : Int32) -> Int32 = "sh_quic_random"

///|
#borrow(cert, key)
extern "C" fn sh_quic_config_new(
  cert : Bytes,
  cert_len : Int32,
  key : Bytes,
  key_len : Int32,
  idle_ms : Int32,
  max_data : Int64,
  max_streams : Int32,
) -> Int64 = "sh_quic_config_new"

///|
extern "C" fn sh_quic_config_free(config : Int64) -> Unit = "sh_quic_config_free"

///|
#borrow(scid, odcid, local_host, peer_host)
extern "C" fn sh_quic_accept(
  config : Int64,
  scid : Bytes,
  scid_len : Int32,
  odcid : Bytes,
  odcid_len : Int32,
  local_host : Bytes,
  local_host_len : Int32,
  local_port : Int32,
  peer_host : Bytes,
  peer_host_len : Int32,
  peer_port : Int32,
) -> Int64 = "sh_quic_accept"

///|
extern "C" fn sh_quic_conn_free(conn : Int64) -> Unit = "sh_quic_conn_free"

///|
extern "C" fn sh_quic_conn_is_established(conn : Int64) -> Int32 = "sh_quic_conn_is_established"

///|
extern "C" fn sh_quic_conn_is_closed(conn : Int64) -> Int32 = "sh_quic_conn_is_closed"

///|
extern "C" fn sh_quic_conn_is_timed_out(conn : Int64) -> Int32 = "sh_quic_conn_is_timed_out"

///|
extern "C" fn sh_quic_conn_close(
  conn : Int64,
  app : Int32,
  err : Int64,
) -> Int32 = "sh_quic_conn_close"

///|
#borrow(data, local_host, peer_host)
extern "C" fn sh_quic_conn_recv(
  conn : Int64,
  data : Bytes,
  len : Int32,
  local_host : Bytes,
  local_host_len : Int32,
  local_port : Int32,
  peer_host : Bytes,
  peer_host_len : Int32,
  peer_port : Int32,
) -> Int32 = "sh_quic_conn_recv"

///|
#borrow(out)
extern "C" fn sh_quic_conn_send(
  conn : Int64,
  out : Bytes,
  out_len : Int32,
) -> Int32 = "sh_quic_conn_send"

///|
extern "C" fn sh_quic_conn_timeout(conn : Int64) -> Int64 = "sh_quic_conn_timeout"

///|
extern "C" fn sh_quic_conn_on_timeout(conn : Int64) -> Unit = "sh_quic_conn_on_timeout"

///|
extern "C" fn sh_h3_new(conn : Int64) -> Int64 = "sh_h3_new"

///|
extern "C" fn sh_h3_free(h3 : Int64) -> Unit = "sh_h3_free"

///|
#borrow(out, stream_id, out_len)
extern "C" fn sh_h3_poll(
  h3 : Int64,
  conn : Int64,
  stream_id : FixedArray[UInt64],
  out : Bytes,
  cap : Int32,
  out_len : FixedArray[Int32],
) -> Int32 = "sh_h3_poll"

///|
#borrow(headers)
extern "C" fn sh_h3_send_response(
  h3 : Int64,
  conn : Int64,
  stream_id : UInt64,
  headers : Bytes,
  headers_len : Int32,
  fin : Bool,
) -> Int32 = "sh_h3_send_response"

///|
#borrow(body)
extern "C" fn sh_h3_send_body(
  h3 : Int64,
  conn : Int64,
  stream_id : UInt64,
  body : Bytes,
  len : Int32,
  fin : Bool,
) -> Int32 = "sh_h3_send_body"

///|
#borrow(out)
extern "C" fn sh_h3_recv_body(
  h3 : Int64,
  conn : Int64,
  stream_id : UInt64,
  out : Bytes,
  cap : Int32,
) -> Int32 = "sh_h3_recv_body"

///|
/// Whether libquiche is available on this host. QUIC is an optional transport,
/// so a test that needs it skips rather than fails when the library is absent;
/// the skip is visible in the `if` and the run still reports the test.
fn quic_present() -> Bool {
  available()
}

///|
test "libquiche is either loadable or absent" {
  // A host without libquiche is a supported deployment (HTTP/1.x and HTTP/2
  // still serve); set SHANHAI_QUICHE_LIB to point at a built libquiche.
  if quic_present() {
    assert_true(version().length() > 0)
  }
}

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

///|
test "flat headers round trip" {
  let pairs = [(":method", "GET"), ("host", "example.com")]
  let flat = flatten_headers(pairs)
  let parsed = parse_flat_headers(flat)
  assert_eq(parsed.length(), 2)
  assert_eq(parsed[0], (":method", "GET"))
  assert_eq(parsed[1], ("host", "example.com"))
}
