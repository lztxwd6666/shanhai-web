///|
// Report only fixed adapter statuses, never a provider's error text.
fn prepare_metadata_fixture_reason(error : Error) -> String? {
  match error {
    MysqlError::Query("prepared_metadata_unavailable") =>
      Some("Connector/C metadata API unavailable")
    MysqlError::Query("prepared_metadata_init") =>
      Some("statement initialization failed")
    MysqlError::Query("prepared_metadata_prepare") =>
      Some("statement preparation failed")
    MysqlError::Query("prepared_metadata_close") =>
      Some("statement cleanup failed")
    MysqlError::Query("prepared_metadata_count_range") =>
      Some("parameter count outside Int32 range")
    MysqlError::Query("prepared_metadata_state") =>
      Some("invalid metadata adapter status")
    MysqlError::Query("prepared_metadata_empty_sql") => Some("empty statement")
    _ => None
  }
}

///|
fn[T] prepare_metadata_fixture_step(
  name : String,
  action : () -> T raise,
  metadata_reason~ : Bool = false,
) -> T raise {
  action() catch {
    error => {
      let label = "MariaDB prepared metadata fixture: " + name
      if metadata_reason &&
        prepare_metadata_fixture_reason(error) is Some(reason) {
        fail(label + " (" + reason + ")")
      } else {
        fail(label)
      }
    }
  }
}

///|
test "MariaDB server counts actual parameter markers without executing the statement" {
  guard mysql_configured() else { return }
  guard prepare_metadata_fixture_step("open connection", local_conn)
    is Some(conn) else {
    fail("MariaDB prepared metadata fixture: connection unavailable")
  }
  defer conn.close()
  ignore(
    prepare_metadata_fixture_step("create temporary table", () => {
      conn.execute(
        "CREATE TEMPORARY TABLE shanhai_prepare_meta (id INT PRIMARY KEY)",
        [],
      )
    }),
  )
  let no_markers = prepare_metadata_fixture_step(
    "count zero markers",
    () => conn.prepare_parameter_count("SELECT 1"),
    metadata_reason=true,
  )
  assert_eq(no_markers, 0)
  let mixed_markers = prepare_metadata_fixture_step(
    "count mixed markers and literal",
    () => conn.prepare_parameter_count("SELECT ?, '?', ?"),
    metadata_reason=true,
  )
  assert_eq(mixed_markers, 2)
  let insert_markers = prepare_metadata_fixture_step(
    "count write markers",
    () => {
      conn.prepare_parameter_count(
        "INSERT INTO shanhai_prepare_meta VALUES (?)",
      )
    },
    metadata_reason=true,
  )
  assert_eq(insert_markers, 1)
  let row_count = prepare_metadata_fixture_step(
    "check that no rows were inserted",
    () => conn.query("SELECT COUNT(*) FROM shanhai_prepare_meta", []),
  )
  assert_eq(row_count, [[Some("0")]])
  let close_count = prepare_metadata_fixture_step(
    "read the statement close count",
    () => conn.query("SHOW SESSION STATUS LIKE 'Com_stmt_close'", []),
  )
  assert_eq(close_count, [[Some("Com_stmt_close"), Some("3")]])
  conn.close()
  let rejected = try {
    ignore(conn.prepare_parameter_count("SELECT ?"))
    false
  } catch {
    MysqlError::Query("connection is closed") => true
    _ => fail("MariaDB prepared metadata fixture: check use after close")
  }
  assert_true(rejected)
}

///|
test "prepared metadata fixture reports only the stage label" {
  let called = prepare_metadata_fixture_step("synthetic success", () => 7)
  assert_eq(called, 7)
  let observed = prepare_metadata_fixture_step("synthetic failure", () => {
    raise MysqlError::Query("private synthetic provider detail")
  }) catch {
    Failure(message) => message
    err => raise err
  }
  assert_true(
    observed.has_suffix("MariaDB prepared metadata fixture: synthetic failure"),
  )
  assert_false(observed.contains("private synthetic provider detail"))
}

///|
test "prepared metadata fixture explains only exact known metadata statuses" {
  let cases : Array[(MysqlError, Bool, String)] = [
    (
      MysqlError::Query("prepared_metadata_unavailable"),
      true,
      " (Connector/C metadata API unavailable)",
    ),
    (
      MysqlError::Query("prepared_metadata_init"),
      true,
      " (statement initialization failed)",
    ),
    (
      MysqlError::Query("prepared_metadata_prepare"),
      true,
      " (statement preparation failed)",
    ),
    (
      MysqlError::Query("prepared_metadata_close"),
      true,
      " (statement cleanup failed)",
    ),
    (
      MysqlError::Query("prepared_metadata_count_range"),
      true,
      " (parameter count outside Int32 range)",
    ),
    (
      MysqlError::Query("prepared_metadata_state"),
      true,
      " (invalid metadata adapter status)",
    ),
    (
      MysqlError::Query("prepared_metadata_empty_sql"),
      true,
      " (empty statement)",
    ),
    (
      MysqlError::Query("prepared_metadata_unavailable with private context"),
      true,
      "",
    ),
    (MysqlError::Connect("prepared_metadata_unavailable"), true, ""),
    (MysqlError::Query("prepared_metadata_unavailable"), false, ""),
  ]
  for (error, metadata_reason, suffix) in cases {
    let observed = prepare_metadata_fixture_step(
      "synthetic status",
      () => raise error,
      metadata_reason~,
    ) catch {
      Failure(message) => message
      err => raise err
    }
    let expected = "MariaDB prepared metadata fixture: synthetic status" +
      suffix
    assert_true(observed.has_suffix(expected))
    assert_false(observed.contains("prepared_metadata_"))
  }
}
