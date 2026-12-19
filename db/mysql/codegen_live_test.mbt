///|
test "mysql codegen renders the shared model and rejects unsupported shapes" {
  guard mysql_configured() else { return }
  guard local_conn() is Some(conn) else { fail("fixture unavailable") }
  defer conn.close()
  defer {
    ignore(
      conn.execute("DROP TABLE IF EXISTS shanhai_codegen_probe", []) catch {
        _ => 0L
      },
    )
    ignore(
      conn.execute("DROP TABLE IF EXISTS shanhai_codegen_bad", []) catch {
        _ => 0L
      },
    )
    ignore(
      conn.execute("DROP TABLE IF EXISTS shanhai_codegen_composite", []) catch {
        _ => 0L
      },
    )
    ignore(
      conn.execute("DROP TABLE IF EXISTS shanhai_codegen_generated", []) catch {
        _ => 0L
      },
    )
    ignore(
      conn.execute("DROP VIEW IF EXISTS shanhai_codegen_view", []) catch {
        _ => 0L
      },
    )
  }
  ignore(conn.execute("DROP TABLE IF EXISTS shanhai_codegen_probe", []))
  ignore(
    conn.execute(
      "CREATE TABLE shanhai_codegen_probe (id INT PRIMARY KEY AUTO_INCREMENT, name VARCHAR(64) NOT NULL, note TEXT, payload BLOB, amount DOUBLE) ENGINE=InnoDB",
      [],
    ),
  )
  let name = match @codegen.RowTypeName::parse("CodegenProbe") {
    Some(name) => name
    None => fail("row type name")
  }
  let source = render_table_source(conn, name, table="shanhai_codegen_probe") catch {
    _ => fail("render table source")
  }
  assert_true(source.contains("pub(all) struct CodegenProbe {"))
  assert_true(source.contains("field_id : Int64"))
  assert_true(source.contains("field_name : String"))
  assert_true(source.contains("field_note : String?"))
  assert_true(source.contains("field_payload : Bytes?"))
  assert_true(source.contains("field_amount : Double?"))
  assert_true(source.contains("pub fn CodegenProbe::table_schema()"))
  ignore(
    conn.execute(
      "CREATE TABLE shanhai_codegen_bad (id INT PRIMARY KEY, happened DATETIME) ENGINE=InnoDB",
      [],
    ),
  )
  let unsupported = try {
    ignore(render_table_source(conn, name, table="shanhai_codegen_bad"))
    false
  } catch {
    IntrospectionError::UnsupportedColumn(_) => true
    _ => false
  }
  assert_true(unsupported)
  ignore(
    conn.execute(
      "CREATE TABLE shanhai_codegen_composite (a INT, b INT, PRIMARY KEY (a, b)) ENGINE=InnoDB",
      [],
    ),
  )
  let composite = try {
    ignore(render_table_source(conn, name, table="shanhai_codegen_composite"))
    false
  } catch {
    IntrospectionError::UnsupportedKey(_) => true
    _ => false
  }
  assert_true(composite)
  ignore(
    conn.execute(
      "CREATE TABLE shanhai_codegen_generated (id INT PRIMARY KEY, base_value INT, doubled INT GENERATED ALWAYS AS (base_value * 2) STORED) ENGINE=InnoDB",
      [],
    ),
  )
  let generated = try {
    ignore(render_table_source(conn, name, table="shanhai_codegen_generated"))
    false
  } catch {
    IntrospectionError::UnsupportedColumn(column) => column == "doubled"
    _ => false
  }
  assert_true(generated)
  ignore(conn.execute("DROP VIEW IF EXISTS shanhai_codegen_view", []))
  ignore(conn.execute("CREATE VIEW shanhai_codegen_view AS SELECT 1 AS id", []))
  let view = try {
    ignore(render_table_source(conn, name, table="shanhai_codegen_view"))
    false
  } catch {
    IntrospectionError::UnsupportedTable(table) =>
      table == "shanhai_codegen_view"
    _ => false
  }
  assert_true(view)
  let missing = try {
    ignore(render_table_source(conn, name, table="shanhai_codegen_absent"))
    false
  } catch {
    IntrospectionError::UnsupportedTable(_) => true
    _ => false
  }
  assert_true(missing)
}

///|
test "mysql migration preview shares ledger status and pending suffix" {
  guard mysql_configured() else { return }
  guard local_conn() is Some(conn) else { fail("fixture unavailable") }
  defer conn.close()
  ignore(
    conn.execute(
      "CREATE TEMPORARY TABLE schema_migrations (version BIGINT PRIMARY KEY, name TEXT NOT NULL, checksum TEXT)",
      [],
    ),
  )
  let first = @db.Migration::new(
    version=1L,
    name="init",
    sql="CREATE TABLE t (id INT)",
  )
  let second = @db.Migration::new(
    version=2L,
    name="add",
    sql="ALTER TABLE t ADD COLUMN x INT",
  )
  let third = @db.Migration::new(version=3L, name="later", sql="SELECT 3")
  ignore(
    conn.execute_values(
      "INSERT INTO schema_migrations (version, name, checksum) VALUES (?, ?, ?)",
      [
        @db.Integer(1L),
        @db.Text("init"),
        @db.Text(@db.checksum_of(first.sql())),
      ],
    ),
  )
  ignore(
    conn.execute_values(
      "INSERT INTO schema_migrations (version, name, checksum) VALUES (?, ?, ?)",
      [
        @db.Integer(2L),
        @db.Text("add"),
        @db.Text(@db.checksum_of(second.sql())),
      ],
    ),
  )
  let report = migration_status(conn, [first, second, third]) catch {
    _ => fail("migration status")
  }
  assert_eq(report.map(s => (s.version, s.name, s.state)), [
    (1L, "init", @db.Verified),
    (2L, "add", @db.Verified),
    (3L, "later", @db.Pending),
  ])
  let pending = migration_forward_preview(conn, [first, second, third]) catch {
    _ => fail("migration preview")
  }
  assert_eq(pending.map(s => s.version), [3L])
  let changed = @db.Migration::new(version=1L, name="init", sql="SELECT 1")
  let invalid_table = try {
    ignore(
      migration_status(conn, [changed], table="schema_migrations; DROP TABLE x"),
    )
    false
  } catch {
    MysqlError::Query(_) => true
    _ => false
  }
  assert_true(invalid_table)
}
