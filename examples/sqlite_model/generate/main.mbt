///|
fn table_model(conn : @db.Conn, table : String, name : String) -> String raise {
  guard @codegen.RowTypeName::parse(name) is Some(row_name) else {
    raise Failure(
      "row type name must start with uppercase ASCII and contain only ASCII letters or digits",
    )
  }
  conn.exec("PRAGMA query_only = ON")
  @sqlite_codegen.render_table_source(conn, row_name, table~)
}

///|
fn file_model(path : String, table : String, name : String) -> String raise {
  let conn = @db.Conn::open_read_only(path~)
  defer conn.close()
  table_model(conn, table, name)
}

///|
fn example_model() -> String raise {
  if @env.get_env_var("SHANHAI_SQLITE_MODEL_FIXTURE") is Some(path) {
    return file_model(path, "notes", "Note")
  }
  let conn = @db.Conn::memory()
  defer conn.close()
  conn.exec(
    "CREATE TABLE notes (id INTEGER PRIMARY KEY, body TEXT NOT NULL DEFAULT 'draft', payload BLOB) STRICT",
  )
  table_model(conn, "notes", "Note")
}

///|
fn main {
  try {
    let source = match @env.args() {
      [_] => example_model()
      [_, path, table, name] => file_model(path, table, name)
      _ => raise Failure("usage: generate [SQLITE_FILE TABLE ROW_TYPE]")
    }
    println(source)
  } catch {
    error => {
      eprintln("SQLite model: " + error.to_string())
      @env.exit(1)
    }
  }
}
