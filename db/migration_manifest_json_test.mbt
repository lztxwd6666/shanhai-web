///|
test "migration manifest JSON preserves exact sorted versions without SQL text" {
  let first = @db.Migration::new(version=1L, name="Catalog", sql="SELECT 1")
  let last = @db.Migration::new(
    version=9223372036854775807L,
    name="Inventory",
    sql="SELECT 2\n",
  )
  let expected : @json.Json = {
    "schema_version": 1,
    "migrations": [
      {
        "version": "1",
        "name": "Catalog",
        "checksum": @db.checksum_of(first.sql()),
      },
      {
        "version": "9223372036854775807",
        "name": "Inventory",
        "checksum": @db.checksum_of(last.sql()),
      },
    ],
  }
  assert_eq(@db.migration_manifest_json([last, first]), expected)
  let empty : @json.Json = { "schema_version": 1, "migrations": [] }
  assert_eq(@db.migration_manifest_json([]), empty)
}

///|
test "migration manifest JSON propagates duplicate versions" {
  let step = @db.Migration::new(version=1L, name="Catalog", sql="SELECT 1")
  let rejected = try @db.migration_manifest_json([step, step]) catch {
    @db.MigrationError::DuplicateVersion(version) => Some(version)
    error => raise error
  } noraise {
    _ => None
  }
  assert_eq(rejected, Some(1L))
}
