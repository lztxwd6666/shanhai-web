///|
/// A prepared statement. Resetting permits reuse; call finalize when done,
/// even if the owning connection has already closed.
pub struct Statement {
  mut handle : Int64
  mut done : Bool
  priv owner : Conn
  priv mut completed : Bool
}

///|
let finalized_statement = "statement is finalized"

///|
fn Statement::is_finalized(self : Statement) -> Bool {
  self.done || self.handle == 0L
}

///|
/// Release the native statement. Later calls to finalize do nothing.
pub fn Statement::finalize(self : Statement) -> Unit {
  if !self.is_finalized() {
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
/// Clear bound values so the statement can run again. Raises Bind if the
/// statement is finalized or its reset reports an SQLite error, and Open
/// if its connection has closed.
pub fn Statement::reset(self : Statement) -> Unit raise DbError {
  guard !self.is_finalized() else { raise DbError::Bind(finalized_statement) }
  self.owner.ensure_open()
  self.completed = false
  if sh_db_reset(self.handle) != 0 {
    raise DbError::Bind(last_error())
  }
}

///|
/// Reset a statement, dropping a reset error.
///
/// The reset runs on an error path or immediately before the statement is
/// reused; a failure there is secondary to the original outcome and must not
/// replace it.
fn reset_quietly(stmt : Statement) -> Unit {
  stmt.reset() catch {
    _ => ()
  }
}

///|
/// Bind values positionally (1-based in SQLite). Raises Bind once the
/// statement is finalized, and Open if its connection has closed.
/// Reject NaN before changing any bindings: SQLite would store it as NULL.
/// Bind Null explicitly when that is intended.
pub fn Statement::bind(
  self : Statement,
  values : Array[Value],
) -> Unit raise DbError {
  guard !self.is_finalized() else { raise DbError::Bind(finalized_statement) }
  self.owner.ensure_open()
  let expected = self.parameter_count()
  if values.length() != expected {
    raise DbError::Bind(
      "statement expects \{expected} parameters, got \{values.length()}",
    )
  }
  // The SQLite C API converts NaN to NULL, which is a different Value
  // tag. Validate the entire input before replacing any native bindings.
  for i, value in values {
    if value is Real(n) && n.is_nan() {
      raise DbError::Bind(
        "SQLite parameter \{i + 1} cannot be NaN; bind Null explicitly",
      )
    }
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
/// Advance the statement. Raises Step if the statement is finalized or a
/// surrounding transaction callback has already rolled back, and Open if
/// the connection has closed. Once Done, subsequent steps remain Done until
/// reset; they do not execute the statement again.
pub fn Statement::step(self : Statement) -> StepResult raise DbError {
  guard !self.is_finalized() else { raise DbError::Step(finalized_statement) }
  self.owner.ensure_can_execute()
  if self.completed {
    return StepResult::Done
  }
  match sh_db_step(self.handle) {
    100 => StepResult::Row
    101 => {
      self.completed = true
      StepResult::Done
    }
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
///
/// The name is copied out of SQLite in two passes: the first sizes the buffer,
/// the second fills it. A fixed 256-byte buffer would truncate a generated
/// alias without saying so.
pub fn Statement::column_name(self : Statement, i : Int32) -> String {
  let len = sh_db_column_name(
    self.handle,
    i,
    Bytes::from_array(FixedArray::make(0, b'\x00')),
    0,
  )
  let size = if len < 0 { 0 } else { len }
  let buf = Bytes::from_array(FixedArray::make(size + 1, b'\x00'))
  let n = sh_db_column_name(self.handle, i, buf, size + 1)
  if n <= 0 {
    ""
  } else {
    @utf8.decode_lossy(buf[:n])
  }
}

///|
/// Read column `i` as a `Value`, copying text and blob bytes out of SQLite.
/// This raw accessor replaces malformed UTF-8 in TEXT for compatibility.
pub fn Statement::column_value(self : Statement, i : Int32) -> Value {
  self.column_value_kind(i, ColumnKind::of(sh_db_column_type(self.handle, i)))
}

///|
fn Statement::column_text_bytes(self : Statement, i : Int32) -> BytesView {
  let len = sh_db_column_bytes(self.handle, i)
  let buf = Bytes::from_array(FixedArray::make(len + 1, b'\x00'))
  let n = sh_db_column_text(self.handle, i, buf, len + 1)
  buf[:n]
}

///|
fn Statement::column_value_kind(
  self : Statement,
  i : Int32,
  kind : ColumnKind,
) -> Value {
  match kind {
    Int => Integer(sh_db_column_int(self.handle, i))
    Float => Real(sh_db_column_double(self.handle, i))
    Str => Text(@utf8.decode_lossy(self.column_text_bytes(i)))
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
/// Read the current row, preserving column order and duplicate names.
/// Like column_value, this raw accessor replaces malformed UTF-8 in TEXT.
pub fn Statement::current_row(self : Statement) -> Row {
  let count = self.column_count()
  let names = []
  let values = []
  for i in 0..<count {
    names.push(self.column_name(i))
    values.push(self.column_value(i))
  }
  Row::new(names, values)
}

///|
/// Typed reads must not pass replacement text into a decoder as if it were
/// the original SQLite value. Unlike raw current_row, fail on malformed TEXT.
fn Statement::checked_row(self : Statement) -> Row raise DbError {
  let count = self.column_count()
  let names = []
  let values = []
  for i in 0..<count {
    names.push(self.column_name(i))
    let kind = ColumnKind::of(sh_db_column_type(self.handle, i))
    let value = if kind is Str {
      let text = @utf8.decode(self.column_text_bytes(i)) catch {
        _ =>
          raise DbError::Decode("invalid UTF-8 in SQLite text column \{i + 1}")
      }
      Text(text)
    } else {
      self.column_value_kind(i, kind)
    }
    values.push(value)
  }
  Row::new(names, values)
}

///|
/// Read the current row as a `Row`. This is the primary accessor; `row_map`
/// is the compatibility view for callers that want a `Map`.
pub fn Statement::row(self : Statement) -> Row {
  self.current_row()
}

///|
/// Read the current row as name -> value pairs.
///
/// Duplicate names collapse; use `current_row` when a query can produce them
/// (a join selecting two `id` columns, for example).
pub fn Statement::row_map(self : Statement) -> Map[String, Value] {
  self.current_row().to_map()
}

///|
/// Run a statement to completion, binding `values` first.
///
/// The statement is reset afterwards, so the same prepared statement can be
/// run again. Rows affected are read from `Conn::changes`.
pub fn Statement::execute(
  self : Statement,
  values : Array[Value],
) -> Unit raise DbError {
  // A failed run may leave the statement mid-execution; reset it on the error
  // path so a retry starts clean. A reset failure is secondary and suppressed.
  errdefer reset_quietly(self)
  self.run_to_completion(values)
}

///|
/// High-level operations start a new run even after manual stepping to Done.
fn Statement::bind_for_run(
  self : Statement,
  values : Array[Value],
) -> Unit raise DbError {
  if self.completed {
    self.reset()
  }
  self.bind(values)
}

///|
/// Bind and step the statement, resetting it at the end on success.
fn Statement::run_to_completion(
  self : Statement,
  values : Array[Value],
) -> Unit raise DbError {
  self.bind_for_run(values)
  for ;; {
    match self.step() {
      StepResult::Done => break
      StepResult::Row => ()
    }
  }
  self.reset()
}

///|
/// Collect every raw row, resetting the statement afterwards.
/// Malformed UTF-8 in SQLite TEXT is replaced as in current_row.
pub fn Statement::all(
  self : Statement,
  values : Array[Value],
) -> Array[Row] raise DbError {
  self.collect_rows(values, checked=false)
}

///|
fn Statement::all_checked(
  self : Statement,
  values : Array[Value],
) -> Array[Row] raise DbError {
  self.collect_rows(values, checked=true)
}

///|
fn Statement::collect_rows(
  self : Statement,
  values : Array[Value],
  checked~ : Bool,
) -> Array[Row] raise DbError {
  let rows = []
  errdefer reset_quietly(self)
  self.bind_for_run(values)
  for ;; {
    match self.step() {
      StepResult::Done => break
      StepResult::Row =>
        rows.push(if checked { self.checked_row() } else { self.current_row() })
    }
  }
  self.reset()
  rows
}

///|
/// Read at most one raw row, resetting the statement afterwards. A returned
/// row is not available if resetting fails. Malformed UTF-8 in SQLite TEXT
/// is replaced as in current_row.
pub fn Statement::first(
  self : Statement,
  values : Array[Value],
) -> Row? raise DbError {
  self.first_row(values, checked=false)
}

///|
fn Statement::first_checked(
  self : Statement,
  values : Array[Value],
) -> Row? raise DbError {
  self.first_row(values, checked=true)
}

///|
fn Statement::first_row(
  self : Statement,
  values : Array[Value],
  checked~ : Bool,
) -> Row? raise DbError {
  errdefer reset_quietly(self)
  self.bind_for_run(values)
  let result = match self.step() {
    StepResult::Done => None
    StepResult::Row =>
      Some(if checked { self.checked_row() } else { self.current_row() })
  }
  self.reset()
  result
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
  fn decode(row : Row) -> Self?
}

///|
/// Collect every row, decoding into `T`. Malformed SQLite TEXT raises Decode
/// before calling the row decoder. A row that fails to decode is an
/// Decode error with a one-based `result_row` field, not a partial result.
/// Call all directly if you want to decide which rows to drop.
pub fn[T : RowDecoder] Statement::all_typed(
  self : Statement,
  values : Array[Value],
) -> Array[T] raise DbError {
  let rows = self.all_checked(values)
  let out = []
  for i, row in rows {
    match RowDecoder::decode(row) {
      Some(decoded) => out.push(decoded)
      None => raise DbError::Decode("result_row=" + (i + 1).to_string())
    }
  }
  out
}

///|
/// Read at most one row into `T`, rejecting malformed SQLite TEXT.
pub fn[T : RowDecoder] Statement::one_typed(
  self : Statement,
  values : Array[Value],
) -> T? raise DbError {
  match self.first_checked(values) {
    Some(row) =>
      match RowDecoder::decode(row) {
        Some(decoded) => Some(decoded)
        None => raise DbError::Decode("the row did not decode")
      }
    None => None
  }
}

///|
/// Read a row's column as text.
pub fn row_text(row : Row, name : String) -> String? {
  match row.get(name) {
    Some(value) => value.as_text()
    None => None
  }
}

///|
/// Read a row's column as an integer.
pub fn row_int(row : Row, name : String) -> Int64? {
  match row.get(name) {
    Some(value) => value.as_int()
    None => None
  }
}

///|
/// Read a row's column as a double.
pub fn row_double(row : Row, name : String) -> Double? {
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
