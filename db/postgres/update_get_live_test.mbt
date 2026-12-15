///|
fn update_docs(
  columns~ : Array[String] = ["name"],
  reject~ : Bool = false,
) -> PgTable[String] raise PgError {
  PgTable::new(name="docs", id_column="id", columns~, decode=row => {
    if reject {
      None
    } else {
      @db.row_text(row, "name")
    }
  })
}

///|
async test "update_get binds a text key and returns the descriptor-decoded updated row" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  ignore(
    conn.execute(
      "CREATE TEMPORARY TABLE docs (id text PRIMARY KEY, name text, note text)",
    ),
  )
  ignore(
    conn.execute(
      "INSERT INTO docs VALUES ('doc''1','old',NULL), ('doc2','second',NULL)",
    ),
  )
  let docs = update_docs()
  let row = docs.update_get(conn, @db.Text("doc'1"), [
    ("name", @db.Text("O'Brien 山海")),
  ])
  assert_eq(row, Some("O'Brien 山海"))
  assert_eq(
    docs.update_get(conn, @db.Text("missing"), [("name", @db.Text("absent"))]),
    None,
  )
  assert_eq(docs.list(conn), ["O'Brien 山海", "second"])
}

///|
async test "update_get validates assignments and keys before I/O" {
  guard local_pg() is Some(conn) else { return }
  conn.close()
  let docs = update_docs()
  let name = ("name", @db.Text("new"))
  for
    (id, values) in [
      (@db.Null, [name]),
      (@db.Real(0.0 / 0.0), [name]),
      (@db.Integer(1L), []),
      (@db.Integer(1L), [("note", @db.Null)]),
      (@db.Integer(1L), [name, name]),
    ] {
    let rejected = try {
      ignore(docs.update_get(conn, id, values))
      false
    } catch {
      PgError::Invalid(_) => true
      _ => false
    }
    assert_true(rejected)
  }
}

///|
async test "update_get rolls back every match when the key is not unique" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  ignore(conn.execute("CREATE TEMPORARY TABLE docs (id integer, name text)"))
  ignore(
    conn.execute(
      "INSERT INTO docs VALUES (1,'first'), (1,'second'), (2,'untouched')",
    ),
  )
  let docs = update_docs()
  let many = try {
    ignore(
      docs.update_get(conn, @db.Integer(1L), [("name", @db.Text("changed"))]),
    )
    false
  } catch {
    PgError::Invalid(message) => message.contains("multiple")
    _ => false
  }
  assert_eq(docs.count_where(conn, [@db.Eq("name", @db.Text("changed"))]), 0L)
  assert_true(many)
  assert_eq(docs.count(conn), 3L)
}

///|
async test "update_get rolls back decode or uniqueness failures without discarding outer writes" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  ignore(
    conn.execute(
      "CREATE TEMPORARY TABLE docs (id INTEGER PRIMARY KEY, name text UNIQUE)",
    ),
  )
  ignore(conn.execute("INSERT INTO docs VALUES (1,'original')"))
  let docs = update_docs()
  let rejecting = update_docs(reject=true)
  conn.transaction(async fn(c) {
    ignore(c.execute("INSERT INTO docs VALUES (2,'outer')"))
    let decode = try {
      ignore(
        rejecting.update_get(c, @db.Integer(1L), [("name", @db.Text("changed"))]),
      )
      false
    } catch {
      PgError::Decode(_) => true
      _ => false
    }
    assert_true(decode)
    assert_eq(docs.list(c), ["original", "outer"])
    let conflict = try {
      ignore(docs.update_get(c, @db.Integer(1L), [("name", @db.Text("outer"))]))
      false
    } catch {
      PgError::Server(code~, ..) => code == "23505"
      _ => false
    }
    assert_true(conflict)
    assert_eq(docs.list(c), ["original", "outer"])
    assert_eq(
      docs.update_get(c, @db.Integer(1L), [("name", @db.Text("new"))]),
      Some("new"),
    )
  })
  assert_eq(docs.list(conn), ["new", "outer"])
}

///|
async test "PostgreSQL update_get None does not undo side effects of a suppressing trigger" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  ignore(
    conn.execute(
      "CREATE TEMPORARY TABLE docs (id INTEGER PRIMARY KEY, name text)",
    ),
  )
  ignore(conn.execute("INSERT INTO docs VALUES (1,'original')"))
  ignore(conn.execute("CREATE TEMPORARY TABLE update_audit (note text)"))
  ignore(
    conn.execute(
      "CREATE FUNCTION pg_temp.skip_edit() RETURNS trigger LANGUAGE plpgsql AS $$BEGIN INSERT INTO pg_temp.update_audit VALUES ('skipped'); RETURN NULL; END;$$",
    ),
  )
  ignore(
    conn.execute(
      "CREATE TRIGGER skip_edit BEFORE UPDATE ON pg_temp.docs FOR EACH ROW EXECUTE PROCEDURE pg_temp.skip_edit()",
    ),
  )
  let docs = update_docs()
  assert_eq(
    docs.update_get(conn, @db.Integer(1L), [("name", @db.Text("new"))]),
    None,
  )
  assert_eq(docs.find(conn, @db.Integer(1L)), Some("original"))
  assert_eq(conn.query("SELECT note FROM pg_temp.update_audit"), [
    [Some("skipped")],
  ])
}
