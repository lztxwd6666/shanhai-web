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
/// How the C binding loaded libmariadb:
/// - `0`: loaded, and every required symbol resolved;
/// - `1`: no candidate library exists on this host;
/// - `2`: a library was found but a required symbol is missing.
///
/// Tests use `1` to skip when the library is simply not installed, while a
/// host whose library is present but unusable (status `2`) still fails: that
/// is an ABI problem, not an absent dependency.
pub fn load_status() -> Int32 {
  sh_mysql_load()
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
extern "C" fn sh_mysql_load() -> Int32 = "sh_mysql_load"

///|
#borrow(buf)
extern "C" fn sh_mysql_last_error(buf : Bytes, len : Int32) -> Int32 = "sh_mysql_last_error"

///|
/// The driver needs libmariadb on the host. Linux CI installs it, while the
/// macOS runner has no MariaDB client at all, so the test skips there. A
/// library that is found but missing a required symbol (load status 2) is a
/// real ABI defect and still fails.
test "mariadb loadable" {
  if load_status() == 1 {
    return
  }
  assert_true(available(), msg="libmariadb not loadable: \{last_error()}")
}
