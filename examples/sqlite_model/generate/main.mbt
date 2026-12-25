///|
fn table_model(
  conn : @db.Conn,
  table : String,
  name : String,
  view~ : Bool = false,
) -> String raise {
  guard @codegen.RowTypeName::parse(name) is Some(row_name) else {
    raise Failure(
      "invalid row type name \{@json.Json::string(name).stringify()}; use an uppercase ASCII initial followed by ASCII letters or digits, not a reserved MoonBit type name",
    )
  }
  conn.exec("PRAGMA query_only = ON")
  if view {
    @sqlite_codegen.render_view_source(conn, row_name, view=table)
  } else {
    @sqlite_codegen.render_table_source(conn, row_name, table~)
  }
}

///|
fn file_model(
  path : String,
  table : String,
  name : String,
  view~ : Bool = false,
) -> String raise {
  let conn = @db.Conn::open_read_only(path~)
  defer conn.close()
  table_model(conn, table, name, view~)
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
fn column_name_diagnostic(name : String) -> String {
  "InvalidColumn: \{@json.Json::string(name).stringify()}; use a bare lowercase ASCII column name beginning with a letter or underscore"
}

///|
fn model_diagnostic(error : Error) -> String {
  match error {
    @sqlite_codegen.IntrospectionError::UnsupportedTable(name) =>
      "UnsupportedTable: \{@json.Json::string(name).stringify()}; choose an ordinary STRICT table in main with supported lowercase ASCII names"
    @sqlite_codegen.IntrospectionError::UnsupportedColumn(name) =>
      "UnsupportedColumn: \{@json.Json::string(name).stringify()} must be an ordinary or VIRTUAL/STORED generated column declared INT, INTEGER, REAL, TEXT, or BLOB"
    @sqlite_codegen.IntrospectionError::UnsupportedKey(context) =>
      "UnsupportedKey: \{@json.Json::string(context).stringify()}; declare exactly one supported non-null primary-key column"
    @codegen.RowSourceError::InvalidColumn(name) => column_name_diagnostic(name)
    @codegen.TableModelError::InvalidTableColumn(name) =>
      column_name_diagnostic(name)
    @codegen.TableModelError::InvalidTable(name) =>
      "InvalidTable: \{@json.Json::string(name).stringify()}; use a bare lowercase ASCII table name beginning with a letter or underscore"
    _ => error.to_string()
  }
}

///|
fn main {
  let args = @env.args()
  try {
    let source = match args {
      [_] => example_model()
      [_, path, table, name] => file_model(path, table, name)
      [_, path, view, name, "view"] => file_model(path, view, name, view=true)
      _ => raise Failure("usage: generate [SQLITE_FILE TABLE ROW_TYPE]")
    }
    println(source)
  } catch {
    error => {
      let diagnostic = match (args, error) {
        (
          [_, _, _, _, "view"],
          @sqlite_codegen.IntrospectionError::UnsupportedTable(view),
        ) =>
          "UnsupportedView: \{@json.Json::string(view).stringify()}; choose an ordinary main-schema view and bare lowercase output names"
        (
          [_, _, _, _, "view"],
          @sqlite_codegen.IntrospectionError::UnsupportedColumn(label),
        ) =>
          "UnsupportedColumn: \{@json.Json::string(label).stringify()}; choose a supported scalar and a bare projection label; alias any SQLite literal (null, current_date, current_time, current_timestamp) in the view"
        _ => model_diagnostic(error)
      }
      eprintln("SQLite model: " + diagnostic)
      @env.exit(1)
    }
  }
}
