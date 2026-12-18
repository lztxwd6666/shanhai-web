///|
fn main {
  let fixture = @env.get_env_var("SHANHAI_SQLITE_MODEL_FIXTURE")
  let conn = try {
    match fixture {
      None => @db.Conn::memory()
      Some(path) => @db.Conn::open_read_only(path~)
    }
  } catch {
    e => abort(e.to_string())
  }
  defer conn.close()
  let name = @codegen.RowTypeName::parse("Note").unwrap()
  let source = try {
    if fixture is None {
      conn.exec(
        "CREATE TABLE notes (id INTEGER PRIMARY KEY, body TEXT NOT NULL DEFAULT 'draft', payload BLOB) STRICT",
      )
    }
    conn.exec("PRAGMA query_only = ON")
    @sqlite_codegen.render_table_source(conn, name, table="notes")
  } catch {
    e => abort(e.to_string())
  }
  println(source)
}
