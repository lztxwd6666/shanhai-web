///|
/// The MySQL driver, verified against a local server; skipped when absent.
fn local_conn() -> Conn? {
  Some(
    Conn::open(user="root", password="helloyyszx123", database="shanhai_test"),
  ) catch {
    _ => None
  }
}

///|
test "dll loads" {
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
