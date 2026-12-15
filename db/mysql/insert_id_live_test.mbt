///|
test "MariaDB reports the existing affected count and first generated ID together" {
  guard local_conn() is Some(conn) else { return }
  defer conn.close()
  ignore(
    conn.execute(
      "CREATE TEMPORARY TABLE items (id bigint unsigned AUTO_INCREMENT PRIMARY KEY, label varchar(20))",
      [],
    ),
  )
  assert_eq(
    conn.execute_with_insert_id("INSERT INTO items (label) VALUES (?),(?)", [
      "north", "south",
    ]),
    (2L, Some(1UL)),
  )
  assert_eq(
    conn.execute_with_insert_id("UPDATE items SET label = ? WHERE id = ?", [
      "east", "2",
    ]),
    (1L, None),
  )
  assert_eq(conn.execute_with_insert_id("SELECT ?", ["control"]), (0L, None))
  assert_eq(conn.execute("INSERT INTO items (label) VALUES (?)", ["west"]), 1L)
  assert_eq(conn.query("SELECT label FROM items WHERE id = ?", ["3"]), [
    [Some("west")],
  ])
}

///|
test "MariaDB insert ID can retain the upper unsigned bigint range" {
  guard local_conn() is Some(conn) else { return }
  defer conn.close()
  ignore(
    conn.execute(
      "CREATE TEMPORARY TABLE items (id bigint unsigned AUTO_INCREMENT PRIMARY KEY, label varchar(20)) " +
      "AUTO_INCREMENT=9223372036854775808",
      [],
    ),
  )
  let result = conn.execute_with_insert_id(
    "INSERT INTO items (label) VALUES (?)",
    ["reading"],
  )
  assert_eq(result, (1L, Some(9223372036854775808UL)))
  assert_eq(conn.query("SELECT id FROM items WHERE label = ?", ["reading"]), [
    [Some("9223372036854775808")],
  ])
}

///|
test "MariaDB ID execution still propagates an ordinary error in a later result" {
  guard maria_live() is Some(conn) else { return }
  defer conn.close()
  ignore(
    conn.execute(
      "CREATE TEMPORARY TABLE items (amount int, CONSTRAINT positive_amount CHECK (amount > 0))",
      [],
    ),
  )
  let sql = "BEGIN NOT ATOMIC SELECT ?; INSERT INTO items VALUES (?); END"
  let rejected = try {
    ignore(conn.execute_with_insert_id(sql, ["first", "-1"]))
    false
  } catch {
    MysqlError::Query(message) => message.contains("positive_amount")
    e => raise e
  }
  assert_true(rejected)
  assert_eq(conn.query("SELECT ?", ["reused"]), [[Some("reused")]])
}
