///|
/// White-box tests for the SQL text the typed PostgreSQL table builds.
///
/// The text is pinned here so a mistake in the placeholder numbering, in the
/// `RETURNING` list, or in the `DEFAULT VALUES` shape is caught without a
/// server. The live tests then only have to prove that the server accepts
/// what these strings say.

///|
test "insert_get renders dollar placeholders and the returning columns" {
  let sql = insert_get_sql("t", ["id", "created_at"], [
    ("name", @db.Text("ada")),
  ]) catch {
    _ => fail("render")
  }
  assert_eq(
    sql.text,
    "INSERT INTO t (name) VALUES ($1) RETURNING id, created_at",
  )
  assert_eq(sql.params, [@db.Text("ada")])
}

///|
test "insert_get with no values renders DEFAULT VALUES" {
  let sql = insert_get_sql("t", ["id"], []) catch { _ => fail("render") }
  assert_eq(sql.text, "INSERT INTO t DEFAULT VALUES RETURNING id")
  assert_eq(sql.params.length(), 0)
}

///|
test "insert_get refuses a table with no columns to return" {
  let refused = try {
    let _ = insert_get_sql("t", [], [("name", @db.Text("ada"))])
    false
  } catch {
    PgError::Invalid(_) => true
    _ => false
  }
  assert_true(refused)
}

///|
test "update_where numbers the assignment and the predicate in one run" {
  let sql = update_where_sql(
    "t",
    [("name", @db.Text("new")), ("version", @db.Integer(2L))],
    [
      @db.Predicate::Eq("id", @db.Text("x")),
      @db.Predicate::Eq("version", @db.Integer(1L)),
    ],
  ) catch {
    _ => fail("render")
  }
  assert_eq(
    sql.text,
    "UPDATE t SET name = $1, version = $2 WHERE id = $3 AND version = $4",
  )
  assert_eq(sql.params.length(), 4)
}

///|
test "delete_where renders its predicates" {
  let sql = delete_where_sql("t", [@db.Predicate::Eq("id", @db.Text("x"))]) catch {
    _ => fail("render")
  }
  assert_eq(sql.text, "DELETE FROM t WHERE id = $1")
  assert_eq(sql.params, [@db.Text("x")])
}

///|
test "a delete predicate with no value renders IS NULL and binds nothing" {
  let sql = delete_where_sql("t", [@db.Predicate::IsNull("deleted_at")]) catch {
    _ => fail("render")
  }
  assert_eq(sql.text, "DELETE FROM t WHERE deleted_at IS NULL")
  assert_eq(sql.params.length(), 0)
}

///|
test "typed write renderers never emit an unguarded statement" {
  for kind in ["update", "delete"] {
    let rejected = try {
      if kind == "update" {
        ignore(update_where_sql("users", [("name", @db.Text("Ada"))], []))
      } else {
        ignore(delete_where_sql("users", []))
      }
      false
    } catch {
      PgError::Invalid(_) => true
      _ => false
    }
    assert_true(rejected, msg=kind)
  }
}

///|
test "insert id decoder requires one row and one column" {
  let key = @db.Row::new(["id"], [@db.Integer(9007199254740993L)])
  assert_eq(read_inserted_id([key]), 9007199254740993L)
  for
    (rows, expected) in [
      ([], "insert returned no row"),
      ([key, key], "insert returned multiple rows"),
      ([@db.Row::new([], [])], "inserted id missing"),
      (
        [@db.Row::new(["id", "other"], [@db.Integer(1L), @db.Null])],
        "insert returned multiple columns",
      ),
      ([@db.Row::new(["id"], [@db.Null])], "inserted id did not decode"),
    ] {
    let message = try {
      ignore(read_inserted_id(rows))
      "unexpected success"
    } catch {
      PgError::Decode(message) => message
      e => raise e
    }
    assert_eq(message, expected)
  }
}
