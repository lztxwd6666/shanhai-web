///|
/// HTTP mappings for the PostgreSQL and MySQL drivers and the pools.
///
/// The PostgreSQL driver carries SQLSTATE, so constraint, serialization, and
/// timeout failures get distinct statuses. The MySQL text protocol does not
/// expose a stable code here, so only transport failures are distinguished.
/// Driver text never reaches the response body.

///|
pub fn pg_to_http(err : Error) -> @web.HttpError? {
  match err {
    @postgres.PgError::Io(_) | @postgres.PgError::Auth(_) =>
      Some(@web.HttpError::Status(code=503, message="database unavailable"))
    @postgres.PgError::Server(code~, ..) => {
      let (status, message) = if code == "23505" {
        (409, "conflict")
      } else if code == "57014" {
        (504, "database timeout")
      } else if code.has_prefix("40") || code.has_prefix("08") {
        (503, "database busy")
      } else {
        (500, "database error")
      }
      Some(@web.HttpError::Status(code=status, message~))
    }
    @postgres.PgError::Protocol(_)
    | @postgres.PgError::Invalid(_)
    | @postgres.PgError::Decode(_) =>
      Some(@web.HttpError::Internal("database error"))
    _ => None
  }
}

///|
pub fn pg_pool_to_http(err : Error) -> @web.HttpError? {
  match err {
    @postgres.PoolError::Open(_)
    | @postgres.PoolError::Exhausted
    | @postgres.PoolError::Closed =>
      Some(@web.HttpError::Status(code=503, message="database unavailable"))
    _ => None
  }
}

///|
pub fn mysql_to_http(err : Error) -> @web.HttpError? {
  match err {
    @mysql.MysqlError::Unavailable | @mysql.MysqlError::Connect(_) =>
      Some(@web.HttpError::Status(code=503, message="database unavailable"))
    @mysql.MysqlError::Query(_)
    | @mysql.MysqlError::Encode(_)
    | @mysql.MysqlError::Decode(_) =>
      Some(@web.HttpError::Internal("database error"))
    _ => None
  }
}

///|
pub fn sqlite_pool_to_http(err : Error) -> @web.HttpError? {
  match err {
    @db.PoolError::Open(_) | @db.PoolError::Exhausted | @db.PoolError::Closed =>
      Some(@web.HttpError::Status(code=503, message="database unavailable"))
    _ => None
  }
}

///|
test "postgres SQLSTATE maps to statuses" {
  match pg_to_http(@postgres.PgError::Server(code="23505", message="dup")) {
    Some(@web.HttpError::Status(code~, message~)) => {
      assert_eq(code, 409)
      assert_false(message.contains("dup"))
    }
    _ => fail("expected 409")
  }
  match
    pg_to_http(@postgres.PgError::Server(code="40P01", message="deadlock")) {
    Some(@web.HttpError::Status(code~, ..)) => assert_eq(code, 503)
    _ => fail("expected 503")
  }
  match pg_to_http(@postgres.PgError::Server(code="57014", message="cancel")) {
    Some(@web.HttpError::Status(code~, ..)) => assert_eq(code, 504)
    _ => fail("expected 504")
  }
  assert_eq(pg_to_http(Failure("other")), None)
}

///|
test "mysql transport failures are 503, query failures are 500" {
  match mysql_to_http(@mysql.MysqlError::Connect("refused")) {
    Some(@web.HttpError::Status(code~, ..)) => assert_eq(code, 503)
    _ => fail("expected 503")
  }
  match mysql_to_http(@mysql.MysqlError::Query("syntax")) {
    Some(@web.HttpError::Internal(_)) => ()
    _ => fail("expected internal")
  }
}

///|
test "pool exhaustion is a 503 for both drivers" {
  match pg_pool_to_http(@postgres.PoolError::Exhausted) {
    Some(@web.HttpError::Status(code~, ..)) => assert_eq(code, 503)
    _ => fail("expected 503")
  }
  match sqlite_pool_to_http(@db.PoolError::Exhausted) {
    Some(@web.HttpError::Status(code~, ..)) => assert_eq(code, 503)
    _ => fail("expected 503")
  }
}

///|
/// Register every database error mapper in one call.
pub fn register_db_error_mappers() -> Unit {
  @web.register_error_mapper(db_to_http)
  @web.register_error_mapper(sqlite_pool_to_http)
  @web.register_error_mapper(pg_to_http)
  @web.register_error_mapper(pg_pool_to_http)
  @web.register_error_mapper(mysql_to_http)
}

///|
test "the combined registration claims a PostgreSQL error" {
  register_db_error_mappers()
  match @web.map_error(@postgres.PgError::Server(code="23505", message="dup")) {
    Some(@web.HttpError::Status(code~, ..)) => assert_eq(code, 409)
    _ => fail("mapper did not claim the error")
  }
}
