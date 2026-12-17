///|
/// A PostgreSQL connection over the async socket.
///
/// The protocol is message-oriented: one length-prefixed message in, one out.
/// This layer owns the socket and the receive buffer; `protocol.mbt` owns the
/// framing and `auth.mbt` owns the credentials exchange, so each is tested on
/// its own.
pub struct Conn {
  socket : @socket.Tcp
  /// Present when the connection was upgraded with SSLRequest. Reads and
  /// writes go through it; the raw socket is retained only to close the fd.
  tls : @tls.Tls?
  mut buffer : @buffer.Buffer
  /// Offset of the first unread byte; advancing it avoids copying the rest of
  /// the buffer after every message (which made a large result quadratic).
  mut pos : Int32
  /// `I` idle, `T` in a transaction, `E` a failed transaction.
  mut status : Byte
  /// Monotonic savepoint suffix; a nested transaction reuses none.
  mut savepoint_seq : Int32
  mut closed : Bool
  priv mut borrower : Pool?
  priv mut busy : Bool
  priv mut pooled : Bool
  priv mut prepared_seq : UInt64
}

///|
/// How to negotiate transport encryption.
#derive(Eq, Debug)
pub(all) enum SslMode {
  /// No SSLRequest; the connection is plaintext.
  Disable
  /// Request TLS, but continue in plaintext when the server refuses.
  Prefer
  /// Require TLS but do not verify the certificate chain.
  Require
  /// Require TLS and verify the certificate and host name.
  VerifyFull
}

///|
/// Connect and complete authentication.
///
/// `password` may be empty for a server that trusts the local peer, and is used
/// for MD5 or SCRAM-SHA-256 depending on what the server asks for.
///
/// `ssl_mode` controls the SSLRequest upgrade. `Prefer` is the default because
/// it keeps local development working; a production deployment that sends
/// credentials over a network should use `VerifyFull`. A positive
/// `connect_timeout_ms` covers socket setup, TLS and authentication together.
/// `require_channel_binding` requires VerifyFull and SCRAM-SHA-256-PLUS.
/// It never falls back to unbound or unauthenticated startup.
pub async fn Conn::connect(
  host~ : String = "127.0.0.1",
  port~ : UInt16 = 5432,
  user~ : String,
  password~ : String,
  database~ : String,
  statement_timeout_ms~ : Int32 = 30_000,
  ssl_mode~ : SslMode = Prefer,
  root_cert? : String,
  connect_timeout_ms~ : Int32 = 30_000,
  require_channel_binding~ : Bool = false,
) -> Conn raise PgError {
  guard connect_timeout_ms > 0 else {
    raise Invalid("connect_timeout_ms must be positive")
  }
  guard !require_channel_binding || ssl_mode == VerifyFull else {
    raise Invalid("channel_binding_requires_verify_full")
  }
  @async.with_timeout(
    connect_timeout_ms,
    async fn() {
      open_connection(
        host, port, user, password, database, statement_timeout_ms, ssl_mode, root_cert,
        require_channel_binding,
      )
    },
    error=PgError::Io("connection timed out"),
  ) catch {
    PgError::_ as err => raise err
    _ => raise Io("cannot connect to \{host}:\{port}")
  }
}

///|
async fn open_connection(
  host : String,
  port : UInt16,
  user : String,
  password : String,
  database : String,
  statement_timeout_ms : Int32,
  ssl_mode : SslMode,
  root_cert : String?,
  require_channel_binding : Bool,
) -> Conn raise PgError {
  let socket = @socket.Tcp::connect_to_host(host, port~) catch {
    _ => raise Io("cannot connect to \{host}:\{port}")
  }
  let mut tls : @tls.Tls? = None
  // The socket exists before a Conn does. Close on refusal, timeout or
  // cancellation throughout negotiation, in TLS-before-transport order.
  let mut ready = false
  defer (if !ready {
    if tls is Some(session) {
      session.close()
    }
    socket.close()
  })
  if ssl_mode != Disable {
    // SSLRequest: an 8-byte message with protocol code 80877103 and no body.
    let request = b"\x00\x00\x00\x08\x04\xd2\x16\x2f"
    socket.write(request) catch {
      _ => raise Io("cannot send SSLRequest")
    }
    let reply = socket.read() catch { _ => raise Io("cannot read SSL reply") }
    let accepted = match reply {
      None => raise Io("server closed during SSL negotiation")
      Some(bytes) =>
        match bytes {
          [b'S'] => true
          [b'N'] => false
          _ => raise Protocol("expected a single SSL negotiation reply")
        }
    }
    if accepted {
      let trust = match ssl_mode {
        VerifyFull =>
          match root_cert {
            Some(pem) => @tls.CustomPemFile(pem)
            None => @tls.SystemRoot
          }
        _ => @tls.NoVerification
      }
      tls = Some(
        @tls.Tls::client(
          socket,
          host~,
          sni=true,
          require_shutdown=false,
          trust~,
        ) catch {
          _ => raise Io("TLS handshake failed")
        },
      )
    } else if ssl_mode == Require || ssl_mode == VerifyFull {
      raise Io("server refused TLS")
    }
  }
  let conn : Conn = {
    socket,
    tls,
    buffer: @buffer.Buffer(),
    pos: 0,
    status: b'I',
    savepoint_seq: 0,
    closed: false,
    borrower: None,
    busy: false,
    pooled: false,
    prepared_seq: 0UL,
  }
  // `statement_timeout` is enforced by the server, so a runaway query is
  // cancelled even if the client stops reading. Setting it in the startup
  // packet avoids a separate round trip on every connection.
  let options = if statement_timeout_ms > 0 {
    "-c statement_timeout=\{statement_timeout_ms}"
  } else {
    ""
  }
  let startup = encode_startup([
    ("user", user),
    ("database", database),
    ("client_encoding", "UTF8"),
    ("application_name", "shanhai"),
    ("options", options),
  ])
  let binding = if require_channel_binding {
    guard tls is Some(session) else { raise Auth("tls_binding_unavailable") }
    let bytes = session.server_endpoint_channel_binding() catch {
      _ => raise Auth("tls_binding_unavailable")
    }
    guard !bytes.is_empty() else { raise Auth("tls_binding_unavailable") }
    Some(bytes)
  } else {
    None
  }
  conn.send_raw(startup)
  conn.authenticate(user, password, binding)
  ready = true
  conn
}

///|
pub fn Conn::close(self : Conn) -> Unit {
  if !self.closed {
    self.closed = true
    match self.tls {
      Some(tls) => tls.close()
      None => ()
    }
    @socket.Tcp::close(self.socket)
  }
}

///|
async fn Conn::send_raw(self : Conn, data : Bytes) -> Unit raise PgError {
  match self.tls {
    Some(tls) => tls.write(data) catch { _ => raise Io("write failed") }
    None => self.socket.write(data) catch { _ => raise Io("write failed") }
  }
}

///|
/// Read until one complete backend message is buffered, then return it.
async fn Conn::read_message(self : Conn) -> Message raise PgError {
  for ;; {
    if self.buffered_message() is Some(message) {
      return message
    }
    let chunk = match self.tls {
      Some(tls) => tls.read() catch { _ => raise Io("read failed") }
      None => self.socket.read() catch { _ => raise Io("read failed") }
    }
    match chunk {
      None => raise Io("server closed the connection")
      Some(data) => self.buffer.write_bytesview(data)
    }
  }
}

///|
/// Inspect the current storage without making an immutable snapshot of
/// every partial prefix or every neighboring row. Only a complete payload
/// is copied out, before mutating or compacting the receive buffer.
fn Conn::buffered_message(self : Conn) -> Message? raise PgError {
  let data = self.buffer.view()[self.pos:]
  guard data.length() >= 5 else { return None }
  let size = frame_size(data[1], data[2], data[3], data[4])
  guard data.length() >= size else { return None }
  let message = { kind: data[0], payload: Bytes::from_array(data[5:size]), }
  self.pos = self.pos + size
  if self.pos == self.buffer.length() {
    // Do not retain the allocation of an unusually large result in a pool.
    if self.pos > 65536 {
      self.buffer = @buffer.Buffer()
    } else {
      self.buffer.reset()
    }
    self.pos = 0
  } else if self.pos > 16384 && self.pos > self.buffer.length() - self.pos {
    self.buffer = @buffer.from_array(self.buffer.view()[self.pos:])
    self.pos = 0
  }
  Some(message)
}

///|
/// Drive the authentication exchange the server asks for.
async fn Conn::authenticate(
  self : Conn,
  user : String,
  password : String,
  binding : Bytes?,
) -> Unit raise PgError {
  let mut plus_verified = false
  let mut scram : ScramState = Start
  for ;; {
    let message = self.read_message()
    match message.kind {
      b'R' => {
        // Authentication request: a 4-byte code, then scheme-specific data.
        guard message.payload.length() >= 4 else {
          raise Protocol("short authentication request")
        }
        let code = read_i32(message.payload, 0)
        if binding is Some(_) &&
          !(code == 10 ||
          code == 11 ||
          code == 12 ||
          (code == 0 && plus_verified)) {
          raise Auth("scram_plus_required")
        }
        match code {
          0 => () // AuthenticationOk
          3 => {
            // CleartextPassword.
            let payload = @buffer.Buffer()
            payload.write_string_utf8(password)
            payload.write_byte(0)
            self.send(b'p', payload.to_bytes())
          }
          5 => {
            // MD5Password: 4-byte salt follows the code.
            if message.payload.length() < 8 {
              raise Protocol("MD5 auth request without a salt")
            }
            let salt = message.payload[4:8]
            let response = md5_password(user, password, salt)
            let payload = @buffer.Buffer()
            payload.write_string_utf8(response)
            payload.write_byte(0)
            self.send(b'p', payload.to_bytes())
          }
          10 => {
            // SASL: a NUL-terminated list of mechanism names.
            let mechanisms = @utf8.decode_lossy(message.payload[4:])
            let mechanism = scram_mechanism(mechanisms, binding is Some(_))
            let nonce = match @util.random_token(24) {
              Some(n) => n
              None => raise Auth("no entropy source for the SCRAM nonce")
            }
            let first = if binding is Some(_) {
              let bare = "n=,r=" + nonce
              { bare, message: scram_plus_header + bare, }
            } else {
              scram_client_first(nonce, user)
            }
            let payload = @buffer.Buffer()
            payload.write_string_utf8(mechanism)
            payload.write_byte(0)
            payload.write_byte((first.message.length() >> 24).to_byte())
            payload.write_byte((first.message.length() >> 16).to_byte())
            payload.write_byte((first.message.length() >> 8).to_byte())
            payload.write_byte(first.message.length().to_byte())
            payload.write_string_utf8(first.message)
            let out = payload.to_bytes()
            self.send(b'p', out)
            scram = FirstSent(first, nonce)
          }
          11 =>
            // SASLContinue: the server-first message.
            match scram {
              FirstSent(first, nonce) => {
                // The payload begins with the 4-byte auth code; the SCRAM
                // message itself starts after it.
                let raw = @utf8.decode_lossy(message.payload[4:])
                // A server rejects a bad password by sending `e=<reason>` in
                // place of the server-first fields; report it as an auth
                // failure, not a malformed message.
                if raw.has_prefix("e=") {
                  raise Auth("server rejected SCRAM: " + raw[2:].to_owned())
                }
                let server_first = parse_scram_server_first(raw) catch {
                  _ => raise Auth("server rejected SCRAM")
                }
                let finish = if binding is Some(bytes) {
                  guard server_first.nonce.has_prefix(nonce) &&
                    server_first.nonce.length() > nonce.length() else {
                    raise Auth("invalid_scram_server_nonce")
                  }
                  scram_plus_final(password, first, server_first, bytes)
                } else {
                  scram_client_final(password, first, server_first)
                }
                let payload = @buffer.Buffer()
                payload.write_string_utf8(finish.message)
                self.send(b'p', payload.to_bytes())
                scram = FinalSent(finish)
              }
              _ => raise Auth("SASLContinue in an unexpected state")
            }
          12 =>
            // SASLFinal: verify the server's signature, which proves the server
            // also knew the password.
            match scram {
              FinalSent(finish) => {
                // Strip the 4-byte auth code, as in SASLContinue.
                let signature = parse_scram_server_final(
                  @utf8.decode_lossy(message.payload[4:]),
                )
                guard signature == finish.server_signature else {
                  raise Auth("server SCRAM signature did not verify")
                }
                plus_verified = binding is Some(_)
                scram = Start
              }
              _ => raise Auth("SASLFinal in an unexpected state")
            }
          other => raise Auth("unsupported authentication method \{other}")
        }
      }
      b'E' => {
        let err = parse_error(message.payload)
        raise Server(code=err.code, message=err.message)
      }
      b'Z' => {
        guard binding is None || plus_verified else {
          raise Auth("scram_plus_required")
        }
        self.status = checked_status(message.payload)
        return
      }
      // ParameterStatus, BackendKeyData, NoticeResponse: nothing to do.
      _ => ()
    }
  }
}

///|
priv enum ScramState {
  Start
  FirstSent(ScramFirst, String)
  FinalSent(ScramFinish)
}

///|
/// Send a typed message.
async fn Conn::send(
  self : Conn,
  kind : Byte,
  payload : Bytes,
) -> Unit raise PgError {
  let out = @buffer.Buffer()
  encode_message(out, kind, payload)
  self.send_raw(out.to_bytes())
}

///|
/// The trailing count in a `CommandComplete` tag; 0 for tags without one.
fn parse_command_count(tag : String) -> Int32 {
  // The tag is NUL-terminated on the wire; drop the NUL before splitting.
  let clean = match tag.find("\u{0}") {
    Some(i) => tag[:i]
    None => tag
  }
  let parts = clean.split(" ").collect()
  if parts.length() == 0 {
    return 0
  }
  @string.parse_int(parts[parts.length() - 1]) catch {
    _ => 0
  }
}

///|
/// Convert a text row and its field metadata into a `Row`, mapping the common
/// OIDs to typed values and leaving everything else as text.
fn row_of(fields : Array[Field], cells : Array[String?]) -> @db.Row {
  let names = []
  let values = []
  for i in 0..<cells.length() {
    let field = fields[i]
    names.push(field.name)
    values.push(value_of(field.type_oid, cells[i]))
  }
  @db.Row::new(names, values)
}

///|
/// Map one text cell to a `Value` using the column's OID.
fn value_of(type_oid : Int32, cell : String?) -> @db.Value {
  match cell {
    None => @db.Null
    Some(text) =>
      match type_oid {
        16 => // bool: the portable Value model has no bool variant
          if text == "t" {
            @db.Integer(1L)
          } else if text == "f" {
            @db.Integer(0L)
          } else {
            @db.Text(text)
          }
        20 | 21 | 23 => int_value(text) // int8, int2, int4
        700 | 701 => double_value(text) // float4, float8
        17 =>
          match decode_bytea(text) {
            Some(bytes) => @db.Blob(bytes)
            None => @db.Text(text)
          } // bytea in text form
        _ => @db.Text(text)
      }
  }
}

///|
test "command counts parse from completion tags" {
  assert_eq(parse_command_count("INSERT 0 3"), 3)
  assert_eq(parse_command_count("UPDATE 5"), 5)
  assert_eq(parse_command_count("DELETE 0"), 0)
  assert_eq(parse_command_count("CREATE TABLE"), 0)
}

///|
/// Parse a PG text integer, falling back to text when the server sends
/// something outside int64 (numeric is text).
fn int_value(text : String) -> @db.Value {
  @db.Integer(@string.parse_int64(text)) catch {
    _ => @db.Text(text)
  }
}

///|
/// Parse a PG text float, falling back to text for special or malformed forms.
fn double_value(text : String) -> @db.Value {
  @db.Real(@string.parse_double(text)) catch {
    _ => @db.Text(text)
  }
}

///|
test "bytea hex text decodes to bytes" {
  match decode_bytea("\\x0041ff") {
    Some(bytes) => assert_eq(bytes, b"\x00\x41\xff")
    None => fail("decode")
  }
}
