///|
test "migration preflight accepts an appended step and ignores label changes" {
  let first = Migration::new(version=2L, name="Catalog", sql="SELECT 2")
  let renamed = Migration::new(version=2L, name="Renamed", sql="SELECT 2")
  let last = Migration::new(version=7L, name="Inventory", sql="SELECT 7")
  let baseline = migration_manifest([first])
  let plan = [last, renamed]
  assert_eq(
    migration_append_preflight(baseline[:], plan),
    migration_manifest([last]),
  )
  assert_eq(migration_append_preflight(baseline[:], [renamed]), [])
  assert_eq(plan[0].version(), 7L)
  assert_eq(migration_append_preflight([], plan), migration_manifest(plan))
}

///|
test "migration preflight rejects changed missing and backdated versions" {
  let first = Migration::new(version=2L, name="Catalog", sql="SELECT 2")
  let edited = Migration::new(version=2L, name="Catalog", sql="SELECT 2 ")
  let early = Migration::new(version=1L, name="Catalog base", sql="SELECT 1")
  let baseline = migration_manifest([first])
  let changed = try migration_append_preflight(baseline[:], [edited]) catch {
    MigrationAppendError::ChangedBaselineSql(v) => Some(v)
    error => raise error
  } noraise {
    _ => None
  }
  let missing = try migration_append_preflight(baseline[:], []) catch {
    MigrationAppendError::MissingBaselineVersion(v) => Some(v)
    error => raise error
  } noraise {
    _ => None
  }
  let backdated = try
    migration_append_preflight(baseline[:], [first, early])
  catch {
    MigrationAppendError::InsertedBeforeBaseline(version~, before~) =>
      Some((version, before))
    error => raise error
  } noraise {
    _ => None
  }
  assert_eq(changed, Some(2L))
  assert_eq(missing, Some(2L))
  assert_eq(backdated, Some((1L, 2L)))
}
