///|
/// Builder edge cases.

///|
test "offset without limit is refused" {
  let refused = try {
    let _ = @db.Select::new("t").offset(5).to_sql()
    false
  } catch {
    @db.DbError::Invalid(_) => true
    _ => false
  }
  assert_true(refused)
}

///|
test "an empty IN list is refused" {
  let refused = try {
    let _ = @db.Select::new("t").where_in("id", []).to_sql()
    false
  } catch {
    @db.DbError::Invalid(_) => true
    _ => false
  }
  assert_true(refused)
}

///|
test "limit then offset is accepted" {
  let sql = @db.Select::new("t").limit(10).offset(5).to_sql() catch {
      _ => fail("render")
    }
  assert_eq(sql.text, "SELECT * FROM t LIMIT 10 OFFSET 5")
}
