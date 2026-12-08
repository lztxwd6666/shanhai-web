///|
/// Database errors.
#derive(Debug)
pub(all) suberror DbError {
  /// SQLite could not be loaded on this host.
  Unavailable
  /// The connection could not be opened.
  Open(String)
  /// A statement could not be prepared.
  Prepare(String)
  /// A statement failed while stepping.
  Step(String)
  /// A constraint or type problem surfaced while binding a value.
  Bind(String)
  /// A column could not be decoded into the requested type.
  Decode(String)
  /// A caller supplied SQL-shaped input (an identifier) that is not a plain
  /// identifier, so it cannot be safely placed in a statement.
  Invalid(String)
}

///|
pub impl Show for DbError with fn output(self, logger) {
  logger.write_string(DbError::to_string(self))
}

///|
pub fn DbError::to_string(self : DbError) -> String {
  match self {
    Unavailable => "sqlite unavailable"
    Open(m) => "open: " + m
    Prepare(m) => "prepare: " + m
    Step(m) => "step: " + m
    Bind(m) => "bind: " + m
    Decode(m) => "decode: " + m
    Invalid(m) => "invalid: " + m
  }
}

///|
/// Whether the SQLite driver is usable on this host.
pub fn available() -> Bool {
  sh_db_available() == 1
}

///|
/// The last error message captured by the driver.
pub fn last_error() -> String {
  let buf = Bytes::from_array(FixedArray::make(512, b'\x00'))
  let n = sh_db_last_error(buf, 512)
  if n <= 0 {
    ""
  } else {
    @utf8.decode_lossy(buf[:n])
  }
}

///|
extern "C" fn sh_db_available() -> Int32 = "sh_db_available"

///|
#borrow(buf)
extern "C" fn sh_db_last_error(buf : Bytes, len : Int32) -> Int32 = "sh_db_last_error"

///|
test "sqlite loadable" {
  let ok = available()
  assert_true(ok, msg="libsqlite3 not loadable; driver says: \{last_error()}")
}
