///|
/// The MySQL driver, verified against a local server; skipped when absent.
fn env_or(name : String, fallback : String) -> String {
  match @env.get_env_var(name) {
    Some(v) if v.length() > 0 => v
    _ => fallback
  }
}

///|
fn local_conn() -> Conn? {
  let port = @string.parse_int(env_or("SHANHAI_MYSQL_PORT", "3306")) catch {
    _ => 3306
  }
  Some(
    Conn::open(
      host=env_or("SHANHAI_MYSQL_HOST", "127.0.0.1"),
      port~,
      user=env_or("SHANHAI_MYSQL_USER", "root"),
      password=env_or("SHANHAI_MYSQL_PASSWORD", ""),
      database=env_or("SHANHAI_MYSQL_DATABASE", "shanhai_test"),
    ),
  ) catch {
    _ => None
  }
}

///|
/// The black-box check that the native library loads. libmariadb is a host
/// dependency: Linux CI has it, the macOS runner has no MariaDB client, so the
/// test skips there. A library that is present but missing a required symbol
/// (load status 2) is a real ABI defect and still fails.
test "dll loads" {
  if load_status() == 1 {
    return
  }
  assert_true(available(), msg=last_error())
}

// The credential above is a local development default; a server without it
// simply skips these tests rather than failing the suite.

///|
test "escape and quote a value" {
  let conn = match local_conn() {
    Some(c) => c
    None => return
  }
  defer conn.close()
  let quoted = conn.quote("a'b\\c") catch { _ => fail("quote") }
  assert_eq(quoted, "'a\\'b\\\\c'")
}

///|
test "round trip through the server" {
  let conn = match local_conn() {
    Some(c) => c
    None => return
  }
  defer conn.close()
  let _ = conn.execute("DROP TABLE IF EXISTS shanhai_probe", []) catch {
    _ => fail("drop")
  }
  let _ = conn.execute(
    "CREATE TABLE shanhai_probe (id INT PRIMARY KEY AUTO_INCREMENT, note VARCHAR(64))",
    [],
  ) catch {
    _ => fail("create")
  }
  let affected = conn.execute("INSERT INTO shanhai_probe (note) VALUES (?)", [
    "hi 'there'",
  ]) catch {
    _ => fail("insert")
  }
  assert_eq(affected, 1L)
  let rows = conn.query("SELECT note FROM shanhai_probe WHERE note = ?", [
    "hi 'there'",
  ]) catch {
    _ => fail("select")
  }
  assert_eq(rows.length(), 1)
  assert_eq(rows[0][0], Some("hi 'there'"))
  let _ = conn.execute("DROP TABLE shanhai_probe", []) catch { _ => 0L }
}

///|
test "SQL NULL and an empty string are distinct" {
  let conn = match local_conn() {
    Some(c) => c
    None => return
  }
  defer conn.close()
  let _ = conn.execute("DROP TABLE IF EXISTS shanhai_null_probe", []) catch {
    _ => 0L
  }
  let _ = conn.execute(
    "CREATE TABLE shanhai_null_probe (id INT PRIMARY KEY, note VARCHAR(16))",
    [],
  ) catch {
    _ => fail("create")
  }
  let _ = conn.execute("INSERT INTO shanhai_null_probe VALUES (1, NULL)", []) catch {
    _ => fail("null insert")
  }
  let _ = conn.execute("INSERT INTO shanhai_null_probe VALUES (2, '')", []) catch {
    _ => fail("empty insert")
  }
  let rows = conn.query("SELECT note FROM shanhai_null_probe ORDER BY id", []) catch {
    _ => fail("select")
  }
  assert_eq(rows[0][0], None)
  assert_eq(rows[1][0], Some(""))
  let _ = conn.execute("DROP TABLE shanhai_null_probe", []) catch { _ => 0L }
}

///|
test "a quote in a parameter cannot break out" {
  let conn = match local_conn() {
    Some(c) => c
    None => return
  }
  defer conn.close()
  let _ = conn.execute("DROP TABLE IF EXISTS shanhai_inj", []) catch { _ => 0L }
  let _ = conn.execute("CREATE TABLE shanhai_inj (note VARCHAR(128))", []) catch {
    _ => fail("create")
  }
  let payload = "x'; DROP TABLE shanhai_inj; --"
  let _ = conn.execute("INSERT INTO shanhai_inj (note) VALUES (?)", [payload]) catch {
    _ => fail("insert")
  }
  // The table must still exist, and the payload must be stored verbatim.
  let rows = conn.query("SELECT note FROM shanhai_inj", []) catch {
    _ => fail("select")
  }
  assert_eq(rows.length(), 1)
  assert_eq(rows[0][0], Some(payload))
  let _ = conn.execute("DROP TABLE shanhai_inj", []) catch { _ => 0L }
}

///|
/// A binary column whose bytes are not valid UTF-8 must raise, not become
/// U+FFFD text. The text protocol cannot carry binary losslessly, so the
/// driver says so instead of corrupting the value silently.
test "non-UTF-8 column bytes raise Decode instead of U+FFFD" {
  let conn = match local_conn() {
    Some(c) => c
    None => return
  }
  defer conn.close()
  // `x'ff'` is a hex literal that yields the single byte 0xFF. A string
  // escape like `\xff` does NOT work: MySQL and MariaDB treat an unknown
  // escape as the character itself, so `'\xff'` is the three-byte text "xff",
  // which is valid UTF-8 and never exercises the decode path.
  let refused = try {
    let _ = conn.query("SELECT CAST(x'ff' AS BINARY)", [])
    false
  } catch {
    // The column index names where the bad value was, not a sentence.
    MysqlError::Decode(column~) if column == 0 => true
    _ => false
  }
  assert_true(refused)
}

///|
/// Valid UTF-8 through the same path still decodes normally.
test "valid text is not refused by the binary check" {
  let conn = match local_conn() {
    Some(c) => c
    None => return
  }
  defer conn.close()
  let rows = conn.query("SELECT 'héllo'", []) catch { _ => fail("query") }
  assert_eq(rows[0][0], Some("héllo"))
}
