///|
/// A MySQL/MariaDB client.
///
/// `libmariadb` is resolved with `dlopen` at first use, so the build needs no
/// headers and the link needs no `-lmariadb`. The driver speaks the text
/// protocol and escapes values with `mysql_real_escape_string`, which is what
/// keeps it free of the version-specific `MYSQL_BIND` layout.
pub fn available() -> Bool {
  sh_mysql_available() == 1
}

///|
/// The last error captured by the binding.
pub fn last_error() -> String {
  let buf = Bytes::from_array(FixedArray::make(512, b'\x00'))
  let n = sh_mysql_last_error(buf, 512)
  if n <= 0 {
    ""
  } else {
    @utf8.decode_lossy(buf[:n])
  }
}

///|
/// MySQL errors.
#derive(Debug)
pub(all) suberror MysqlError {
  /// libmariadb could not be loaded.
  Unavailable
  /// The connection failed.
  Connect(String)
  /// A query failed; the message is the server's own.
  Query(String)
  /// A value could not be encoded.
  Encode(String)
  /// A column value is not valid UTF-8 — a binary column read through the
  /// text protocol. `column` is its zero-based position in the result.
  Decode(column~ : Int32)
}

///|
extern "C" fn sh_mysql_available() -> Int32 = "sh_mysql_available"

///|
#borrow(buf)
extern "C" fn sh_mysql_last_error(buf : Bytes, len : Int32) -> Int32 = "sh_mysql_last_error"

///|
test "mariadb loadable" {
  assert_true(available(), msg="libmariadb not loadable: \{last_error()}")
}
