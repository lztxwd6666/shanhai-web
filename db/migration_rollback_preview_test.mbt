///|
fn rollback_ledger_row(version : Int64, name : String, checksum : Value) -> Row {
  Row::new(["version", "name", "checksum"], [
    Integer(version),
    Value::Text(name),
    checksum,
  ])
}

///|
test "rollback preview lists verified applied versions in reverse above an inclusive cutoff" {
  let old = Migration::new(version=1L, name="old", sql="SELECT 1")
  let middle = Migration::new(version=3L, name="middle", sql="SELECT 3")
  let newest = Migration::new(version=8L, name="newest", sql="SELECT 8")
  let pending = Migration::new(version=10L, name="pending", sql="SELECT 10")
  let steps = [newest, old, pending, middle]
  let rows = [old, middle, newest].map(step => {
    rollback_ledger_row(
      step.version(),
      step.name(),
      Value::Text(checksum_of(step.sql())),
    )
  })
  assert_eq(
    migration_rollback_preview(steps, rows, keep_through=1L).map(entry => {
      entry.version
    }),
    [8L, 3L],
  )
  assert_eq(migration_rollback_preview(steps, rows, keep_through=8L), [])
  assert_eq(steps[0].version(), 8L)
}

///|
test "rollback preview refuses changed unverified and unknown history even below cutoff" {
  let first = Migration::new(version=1L, name="first", sql="SELECT 1")
  for
    (steps, stored, expected) in [
      ([first], Value::Text(checksum_of("SELECT 2")), MigrationState::Changed),
      ([first], Value::Null, MigrationState::Unverified),
      ([], Value::Text(checksum_of(first.sql())), MigrationState::Unknown),
    ] {
    let rejected = try
      migration_rollback_preview(
        steps,
        [rollback_ledger_row(1L, "first", stored)],
        keep_through=2L,
      )
    catch {
      MigrationRollbackPreviewError::UnconfirmedHistory(version~, state~) =>
        Some((version, state))
      error => raise error
    } noraise {
      _ => None
    }
    assert_eq(rejected, Some((1L, expected)))
  }
}
