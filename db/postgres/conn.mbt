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
) -> Conn raise PgError {
  guard connect_timeout_ms > 0 else {
    raise Invalid("connect_timeout_ms must be positive")
  }
  @async.with_timeout(
    connect_timeout_ms,
    async fn() {
      open_connection(
        host, port, user, password, database, statement_timeout_ms, ssl_mode, root_cert,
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
  conn.send_raw(startup)
  conn.authenticate(user, password)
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
    let parsed = parse_message(self.available_view())
    match parsed {
      Parsed::Message(message, used) => {
        self.consume(used)
        return message
      }
      Parsed::Incomplete => ()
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
fn Conn::available_view(self : Conn) -> BytesView {
  self.buffer.to_bytes()[self.pos:]
}

///|
/// Advance past `n` consumed bytes, compacting only when the discarded prefix
/// has grown large. Copying the remainder after every message is what made a
/// multi-row result O(n^2).
fn Conn::consume(self : Conn, n : Int32) -> Unit {
  self.pos = self.pos + n
  if self.pos > 16384 && self.pos * 2 > self.buffer.length() {
    let rest = self.buffer.to_bytes()[self.pos:]
    let fresh = @buffer.Buffer(capacity=rest.length())
    fresh.write_bytesview(rest)
    self.buffer = fresh
    self.pos = 0
  }
}

///|
/// Drive the authentication exchange the server asks for.
async fn Conn::authenticate(
  self : Conn,
  user : String,
  password : String,
) -> Unit raise PgError {
  let mut scram : ScramState = Start
  for ;; {
    let message = self.read_message()
    match message.kind {
      b'R' => {
        // Authentication request: a 4-byte code, then scheme-specific data.
        let code = read_i32(message.payload, 0)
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
            guard mechanisms.contains("SCRAM-SHA-256") else {
              raise Auth("server offers no supported SASL mechanism")
            }
            let nonce = match @util.random_token(24) {
              Some(n) => n
              None => raise Auth("no entropy source for the SCRAM nonce")
            }
            let first = scram_client_first(nonce, user)
            let payload = @buffer.Buffer()
            payload.write_string_utf8("SCRAM-SHA-256")
            payload.write_byte(0)
            payload.write_byte((first.message.length() >> 24).to_byte())
            payload.write_byte((first.message.length() >> 16).to_byte())
            payload.write_byte((first.message.length() >> 8).to_byte())
            payload.write_byte(first.message.length().to_byte())
            payload.write_string_utf8(first.message)
            let out = payload.to_bytes()
            self.send(b'p', out)
            scram = FirstSent(first)
          }
          11 =>
            // SASLContinue: the server-first message.
            match scram {
              FirstSent(first) => {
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
                let finish = scram_client_final(password, first, server_first)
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
        self.status = ready_status(message.payload)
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
  FirstSent(ScramFirst)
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
/// Run one SQL statement and return its rows in text form.
///
/// A statement that returns no rows yields an empty array. Multiple statements
/// in one call are rejected: the simple-query protocol would run them, but a
/// caller that thinks it sent one statement and ran three is a footgun.
pub async fn Conn::query(
  self : Conn,
  sql : String,
) -> Array[Array[String?]] raise PgError {
  guard is_single_statement(sql) else {
    raise Protocol("multiple statements in one query")
  }
  let payload = @buffer.Buffer()
  payload.write_string_utf8(sql)
  payload.write_byte(0)
  self.send(b'Q', payload.to_bytes())
  let rows = []
  let mut error : ServerError? = None
  for ;; {
    let message = self.read_message()
    match message.kind {
      b'D' => rows.push(parse_data_row(message.payload))
      b'E' => error = Some(parse_error(message.payload))
      b'Z' => {
        self.status = ready_status(message.payload)
        break
      }
      // RowDescription, CommandComplete, EmptyQueryResponse, NoticeResponse.
      _ => ()
    }
  }
  match error {
    Some(e) => raise Server(code=e.code, message=e.message)
    None => rows
  }
}

///|
/// Execute a statement and return the number of affected rows, parsed from
/// `CommandComplete` (`INSERT 0 3`, `UPDATE 5`, ...).
pub async fn Conn::execute(self : Conn, sql : String) -> Int32 raise PgError {
  guard is_single_statement(sql) else {
    raise Protocol("multiple statements in one query")
  }
  let payload = @buffer.Buffer()
  payload.write_string_utf8(sql)
  payload.write_byte(0)
  self.send(b'Q', payload.to_bytes())
  let mut affected = 0
  let mut error : ServerError? = None
  for ;; {
    let message = self.read_message()
    match message.kind {
      b'C' => {
        let tag = @utf8.decode_lossy(message.payload)
        affected = parse_command_count(tag)
      }
      b'E' => error = Some(parse_error(message.payload))
      b'Z' => {
        self.status = ready_status(message.payload)
        break
      }
      _ => ()
    }
  }
  match error {
    Some(e) => raise Server(code=e.code, message=e.message)
    None => affected
  }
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
/// Run a parameterized statement through the extended-query protocol and
/// return its rows as text, with `None` for SQL NULL.
///
/// SQL and parameters travel in separate protocol messages, so a value is never
/// interpolated into the statement text. The statement is prepared unnamed and
/// closed after the cycle.
pub async fn Conn::query_params(
  self : Conn,
  sql : String,
  params : Array[Param],
) -> Array[Array[String?]] raise PgError {
  self.run_extended(sql, params)
}

///|
/// Run a parameterized statement and return the affected-row count.
pub async fn Conn::execute_params(
  self : Conn,
  sql : String,
  params : Array[Param],
) -> Int32 raise PgError {
  let messages = self.extended_round_trip(sql, params)
  let mut affected = 0
  let mut error : ServerError? = None
  for message in messages {
    match message.kind {
      b'C' =>
        affected = parse_command_count(@utf8.decode_lossy(message.payload))
      b'E' => error = Some(parse_error(message.payload))
      _ => ()
    }
  }
  match error {
    Some(e) => raise Server(code=e.code, message=e.message)
    None => affected
  }
}

///|
/// Run an extended-query cycle, returning every message up to ReadyForQuery.
async fn Conn::extended_round_trip(
  self : Conn,
  sql : String,
  params : Array[Param],
) -> Array[Message] raise PgError {
  let out = @buffer.Buffer()
  encode_parse(out, "", sql, [])
  encode_bind(out, "", "", params)
  encode_describe(out, b'S', "")
  encode_execute(out, "", 0)
  encode_sync(out)
  self.send_raw(out.to_bytes())
  let messages = []
  for ;; {
    let message = self.read_message()
    if message.kind == b'Z' {
      self.status = ready_status(message.payload)
      messages.push(message)
      break
    }
    messages.push(message)
  }
  messages
}

///|
/// Run an extended-query cycle and collect the rows.
async fn Conn::run_extended(
  self : Conn,
  sql : String,
  params : Array[Param],
) -> Array[Array[String?]] raise PgError {
  let messages = self.extended_round_trip(sql, params)
  let rows = []
  let mut error : ServerError? = None
  for message in messages {
    match message.kind {
      b'D' => rows.push(parse_data_row(message.payload))
      b'E' => error = Some(parse_error(message.payload))
      _ => ()
    }
  }
  match error {
    Some(e) => raise Server(code=e.code, message=e.message)
    None => rows
  }
}

///|
/// Run a parameterized query and return `Row`s with column names and typed
/// values.
pub async fn Conn::query_rows(
  self : Conn,
  sql : String,
  params : Array[Param],
) -> Array[@db.Row] raise PgError {
  let messages = self.extended_round_trip(sql, params)
  let rows = []
  let mut fields : Array[Field] = []
  let mut error : ServerError? = None
  for message in messages {
    match message.kind {
      b'T' =>
        fields = parse_row_description(message.payload) catch {
          _ => raise Protocol("bad RowDescription")
        }
      b'D' => rows.push(row_of(fields, parse_data_row(message.payload)))
      b'E' => error = Some(parse_error(message.payload))
      _ => ()
    }
  }
  match error {
    Some(e) => raise Server(code=e.code, message=e.message)
    None => rows
  }
}

///|
/// Convert a text row and its field metadata into a `Row`, mapping the common
/// OIDs to typed values and leaving everything else as text.
fn row_of(fields : Array[Field], cells : Array[String?]) -> @db.Row {
  let names = []
  let values = []
  for i in 0..<cells.length() {
    let field = if i < fields.length() {
      fields[i]
    } else {
      { name: "", type_oid: 0, format: 0, }
    }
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
/// Hex value of one ASCII digit, or `None`.
fn hex_digit(c : Byte) -> Int32? {
  if c >= b'0' && c <= b'9' {
    Some((c - b'0').to_int())
  } else if c >= b'a' && c <= b'f' {
    Some((c - b'a').to_int() + 10)
  } else if c >= b'A' && c <= b'F' {
    Some((c - b'A').to_int() + 10)
  } else {
    None
  }
}

///|
/// Decode PostgreSQL's text representation of `bytea`.
///
/// The default `bytea_output` is hex (`\xDEADBEEF`); the older escape format
/// is not guessed at, so an unexpected form stays text for the caller.
fn decode_bytea(text : String) -> Bytes? {
  let bytes = @utf8.encode(text)
  if bytes.length() < 2 || bytes[0] != b'\\' || bytes[1] != b'x' {
    return None
  }
  let out = @buffer.Buffer()
  let mut i = 2
  while i + 1 < bytes.length() {
    let hi = match hex_digit(bytes[i]) {
      Some(v) => v
      None => return None
    }
    let lo = match hex_digit(bytes[i + 1]) {
      Some(v) => v
      None => return None
    }
    out.write_byte(((hi << 4) | lo).to_byte())
    i = i + 2
  }
  if i != bytes.length() {
    return None
  }
  Some(out.to_bytes())
}

///|
test "bytea hex text decodes to bytes" {
  match decode_bytea("\\x0041ff") {
    Some(bytes) => assert_eq(bytes, b"\x00\x41\xff")
    None => fail("decode")
  }
}
