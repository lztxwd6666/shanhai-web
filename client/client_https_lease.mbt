///|
/// One owned raw socket and its negotiated TLS state. Ownership must be
/// either with one borrower or the idle pool, never both.
priv struct HttpsClientLease {
  raw : &@server.Transport
  // Concrete transport retained only for direct leases.
  direct_tcp : @server.TcpTransport?
  handle : Int64
  read_wire : async (Int32) -> Bytes?
  protocol : VerifiedClientProtocol
  mut closed : Bool
  mut h2_session : H2Sequential?
  opened_at : Int64
}

///|
async fn HttpsClientLease::open(
  raw : &@server.Transport,
  hostname : String,
  ca_file : String,
  tunnel? : Url,
  proxy_authorization? : String,
  direct_tcp? : @server.TcpTransport,
) -> HttpsClientLease {
  let mut handed_off = false
  defer (if !handed_off { raw.close() })
  let mut pending = if tunnel is Some(origin) {
    establish_https2_tunnel(origin, raw, proxy_authorization?)
  } else {
    b""[:]
  }
  let read_wire : async (Int32) -> Bytes? = max_len => {
    if pending.is_empty() {
      raw.read_some(max_len~)
    } else {
      let size = pending.length().min(max_len)
      let chunk = pending[:size].to_owned()
      pending = pending[size:]
      Some(chunk)
    }
  }
  let (handle, protocol) = open_verified_client_tls(
    hostname,
    ca_file,
    write_wire=bytes => raw.write_all(bytes),
    read_wire~,
    allow_h1=true,
  )
  handed_off = true
  {
    raw,
    direct_tcp,
    handle,
    read_wire,
    protocol,
    closed: false,
    h2_session: None,
    opened_at: @async.now(),
  }
}

///|
/// Retain the concrete transport without a second owner or dial.
async fn HttpsClientLease::open_direct(
  raw : @server.TcpTransport,
  hostname : String,
  ca_file : String,
) -> HttpsClientLease {
  HttpsClientLease::open(raw, hostname, ca_file, direct_tcp=raw)
}

///|
#borrow(fd)
extern "C" fn verified_h1_socket_quiet(fd : @async_types.Fd) -> Int32 = "shanhai_h1_socket_quiet"

///|
/// Observe already-queued data/FIN without consuming bytes or yielding.
/// Returns 1 for quiet, 0 for queued data/EOF, and -1 when unavailable.
fn HttpsClientLease::direct_h1_socket_state(self : HttpsClientLease) -> Int32 {
  if !self.closed && self.direct_tcp is Some(tcp) {
    verified_h1_socket_quiet(tcp.tcp.fd())
  } else {
    -1
  }
}

///|
/// Inspect only already-buffered input; do not start or leave an SSL read.
fn HttpsClientLease::direct_h1_read_quiescent(self : HttpsClientLease) -> Bool {
  self.protocol is H1 && self.direct_read_quiescent()
}

///|
fn HttpsClientLease::direct_read_quiescent(self : HttpsClientLease) -> Bool {
  !self.closed &&
  self.direct_tcp is Some(tcp) &&
  tcp.pending.is_empty() &&
  verified_h1_read_quiescent(self.handle) == 1
}

///|
fn HttpsClientLease::close(self : HttpsClientLease) -> Unit {
  if !self.closed {
    self.closed = true
    verified_h2_free(self.handle)
    self.raw.close()
  }
}

///|
async fn HttpsClientLease::write(
  self : HttpsClientLease,
  bytes : Bytes,
  attempted_write? : Ref[Bool],
) -> Unit {
  guard !self.closed else { raise Http2GetOnceError::IoFailed }
  write_verified_client_tls(
    self.handle,
    bytes,
    data => {
      if attempted_write is Some(flag) {
        flag.val = true
      }
      self.raw.write_all(data)
    },
    self.read_wire,
  )
}

///|
async fn HttpsClientLease::read(
  self : HttpsClientLease,
  limit : Int32,
  require_close_notify~ : Bool = false,
) -> Bytes? {
  guard !self.closed else { raise Http2GetOnceError::IoFailed }
  read_verified_client_tls(
    self.handle,
    limit,
    data => self.raw.write_all(data),
    self.read_wire,
    allow_unnotified_eof=self.protocol is H1 && !require_close_notify,
  )
}
