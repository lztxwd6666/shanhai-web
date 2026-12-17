///|
/// A decoded release artifact that does not match the migration manifest format.
pub suberror MigrationManifestParseError {
  InvalidEnvelope
  UnsupportedSchemaVersion
  InvalidEntry(Int32)
  UnorderedVersion(Int64)
}

///|
/// Read a decoded version-1 migration manifest for offline review or preflight.
/// Versions must be canonical Int64 decimal strings, strictly ascending.
/// Checksums must be the lowercase hexadecimal strings produced by the exporter.
/// This checks the artifact format, not its origin or checksums against SQL.
pub fn parse_migration_manifest(
  body : @json.Json,
) -> Array[MigrationManifestEntry] raise MigrationManifestParseError {
  guard body is @json.Object(root) else { raise InvalidEnvelope }
  guard root.get("schema_version") is Some(@json.Number(version, ..)) &&
    version == 1.0 else {
    raise UnsupportedSchemaVersion
  }
  guard root.get("migrations") is Some(@json.Array(entries)) else {
    raise InvalidEnvelope
  }
  let result = []
  let mut previous : Int64? = None
  for i, encoded in entries {
    guard encoded is @json.Object(fields) &&
      fields.get("version") is Some(@json.String(text)) &&
      fields.get("name") is Some(@json.String(name)) &&
      fields.get("checksum") is Some(@json.String(checksum)) else {
      raise InvalidEntry(i)
    }
    let version = @string.parse_int64(text) catch { _ => raise InvalidEntry(i) }
    guard version.to_string() == text &&
      checksum.length() == 64 &&
      checksum[:].all(fn(ch) {
        (ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'f')
      }) else {
      raise InvalidEntry(i)
    }
    if previous is Some(last) && version <= last {
      raise UnorderedVersion(version)
    }
    previous = Some(version)
    result.push({ version, name, checksum, })
  }
  result
}
