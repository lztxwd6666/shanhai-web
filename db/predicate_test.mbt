///|
/// Write-side predicate tests.
///
/// Every operator is pinned by its exact SQL text and its exact parameter
/// list: a predicate that renders the wrong operator, or that binds its value
/// in the wrong order, is a silent write against the wrong rows.

///|
fn update_with(predicate : @db.Predicate) -> @db.Sql raise @db.DbError {
  @db.Update::new("t").set("x", @db.Integer(1L)).where_pred(predicate).to_sql()
}

///|
test "Eq renders an equals sign and binds the value" {
  let sql = update_with(@db.Predicate::Eq("a", @db.Integer(7L))) catch {
    _ => fail("render")
  }
  assert_eq(sql.text, "UPDATE t SET x = ? WHERE a = ?")
  assert_eq(sql.params, [@db.Integer(1L), @db.Integer(7L)])
}

///|
test "Ne renders a not-equals sign" {
  let sql = update_with(@db.Predicate::Ne("a", @db.Integer(7L))) catch {
    _ => fail("render")
  }
  assert_eq(sql.text, "UPDATE t SET x = ? WHERE a <> ?")
  assert_eq(sql.params, [@db.Integer(1L), @db.Integer(7L)])
}

///|
test "Gt renders a greater-than sign" {
  let sql = update_with(@db.Predicate::Gt("a", @db.Integer(7L))) catch {
    _ => fail("render")
  }
  assert_eq(sql.text, "UPDATE t SET x = ? WHERE a > ?")
  assert_eq(sql.params, [@db.Integer(1L), @db.Integer(7L)])
}

///|
test "Ge renders a greater-than-or-equals sign" {
  let sql = update_with(@db.Predicate::Ge("a", @db.Integer(7L))) catch {
    _ => fail("render")
  }
  assert_eq(sql.text, "UPDATE t SET x = ? WHERE a >= ?")
  assert_eq(sql.params, [@db.Integer(1L), @db.Integer(7L)])
}

///|
test "Lt renders a less-than sign" {
  let sql = update_with(@db.Predicate::Lt("a", @db.Integer(7L))) catch {
    _ => fail("render")
  }
  assert_eq(sql.text, "UPDATE t SET x = ? WHERE a < ?")
  assert_eq(sql.params, [@db.Integer(1L), @db.Integer(7L)])
}

///|
test "Le renders a less-than-or-equals sign" {
  let sql = update_with(@db.Predicate::Le("a", @db.Integer(7L))) catch {
    _ => fail("render")
  }
  assert_eq(sql.text, "UPDATE t SET x = ? WHERE a <= ?")
  assert_eq(sql.params, [@db.Integer(1L), @db.Integer(7L)])
}

///|
test "Like renders the LIKE operator" {
  let sql = update_with(@db.Predicate::Like("a", @db.Text("a%"))) catch {
    _ => fail("render")
  }
  assert_eq(sql.text, "UPDATE t SET x = ? WHERE a LIKE ?")
  assert_eq(sql.params, [@db.Integer(1L), @db.Text("a%")])
}

///|
test "In renders one placeholder per value, in order" {
  let sql = update_with(
    @db.Predicate::In("a", [@db.Integer(1L), @db.Integer(2L)]),
  ) catch {
    _ => fail("render")
  }
  assert_eq(sql.text, "UPDATE t SET x = ? WHERE a IN (?, ?)")
  assert_eq(sql.params, [@db.Integer(1L), @db.Integer(1L), @db.Integer(2L)])
}

///|
test "IsNull renders no value and binds nothing" {
  let sql = update_with(@db.Predicate::IsNull("a")) catch {
    _ => fail("render")
  }
  assert_eq(sql.text, "UPDATE t SET x = ? WHERE a IS NULL")
  assert_eq(sql.params, [@db.Integer(1L)])
}

///|
test "IsNotNull renders no value and binds nothing" {
  let sql = update_with(@db.Predicate::IsNotNull("a")) catch {
    _ => fail("render")
  }
  assert_eq(sql.text, "UPDATE t SET x = ? WHERE a IS NOT NULL")
  assert_eq(sql.params, [@db.Integer(1L)])
}

///|
test "delete chains predicates with AND and keeps the parameter order" {
  let sql = @db.Delete::new("t")
    .where_pred(@db.Predicate::Eq("a", @db.Integer(1L)))
    .where_pred(@db.Predicate::Ne("b", @db.Integer(2L)))
    .to_sql() catch {
      _ => fail("render")
    }
  assert_eq(sql.text, "DELETE FROM t WHERE a = ? AND b <> ?")
  assert_eq(sql.params, [@db.Integer(1L), @db.Integer(2L)])
}

///|
test "a soft-delete guard renders IS NULL and binds only the assignment" {
  let sql = @db.Update::new("t")
    .set("deleted_at", @db.Text("now"))
    .where_pred(@db.Predicate::IsNull("deleted_at"))
    .to_sql() catch {
      _ => fail("render")
    }
  assert_eq(sql.text, "UPDATE t SET deleted_at = ? WHERE deleted_at IS NULL")
  assert_eq(sql.params.length(), 1)
}

///|
test "an empty IN list is refused" {
  let refused = try {
    let _ = update_with(@db.Predicate::In("a", []))
    false
  } catch {
    @db.DbError::Invalid(_) => true
    _ => false
  }
  assert_true(refused)
}

///|
test "a column name that is not a plain identifier is refused" {
  let refused = try {
    let _ = update_with(@db.Predicate::Eq("a;drop", @db.Integer(1L)))
    false
  } catch {
    @db.DbError::Invalid(_) => true
    _ => false
  }
  assert_true(refused)
}

///|
test "where_eq on NULL still renders an equals sign and binds the NULL" {
  let sql = @db.Update::new("t")
    .set("x", @db.Integer(1L))
    .where_eq("a", @db.Null)
    .to_sql() catch {
      _ => fail("render")
    }
  assert_eq(sql.text, "UPDATE t SET x = ? WHERE a = ?")
  assert_eq(sql.params, [@db.Integer(1L), @db.Null])
}

///|
test "a bare update without a predicate stays a whole-table write" {
  let sql = @db.Update::new("t").set("x", @db.Integer(1L)).to_sql() catch {
      _ => fail("render")
    }
  assert_eq(sql.text, "UPDATE t SET x = ?")
  assert_eq(sql.params.length(), 1)
}

///|
test "flat IN conditions snapshot values across select, count, update and delete" {
  let selection = [@db.Integer(2L), @db.Integer(4L)]
  let predicate = @db.In("id", selection)
  let single = @db.Select::new("orders").where_pred(predicate)
  let many = @db.Select::new("orders").where_all([predicate])
  let update = @db.Update::new("orders")
    .set("state", @db.Text("packed"))
    .where_pred(predicate)
  let remove = @db.Delete::new("orders").where_pred(predicate)
  selection.clear()
  selection.push(@db.Integer(9L))

  for style in [@db.Question, @db.Dollar] {
    assert_eq(
      [
        single.to_sql(style~).params,
        many.to_sql(style~).params,
        many.to_count_sql(style~).params,
        update.to_sql(style~).params,
        remove.to_sql(style~).params,
      ],
      [
        [@db.Integer(2L), @db.Integer(4L)],
        [@db.Integer(2L), @db.Integer(4L)],
        [@db.Integer(2L), @db.Integer(4L)],
        [@db.Text("packed"), @db.Integer(2L), @db.Integer(4L)],
        [@db.Integer(2L), @db.Integer(4L)],
      ],
    )
  }
  assert_eq(@db.Select::new("orders").where_pred(predicate).to_sql().params, [
    @db.Integer(9L),
  ])
}
