///|
fn decode_steps(text : String) -> Array[@db.Migration] raise {
  guard @json.parse(text) is @json.Array(steps) else {
    raise Failure("expected a private migration plan array")
  }
  steps.map(step => {
    guard step is @json.Object(fields) &&
      fields.get("version") is Some(@json.String(version)) &&
      fields.get("name") is Some(@json.String(name)) &&
      fields.get("sql") is Some(@json.String(sql)) else {
      raise Failure("invalid private migration step")
    }
    @db.Migration::new(version=@string.parse_int64(version), name~, sql~)
  })
}

///|
fn state_label(state : @db.MigrationState) -> String {
  match state {
    Changed => "changed"
    Unverified => "unverified"
    Unknown => "unknown"
    Pending => "pending"
    Verified => "verified"
  }
}

///|
fn checked_pending(
  conn : @db.Conn,
  steps : Array[@db.Migration],
) -> Array[@db.MigrationStatus] raise {
  conn.migration_forward_preview(steps) catch {
    @db.MigrationForwardPreviewError::UntrustedLedgerVersion(version~, state~) =>
      raise Failure("ledger migration \{version} is \{state_label(state)}")
    @db.MigrationForwardPreviewError::AppliedAfterPending(
      version~,
      first_pending~,
    ) =>
      raise Failure(
        "ledger migration \{version} follows pending migration \{first_pending}",
      )
    error => raise error
  }
}

///|
fn step_json(version : Int64, name : String) -> @json.Json {
  {
    "version": @json.Json::string(version.to_string()),
    "name": @json.Json::string(name),
  }
}

///|
fn main_schema_is_empty(conn : @db.Conn) -> Bool raise {
  let query = conn.prepare("SELECT 1 FROM main.sqlite_schema LIMIT 1")
  defer query.finalize()
  match query.step() {
    Done => true
    Row(_) => false
  }
}

///|
fn pending_for_forward_copy(
  conn : @db.Conn,
  steps : Array[@db.Migration],
) -> Array[@db.MigrationStatus] raise {
  if main_schema_is_empty(conn) {
    @db.migration_forward_preview(steps, [])
  } else {
    checked_pending(conn, steps)
  }
}

///|
async fn preview(
  path : String,
  plan : String,
  allow_empty_schema~ : Bool = false,
) -> @json.Json {
  let steps = decode_steps(@fs.read_text(plan))
  let conn = @db.Conn::open_read_only(path~)
  defer conn.close()
  let pending = if allow_empty_schema {
    pending_for_forward_copy(conn, steps)
  } else {
    checked_pending(conn, steps)
  }
  let entries = pending.map(entry => step_json(entry.version, entry.name))
  {
    "schema_version": @json.Json::number(1.0),
    "pending": @json.Json::array(entries),
  }
}

///|
fn rollback_journal(conn : @db.Conn) -> Unit raise {
  let query = conn.prepare("PRAGMA journal_mode=DELETE")
  defer query.finalize()
  guard query.all([]) is [row] && row.at(0) is Some(@db.Value::Text("delete")) else {
    raise Failure(
      "could not restore rollback-journal mode on the migration copy",
    )
  }
}

///|
fn check_copy_foreign_keys(conn : @db.Conn) -> Unit raise {
  let result = try {
    let query = conn.prepare("PRAGMA main.foreign_key_check")
    defer query.finalize()
    query.step()
  } catch {
    _ => raise Failure("migration copy foreign-key check could not finish")
  }
  guard result is @db.StepResult::Done else {
    raise Failure("migration copy has foreign-key violations")
  }
}

///|
fn check_copy_integrity(conn : @db.Conn) -> Unit raise {
  let result = try {
    conn.exec("PRAGMA ignore_check_constraints=OFF")
    let query = conn.prepare("PRAGMA main.quick_check(1)")
    defer query.finalize()
    query.all([])
  } catch {
    _ => raise Failure("migration copy SQLite quick_check could not finish")
  }
  guard result is [row] && row.at(0) is Some(@db.Value::Text("ok")) else {
    raise Failure("migration copy did not pass SQLite quick_check")
  }
}

///|
/// quick_check does not resolve view queries. Prepare, but never execute,
/// each main view using the scratch SQLite runtime. Catalog names can
/// contain quotes independently of the structured inverse restrictions.
fn check_copy_views(conn : @db.Conn, phase : String) -> Unit raise {
  let catalog = conn.prepare(
    "SELECT name FROM main.sqlite_schema WHERE type = 'view' ORDER BY name",
  )
  defer catalog.finalize()
  while catalog.step() is @db.StepResult::Row {
    guard catalog.column_value(0) is @db.Text(name) else {
      raise Failure("migration copy needs valid main view names")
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
async fn apply_working_copy() -> @json.Json {
  let steps = decode_steps(@fs.read_text("plan.json"))
  // Fixed internal paths: the unified CLI starts this mode in private scratch
  // after copying the reviewed input. This is not an arbitrary-SQL sandbox.
  let conn = @db.Conn::open(path="database.sqlite3")
  defer conn.close()
  let applied = conn.transaction(conn => {
    let expected = pending_for_forward_copy(conn, steps).map(entry => {
      entry.version
    })
    let applied = @db.run(conn, steps).filter(entry => entry.applied)
    guard applied.map(entry => entry.version) == expected &&
      checked_pending(conn, steps).is_empty() else {
      raise Failure("migration copy did not reach its reviewed ledger")
    }
    check_copy_foreign_keys(conn)
    check_copy_integrity(conn)
    // Validate the final plan, not intermediate view states that a later
    // reviewed migration may intentionally repair.
    check_copy_views(conn, "after forward migrations")
    applied.map(entry => step_json(entry.version, entry.name))
  })
  rollback_journal(conn)
  {
    "schema_version": @json.Json::number(1.0),
    "applied": @json.Json::array(applied),
  }
}

///|
async fn main {
  try {
    let report = match @env.args() {
      [_, snapshot, plan, "allow-empty-schema"] =>
        preview(snapshot, plan, allow_empty_schema=true)
      [_, snapshot, plan] => preview(snapshot, plan)
      [_, "apply-working-copy"] => apply_working_copy()
      [_, "review-working-rename"] => rehearse_rename(false)
      [_, "reverse-working-copy"] => rehearse_rename(true)
      [_, "review-working-index"] => rehearse_index(false)
      [_, "reverse-working-index"] => rehearse_index(true)
      _ => raise Failure("use scripts/shanhai.py migrate --help")
    }
    println(report.stringify())
  } catch {
    @db.MigrationError::_ as error => {
      eprintln(error.to_string())
      @env.exit(1)
    }
    error => {
      eprintln(error.to_string())
      @env.exit(1)
    }
  }
}
