///|
priv suberror TableDemoRollback {
  TableDemoRollback
}

///|
#derive(Eq)
priv struct Note {
  id : Int64
  title : String
  body : String?
  payload : Bytes?
}

///|
fn required_env(name : String) -> String raise {
  let value = @env.get_env_var(name).unwrap_or("")
  guard !value.is_empty() else { raise Failure("missing " + name) }
  value
}

///|
fn demo_port() -> Int32 raise {
  let port = @string.parse_int(
    @env.get_env_var("SHANHAI_MYSQL_PORT").unwrap_or("3306"),
  )
  guard port > 0 && port <= 65535 else {
    raise Failure("invalid SHANHAI_MYSQL_PORT")
  }
  port
}

///|
fn decode_note(row : @db.Row) -> Note? {
  let id = match row.get("id") {
    Some(@db.Integer(value)) => value
    _ => return None
  }
  let title = match row.get("title") {
    Some(@db.Text(value)) => value
    _ => return None
  }
  let body = match row.get("body") {
    Some(@db.Null) => None
    Some(@db.Text(value)) => Some(value)
    _ => return None
  }
  let payload = match row.get("payload") {
    Some(@db.Null) => None
    Some(@db.Blob(value)) => Some(value)
    _ => return None
  }
  Some({ id, title, body, payload, })
}

///|
fn note_table() -> @mysql.Table[Note] raise @mysql.MysqlError {
  let int : @mysql.ColumnType = Int
  let text : @mysql.ColumnType = Text
  let bytes : @mysql.ColumnType = Bytes
  @mysql.Table::new(
    name="shanhai_table_demo",
    id_column="id",
    columns=["id", "title", "body", "payload"],
    types=Map([("id", int), ("title", text), ("body", text), ("payload", bytes)]),
    decode=decode_note,
  )
}

///|
fn run_demo() -> Unit raise {
  let conn = @mysql.Conn::open(
    host=@env.get_env_var("SHANHAI_MYSQL_HOST").unwrap_or("127.0.0.1"),
    port=demo_port(),
    user=required_env("SHANHAI_MYSQL_USER"),
    password=@env.get_env_var("SHANHAI_MYSQL_PASSWORD").unwrap_or(""),
    database=required_env("SHANHAI_MYSQL_DATABASE"),
  )
  defer conn.close()
  ignore(
    conn.execute(
      "CREATE TEMPORARY TABLE shanhai_table_demo (id BIGINT PRIMARY KEY AUTO_INCREMENT, title VARCHAR(64) NOT NULL, body VARCHAR(128) NULL, payload BLOB NULL) ENGINE=InnoDB",
      [],
    ),
  )
  let table = note_table()
  let first = table.insert_get(conn, [
    ("title", @db.Text("first")),
    ("body", @db.Text("hello")),
    ("payload", @db.Blob(b"\x00\xff")),
  ])
  guard first.id == 1L &&
    first.title == "first" &&
    first.body == Some("hello") &&
    first.payload == Some(b"\x00\xff") else {
    raise Failure("typed insert_get mismatch")
  }
  guard table.find(conn, @db.Integer(first.id)) == Some(first) else {
    raise Failure("typed find mismatch")
  }
  guard table.update(conn, @db.Integer(first.id), [
      ("body", @db.Text("updated")),
    ]) ==
    1L else {
    raise Failure("typed update mismatch")
  }
  guard table.find(conn, @db.Integer(first.id)).map(row => row.body) ==
    Some(Some("updated")) else {
    raise Failure("typed update readback mismatch")
  }
  conn.transaction(tx => {
    ignore(table.insert(tx, [("title", @db.Text("committed"))]))
  })
  let rolled_back = try {
    conn.transaction(tx => {
      ignore(table.insert(tx, [("title", @db.Text("rolled-back"))]))
      raise TableDemoRollback::TableDemoRollback
    })
    false
  } catch {
    TableDemoRollback::TableDemoRollback => true
    _ => false
  }
  guard rolled_back else { raise Failure("rollback callback did not raise") }
  // Read through raw SQL, independently of the typed table decoder.
  let rows = conn.query(
    "SELECT title, body FROM shanhai_table_demo ORDER BY id",
    [],
  )
  guard rows == [[Some("first"), Some("updated")], [Some("committed"), None]] else {
    raise Failure("independent SQL readback mismatch")
  }
  guard table.count(conn) == 2L else { raise Failure("typed count mismatch") }
  guard table.delete(conn, @db.Integer(first.id)) == 1L else {
    raise Failure("typed delete mismatch")
  }
  guard table.find(conn, @db.Integer(first.id)) == None else {
    raise Failure("deleted row still visible")
  }
  println(
    "typed CRUD ok; transaction commit kept 1 row; rollback discarded 1 row",
  )
  println("independent SQL readback: first=updated, committed=NULL")
}

///|
fn main {
  run_demo() catch {
    _ => {
      eprintln(
        "MySQL typed table demo failed; check loopback ports, credentials and a disposable database.",
      )
      @env.exit(1)
    }
  }
}
