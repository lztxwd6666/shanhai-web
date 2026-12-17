///|
fn forward_ledger_row(step : Migration, checksum : Value) -> Row {
  Row::new(["version", "name", "checksum"], [
    Integer(step.version()),
    Value::Text(step.name()),
    checksum,
  ])
}

///|
test "forward preview returns only the pending suffix of a verified ledger prefix" {
  let first = Migration::new(version=2L, name="first", sql="SELECT 2")
  let next = Migration::new(version=5L, name="next", sql="SELECT 5")
  let last = Migration::new(version=8L, name="last", sql="SELECT 8")
  let steps = [last, first, next]
  let ledger = [
    forward_ledger_row(first, Value::Text(checksum_of(first.sql()))),
  ]
  assert_eq(
    migration_forward_preview(steps, ledger).map(step => step.version),
    [5L, 8L],
  )
  assert_eq(migration_forward_preview(steps, []).map(step => step.version), [
    2L, 5L, 8L,
  ])
  assert_eq(steps[0].version(), 8L)
  let rejected = try {
    ignore(
      migration_forward_preview(steps, [
        forward_ledger_row(next, Value::Text(checksum_of(next.sql()))),
      ]),
    )
    None
  } catch {
    MigrationForwardPreviewError::AppliedAfterPending(version~, first_pending~) =>
      Some((version, first_pending))
    e => raise e
  }
  assert_eq(rejected, Some((5L, 2L)))
}

///|
test "forward preview refuses changed, unverified or unknown history" {
  let first = Migration::new(version=2L, name="first", sql="SELECT 2")
  for
    (steps, checksum, state) in [
      ([first], Value::Text(checksum_of("SELECT 3")), MigrationState::Changed),
      ([first], Value::Null, MigrationState::Unverified),
      ([], Value::Text(checksum_of(first.sql())), MigrationState::Unknown),
    ] {
    let rejected = try {
      ignore(
        migration_forward_preview(steps, [forward_ledger_row(first, checksum)]),
      )
      None
    } catch {
      MigrationForwardPreviewError::UntrustedLedgerVersion(version~, state~) =>
        Some((version, state))
      e => raise e
    }
    assert_eq(rejected, Some((2L, state)))
  }
}

///|
test "verified suffix refuses an out-of-order caller-created status report" {
  let refused = try {
    ignore(
      MigrationStatus::verified_pending_suffix([
        { version: 5L, name: "later", state: Verified, },
        { version: 2L, name: "earlier", state: Pending, },
      ]),
    )
    None
  } catch {
    MigrationForwardPreviewError::InvalidReportOrder(version) => Some(version)
    e => raise e
  }
  assert_eq(refused, Some(2L))
}
