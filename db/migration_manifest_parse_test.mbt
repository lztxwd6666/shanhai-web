///|
test "migration manifest passes through JSON into offline append preflight" {
  let initial = Migration::new(version=1L, name="Catalog", sql="SELECT 1")
  let current = Migration::new(
    version=9007199254740993L,
    name="Inventory",
    sql="SELECT 2\n",
  )
  let saved = @json.parse(
    migration_manifest_json([current, initial]).stringify(),
  )
  let baseline = parse_migration_manifest(saved)
  assert_eq(baseline, migration_manifest([initial, current]))
  let next = Migration::new(
    version=9223372036854775807L,
    name="Edition",
    sql="SELECT 3",
  )
  assert_eq(
    migration_append_preflight(baseline[:], [next, current, initial]),
    migration_manifest([next]),
  )
}

///|
test "migration manifest reader rejects unsupported version and malformed release entry" {
  let unsupported : @json.Json = { "schema_version": 2, "migrations": [] }
  let version = try parse_migration_manifest(unsupported) catch {
    MigrationManifestParseError::UnsupportedSchemaVersion => true
    error => raise error
  } noraise {
    _ => false
  }
  assert_true(version)
  let invalid : @json.Json = {
    "schema_version": 1,
    "migrations": [
      {
        "version": "01",
        "name": "Catalog",
        "checksum": checksum_of("SELECT 1"),
      },
    ],
  }
  let entry = try parse_migration_manifest(invalid) catch {
    MigrationManifestParseError::InvalidEntry(index) => Some(index)
    error => raise error
  } noraise {
    _ => None
  }
  assert_eq(entry, Some(0))
}

///|
test "migration manifest reader rejects repeated ordered versions" {
  let entry : @json.Json = {
    "version": "1",
    "name": "Catalog",
    "checksum": checksum_of("SELECT 1"),
  }
  let data : @json.Json = { "schema_version": 1, "migrations": [entry, entry] }
  let version = try parse_migration_manifest(data) catch {
    MigrationManifestParseError::UnorderedVersion(v) => Some(v)
    error => raise error
  } noraise {
    _ => None
  }
  assert_eq(version, Some(1L))
}
