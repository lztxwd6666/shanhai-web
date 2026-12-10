///|
/// Typed-table tests that need no server.

///|
test "a qualified column name is refused, a qualified table name is not" {
  let refused = try {
    let _table : PgTable[Int64] = PgTable::new(
      name="users",
      id_column="id",
      columns=["users.id"],
      decode=fn(_row : @db.Row) -> Int64? { None },
    )
    let _ = _table
    false
  } catch {
    PgError::Invalid(_) => true
    _ => false
  }
  assert_true(refused)
  let refused_id = try {
    let _table : PgTable[Int64] = PgTable::new(
      name="users",
      id_column="users.id",
      columns=["id"],
      decode=fn(_row : @db.Row) -> Int64? { None },
    )
    let _ = _table
    false
  } catch {
    PgError::Invalid(_) => true
    _ => false
  }
  assert_true(refused_id)
  let accepted = PgTable::new(
    name="public.users",
    id_column="id",
    columns=["id", "name"],
    decode=fn(_row : @db.Row) -> Int64? { None },
  ) catch {
    _ => fail("table")
  }
  ignore(accepted)
}
