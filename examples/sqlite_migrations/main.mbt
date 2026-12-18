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
fn forward_preview(
  conn : @db.Conn,
  steps : Array[@db.Migration],
) -> @json.Json raise {
  let pending = conn.migration_forward_preview(steps) catch {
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
  let entries = pending.map(entry => {
    let fields : @json.Json = {
      "version": @json.Json::string(entry.version.to_string()),
      "name": @json.Json::string(entry.name),
    }
    fields
  })
  {
    "schema_version": @json.Json::number(1.0),
    "pending": @json.Json::array(entries),
  }
}

///|
async fn main {
  try {
    guard @env.args() is [_, snapshot, plan] else {
      raise Failure("use scripts/shanhai.py migrate --help")
    }
    let steps = decode_steps(@fs.read_text(plan))
    let conn = @db.Conn::open_read_only(path=snapshot)
    defer conn.close()
    println(forward_preview(conn, steps).stringify())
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
