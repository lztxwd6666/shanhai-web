///|
async test "forward PostgreSQL preview inspects a verified ledger in a read-only transaction" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  ignore(
    conn.execute(
      "CREATE TEMP TABLE shanhai_forward (version bigint, name text, checksum text)",
    ),
  )
  let earlier = @db.Migration::new(version=1L, name="earlier", sql="SELECT 1")
  let applied = @db.Migration::new(version=3L, name="applied", sql="SELECT 3")
  let later = @db.Migration::new(version=6L, name="later", sql="SELECT 6")
  let checksum = @db.migration_manifest([applied])[0].checksum
  ignore(
    conn.execute_params("INSERT INTO shanhai_forward VALUES ($1, $2, $3)", [
      Int(3L),
      Text("applied"),
      Text(checksum),
    ]),
  )
  ignore(conn.execute("BEGIN READ ONLY"))
  let preview = migration_forward_preview(
    conn,
    [later, applied],
    table="pg_temp.shanhai_forward",
  )
  assert_eq(preview.map(step => (step.version, step.state)), [(6L, @db.Pending)])
  let refused = try {
    ignore(
      migration_forward_preview(
        conn,
        [later, earlier, applied],
        table="pg_temp.shanhai_forward",
      ),
    )
    false
  } catch {
    @db.MigrationForwardPreviewError::AppliedAfterPending(
      version=3L,
      first_pending=1L,
    ) => true
    e => raise e
  }
  assert_true(refused)
  assert_eq(conn.query("SELECT count(*) FROM shanhai_forward"), [[Some("1")]])
  assert_eq(
    conn.query(
      "SELECT count(*) FROM pg_locks WHERE pid = pg_backend_pid() AND locktype = 'advisory'",
    ),
    [[Some("0")]],
  )
  ignore(conn.execute("COMMIT"))
}
