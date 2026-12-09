///|
/// Server-side TLS for Shanhai.
///
/// Shanhai's own binding, built on OpenSSL memory BIOs: the handshake and
/// record layers are driven by explicit `feed`/`drain` calls instead of
/// blocking reads, which is what lets the async server pump them and what makes
/// the state machine testable against byte arrays.
///
/// OpenSSL is resolved at first use with `dlopen`; building Shanhai needs no
/// OpenSSL headers and linking needs no `-lssl`.
pub fn available() -> Bool {
  shanhai_tls_available() == 1
}

///|
/// The last error captured by the binding.
pub fn last_error() -> String {
  // The buffer must be the SAME object C writes into: `Bytes::from_array`
  // copies, so writing into a fresh copy and reading the original would read
  // zeroes.
  let buf = Bytes::from_array(FixedArray::make(256, b'\x00'))
  let n = shanhai_tls_last_error(buf, 256)
  if n <= 0 {
    ""
  } else {
    @utf8.decode_lossy(buf[:n])
  }
}

///|
/// TLS errors.
#derive(Debug)
pub(all) suberror TlsError {
  /// OpenSSL could not be loaded on this host.
  OpenSslUnavailable
  /// The certificate/key pair could not be used.
  BadCredentials(String)
  /// The handshake or record layer failed.
  Protocol(String)
}

///|
/// A TLS server context: certificate chain plus private key.
pub struct Context {
  mut handle : Int64
}

///|
/// Load a server context from PEM file paths.
///
/// The files are read by OpenSSL itself, so a missing or malformed file is
/// reported as `BadCredentials` with OpenSSL's own message.
///
/// Every context carries the default server policy: a TLS 1.2 minimum, a
/// forward-secret AEAD cipher list (no RC4/3DES/export/NULL suites), TLS 1.3
/// AEAD suites, and compression and renegotiation disabled. The policy is
/// applied at creation, so every connection from this context inherits it.
pub fn Context::new(
  cert_path : String,
  key_path : String,
) -> Context raise TlsError {
  if !available() {
    raise TlsError::OpenSslUnavailable
  }
  let cert = @utf8.encode(cert_path)
  let key = @utf8.encode(key_path)
  let ctx = shanhai_tls_ctx_new(cert, 0, cert.length(), key, 0, key.length())
  if ctx == 0L {
    raise TlsError::BadCredentials(last_error())
  }
  { handle: ctx, }
}

///|
/// The minimum protocol version the context accepts: `0x0303` (TLS 1.2), or
/// `0` when the loaded library cannot report it.
pub fn Context::min_version(self : Context) -> Int32 {
  if self.handle == 0L {
    0
  } else {
    shanhai_tls_ctx_min_version(self.handle)
  }
}

///|
pub fn Context::close(self : Context) -> Unit {
  if self.handle != 0L {
    shanhai_tls_ctx_free(self.handle)
    self.handle = 0L
  }
}

///|
/// Offer ALPN "h2" then "http/1.1" on every connection from this context.
///
/// ALPN is how a TLS client and server agree on HTTP/2 versus HTTP/1.1 before
/// the first application byte. A client that offers neither protocol gets
/// HTTP/1.1, which is what it expects when it does not implement ALPN at all.
///
/// Raises `TlsError::Protocol` when the loaded OpenSSL predates ALPN, so a
/// server can decide to keep serving HTTP/1.1 instead of failing to start.
pub fn Context::enable_h2(self : Context) -> Unit raise TlsError {
  if self.handle == 0L {
    raise TlsError::Protocol("context is closed")
  }
  if shanhai_tls_ctx_set_alpn_h2(self.handle) != 0 {
    raise TlsError::Protocol("ALPN is unavailable: " + last_error())
  }
}

///|
/// A second hostname and its certificate, for SNI.
pub(all) struct SniCert {
  name : String
  cert_path : String
  key_path : String
}

///|
pub fn SniCert::new(
  name~ : String,
  cert_path~ : String,
  key_path~ : String,
) -> SniCert {
  { name, cert_path, key_path, }
}

///|
/// Whether the handshake carried a client certificate.
///
/// TLS 1.3 sends CertificateRequest but does not always abort an anonymous
/// client the way TLS 1.2 did, so a server that requires mutual TLS checks here
/// after the handshake.
pub fn Conn::has_peer_cert(self : Conn) -> Bool {
  shanhai_tls_conn_has_peer_cert(self.handle) == 1
}

///|
/// The context's client-certificate verification mode, for a startup check.
///
/// 3 means "ask for a certificate and fail when none is sent"; 0 means the
/// server treats every client as anonymous. Exposed so a deployment can assert
/// that mutual TLS is actually on before it accepts a request.
pub fn Context::verify_mode(self : Context) -> Int32 {
  if self.handle == 0L {
    -1
  } else {
    shanhai_tls_ctx_verify_mode(self.handle)
  }
}

///|
/// Require a client certificate signed by the CA in `ca_file`.
///
/// A service that authenticates its callers by certificate (a service mesh, an
/// internal API) needs this; without it every client was anonymous. The
/// handshake fails when the client sends no certificate or one the CA did not
/// sign, so a handler only ever sees authenticated peers.
///
/// An empty `ca_file` keeps OpenSSL's default trust store.

///|
/// Answer for `name` with its own certificate.
///
/// A host serving several names (a shared box, a wildcard-less multi-tenant
/// deployment) needs a certificate per name; without SNI every client received
/// the one default certificate and the handshake failed for the others. The
/// client's requested name selects the entry at handshake time; an unknown name
/// falls back to the context's default certificate.
pub fn Context::add_sni_cert(
  self : Context,
  name~ : String,
  cert_path~ : String,
  key_path~ : String,
) -> Unit raise TlsError {
  if self.handle == 0L {
    raise TlsError::Protocol("context is closed")
  }
  let n = @utf8.encode(name)
  let c = @utf8.encode(cert_path)
  let k = @utf8.encode(key_path)
  let rc = shanhai_tls_ctx_add_sni(
    self.handle,
    n,
    0,
    n.length(),
    c,
    0,
    c.length(),
    k,
    0,
    k.length(),
  )
  if rc != 0 {
    raise TlsError::Protocol("cannot add SNI certificate: " + last_error())
  }
}

///|
pub fn Context::require_client_cert(
  self : Context,
  ca_file~ : String = "",
) -> Unit raise TlsError {
  if self.handle == 0L {
    raise TlsError::Protocol("context is closed")
  }
  let ca = @utf8.encode(ca_file)
  let rc = shanhai_tls_ctx_require_client_cert(self.handle, ca, 0, ca.length())
  if rc != 0 {
    raise TlsError::Protocol("client verification unavailable: " + last_error())
  }
}

///|
/// A TLS server connection over memory BIOs.
pub struct Conn {
  mut handle : Int64
  mut closed : Bool
}

///|
pub fn Conn::new(ctx : Context) -> Conn raise TlsError {
  let conn = shanhai_tls_conn_new(ctx.handle)
  if conn == 0L {
    raise TlsError::BadCredentials(last_error())
  }
  { handle: conn, closed: false, }
}

///|
/// Feed ciphertext received from the peer.
pub fn Conn::feed(self : Conn, data : BytesView) -> Unit raise TlsError {
  let n = shanhai_tls_feed(self.handle, data.to_owned(), 0, data.length())
  if n < 0 {
    raise TlsError::Protocol(last_error())
  }
}

///|
/// Drain ciphertext the TLS layer wants sent to the peer.
pub fn Conn::drain(self : Conn) -> Bytes {
  let out = @buffer.Buffer()
  for ;; {
    let pending = shanhai_tls_pending(self.handle)
    if pending <= 0 {
      break
    }
    let buf = Bytes::from_array(FixedArray::make(pending, b'\x00'))
    let n = shanhai_tls_drain(self.handle, buf, pending)
    if n <= 0 {
      break
    }
    out.write_bytesview(buf[:n])
  }
  out.to_bytes()
}

///|
/// The outcome of one handshake step.
#derive(Eq, Debug)
pub(all) enum Step {
  /// The handshake completed.
  Done
  /// Feed more ciphertext, then step again.
  NeedMore
  /// Drain and send ciphertext, then step again.
  NeedWrite
  /// The handshake failed; `last_error` says why.
  Failed
}

///|
pub fn Step::to_string(self : Step) -> String {
  match self {
    Done => "Done"
    NeedMore => "NeedMore"
    NeedWrite => "NeedWrite"
    Failed => "Failed"
  }
}

///|
pub fn Conn::handshake(self : Conn) -> Step {
  match shanhai_tls_handshake(self.handle) {
    0 => Step::Done
    2 => Step::NeedMore
    3 => Step::NeedWrite
    _ => Step::Failed
  }
}

///|
/// Read application data.
///
/// Returns `Some(bytes)` with 0..n plaintext bytes, `None` when the peer closed,
/// and raises when the record layer failed. `NeedMore`/`NeedWrite` are reported
/// as `Some(b"")` so the caller drains and feeds before trying again.
pub fn Conn::read_some(self : Conn, max_len : Int32) -> Bytes? raise TlsError {
  let buf = Bytes::from_array(FixedArray::make(max_len, b'\x00'))
  let n = shanhai_tls_read(self.handle, buf, max_len)
  if n >= 0 {
    return Some(buf[:n].to_owned())
  }
  match n {
    -1 | -2 => Some(b"")
    -3 => None
    _ => raise TlsError::Protocol(last_error())
  }
}

///|
/// Write application data. Returns how many plaintext bytes were accepted; the
/// caller drains ciphertext afterwards.
pub fn Conn::write_some(self : Conn, data : BytesView) -> Int32 raise TlsError {
  let n = shanhai_tls_write(self.handle, data.to_owned(), 0, data.length())
  if n >= 0 {
    n
  } else if n == -1 || n == -2 {
    0
  } else if n == -3 {
    raise TlsError::Protocol("connection closed")
  } else {
    raise TlsError::Protocol(last_error())
  }
}

///|
pub fn Conn::version(self : Conn) -> String {
  let buf = Bytes::from_array(FixedArray::make(32, b'\x00'))
  let n = shanhai_tls_version(self.handle, buf, 32)
  if n <= 0 {
    "unknown"
  } else {
    @utf8.decode_lossy(buf[:n])
  }
}

///|
/// The protocol the peer agreed to with ALPN (`"h2"`, `"http/1.1"`), or `None`
/// when no ALPN was negotiated.
///
/// Only meaningful after the handshake has completed.
pub fn Conn::alpn_selected(self : Conn) -> String? {
  let buf = Bytes::from_array(FixedArray::make(32, b'\x00'))
  let n = shanhai_tls_alpn_selected(self.handle, buf, 32)
  if n <= 0 {
    None
  } else {
    Some(@utf8.decode_lossy(buf[:n]))
  }
}

///|
/// Send `close_notify` and free the connection.
///
/// RFC 8446 §6.1 / RFC 5246 §7.2.1: a clean TLS close is a `close_notify`
/// alert the peer can read as end-of-data, which is what distinguishes it from
/// a truncation attack. `SSL_shutdown` only queues the alert in the memory BIO;
/// freeing the handle right after would discard the ciphertext, so the caller
/// must drain it. `TlsTransport` does exactly that before calling this.
pub fn Conn::close(self : Conn) -> Unit {
  if !self.closed && self.handle != 0L {
    self.closed = true
    ignore(shanhai_tls_shutdown(self.handle))
    shanhai_tls_conn_free(self.handle)
    self.handle = 0L
  }
}

///|
/// Begin the close handshake without freeing the handle.
///
/// Returns `true` when `close_notify` has been queued (the caller drains it),
/// `false` when the connection is already closed or the alert could not be
/// queued. The handle stays usable only for `drain`; `close` frees it.
pub fn Conn::shutdown(self : Conn) -> Bool {
  if self.closed || self.handle == 0L {
    return false
  }
  shanhai_tls_shutdown(self.handle) >= 0
}

///|
extern "C" fn shanhai_tls_available() -> Int32 = "shanhai_tls_available"

///|
#borrow(buf)
extern "C" fn shanhai_tls_last_error(buf : Bytes, len : Int32) -> Int32 = "shanhai_tls_last_error"

///|
#borrow(cert, key)
extern "C" fn shanhai_tls_ctx_new(
  cert : Bytes,
  cert_off : Int32,
  cert_len : Int32,
  key : Bytes,
  key_off : Int32,
  key_len : Int32,
) -> Int64 = "shanhai_tls_ctx_new"

///|
extern "C" fn shanhai_tls_ctx_free(ctx : Int64) = "shanhai_tls_ctx_free"

///|
extern "C" fn shanhai_tls_ctx_min_version(ctx : Int64) -> Int32 = "shanhai_tls_ctx_min_version"

///|
extern "C" fn shanhai_tls_conn_new(ctx : Int64) -> Int64 = "shanhai_tls_conn_new"

///|
extern "C" fn shanhai_tls_conn_free(conn : Int64) = "shanhai_tls_conn_free"

///|
#borrow(data)
extern "C" fn shanhai_tls_feed(
  conn : Int64,
  data : Bytes,
  offset : Int32,
  len : Int32,
) -> Int32 = "shanhai_tls_feed"

///|
#borrow(buf)
extern "C" fn shanhai_tls_drain(
  conn : Int64,
  buf : Bytes,
  len : Int32,
) -> Int32 = "shanhai_tls_drain"

///|
extern "C" fn shanhai_tls_pending(conn : Int64) -> Int32 = "shanhai_tls_pending"

///|
extern "C" fn shanhai_tls_handshake(conn : Int64) -> Int32 = "shanhai_tls_handshake"

///|
#borrow(buf)
extern "C" fn shanhai_tls_read(conn : Int64, buf : Bytes, len : Int32) -> Int32 = "shanhai_tls_read"

///|
#borrow(data)
extern "C" fn shanhai_tls_write(
  conn : Int64,
  data : Bytes,
  offset : Int32,
  len : Int32,
) -> Int32 = "shanhai_tls_write"

///|
extern "C" fn shanhai_tls_shutdown(conn : Int64) -> Int32 = "shanhai_tls_shutdown"

///|
#borrow(buf)
extern "C" fn shanhai_tls_version(
  conn : Int64,
  buf : Bytes,
  len : Int32,
) -> Int32 = "shanhai_tls_version"

///|
extern "C" fn shanhai_tls_ctx_set_alpn_h2(ctx : Int64) -> Int32 = "shanhai_tls_ctx_set_alpn_h2"

///|
#borrow(name, cert, key)
extern "C" fn shanhai_tls_ctx_add_sni(
  ctx : Int64,
  name : Bytes,
  name_off : Int32,
  name_len : Int32,
  cert : Bytes,
  cert_off : Int32,
  cert_len : Int32,
  key : Bytes,
  key_off : Int32,
  key_len : Int32,
) -> Int32 = "shanhai_tls_ctx_add_sni"

///|
extern "C" fn shanhai_tls_ctx_verify_mode(ctx : Int64) -> Int32 = "shanhai_tls_ctx_verify_mode"

///|
extern "C" fn shanhai_tls_conn_has_peer_cert(conn : Int64) -> Int32 = "shanhai_tls_conn_has_peer_cert"

///|
#borrow(ca)
extern "C" fn shanhai_tls_ctx_require_client_cert(
  ctx : Int64,
  ca : Bytes,
  ca_off : Int32,
  ca_len : Int32,
) -> Int32 = "shanhai_tls_ctx_require_client_cert"

///|
#borrow(buf)
extern "C" fn shanhai_tls_alpn_selected(
  conn : Int64,
  buf : Bytes,
  len : Int32,
) -> Int32 = "shanhai_tls_alpn_selected"

///|
test "openssl loadable" {
  assert_true(available(), msg="OpenSSL not loadable on this host")
}
