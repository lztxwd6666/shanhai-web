///|
/// One request owns the wire until ReadyForQuery. Consume each message as
/// it arrives: the extended path should not retain a second, raw copy of
/// the entire result set alongside the rows returned to the caller.
async fn Conn::cycle(
  self : Conn,
  request : Bytes,
  consume : (Message) -> Unit raise PgError,
) -> Unit raise PgError {
  guard !self.closed else { raise Io("connection is closed") }
  guard !self.busy else { raise Invalid("a query is already in progress") }
  self.busy = true
  let mut ready = false
  defer {
    self.busy = false
    // Cancellation, transport loss, or interrupted decoding can leave a
    // partial reply. A later borrower must never read that reply.
    if !ready {
      self.close()
    }
  }
  self.send_raw(request)
  let mut error : ServerError? = None
  for ;; {
    let message = self.read_message()
    match message.kind {
      b'E' => error = Some(parse_error(message.payload))
      b'Z' => {
        self.status = checked_status(message.payload)
        ready = true
        break
      }
      // COPY has its own bidirectional protocol, which this driver does not
      // implement. In particular, CopyIn waits for input, not another read.
      b'G' | b'H' | b'W' => raise Invalid("COPY streams are not supported")
      _ => consume(message)
    }
  }
  // SQL errors followed by ReadyForQuery leave the protocol synchronized.
  if error is Some(e) {
    raise Server(code=e.code, message=e.message)
  }
}

///|
fn checked_status(payload : BytesView) -> Byte raise PgError {
  match payload {
    [b'I'] | [b'T'] | [b'E'] => ready_status(payload)
    _ => raise Protocol("invalid ReadyForQuery status")
  }
}

///|
fn simple_request(sql : String) -> Bytes raise PgError {
  guard is_single_statement(sql) else {
    raise Protocol("multiple statements in one query")
  }
  let payload = @buffer.Buffer()
  payload.write_string_utf8(sql)
  payload.write_byte(0)
  let out = @buffer.Buffer()
  encode_message(out, b'Q', payload.to_bytes())
  out.to_bytes()
}

///|
fn extended_request(
  sql : String,
  params : Array[Param],
  binary~ : Bool = false,
) -> Bytes raise PgError {
  // Bind stores the parameter count in an unsigned 16-bit field.
  guard params.length() <= 65535 else {
    raise Invalid("PostgreSQL allows at most 65535 parameters")
  }
  let out = @buffer.Buffer()
  encode_parse(out, "", sql, [])
  encode_bind_results(out, "", "", params, binary~)
  // Portal descriptions include the result formats selected in Bind.
  encode_describe(out, if binary { b'P' } else { b'S' }, "")
  encode_execute(out, "", 0)
  encode_sync(out)
  out.to_bytes()
}

///|
async fn Conn::text_rows(
  self : Conn,
  request : Bytes,
) -> Array[Array[String?]] raise PgError {
  let rows = []
  self.cycle(request, message => {
    if message.kind == b'D' {
      rows.push(parse_data_row(message.payload))
    }
  })
  rows
}

///|
async fn Conn::affected(self : Conn, request : Bytes) -> Int32 raise PgError {
  let mut count = 0
  self.cycle(request, message => {
    if message.kind == b'C' {
      count = parse_command_count(@utf8.decode_lossy(message.payload))
    }
  })
  count
}

///|
/// Run one SQL statement and return its rows as text. A statement returning
/// no rows yields an empty array. Use query_params for values.
pub async fn Conn::query(
  self : Conn,
  sql : String,
) -> Array[Array[String?]] raise PgError {
  self.text_rows(simple_request(sql))
}

///|
/// Execute one SQL statement and return the affected-row count.
pub async fn Conn::execute(self : Conn, sql : String) -> Int32 raise PgError {
  self.affected(simple_request(sql))
}

///|
/// Run a parameterized query, returning text columns and None for SQL NULL.
/// SQL and values travel in separate messages.
pub async fn Conn::query_params(
  self : Conn,
  sql : String,
  params : Array[Param],
) -> Array[Array[String?]] raise PgError {
  self.text_rows(extended_request(sql, params))
}

///|
/// Run a parameterized statement and return the affected-row count.
pub async fn Conn::execute_params(
  self : Conn,
  sql : String,
  params : Array[Param],
) -> Int32 raise PgError {
  self.affected(extended_request(sql, params))
}

///|
/// Run a parameterized query, returning named, typed rows.
pub async fn Conn::query_rows(
  self : Conn,
  sql : String,
  params : Array[Param],
) -> Array[@db.Row] raise PgError {
  self.rows_request(extended_request(sql, params))
}

///|
async fn Conn::rows_request(
  self : Conn,
  request : Bytes,
) -> Array[@db.Row] raise PgError {
  let rows = []
  self.visit_rows_request(request, row => rows.push(row))
  rows
}

///|
async fn Conn::visit_rows_request(
  self : Conn,
  request : Bytes,
  visit : (@db.Row) -> Unit,
) -> Unit raise PgError {
  let mut fields : Array[Field] = []
  self.cycle(request, message => {
    match message.kind {
      b'T' => fields = parse_row_description(message.payload)
      b'D' => {
        let cells = parse_data_row(message.payload)
        guard cells.length() == fields.length() else {
          raise Protocol("row does not match field count")
        }
        visit(row_of(fields, cells))
      }
      _ => ()
    }
  })
}

///|
/// Run a bound query and decode every row in result order.
/// Empty results stay empty; a decoder returning None raises Decode.
pub async fn[T : @db.RowDecoder] Conn::query_typed(
  self : Conn,
  sql : String,
  params : Array[Param],
) -> Array[T] raise PgError {
  decode_query_rows(self.query_rows(sql, params))
}

///|
fn[T : @db.RowDecoder] decode_query_rows(
  rows : Array[@db.Row],
) -> Array[T] raise PgError {
  let decoded = []
  for i, row in rows {
    guard @db.RowDecoder::decode(row) is Some(value) else {
      raise Decode("row " + (i + 1).to_string() + " did not decode")
    }
    decoded.push(value)
  }
  decoded
}
