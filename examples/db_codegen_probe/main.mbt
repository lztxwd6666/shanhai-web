///|
/// Live PostgreSQL/MySQL schema-codegen probe for
/// `scripts/load/db_codegen_loopback.py`.
///
/// Usage:
///   db_codegen_probe <postgres|mysql> <render|cleanup> TABLE ROW_TYPE
///
/// `render` creates one supported table on the configured loopback server and
/// prints the generated MoonBit source; `cleanup` drops that table. Connection
/// settings come from `SHANHAI_PG_*` / `SHANHAI_MYSQL_*` with the same
/// defaults the CI database job uses.
fn probe_env(name : String, fallback : String) -> String {
  match @env.get_env_var(name) {
    Some(value) if !value.is_empty() => value
    _ => fallback
  }
}

///|
fn probe_port(name : String, fallback : String) -> Int32 raise {
  let port = @string.parse_int(probe_env(name, fallback))
  guard port > 0 && port <= 65535 else { raise Failure("invalid " + name) }
  port
}

///|
fn probe_row_name(name : String) -> @codegen.RowTypeName raise {
  guard @codegen.RowTypeName::parse(name) is Some(row_name) else {
    raise Failure(
      "row type name must start with uppercase ASCII, contain only ASCII letters or digits, and not be a reserved MoonBit type name",
    )
  }
  row_name
}

///|
fn probe_identifier(text : String) -> String raise {
  guard !text.is_empty() && text.length() <= 64 else {
    raise Failure("table name must be 1 to 64 characters")
  }
  guard text
    .iter()
    .all(c => {
      let code = c.to_int()
      (code >= 97 && code <= 122) || (code >= 48 && code <= 57) || code == 95
    }) else {
    raise Failure(
      "table name must use lowercase ASCII letters, digits, or underscore",
    )
  }
  text
}

///|
async fn postgres_source(
  action : String,
  table : String,
  name : String,
) -> String? {
  let port = probe_port("SHANHAI_PG_PORT", "5432").to_uint16()
  let conn = @postgres.Conn::connect(
    host=probe_env("SHANHAI_PG_HOST", "127.0.0.1"),
    port~,
    user=probe_env("SHANHAI_PG_USER", "vben"),
    password=probe_env("SHANHAI_PG_PASSWORD", ""),
    database=probe_env("SHANHAI_PG_DATABASE", "vben_backend"),
  ) catch {
    _ => raise Failure("postgres connect failed")
  }
  defer conn.close()
  match action {
    "cleanup" => {
      ignore(conn.execute("DROP TABLE IF EXISTS " + table))
      None
    }
    "render" => {
      let row_name = probe_row_name(name)
      ignore(conn.execute("DROP TABLE IF EXISTS " + table))
      ignore(
        conn.execute(
          "CREATE TABLE " +
          table +
          " (id BIGINT PRIMARY KEY, small_value SMALLINT NOT NULL, int_value INTEGER NOT NULL, real_value REAL, double_value DOUBLE PRECISION, text_value TEXT NOT NULL, varchar_value VARCHAR(64), char_value CHAR(2), bytea_value BYTEA)",
        ),
      )
      let source = @postgres.render_table_source(conn, row_name, table~) catch {
        _ => {
          ignore(conn.execute("DROP TABLE IF EXISTS " + table) catch { _ => 0 })
          raise Failure("postgres render failed")
        }
      }
      Some(source)
    }
    _ => raise Failure("unknown action: " + action)
  }
}

///|
fn mysql_source(
  action : String,
  table : String,
  name : String,
) -> String? raise {
  let port = probe_port("SHANHAI_MYSQL_PORT", "3306")
  let conn = @mysql.Conn::open(
    host=probe_env("SHANHAI_MYSQL_HOST", "127.0.0.1"),
    port~,
    user=probe_env("SHANHAI_MYSQL_USER", "root"),
    password=probe_env("SHANHAI_MYSQL_PASSWORD", ""),
    database=probe_env("SHANHAI_MYSQL_DATABASE", "shanhai_test"),
  ) catch {
    _ => raise Failure("mysql connect failed")
  }
  defer conn.close()
  match action {
    "cleanup" => {
      ignore(conn.execute("DROP TABLE IF EXISTS " + table, []))
      None
    }
    "render" => {
      let row_name = probe_row_name(name)
      ignore(conn.execute("DROP TABLE IF EXISTS " + table, []))
      ignore(
        conn.execute(
          "CREATE TABLE " +
          table +
          " (id BIGINT PRIMARY KEY, small_value SMALLINT NOT NULL, int_value INTEGER NOT NULL, real_value FLOAT, double_value DOUBLE, text_value TEXT NOT NULL, varchar_value VARCHAR(64), char_value CHAR(2), blob_value BLOB) ENGINE=InnoDB",
          [],
        ),
      )
      let source = @mysql.render_table_source(conn, row_name, table~) catch {
        _ => {
          ignore(
            conn.execute("DROP TABLE IF EXISTS " + table, []) catch {
              _ => 0L
            },
          )
          raise Failure("mysql render failed")
        }
      }
      Some(source)
    }
    _ => raise Failure("unknown action: " + action)
  }
}

///|
async fn main {
  try {
    match @env.args() {
      [_, backend, action, table, name] => {
        let safe_table = probe_identifier(table)
        let source = match backend {
          "postgres" => postgres_source(action, safe_table, name)
          "mysql" => mysql_source(action, safe_table, name)
          _ => raise Failure("backend must be postgres or mysql")
        }
        match source {
          Some(text) => println(text)
          None => ()
        }
      }
      _ =>
        raise Failure(
          "usage: db_codegen_probe <postgres|mysql> <render|cleanup> TABLE ROW_TYPE",
        )
    }
  } catch {
    error => {
      eprintln("db codegen probe: " + error.to_string())
      @env.exit(1)
    }
  }
}
