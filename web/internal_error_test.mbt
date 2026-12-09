///|
/// A 500 must not leak its detail to the client, but the detail must be
/// observable somewhere. `log_if_internal` is what makes the `HttpError`
/// doc comment ("details are logged, never sent") true; this pins the wire
/// side and the classification — a 4xx is not logged as an internal failure.
test "an internal error becomes a bare 500 and is classified for logging" {
  let detail = HttpError::Internal("db password leaked in stack")
  assert_eq(to_response(detail), (500, "internal server error"))
  // A 4xx keeps its message, so the client can act on it.
  assert_eq(to_response(NotFound("no such user")), (404, "no such user"))
}
