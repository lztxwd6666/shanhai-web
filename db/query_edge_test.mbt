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

///|
test "returning renders several columns" {
  let sql = @db.Insert::new("t")
    .set(["name"], [@db.Text("ada")])
    .returning_columns(["id", "created_at"])
    .to_sql() catch {
      _ => fail("render")
    }
  assert_eq(
    sql.text,
    "INSERT INTO t (name) VALUES (?) RETURNING id, created_at",
  )
  assert_eq(sql.params, [@db.Text("ada")])
}

///|
test "a returning column that is not a plain identifier is refused" {
  let refused = try {
    let _ = @db.Insert::new("t")
      .set(["name"], [@db.Text("ada")])
      .returning_columns(["id;drop"])
      .to_sql()
    false
  } catch {
    @db.DbError::Invalid(_) => true
    _ => false
  }
  assert_true(refused)
}

///|
test "an empty returning list renders no RETURNING clause" {
  let sql = @db.Insert::new("t")
    .set(["name"], [@db.Text("ada")])
    .returning_columns([])
    .to_sql() catch {
      _ => fail("render")
    }
  assert_eq(sql.text, "INSERT INTO t (name) VALUES (?)")
}

///|
test "returning one column still renders a single RETURNING clause" {
  let sql = @db.Insert::new("t")
    .set(["name"], [@db.Text("ada")])
    .returning("id")
    .to_sql() catch {
      _ => fail("render")
    }
  assert_eq(sql.text, "INSERT INTO t (name) VALUES (?) RETURNING id")
}

///|
test "default values renders a column-less insert" {
  let sql = @db.Insert::new("t")
    .default_values()
    .returning_columns(["id"])
    .to_sql() catch {
      _ => fail("render")
    }
  assert_eq(sql.text, "INSERT INTO t DEFAULT VALUES RETURNING id")
  assert_eq(sql.params.length(), 0)
}

///|
test "default values and set cannot be combined" {
  let refused = try {
    let _ = @db.Insert::new("t")
      .default_values()
      .set(["name"], [@db.Text("ada")])
      .to_sql()
    false
  } catch {
    @db.DbError::Invalid(_) => true
    _ => false
  }
  assert_true(refused)
}

///|
test "default values and row cannot be combined" {
  let refused = try {
    let _ = @db.Insert::new("t")
      .default_values()
      .row([@db.Text("ada")])
      .to_sql()
    false
  } catch {
    @db.DbError::Invalid(_) => true
    _ => false
  }
  assert_true(refused)
}

///|
test "an insert with no columns and no default values is refused" {
  let refused = try {
    let _ = @db.Insert::new("t").to_sql()
    false
  } catch {
    @db.DbError::Invalid(_) => true
    _ => false
  }
  assert_true(refused)
}
