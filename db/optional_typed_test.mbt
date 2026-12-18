///|
priv struct PartnerLookup {
  name : String
}

///|
let optional_decode_calls : Array[String] = []

///|
impl RowDecoder for PartnerLookup with fn decode(row) {
  optional_decode_calls.push("call")
  match row.get("name") {
    Some(Text(name)) => Some({ name, })
    _ => None
  }
}

///|
test "strict SQLite typed lookup does not pick a row from duplicate external references" {
  optional_decode_calls.clear()
  let conn = Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TABLE partners (id INTEGER, ref TEXT, name TEXT); " +
    "INSERT INTO partners VALUES (1,'import-duplicate','First'), " +
    "(2,'import-duplicate','Second'), (3,'import-valid','Only'), " +
    "(4,'import-bad',NULL)",
  )
  let stmt = conn.prepare("SELECT name FROM partners WHERE ref = ? ORDER BY id")
  defer stmt.finalize()
  let missing : PartnerLookup? = stmt.optional_typed([Text("unknown")])
  assert_true(missing is None)
  let duplicate = try {
    let _ : PartnerLookup? = stmt.optional_typed([Text("import-duplicate")])
    "unexpected success"
  } catch {
    DbError::Decode(text) => text
    e => raise e
  }
  assert_eq(duplicate, "expected_at_most_one_result_row")
  assert_eq(optional_decode_calls.length(), 0)

  let invalid = try {
    let _ : PartnerLookup? = stmt.optional_typed([Text("import-bad")])
    "unexpected success"
  } catch {
    DbError::Decode(text) => text
    e => raise e
  }
  assert_eq(invalid, "result_row=1")
  let unique : PartnerLookup? = stmt.optional_typed([Text("import-valid")])
  assert_eq(unique.map(record => record.name), Some("Only"))
  assert_eq(optional_decode_calls.length(), 2)

  // The legacy first-row accessor keeps its documented behavior.
  let legacy : PartnerLookup? = stmt.one_typed([Text("import-duplicate")])
  assert_eq(legacy.map(record => record.name), Some("First"))
  assert_eq(optional_decode_calls.length(), 3)
}

///|
test "SQLite strict optional read reports step failures rather than decoding a partial result" {
  let conn = Conn::memory()
  defer conn.close()
  let stmt = conn.prepare(
    "WITH records(pos) AS (VALUES (1), (2)) " +
    "SELECT CASE WHEN pos = 1 THEN 'First' ELSE abs(?) END AS name FROM records",
  )
  defer stmt.finalize()
  optional_decode_calls.clear()
  let min_int = -9223372036854775807L - 1L
  // The first row is readable, but reading the second produces a normal
  // SQLite integer overflow. That is not a successful one-row query.
  let step_failed = try {
    let _ : PartnerLookup? = stmt.optional_typed([Integer(min_int)])
    false
  } catch {
    DbError::Step(message) => message.contains("integer overflow")
    e => raise e
  }
  assert_true(step_failed)
  assert_eq(optional_decode_calls.length(), 0)
  let legacy : PartnerLookup? = stmt.one_typed([Integer(1L)])
  assert_eq(legacy.map(record => record.name), Some("First"))
}

///|
test "SQLite strict optional decode error does not roll back RETURNING writes" {
  let conn = Conn::memory()
  defer conn.close()
  conn.exec("CREATE TABLE notes (id INTEGER, name TEXT)")
  let insert = conn.prepare(
    "INSERT INTO notes VALUES (1,'a'), (2,'b') RETURNING name",
  )
  defer insert.finalize()
  let rejected = try {
    let _ : PartnerLookup? = insert.optional_typed([])
    false
  } catch {
    DbError::Decode("expected_at_most_one_result_row") => true
    e => raise e
  }
  assert_true(rejected)
  let count = conn.prepare("SELECT COUNT(*) FROM notes")
  defer count.finalize()
  assert_eq(count.first([]).unwrap().at(0), Some(Integer(2L)))
}
