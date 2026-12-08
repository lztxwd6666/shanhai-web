///|
/// Live tests for the statement splitter's effect on the query guard.

///|
async test "a literal semicolon reaches the server" {
  let conn = match local_pg() {
    Some(c) => c
    None => return
  }
  defer conn.close()
  let rows = conn.query("SELECT ';' AS s") catch {
    _ => fail("literal semicolon was rejected")
  }
  assert_eq(rows[0][0], Some(";"))
}

///|
async test "two statements are still rejected" {
  let conn = match local_pg() {
    Some(c) => c
    None => return
  }
  defer conn.close()
  let rejected = try {
    let _ = conn.query("SELECT 1; SELECT 2")
    false
  } catch {
    PgError::Protocol(_) => true
    _ => false
  }
  assert_true(rejected)
}
