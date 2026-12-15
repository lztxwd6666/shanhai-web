///|
test "UPDATE and DELETE returning preserve bind order and replace result columns" {
  let filter = Filter::any([
    Filter::pred(Eq("team", Text("O'Brien"))),
    Filter::pred(IsNull("team")),
  ])
  let update = Update::new("main.members")
    .set("name", Text("山海"))
    .where_eq("tenant", Integer(7L))
    .where_filter(filter)
  let remove = Delete::new("members").where_filter(filter)
  let fields = ["name", "id"]
  let updated = update.returning("prior").returning_columns(fields)
  let deleted = remove.returning_columns(fields)
  fields.clear()
  let sql = updated.to_sql(style=Dollar)
  assert_eq(
    sql.text,
    "UPDATE main.members SET name = $1 WHERE tenant = $2 AND (team = $3 OR team IS NULL) RETURNING name, id",
  )
  assert_eq(sql.params, [Text("山海"), Integer(7L), Text("O'Brien")])
  assert_eq(
    deleted.to_sql().text,
    "DELETE FROM members WHERE (team = ? OR team IS NULL) RETURNING name, id",
  )
  let single = deleted.returning("id").to_sql(style=Dollar)
  assert_eq(
    single.text,
    "DELETE FROM members WHERE (team = $1 OR team IS NULL) RETURNING id",
  )
  assert_eq(single.params, [Text("O'Brien")])
  assert_eq(updated.returning_columns([]).to_sql().text, update.to_sql().text)
  assert_eq(deleted.returning_columns([]).to_sql().text, remove.to_sql().text)
}

///|
test "UPDATE and DELETE returning require bare result names" {
  for style in [@db.Question, @db.Dollar] {
    for field in ["", "members.id", "*", "lower(name)", "id AS user_id"] {
      for update in [true, false] {
        let invalid = try {
          if update {
            ignore(
              Update::new("members")
              .set("name", Null)
              .returning(field)
              .to_sql(style~),
            )
          } else {
            ignore(
              Delete::new("members")
              .returning_columns(["id", field])
              .to_sql(style~),
            )
          }
          false
        } catch {
          DbError::Invalid(_) => true
          _ => false
        }
        assert_true(invalid)
      }
    }
  }
}

///|
test "SQLite returns all changed rows, deleted values and empty results on no match" {
  let conn = Conn::memory()
  defer conn.close()
  if !sqlite_supports_returning(conn) {
    println("skipping: SQLite 3.35 or newer is required for RETURNING")
    return
  }
  conn.exec(
    "CREATE TABLE docs (id INTEGER PRIMARY KEY, name TEXT, revision INTEGER); " +
    "INSERT INTO docs VALUES (1, 'Ada', 1), (2, 'Ben', 1), (3, 'Else', 0)",
  )
  let edit = Update::new("docs")
    .set("name", Text("O'Brien"))
    .set("revision", Integer(2L))
    .where_eq("revision", Integer(1L))
    .returning_columns(["id", "name", "revision"])
    .to_sql()
  let update = conn.prepare(edit.text)
  defer update.finalize()
  let rows = update.all(edit.params)
  assert_eq(conn.changes(), 2L)
  assert_eq(rows.length(), 2)
  for row in rows {
    assert_eq(row_text(row, "name"), Some("O'Brien"))
    assert_eq(row_int(row, "revision"), Some(2L))
  }
  assert_eq(update.all(edit.params).length(), 0)
  assert_eq(conn.changes(), 0L)
  let del = Delete::new("docs")
    .where_eq("revision", Integer(2L))
    .returning("id")
    .to_sql()
  let remove = conn.prepare(del.text)
  defer remove.finalize()
  let ids = remove.all(del.params).map(row => row_int(row, "id"))
  assert_eq(ids.length(), 2)
  assert_true(ids.contains(Some(1L)) && ids.contains(Some(2L)))
  assert_eq(conn.changes(), 2L)
  assert_eq(remove.all(del.params).length(), 0)
  assert_eq(conn.changes(), 0L)
}

///|
test "existing INSERT returning still accepts a qualified PostgreSQL reference" {
  let insert = Insert::new("docs")
    .set(["name"], [Text("new")])
    .returning("docs.id")
    .to_sql(style=Dollar)
  assert_eq(
    insert.text,
    "INSERT INTO docs (name) VALUES ($1) RETURNING docs.id",
  )
}

///|
test "SQLite RETURNING reports the deferred foreign key failure from reset" {
  let conn = Conn::memory()
  defer conn.close()
  if !sqlite_supports_returning(conn) {
    println("skipping: SQLite 3.35 or newer is required for RETURNING")
    return
  }
  conn.exec(
    "CREATE TABLE projects (id INTEGER PRIMARY KEY); " +
    "CREATE TABLE notes (id INTEGER PRIMARY KEY, project_id INTEGER NOT NULL REFERENCES projects(id) DEFERRABLE INITIALLY DEFERRED)",
  )
  let other = Conn::memory()
  defer other.close()
  other.exec(
    "CREATE TABLE names (name TEXT UNIQUE); INSERT INTO names VALUES ('used')",
  )
  let conflict = try {
    other.exec("INSERT INTO names VALUES ('used')")
    false
  } catch {
    DbError::Step(message) => message.contains("UNIQUE")
    e => raise e
  }
  assert_true(conflict)
  let stmt = conn.prepare(
    "INSERT INTO notes (project_id) VALUES (?) RETURNING id",
  )
  defer stmt.finalize()
  stmt.bind([Integer(404L)])
  assert_eq(stmt.step(), StepResult::Row)
  assert_eq(row_int(stmt.row(), "id"), Some(1L))
  let reset_message = try {
    stmt.reset()
    "no reset error"
  } catch {
    DbError::Bind(message) => message
    e => raise e
  }
  let notes = Table::new(
    name="notes",
    id_column="id",
    columns=["id", "project_id"],
    decode=row => row_int(row, "project_id"),
  )
  let typed_message = try {
    ignore(notes.insert_get(conn, [("project_id", Integer(404L))]))
    "no typed insert error"
  } catch {
    DbError::Bind(message) => message
    e => raise e
  }
  assert_eq([reset_message, typed_message], [
    "FOREIGN KEY constraint failed", "FOREIGN KEY constraint failed",
  ])
  assert_eq(notes.count(conn), 0L)
  conn.exec("INSERT INTO projects VALUES (404)")
  assert_eq(notes.insert_get(conn, [("project_id", Integer(404L))]), 404L)
  assert_eq(notes.count(conn), 1L)
}
