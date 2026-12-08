///|
/// Migration checksum tests.

///|
test "an edited applied migration is rejected" {
  let conn = @db.Conn::memory() catch { _ => fail("memory") }
  defer conn.close()
  let original = [
    @db.Migration::new(version=1L, name="create-a", sql="CREATE TABLE a (x)"),
  ]
  ignore(@db.run(conn, original) catch { _ => fail("first run") })
  let edited = [
    @db.Migration::new(version=1L, name="create-a", sql="CREATE TABLE a (x, y)"),
  ]
  let rejected = try {
    ignore(@db.run(conn, edited))
    false
  } catch {
    @db.MigrationError::Modified(version~) => version == 1L
    _ => false
  }
  assert_true(rejected)
}

///|
test "an unchanged applied migration still verifies" {
  let conn = @db.Conn::memory() catch { _ => fail("memory") }
  defer conn.close()
  let migrations = [
    @db.Migration::new(version=1L, name="create-a", sql="CREATE TABLE a (x)"),
  ]
  ignore(@db.run(conn, migrations) catch { _ => fail("first") })
  let second = @db.run(conn, migrations) catch { _ => fail("second") }
  assert_eq(second.length(), 1)
  assert_eq(second[0].applied, false)
}

///|
test "a failed migration reports the database error, not its name" {
  let conn = @db.Conn::memory() catch { _ => fail("memory") }
  defer conn.close()
  let bad = [
    @db.Migration::new(version=1L, name="bad-sql", sql="THIS IS NOT SQL"),
  ]
  let msg = try {
    ignore(@db.run(conn, bad))
    "no error"
  } catch {
    @db.MigrationError::Failed(version~, message~) => {
      assert_eq(version, 1L)
      message
    }
    _ => "wrong error"
  }
  assert_true(msg.contains("syntax") || msg.contains("near"), msg~)
}
