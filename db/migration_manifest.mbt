///|
/// Review metadata for one migration declared by the application.
#derive(Debug, Eq)
pub(all) struct MigrationManifestEntry {
  version : Int64
  name : String
  checksum : String
}

///|
/// Describe a migration plan in version order without opening a connection.
/// Duplicate versions are refused using the runner's ordering rules. The
/// checksum matches the ledger checksum of the exact SQL bytes; the manifest
/// is not a ledger report and does not include SQL or infer schema changes.
pub fn migration_manifest(
  migrations : Array[Migration],
) -> Array[MigrationManifestEntry] raise MigrationError {
  order(migrations).map(step => {
    version: step.version,
    name: step.name,
    checksum: checksum_of(step.sql),
  })
}
