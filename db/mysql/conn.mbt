///|
/// A MySQL connection.
///
/// Supply a trusted query template with `?` in value positions. The driver
/// escapes and quotes values on the client, not through server-side binds.

///|
/// The sentinel the C side returns for a query error.
let query_error_sentinel : Int64 = -9223372036854775807L - 1L

///|
pub struct Conn {
  mut handle : Int64
  mut closed : Bool
  priv mut in_transaction_callback : Bool
}

///|
/// Connector/C takes whole seconds. Round up so that a positive subsecond
/// timeout never becomes zero (the library default), without overflowing
/// when the caller passes Int32's largest positive value.
fn timeout_seconds(ms : Int32) -> Int32 raise MysqlError {
  guard ms > 0 else { raise MysqlError::Connect("timeout must be positive") }
  1 + (ms - 1) / 1000
}

///|
/// Connect to a MySQL/MariaDB server.
///
/// Every call is synchronous: the C client blocks the calling thread. The
/// read/write defaults are deliberately short (5 s) so a dead server cannot
/// pin a request thread; a caller with a legitimately long query passes
/// `read_timeout_ms` explicitly. All three timeouts must be positive; the
/// native client rounds them up to whole seconds.
pub fn Conn::open(
  host~ : String = "127.0.0.1",
  port~ : Int32 = 3306,
  user~ : String,
  password~ : String,
  database~ : String,
  connect_timeout_ms~ : Int32 = 5000,
  read_timeout_ms~ : Int32 = 5000,
  write_timeout_ms~ : Int32 = 5000,
) -> Conn raise MysqlError {
  guard port > 0 && port <= 65535 else {
    raise MysqlError::Connect("port must be between 1 and 65535")
  }
  let connect_seconds = timeout_seconds(connect_timeout_ms)
  let read_seconds = timeout_seconds(read_timeout_ms)
  let write_seconds = timeout_seconds(write_timeout_ms)
  if !available() {
    raise MysqlError::Unavailable
  }
  let h = @utf8.encode(host)
  let u = @utf8.encode(user)
  let p = @utf8.encode(password)
  let d = @utf8.encode(database)
  let handle = sh_mysql_connect(
    h,
    0,
    h.length(),
    u,
    0,
    u.length(),
    p,
    0,
    p.length(),
    d,
    0,
    d.length(),
    port,
    connect_seconds,
    read_seconds,
    write_seconds,
  )
  if handle == 0L {
    raise MysqlError::Connect(last_error())
  }
  { handle, closed: false, in_transaction_callback: false, }
}

///|
pub fn Conn::close(self : Conn) -> Unit {
  if !self.closed && self.handle != 0L {
    self.closed = true
    sh_mysql_close(self.handle)
    self.handle = 0L
  }
}

///|
/// Escape one string value and include its surrounding quotes. This is
/// not identifier quoting. A client escape failure raises MysqlError::Encode.
pub fn Conn::quote(self : Conn, value : StringView) -> String raise MysqlError {
  guard !self.closed else { raise MysqlError::Encode("connection is closed") }
  let bytes = @utf8.encode(value)
  let out_len = @ref.Ref(0)
  let ptr = sh_mysql_quote(self.handle, bytes, 0, bytes.length(), out_len)
  if ptr == 0L {
    raise MysqlError::Encode(last_error())
  }
  let quoted = ptr_bytes(ptr, out_len.val)
  // The C side allocated the buffer; release it now that it is copied.
  sh_mysql_free(ptr)
  @utf8.decode_lossy(quoted)
}

///|
/// Replace each `?` in `sql` with the next escaped parameter.
///
/// A `?` inside a quoted SQL string literal is not special-cased: the driver
/// does not parse SQL, and a template that embeds a literal `?` should bind it
/// as a value instead.
pub fn Conn::interpolate(
  self : Conn,
  sql : StringView,
  params : Array[String],
) -> String raise MysqlError {
  guard !self.closed else { raise MysqlError::Query("connection is closed") }
  let parts = sql.split("?").collect()
  // n placeholders means n + 1 parts.
  if parts.length() != params.length() + 1 {
    raise MysqlError::Query(
      "template has \{parts.length() - 1} placeholders but \{params.length()} parameters",
    )
  }
  let out = @buffer.Buffer()
  for i in 0..<parts.length() {
    if i > 0 {
      out.write_string_utf8(self.quote(params[i - 1]))
    }
    out.write_string_utf8(parts[i])
  }
  @utf8.decode_lossy(out.to_bytes())
}

///|
/// Run a statement and return its first result as name-free columns.
/// Later results are consumed but not returned. Read fields by index.
pub fn Conn::query(
  self : Conn,
  sql : String,
  params : Array[String],
) -> Array[Array[String?]] raise MysqlError {
  self.query_cells(sql, params, (col, raw) => {
    @utf8.decode(raw) catch {
      _ => raise MysqlError::Decode(column=col)
    }
  })
}

///|
/// Return owned positional bytes from the first result, without UTF-8
/// decoding or type inference. SQL NULL is None, empty bytes are Some(b"").
/// Later results are drained. Input values still use the existing text
/// protocol quoting; this is not server-side parameter binding.
pub fn Conn::query_bytes(
  self : Conn,
  sql : String,
  params : Array[String],
) -> Array[Array[Bytes?]] raise MysqlError {
  self.query_cells(sql, params, (_, raw) => raw.to_owned())
}

///|
fn[T] Conn::query_cells(
  self : Conn,
  sql : String,
  params : Array[String],
  convert : (Int32, BytesView) -> T raise MysqlError,
) -> Array[Array[T?]] raise MysqlError {
  self.query_cells_text(self.interpolate(sql, params), convert)
}

///|
fn[T] Conn::query_cells_text(
  self : Conn,
  text : String,
  convert : (Int32, BytesView) -> T raise MysqlError,
) -> Array[Array[T?]] raise MysqlError {
  let bytes = @utf8.encode(text)
  let insert_id = @ref.Ref(0L)
  let result = sh_mysql_query(self.handle, bytes, 0, bytes.length(), insert_id)
  if result == query_error_sentinel {
    raise MysqlError::Query(last_error())
  }
  // A non-row result is negative (`-1 - affected`), a result handle positive.
  let rows = if result < 0L {
    []
  } else {
    errdefer self.drain_results_quietly()
    self.read_rows(result, convert)
  }
  self.drain_results()
  rows
}

///|
/// Map the first result's positional text rows in order after draining all
/// results. SQL NULL is None. A callback error propagates unchanged.
pub fn[T] Conn::query_map(
  self : Conn,
  sql : String,
  params : Array[String],
  decode~ : (Array[String?]) -> T raise,
) -> Array[T] raise {
  let rows = self.query(sql, params)
  let mapped = []
  for row in rows {
    mapped.push(decode(row))
  }
  mapped
}

///|
fn[T] Conn::read_rows(
  self : Conn,
  res : Int64,
  convert : (Int32, BytesView) -> T raise MysqlError,
) -> Array[Array[T?]] raise MysqlError {
  defer sh_mysql_result_free(res)
  let columns = sh_mysql_result_columns(res)
  let rows = []
  for ;; {
    let fetched = sh_mysql_fetch(self.handle, res)
    if fetched < 0 {
      raise MysqlError::Query(last_error())
    }
    if fetched == 0 {
      break
    }
    let row = []
    for c in 0..<columns {
      let n = sh_mysql_value_length(c)
      if n < 0 {
        row.push(None)
      } else {
        let buf = Bytes::from_array(FixedArray::make(n + 1, b'\x00'))
        let copied = sh_mysql_value(c, buf, n + 1)
        row.push(Some(convert(c, buf[:copied])))
      }
    }
    rows.push(row)
  }
  rows
}

///|
/// Run a statement and return the first result's affected-row count, or
/// zero for a row set. Discard all result sets before returning.
pub fn Conn::execute(
  self : Conn,
  sql : String,
  params : Array[String],
) -> Int64 raise MysqlError {
  self.execute_with_insert_id(sql, params).0
}

///|
/// Return the first result's affected count and nonzero connector insert ID.
/// A row set returns (0, None). Drain later results before returning.
pub fn Conn::execute_with_insert_id(
  self : Conn,
  sql : String,
  params : Array[String],
) -> (Int64, UInt64?) raise MysqlError {
  self.execute_text_with_insert_id(self.interpolate(sql, params))
}

///|
fn Conn::execute_text_with_insert_id(
  self : Conn,
  text : String,
) -> (Int64, UInt64?) raise MysqlError {
  let bytes = @utf8.encode(text)
  let insert_id = @ref.Ref(0L)
  let result = sh_mysql_query(self.handle, bytes, 0, bytes.length(), insert_id)
  if result == query_error_sentinel {
    raise MysqlError::Query(last_error())
  }
  if result > 0L {
    sh_mysql_result_free(result)
  }
  self.drain_results()
  if result < 0L {
    let id = insert_id.val.reinterpret_as_uint64()
    (-1L - result, if id == 0UL { None } else { Some(id) })
  } else {
    (0L, None)
  }
}

///|
fn Conn::drain_results(self : Conn) -> Unit raise MysqlError {
  let status = sh_mysql_drain_results(self.handle)
  if status != 0 {
    let message = last_error()
    if must_close_after_drain(status) {
      self.close()
    }
    raise MysqlError::Query(message)
  }
}

///|
/// An incomplete read, or a connector error that makes reuse unsafe.
/// Use specific errmsg.h codes shared by Oracle and MariaDB rather than
/// treating every SQL error as fatal. 5027 is MariaDB's metadata limit.
fn must_close_after_drain(code : Int32) -> Bool {
  code < 0 ||
  code is (2000 | 2006 | 2008 | 2013 | 2014 | 2020 | 2026 | 2027 | 2055 | 5027)
}

///|
/// After a row decoding error, tidy the stream without masking that error.
fn Conn::drain_results_quietly(self : Conn) -> Unit {
  self.drain_results() catch {
    _ => ()
  }
}

///|
#borrow(host, user, pass, db)
extern "C" fn sh_mysql_connect(
  host : Bytes,
  host_off : Int32,
  host_len : Int32,
  user : Bytes,
  user_off : Int32,
  user_len : Int32,
  pass : Bytes,
  pass_off : Int32,
  pass_len : Int32,
  db : Bytes,
  db_off : Int32,
  db_len : Int32,
  port : Int32,
  connect_seconds : Int32,
  read_seconds : Int32,
  write_seconds : Int32,
) -> Int64 = "sh_mysql_connect"

///|
extern "C" fn sh_mysql_close(conn : Int64) = "sh_mysql_close"

///|
#owned(ptr)
extern "C" fn sh_mysql_free(ptr : Int64) = "sh_mysql_free"

///|
#borrow(data, out_len)
extern "C" fn sh_mysql_quote(
  conn : Int64,
  data : Bytes,
  off : Int32,
  len : Int32,
  out_len : @ref.Ref[Int32],
) -> Int64 = "sh_mysql_quote"

///|
#borrow(sql, insert_id)
extern "C" fn sh_mysql_query(
  conn : Int64,
  sql : Bytes,
  off : Int32,
  len : Int32,
  insert_id : @ref.Ref[Int64],
) -> Int64 = "sh_mysql_query"

///|
extern "C" fn sh_mysql_drain_results(conn : Int64) -> Int32 = "sh_mysql_drain_results"

///|
extern "C" fn sh_mysql_result_columns(res : Int64) -> Int32 = "sh_mysql_result_columns"

///|
extern "C" fn sh_mysql_fetch(conn : Int64, res : Int64) -> Int32 = "sh_mysql_fetch"

///|
extern "C" fn sh_mysql_value_length(col : Int32) -> Int32 = "sh_mysql_value_length"

///|
#borrow(dst)
extern "C" fn sh_mysql_value(col : Int32, dst : Bytes, len : Int32) -> Int32 = "sh_mysql_value"

///|
extern "C" fn sh_mysql_result_free(res : Int64) = "sh_mysql_result_free"

///|
/// Copy `len` bytes from a raw address the C side allocated.
fn ptr_bytes(ptr : Int64, len : Int32) -> Bytes {
  let out = Bytes::from_array(FixedArray::make(len, b'\x00'))
  sh_mysql_copy(ptr, out, len)
  out
}

///|
#borrow(dst)
extern "C" fn sh_mysql_copy(src : Int64, dst : Bytes, len : Int32) = "sh_mysql_copy"
