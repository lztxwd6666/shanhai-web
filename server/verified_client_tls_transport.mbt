///|
/// Failure to establish a direct, verified outbound TLS byte stream.
#derive(Debug)
pub(all) suberror VerifiedClientTlsError {
  InvalidEndpoint
  InvalidDeadline
  Connect(TcpConnectError)
  Handshake
  Timeout
}

///|
/// A fresh outbound TLS connection using the standard async TLS client.
/// Intended for protocols requiring an HTTP/1 byte stream without an ALPN
/// offer. Owns both TLS and TCP; no unverified mode or plaintext fallback.
pub struct VerifiedClientTlsTransport {
  priv raw : TcpTransport
  priv tls : @coretls.Tls
  priv mut closed : Bool
}

///|
/// Dial a DNS hostname using system trust or an explicit PEM root, with
/// hostname verification and SNI. The deadline covers dial and handshake.
/// No ALPN negotiation is requested by the installed client provider.
pub async fn VerifiedClientTlsTransport::connect(
  host : StringView,
  port~ : UInt16,
  timeout_ms~ : Int32,
  ca_file? : String,
) -> VerifiedClientTlsTransport raise VerifiedClientTlsError {
  guard timeout_ms > 0 else { raise InvalidDeadline }
  guard port != 0 &&
    !host.contains(":") &&
    !host.has_prefix("[") &&
    @http.normalize_host(host) is Some(_) &&
    host.iter().any(c => (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')) &&
    ca_file != Some("") else {
    raise InvalidEndpoint
  }
  let trust = match ca_file {
    Some(path) => @coretls.CustomPemFile(path)
    None => @coretls.SystemRoot
  }
  let mut raw_owned : TcpTransport? = None
  let mut tls_owned : @coretls.Tls? = None
  defer {
    if tls_owned is Some(tls) {
      tls.close()
    }
    if raw_owned is Some(raw) {
      Transport::close(raw)
    }
  }
  let transport = @async.with_timeout(
    timeout_ms,
    async fn() {
      let raw = TcpTransport::connect_host(host, port~, timeout_ms~) catch {
        TcpConnectError::Timeout => raise VerifiedClientTlsError::Timeout
        err => raise VerifiedClientTlsError::Connect(err)
      }
      raw_owned = Some(raw)
      let tls = @coretls.Tls::client(
        raw.tcp,
        host=host.to_owned(),
        sni=true,
        trust~,
      ) catch {
        _ => {
          if @async.is_being_cancelled() {
            @async.pause()
          }
          raise VerifiedClientTlsError::Handshake
        }
      }
      tls_owned = Some(tls)
      { raw, tls, closed: false, }
    },
    error=VerifiedClientTlsError::Timeout,
  ) catch {
    VerifiedClientTlsError::_ as error => raise error
    _ => raise Handshake
  }
  if @async.is_being_cancelled() {
    @async.pause()
  }
  tls_owned = None
  raw_owned = None
  transport
}

///|
/// Perform orderly TLS shutdown. Call within the caller's operation deadline
/// and then release the connection with Transport::close.
pub async fn VerifiedClientTlsTransport::shutdown(
  self : VerifiedClientTlsTransport,
) -> Unit {
  if !self.closed {
    self.tls.shutdown()
  }
}

///|
pub impl Transport for VerifiedClientTlsTransport with fn read_some(
  self,
  max_len~,
) {
  guard !self.closed else { return None }
  guard max_len > 0 else { raise Failure("invalid TLS read limit") }
  let buf = FixedArray::make(max_len.min(16384), b'\x00')
  let read = self.tls.read_into(buf.mut_view())
  if read == 0 {
    None
  } else {
    Some(Bytes::from_array(buf)[:read].to_owned())
  }
}

///|
pub impl Transport for VerifiedClientTlsTransport with fn write_all(self, data) {
  guard !self.closed else { raise Failure("closed TLS transport") }
  self.tls.write(data)
  self.tls.flush_partial_data()
}

///|
pub impl Transport for VerifiedClientTlsTransport with fn close(self) {
  if !self.closed {
    self.closed = true
    self.tls.close()
    Transport::close(self.raw)
  }
}

///|
pub impl Transport for VerifiedClientTlsTransport with fn peer_addr(self) {
  Transport::peer_addr(self.raw)
}
