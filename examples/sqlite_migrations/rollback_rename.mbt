///|
priv struct RehearsalRename {
  version : Int64
  table : String
  before : String
  after : String
  statement : String
}

///|
fn reversal_text(fields : Map[String, Json], field : String) -> String raise {
  guard fields.get(field) is Some(String(value)) else {
    raise Failure("invalid private rename plan")
  }
  value
}

///|
fn simple_rename_identifier(name : String) -> Bool {
  guard name.length() > 0 && name.length() <= 63 else { return false }
  for i, unit in name.code_units() {
    if !(unit == 95 ||
      (unit >= 65 && unit <= 90) ||
      (unit >= 97 && unit <= 122) ||
      (i > 0 && unit >= 48 && unit <= 57)) {
      return false
    }
  }
  true
}

///|
fn decode_reversal(text : String) -> RehearsalRename raise {
  guard @json.parse(text) is Object(fields) else {
    raise Failure("expected a private rename plan")
  }
  let version = @string.parse_int64(reversal_text(fields, "version"))
  let table = reversal_text(fields, "table")
  let before = reversal_text(fields, "from")
  let after = reversal_text(fields, "to")
  guard simple_rename_identifier(table) &&
    simple_rename_identifier(before) &&
    simple_rename_identifier(after) &&
    table.to_lower() != "schema_migrations" &&
    !table.to_lower().has_prefix("sqlite_") &&
    before.to_lower() != after.to_lower() else {
    raise Failure("invalid rename identifiers")
  }
  let statement = "ALTER TABLE main.\"\{table}\" RENAME COLUMN \"\{before}\" TO \"\{after}\""
  guard reversal_text(fields, "statement") == statement else {
    raise Failure("rename statement does not match its structured plan")
  }
  { version, table, before, after, statement, }
}

///|
fn check_rename_catalog(conn : @db.Conn, spec : RehearsalRename) -> Unit raise {
  let tables = conn.prepare("SELECT schema, type FROM pragma_table_list(?)")
  defer tables.finalize()
  guard tables.all([@db.Text(spec.table)]) is [row] &&
    @db.row_text(row, "schema") == Some("main") &&
    @db.row_text(row, "type") == Some("table") else {
    raise Failure("rename needs one ordinary main table")
  }
  let cols = conn.prepare(
    "SELECT name, hidden FROM pragma_table_xinfo(?, 'main')",
  )
  defer cols.finalize()
  let mut found = false
  for column in cols.all([@db.Text(spec.table)]) {
    guard @db.row_text(column, "name") is Some(name) else {
      raise Failure("invalid column catalog")
    }
    if name.to_lower() == spec.after.to_lower() {
      raise Failure("rename destination already exists")
    }
    if name.to_lower() == spec.before.to_lower() &&
      @db.row_int(column, "hidden") == Some(0L) {
      found = true
    }
  }
  guard found else { raise Failure("rename source must be an ordinary column") }
}

///|
fn canonical_ledger(
  conn : @db.Conn,
) -> Array[(Int64, String, String, Int64)] raise {
  let query = conn.prepare(
    "SELECT version, name, checksum, applied_at FROM main.schema_migrations ORDER BY version",
  )
  defer query.finalize()
  query
  .all([])
  .map(row => {
    guard @db.row_int(row, "version") is Some(version) &&
      @db.row_text(row, "name") is Some(name) &&
      @db.row_text(row, "checksum") is Some(checksum) &&
      @db.row_int(row, "applied_at") is Some(applied_at) else {
      raise Failure("rename rehearsal needs canonical ledger rows")
    }
    (version, name, checksum, applied_at)
  })
}

///|
fn check_ledger_dependencies(conn : @db.Conn) -> Unit raise {
  let ledger_table = conn.prepare(
    "SELECT 1 FROM pragma_table_list WHERE schema = 'main' AND type = 'table' AND name = 'schema_migrations' COLLATE NOCASE",
  )
  defer ledger_table.finalize()
  guard ledger_table.all([]) is [_] else {
    raise Failure("rename rehearsal needs an ordinary migration ledger")
  }
  let triggers = conn.prepare(
    "SELECT 1 FROM main.sqlite_schema WHERE type = 'trigger' AND tbl_name = 'schema_migrations' COLLATE NOCASE",
  )
  defer triggers.finalize()
  guard triggers.all([]).is_empty() else {
    raise Failure("rename rehearsal does not modify a ledger with triggers")
  }
  let references = conn.prepare(
    "SELECT 1 FROM pragma_table_list AS t, pragma_foreign_key_list(t.name, 'main') AS f WHERE t.schema = 'main' AND t.type = 'table' AND f.\"table\" = 'schema_migrations' COLLATE NOCASE LIMIT 1",
  )
  defer references.finalize()
  guard references.all([]).is_empty() else {
    raise Failure(
      "rename rehearsal does not modify a referenced migration ledger",
    )
  }
}

///|
fn check_rehearsal(
  conn : @db.Conn,
  steps : Array[@db.Migration],
  spec : RehearsalRename,
) -> (Array[(Int64, String, String, Int64)], Array[Int64]) raise {
  let pending = checked_pending(conn, steps).map(step => step.version)
  let ledger = canonical_ledger(conn)
  guard ledger.last() is Some((version, _, checksum, _)) &&
    version == spec.version &&
    steps.any(step => {
      step.version() == version && @db.checksum_of(step.sql()) == checksum
    }) else {
    raise Failure("rename must reverse the latest verified migration")
  }
  check_ledger_dependencies(conn)
  check_rename_catalog(conn, spec)
  (ledger, pending)
}

///|
fn reverse_rename(
  conn : @db.Conn,
  steps : Array[@db.Migration],
  spec : RehearsalRename,
) -> Unit raise {
  let (ledger, pending) = check_rehearsal(conn, steps, spec)
  guard ledger.pop() is Some((version, _, checksum, _)) else {
    raise Failure("reviewed ledger row is missing")
  }
  conn.exec(spec.statement)
  let remove = conn.prepare(
    "DELETE FROM main.schema_migrations WHERE version = ? AND checksum = ?",
  )
  defer remove.finalize()
  ignore(remove.all([@db.Integer(version), @db.Text(checksum)]))
  let expected = [version, ..pending]
  guard conn.changes() == 1L &&
    canonical_ledger(conn) == ledger &&
    checked_pending(conn, steps).map(step => step.version) == expected else {
    raise Failure("rename rehearsal did not reach its reviewed ledger")
  }
  check_copy_foreign_keys(conn)
  check_copy_integrity(conn)
}

///|
async fn rehearse_rename(apply : Bool) -> Json {
  let steps = decode_steps(@fs.read_text("plan.json"))
  let spec = decode_reversal(@fs.read_text("reversal.json"))
  let conn = if apply {
    @db.Conn::open(path="database.sqlite3")
  } else {
    @db.Conn::open_read_only(path="database.sqlite3")
  }
  defer conn.close()
  if apply {
    conn.transaction(conn => reverse_rename(conn, steps, spec))
    rollback_journal(conn)
  } else {
    ignore(check_rehearsal(conn, steps, spec))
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
    ]),
  )
}
