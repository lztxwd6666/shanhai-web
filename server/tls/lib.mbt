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
/// Release string reported by the loaded OpenSSL library, if available.
/// This is not the negotiated TLS protocol or an ABI compatibility check.
pub fn library_version() -> String? {
  let buf = Bytes::from_array(FixedArray::make(256, b'\x00'))
  let n = shanhai_tls_library_version(buf, 256)
  if n <= 0 {
    None
  } else {
    Some(@utf8.decode_lossy(buf[:n]))
  }
}

///|
#borrow(buf)
extern "C" fn shanhai_tls_library_version(buf : Bytes, len : Int32) -> Int32 = "shanhai_tls_library_version"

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
/// How the C binding loaded OpenSSL:
/// - `0`: loaded, and every required symbol resolved;
/// - `1`: no candidate library exists on this host;
/// - `2`: a library was found but a required symbol is missing.
///
/// Tests use `1` to skip when the library is simply not installed, while a
/// host whose library is present but unusable (status `2`) still fails: that
/// is an ABI problem, not an absent dependency.
pub fn load_status() -> Int32 {
  shanhai_tls_load()
}

///|
/// Check that the loaded provider can create a server context and apply the
/// default policy. Does not load credentials, negotiate TLS, or check an
/// OpenSSL release floor.
pub fn check_provider_policy() -> Unit raise TlsError {
  if !available() {
    raise TlsError::OpenSslUnavailable
  }
  if shanhai_tls_check_provider_policy() != 0 {
    raise TlsError::Protocol(last_error())
  }
}

///|
extern "C" fn shanhai_tls_check_provider_policy() -> Int32 = "shanhai_tls_check_provider_policy"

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
  /// A virtual host name is not a host, or is already registered.
  BadHost(String)
}

///|
/// A TLS server context: certificate chain plus private key.
pub struct Context {
  mut handle : Int64
  priv mut alpn_h2 : Bool
  priv mut client_ca : String?
  priv hosts : Array[(String, String, String)]
  priv retired : Array[Int64]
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
  { handle: ctx, alpn_h2: false, client_ca: None, hosts: [], retired: [], }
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
  for old in self.retired {
    shanhai_tls_ctx_free(old)
  }
  self.retired.clear()
}

///|
/// Atomically replace the server certificate and key while the listener keeps
/// running. A new context is built and fully validated (policy, ALPN, client
/// certificate policy, and every registered SNI host) before the current
/// handle is swapped; any failure leaves the old context serving unchanged.
/// Old contexts are retained until `close`, so established connections and
/// in-flight handshakes are not disturbed. Existing connections keep their
/// negotiated state; new connections use the replacement.
pub fn Context::reload(
  self : Context,
  cert_path : String,
  key_path : String,
) -> Unit raise TlsError {
  if self.handle == 0L {
    raise TlsError::Protocol("context is closed")
  }
  let fresh = Context::new(cert_path, key_path)
  let mut transferred = false
  defer (if !transferred { fresh.close() })
  if self.alpn_h2 {
    fresh.enable_h2()
  }
  match self.client_ca {
    Some(ca) => fresh.require_client_cert(ca_file=ca)
    None => ()
  }
  for item in self.hosts.copy() {
    let (host, cert, key) = item
    fresh.add_host(host, cert, key)
  }
  let old = self.handle
  let replacement = fresh.handle
  fresh.handle = 0L
  self.retired.push(old)
  self.handle = replacement
  transferred = true
}

///|
/// Register the certificate of one virtual host.
///
/// A client that sends this name in the TLS server-name extension gets this
/// certificate; every other name keeps the certificate of the context. The
/// name is matched exactly, with ASCII case folded and one trailing dot
/// ignored.
///
/// The name is reduced to a host identity first (`@http.normalize_host`), so
/// `ALT.LOCALHOST` and `alt.localhost` are one host, and a name that cannot be
/// a host (`user@x`) is refused with `BadHost`. A host that is already
/// registered is refused as well, and a certificate that cannot be loaded is
/// reported as `BadCredentials`.
///
/// The registration is per context and lasts as long as it: `close` frees the
/// registered certificates with the context, and a closed context accepts no
/// further host.
pub fn Context::add_host(
  self : Context,
  host : String,
  cert_path : String,
  key_path : String,
) -> Unit raise TlsError {
  if self.handle == 0L {
    raise TlsError::BadHost("context is closed")
  }
  let name = match @http.normalize_host(host) {
    Some(normalized) => normalized
    None => raise TlsError::BadHost("not a host name: " + host)
  }
  let name_bytes = @utf8.encode(name)
  let cert = @utf8.encode(cert_path)
  let key = @utf8.encode(key_path)
  let rc = shanhai_tls_ctx_add_host(
    self.handle,
    name_bytes,
    0,
    name_bytes.length(),
    cert,
    0,
    cert.length(),
    key,
    0,
    key.length(),
  )
  match rc {
    0 => self.hosts.push((name, cert_path, key_path))
    // The loaded OpenSSL has no server-name support.
    2 => raise TlsError::OpenSslUnavailable
    // The name is not a host, or it is already registered.
    3 => raise TlsError::BadHost("host already registered: " + name)
    _ => raise TlsError::BadCredentials(last_error())
  }
}

///|
/// Offer ALPN "h2" then "http/1.1" on every connection from this context.
///
/// ALPN is how a TLS client and server agree on HTTP/2 versus HTTP/1.1 before
/// the first application byte. A client without an ALPN offer uses HTTP/1.1.
/// A client offering only unsupported protocols receives a fatal
/// `no_application_protocol` alert (RFC 7301 §3.2).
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
  self.alpn_h2 = true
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
/// Whether the handshake carried a client certificate.
///
/// TLS 1.3 sends CertificateRequest but does not reliably abort an anonymous
/// client the way TLS 1.2 did, so a server that requires mutual TLS checks here
/// after the handshake and drops the connection itself.
pub fn Conn::has_peer_cert(self : Conn) -> Bool {
  shanhai_tls_conn_has_peer_cert(self.handle) == 1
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
  self.client_ca = Some(ca_file)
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
extern "C" fn shanhai_tls_load() -> Int32 = "shanhai_tls_load"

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
#borrow(host, cert, key)
extern "C" fn shanhai_tls_ctx_add_host(
  ctx : Int64,
  host : Bytes,
  host_off : Int32,
  host_len : Int32,
  cert : Bytes,
  cert_off : Int32,
  cert_len : Int32,
  key : Bytes,
  key_off : Int32,
  key_len : Int32,
) -> Int32 = "shanhai_tls_ctx_add_host"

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
/// The test's premise is that the host has a loadable OpenSSL: Linux CI has
/// OpenSSL 3, and the assertions below run there. The macOS runner ships only
/// LibreSSL, not OpenSSL 3, and has no Homebrew keg unless the CI install step
/// succeeds; a host where no candidate library loads skips here. A library
/// that is found but missing a required symbol (load status 2) is a real ABI
/// defect and still fails.
test "openssl loadable" {
  if load_status() == 1 {
    return
  }
  assert_true(available(), msg="OpenSSL not loadable on this host")
}
