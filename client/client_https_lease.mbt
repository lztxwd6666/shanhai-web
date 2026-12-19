///|
/// One owned raw socket and its negotiated TLS state. Ownership must be
/// either with one borrower or the idle pool, never both.
priv struct HttpsClientLease {
  raw : &@server.Transport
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
    handle,
    read_wire,
    protocol,
    closed: false,
    h2_session: None,
    opened_at: @async.now(),
  }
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
) -> Bytes? {
  guard !self.closed else { raise Http2GetOnceError::IoFailed }
  read_verified_client_tls(
    self.handle,
    limit,
    data => self.raw.write_all(data),
    self.read_wire,
    allow_unnotified_eof=self.protocol is H1,
  )
}
