///|
priv struct RehearsalIndex {
  version : Int64
  table : String
  index : String
  column : String
  statement : String
}

///|
fn decode_index_reversal(text : String) -> RehearsalIndex raise {
  guard @json.parse(text) is Object(fields) &&
    reversal_text(fields, "kind") == "index" else {
    raise Failure("expected a private index reversal plan")
  }
  let version = @string.parse_int64(reversal_text(fields, "version"))
  let table = reversal_text(fields, "table")
  let index = reversal_text(fields, "index")
  let column = reversal_text(fields, "column")
  guard simple_rename_identifier(table) &&
    simple_rename_identifier(index) &&
    simple_rename_identifier(column) &&
    table.to_lower() != "schema_migrations" &&
    !table.to_lower().has_prefix("sqlite_") &&
    !index.to_lower().has_prefix("sqlite_") else {
    raise Failure("invalid ordinary index identifiers")
  }
  let statement = "DROP INDEX main.\"\{index}\""
  guard reversal_text(fields, "statement") == statement else {
    raise Failure("index statement does not match its structured plan")
  }
  { version, table, index, column, statement, }
}

///|
fn check_index_catalog(conn : @db.Conn, spec : RehearsalIndex) -> String raise {
  let tables = conn.prepare("SELECT schema, type FROM pragma_table_list(?)")
  defer tables.finalize()
  guard tables.all([@db.Text(spec.table)]) is [row] &&
    @db.row_text(row, "schema") == Some("main") &&
    @db.row_text(row, "type") == Some("table") else {
    raise Failure("index reversal needs one ordinary main table")
  }
  let indexes = conn.prepare(
    "SELECT \"unique\" AS is_unique, origin, partial FROM pragma_index_list(?, 'main') WHERE name = ? COLLATE NOCASE",
  )
  defer indexes.finalize()
  guard indexes.all([@db.Text(spec.table), @db.Text(spec.index)]) is [row] &&
    @db.row_int(row, "is_unique") == Some(0L) &&
    @db.row_text(row, "origin") == Some("c") &&
    @db.row_int(row, "partial") == Some(0L) else {
    raise Failure(
      "index reversal requires an ordinary nonunique, nonpartial index",
    )
  }
  let columns = conn.prepare(
    "SELECT name, cid, \"desc\" AS descending FROM pragma_index_xinfo(?, 'main') WHERE key = 1",
  )
  defer columns.finalize()
  guard columns.all([@db.Text(spec.index)]) is [row] &&
    @db.row_text(row, "name") is Some(name) &&
    name.to_lower() == spec.column.to_lower() &&
    @db.row_int(row, "cid") is Some(cid) &&
    cid >= 0L &&
    @db.row_int(row, "descending") == Some(0L) else {
    raise Failure("index reversal needs one ordinary ascending indexed column")
  }
  let schema = conn.prepare(
    "SELECT sql FROM main.sqlite_schema WHERE type = 'index' AND name = ? COLLATE NOCASE AND tbl_name = ? COLLATE NOCASE",
  )
  defer schema.finalize()
  guard schema.all([@db.Text(spec.index), @db.Text(spec.table)]) is [row] &&
    @db.row_text(row, "sql") is Some(sql) else {
    raise Failure("index reversal needs the catalog creation statement")
  }
  sql
}

///|
/// quick_check does not resolve view queries. Prepare, but never execute,
/// each main view before and after dropping the index. Catalog names are
/// quoted independently of the simple-name restriction on the inverse.
fn check_index_views(conn : @db.Conn, phase : String) -> Unit raise {
  let catalog = conn.prepare(
    "SELECT name FROM main.sqlite_schema WHERE type = 'view' ORDER BY name",
  )
  defer catalog.finalize()
  while catalog.step() is @db.StepResult::Row {
    guard catalog.column_value(0) is @db.Text(name) else {
      raise Failure("index reversal needs valid main view names")
    }
    let quoted = "\"" + name.replace_all(old="\"", new="\"\"") + "\""
    let projection = conn.prepare("SELECT * FROM main." + quoted + " LIMIT 0") catch {
      _ =>
        raise Failure(
          "could not prepare main view " +
          @json.Json::string(name).stringify() +
          " " +
          phase,
        )
    }
    projection.finalize()
  }
}

///|
fn check_index_rehearsal(
  conn : @db.Conn,
  steps : Array[@db.Migration],
  spec : RehearsalIndex,
) -> (Array[(Int64, String, String, Int64)], Array[Int64], String) raise {
  let pending = checked_pending(conn, steps).map(step => step.version)
  let ledger = canonical_ledger(conn)
  guard ledger.last() is Some((version, _, checksum, _)) &&
    version == spec.version &&
    steps.any(step => {
      step.version() == version && @db.checksum_of(step.sql()) == checksum
    }) else {
    raise Failure("index reversal must reverse the latest verified migration")
  }
  check_ledger_dependencies(conn)
  let catalog_sql = check_index_catalog(conn, spec)
  check_index_views(conn, "before index removal")
  (ledger, pending, catalog_sql)
}

///|
fn reverse_index(
  conn : @db.Conn,
  steps : Array[@db.Migration],
  spec : RehearsalIndex,
) -> String raise {
  let (ledger, pending, catalog_sql) = check_index_rehearsal(conn, steps, spec)
  guard ledger.pop() is Some((version, _, checksum, _)) else {
    raise Failure("reviewed ledger row is missing")
  }
  conn.exec(spec.statement)
  check_index_views(conn, "after index removal")
  let remove = conn.prepare(
    "DELETE FROM main.schema_migrations WHERE version = ? AND checksum = ?",
  )
  defer remove.finalize()
  ignore(remove.all([@db.Integer(version), @db.Text(checksum)]))
  guard conn.changes() == 1L &&
    canonical_ledger(conn) == ledger &&
    checked_pending(conn, steps).map(step => step.version) ==
    [version, ..pending] else {
    raise Failure("index rehearsal did not reach its reviewed ledger")
  }
  let remaining = conn.prepare(
    "SELECT 1 FROM main.sqlite_schema WHERE type = 'index' AND name = ? COLLATE NOCASE",
  )
  defer remaining.finalize()
  guard remaining.all([@db.Text(spec.index)]).is_empty() else {
    raise Failure("index rehearsal did not remove the reviewed index")
  }
  check_copy_foreign_keys(conn)
  check_copy_integrity(conn)
  catalog_sql
}

///|
async fn rehearse_index(apply : Bool) -> Json {
  let steps = decode_steps(@fs.read_text("plan.json"))
  let spec = decode_index_reversal(@fs.read_text("reversal.json"))
  let conn = if apply {
    @db.Conn::open(path="database.sqlite3")
  } else {
    @db.Conn::open_read_only(path="database.sqlite3")
  }
  defer conn.close()
  let catalog_sql = if apply {
    let sql = conn.transaction(conn => reverse_index(conn, steps, spec))
    rollback_journal(conn)
    sql
  } else {
    let (_, _, sql) = check_index_rehearsal(conn, steps, spec)
    sql
  }
  let entry : Json = {
    "version": @json.Json::string(spec.version.to_string()),
    "statement": @json.Json::string(spec.statement),
  }
  let key = if apply { "reversed" } else { "reversal" }
  @json.Json::object(
    Map([
      ("schema_version", @json.Json::number(1.0)),
      (key, @json.Json::array([entry])),
      ("catalog_sql", @json.Json::string(catalog_sql)),
    ]),
  )
}
