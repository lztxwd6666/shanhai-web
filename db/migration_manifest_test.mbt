///|
test "migration manifest follows runner order and exact SQL checksums" {
  let initial = @db.Migration::new(
    version=1L,
    name="catalog",
    sql="CREATE TABLE catalog (id INTEGER)",
  )
  let second = @db.Migration::new(
    version=9223372036854775807L,
    name="inventory",
    sql="CREATE TABLE inventory (id INTEGER)\n",
  )
  let steps = [second, initial]
  let manifest = @db.migration_manifest(steps)
  assert_eq(manifest.map(entry => entry.version), [1L, 9223372036854775807L])
  assert_eq(manifest.map(entry => entry.name), ["catalog", "inventory"])
  assert_eq(manifest[1].checksum, @db.checksum_of(second.sql()))
  assert_true(
    manifest[1].checksum != @db.checksum_of(second.sql().trim().to_owned()),
  )
  assert_eq(steps[0].version(), 9223372036854775807L)
  assert_eq(@db.migration_manifest([]), [])
}

///|
test "migration manifest refuses repeated versions" {
  let step = @db.Migration::new(version=7L, name="catalog", sql="SELECT 1")
  let repeated = try @db.migration_manifest([step, step]) catch {
    @db.MigrationError::DuplicateVersion(v) => Some(v)
    error => raise error
  } noraise {
    _ => None
  }
  assert_eq(repeated, Some(7L))
}
