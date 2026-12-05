///|
/// A prepared statement. Call `finalize` (or use `bind`/`query`/`execute`,
/// which reset it) when done.
pub struct Statement {
  mut handle : Int64
  mut done : Bool
}

///|
pub fn Statement::finalize(self : Statement) -> Unit {
  if !self.done && self.handle != 0L {
    self.done = true
    sh_db_finalize(self.handle)
    self.handle = 0L
  }
}

///|
/// The number of positional parameters the statement expects.
pub fn Statement::parameter_count(self : Statement) -> Int32 {
  sh_db_bind_count(self.handle)
}

///|
/// Clear bound values so the statement can run again.
pub fn Statement::reset(self : Statement) -> Unit raise DbError {
  if sh_db_reset(self.handle) != 0 {
    raise DbError::Bind(last_error())
  }
}

///|
/// Bind values positionally (1-based in SQLite, so index starts at 1).
pub fn Statement::bind(
  self : Statement,
  values : Array[Value],
) -> Unit raise DbError {
  let expected = self.parameter_count()
  if values.length() != expected {
    raise DbError::Bind(
      "statement expects \{expected} parameters, got \{values.length()}",
    )
  }
  for i in 0..<values.length() {
    let index = i + 1
    let rc = match values[i] {
      Null => sh_db_bind_null(self.handle, index)
      Integer(v) => sh_db_bind_int(self.handle, index, v)
      Real(v) => sh_db_bind_double(self.handle, index, v)
      Text(t) => {
        let bytes = @utf8.encode(t)
        sh_db_bind_text(self.handle, index, bytes, 0, bytes.length())
      }
      Blob(b) => sh_db_bind_blob(self.handle, index, b, 0, b.length())
    }
    if rc != 0 {
      raise DbError::Bind(last_error())
    }
  }
}

///|
/// One step of the statement.
#derive(Eq, Debug)
pub(all) enum StepResult {
  /// A row is available; read it with `column_*`.
  Row
  /// The statement finished; `changes` is meaningful.
  Done
}

///|
/// Advance the statement.
pub fn Statement::step(self : Statement) -> StepResult raise DbError {
  match sh_db_step(self.handle) {
    100 => StepResult::Row
    101 => StepResult::Done
    _ => raise DbError::Step(last_error())
  }
}

///|
/// The number of columns in the current result.
pub fn Statement::column_count(self : Statement) -> Int32 {
  sh_db_column_count(self.handle)
}

///|
/// The name of column `i` (0-based).
pub fn Statement::column_name(self : Statement, i : Int32) -> String {
  let buf = Bytes::from_array(FixedArray::make(256, b'\x00'))
  let n = sh_db_column_name(self.handle, i, buf, 256)
  if n <= 0 {
    ""
  } else {
    @utf8.decode_lossy(buf[:n])
  }
}

///|
/// Read column `i` as a `Value`, copying text and blob bytes out of SQLite.
pub fn Statement::column_value(self : Statement, i : Int32) -> Value {
  match ColumnKind::of(sh_db_column_type(self.handle, i)) {
    Int => Integer(sh_db_column_int(self.handle, i))
    Float => Real(sh_db_column_double(self.handle, i))
    Str => {
      let len = sh_db_column_bytes(self.handle, i)
      let buf = Bytes::from_array(FixedArray::make(len + 1, b'\x00'))
      let n = sh_db_column_text(self.handle, i, buf, len + 1)
      Text(@utf8.decode_lossy(buf[:n]))
    }
    Bytes => {
      let len = sh_db_column_bytes(self.handle, i)
      let buf = Bytes::from_array(FixedArray::make(len, b'\x00'))
      let n = sh_db_column_blob(self.handle, i, buf, len)
      Blob(buf[:n].to_owned())
    }
    NullKind => Null
  }
}

///|
/// Read the current row as name -> value pairs, in column order.
pub fn Statement::row(self : Statement) -> Map[String, Value] {
  let out = Map([])
  for i in 0..<self.column_count() {
    out[self.column_name(i)] = self.column_value(i)
  }
  out
}

///|
/// Run a statement to completion, binding `values` first.
///
/// Rows affected are read from `Conn::changes`; call `reset` before reusing the
/// statement.
pub fn Statement::execute(
  self : Statement,
  values : Array[Value],
) -> Unit raise DbError {
  self.bind(values)
  for ;; {
    match self.step() {
      StepResult::Done => break
      StepResult::Row => ()
    }
  }
}

///|
/// Collect every row.
pub fn Statement::all(
  self : Statement,
  values : Array[Value],
) -> Array[Map[String, Value]] raise DbError {
  self.bind(values)
  let rows = []
  for ;; {
    match self.step() {
      StepResult::Done => break
      StepResult::Row => rows.push(self.row())
    }
  }
  rows
}

///|
/// Read at most one row; `None` when the statement produced none.
pub fn Statement::first(
  self : Statement,
  values : Array[Value],
) -> Map[String, Value]? raise DbError {
  self.bind(values)
  match self.step() {
    StepResult::Done => None
    StepResult::Row => Some(self.row())
  }
}

///|
extern "C" fn sh_db_finalize(stmt : Int64) = "sh_db_finalize"

///|
extern "C" fn sh_db_reset(stmt : Int64) -> Int32 = "sh_db_reset"

///|
extern "C" fn sh_db_bind_count(stmt : Int64) -> Int32 = "sh_db_bind_count"

///|
extern "C" fn sh_db_bind_null(stmt : Int64, i : Int32) -> Int32 = "sh_db_bind_null"

///|
extern "C" fn sh_db_bind_int(stmt : Int64, i : Int32, v : Int64) -> Int32 = "sh_db_bind_int"

///|
extern "C" fn sh_db_bind_double(stmt : Int64, i : Int32, v : Double) -> Int32 = "sh_db_bind_double"

///|
#borrow(text)
extern "C" fn sh_db_bind_text(
  stmt : Int64,
  i : Int32,
  text : Bytes,
  off : Int32,
  len : Int32,
) -> Int32 = "sh_db_bind_text"

///|
#borrow(data)
extern "C" fn sh_db_bind_blob(
  stmt : Int64,
  i : Int32,
  data : Bytes,
  off : Int32,
  len : Int32,
) -> Int32 = "sh_db_bind_blob"

///|
extern "C" fn sh_db_step(stmt : Int64) -> Int32 = "sh_db_step"

///|
extern "C" fn sh_db_column_count(stmt : Int64) -> Int32 = "sh_db_column_count"

///|
#borrow(buf)
extern "C" fn sh_db_column_name(
  stmt : Int64,
  i : Int32,
  buf : Bytes,
  len : Int32,
) -> Int32 = "sh_db_column_name"

///|
extern "C" fn sh_db_column_type(stmt : Int64, i : Int32) -> Int32 = "sh_db_column_type"

///|
extern "C" fn sh_db_column_int(stmt : Int64, i : Int32) -> Int64 = "sh_db_column_int"

///|
extern "C" fn sh_db_column_double(stmt : Int64, i : Int32) -> Double = "sh_db_column_double"

///|
extern "C" fn sh_db_column_bytes(stmt : Int64, i : Int32) -> Int32 = "sh_db_column_bytes"

///|
#borrow(buf)
extern "C" fn sh_db_column_text(
  stmt : Int64,
  i : Int32,
  buf : Bytes,
  len : Int32,
) -> Int32 = "sh_db_column_text"

// ---------------------------------------------------------------------------
// Typed rows
// ---------------------------------------------------------------------------

///|
/// Convert one row into an application type.
///
/// A driver cannot know a caller's struct, and MoonBit has no reflection, so
/// the caller supplies the mapping. `decode` returns `None` when a required
/// column is missing or the wrong type.
///
/// ```moonbit nocheck
/// struct User {
///   id : Int64
///   name : String
/// }
///
/// impl RowDecoder for User with fn decode(row) {
///   let id = row_int(row, "id")
///   let name = row_text(row, "name")
///   match (id, name) {
///     (Some(id), Some(name)) => Some({ id, name, })
///     _ => None
///   }
/// }
/// ```
pub(open) trait RowDecoder {
  /// Decode one row into `Self`.
  fn decode(row : Map[String, Value]) -> Self?
}

///|
/// Collect every row, decoding into `T`. A row that fails to decode is an
/// error, not a silent skip: a caller that wants tolerant behaviour can drop
/// the row itself.
pub fn[T : RowDecoder] Statement::all_typed(
  self : Statement,
  values : Array[Value],
) -> Array[T] raise DbError {
  let rows = self.all(values)
  let out = []
  for row in rows {
    match RowDecoder::decode(row) {
      Some(decoded) => out.push(decoded)
      None => raise DbError::Step("a row did not decode")
    }
  }
  out
}

///|
/// Read at most one row, decoded into `T`.
pub fn[T : RowDecoder] Statement::one_typed(
  self : Statement,
  values : Array[Value],
) -> T? raise DbError {
  match self.first(values) {
    Some(row) =>
      match RowDecoder::decode(row) {
        Some(decoded) => Some(decoded)
        None => raise DbError::Step("the row did not decode")
      }
    None => None
  }
}

///|
/// Read a row's column as text.
pub fn row_text(row : Map[String, Value], name : String) -> String? {
  match row.get(name) {
    Some(value) => value.as_text()
    None => None
  }
}

///|
/// Read a row's column as an integer.
pub fn row_int(row : Map[String, Value], name : String) -> Int64? {
  match row.get(name) {
    Some(value) => value.as_int()
    None => None
  }
}

///|
/// Read a row's column as a double.
pub fn row_double(row : Map[String, Value], name : String) -> Double? {
  match row.get(name) {
    Some(value) => value.as_double()
    None => None
  }
}

///|
test "typed row decoding" {
  let conn = Conn::memory() catch { _ => fail("memory") }
  defer conn.close()
  conn.exec("CREATE TABLE users (id INTEGER, name TEXT)") catch {
    _ => fail("create")
  }
  let stmt = conn.prepare("INSERT INTO users VALUES (1, 'ada'), (2, 'alan')") catch {
    _ => fail("prepare")
  }
  stmt.execute([]) catch {
    _ => fail("insert")
  }
  stmt.finalize()
  let query = conn.prepare("SELECT id, name FROM users ORDER BY id") catch {
    _ => fail("select")
  }
  let rows = query.all([]) catch { _ => fail("all") }
  query.finalize()
  assert_eq(rows.length(), 2)
  assert_eq(row_int(rows[0], "id"), Some(1L))
  assert_eq(row_text(rows[0], "name"), Some("ada"))
}

///|
#borrow(buf)
extern "C" fn sh_db_column_blob(
  stmt : Int64,
  i : Int32,
  buf : Bytes,
  len : Int32,
) -> Int32 = "sh_db_column_blob"
