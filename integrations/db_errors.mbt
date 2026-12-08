///|
/// Map a `DbError` onto an `HttpError` so a handler can `raise` a database
/// failure and get the right status.
///
/// Register once at startup:
///
/// ```moonbit nocheck
/// @web.register_error_mapper(@integrations.db_to_http)
/// ```
///
/// `Unavailable` is a 503: the service is up but cannot reach its database, and
/// the client may retry. Driver text never reaches the response body — that
/// text is for the log.
pub fn db_to_http(err : Error) -> @web.HttpError? {
  match err {
    @db.DbError::Unavailable =>
      Some(@web.HttpError::Status(code=503, message="database unavailable"))
    @db.DbError::Open(_)
    | @db.DbError::Prepare(_)
    | @db.DbError::Step(_)
    | @db.DbError::Bind(_)
    | @db.DbError::Decode(_)
    | @db.DbError::Invalid(_) =>
      Some(@web.HttpError::Internal("database error"))
    _ => None
  }
}

///|
test "db errors map to statuses without leaking driver text" {
  match db_to_http(@db.DbError::Unavailable) {
    Some(@web.HttpError::Status(code~, message~)) => {
      assert_eq(code, 503)
      assert_false(message.contains("sqlite"))
    }
    _ => fail("expected 503")
  }
  match db_to_http(@db.DbError::Step("no such table: secret")) {
    Some(@web.HttpError::Internal(_)) => ()
    _ => fail("expected internal")
  }
  assert_eq(db_to_http(Failure("other")), None)
}

///|
test "mapper integrates with the framework conversion point" {
  @web.register_error_mapper(db_to_http)
  match @web.map_error(@db.DbError::Unavailable) {
    Some(@web.HttpError::Status(code~, ..)) => assert_eq(code, 503)
    _ => fail("mapper did not claim the error")
  }
}
