///|
/// One owned raw socket and its negotiated TLS state. Ownership must be
/// either with one borrower or the idle pool, never both.
priv struct HttpsClientLease {
  raw : &@server.Transport
  handle : Int64
  protocol : VerifiedClientProtocol
  mut closed : Bool
}

///|
async fn HttpsClientLease::open(
  raw : &@server.Transport,
  hostname : String,
  ca_file : String,
) -> HttpsClientLease {
  let mut handed_off = false
  defer (if !handed_off { raw.close() })
  let (handle, protocol) = open_verified_client_tls(
    hostname,
    ca_file,
    write_wire=bytes => raw.write_all(bytes),
    read_wire=max_len => raw.read_some(max_len~),
    allow_h1=true,
  )
  handed_off = true
  { raw, handle, protocol, closed: false, }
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
    max_len => self.raw.read_some(max_len~),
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
    max_len => self.raw.read_some(max_len~),
    allow_unnotified_eof=self.protocol is H1,
  )
}
