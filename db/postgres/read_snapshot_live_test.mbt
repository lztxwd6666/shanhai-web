///|
async test "read snapshot keeps multi-query catalog visibility stable" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  guard local_pg() is Some(other) else { fail("second fixture connection") }
  defer other.close()
  ignore(other.execute("CREATE TEMP TABLE snapshot_seed (id integer)"))
  let schemas = other.query("SELECT pg_my_temp_schema()::text")
  guard schemas is [[Some(schema)]] else { fail("missing fixture namespace") }
  let query = "SELECT count(*) FROM pg_class WHERE relnamespace = $1::oid AND relname = $2"
  let params : Array[Param] = [Text(schema), Text("snapshot_added_item")]
  let returned = conn.read_snapshot(async fn(tx) {
    assert_eq(tx.query("SHOW transaction_isolation"), [
      [Some("repeatable read")],
    ])
    assert_eq(tx.query("SHOW transaction_read_only"), [[Some("on")]])
    assert_eq(tx.query_params(query, params), [[Some("0")]])
    ignore(other.execute("CREATE TEMP TABLE snapshot_added_item (id integer)"))
    assert_eq(tx.query_params(query, params), [[Some("0")]])
    "complete"
  })
  assert_eq(returned, "complete")
  assert_eq(conn.query_params(query, params), [[Some("1")]])
}

///|
async test "read snapshot rejects an active transaction without ending it" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  conn.transaction(async fn(tx) {
    let refused = try {
      tx.read_snapshot(_ => ())
      false
    } catch {
      PgError::Invalid("read_snapshot_requires_idle_connection") => true
      e => raise e
    }
    assert_true(refused)
    assert_eq(tx.query("SELECT 1"), [[Some("1")]])
  })
}
