///|
/// Render a migration plan as a versioned JSON release-review artifact.
/// Exact migration versions are decimal strings, avoiding loss in JSON readers
/// that represent numbers as doubles. SQL is omitted. No ledger is queried,
/// and duplicate versions are rejected as in migration_manifest.
pub fn migration_manifest_json(
  migrations : Array[Migration],
) -> @json.Json raise MigrationError {
  let steps = migration_manifest(migrations).map(fn(entry) {
    let step : @json.Json = {
      "version": @json.Json::string(entry.version.to_string()),
      "name": @json.Json::string(entry.name),
      "checksum": @json.Json::string(entry.checksum),
    }
    step
  })
  {
    "schema_version": @json.Json::number(1.0),
    "migrations": @json.Json::array(steps),
  }
}
