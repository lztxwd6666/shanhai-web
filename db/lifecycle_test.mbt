///|
/// Lifecycle regression tests.

///|
test "a closed connection reports a clear error" {
  let conn = Conn::memory() catch { _ => fail("open") }
  conn.close()
  let message = try {
    conn.exec("SELECT 1")
    "no error"
  } catch {
    DbError::Open(m) => m
    e => "wrong error: \{e}"
  }
  assert_eq(message, "connection is closed")
}
