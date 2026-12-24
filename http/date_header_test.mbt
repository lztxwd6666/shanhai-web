///|
/// `http.date_header` is the one place that decides whether a response takes a
/// `Date` field and what its value is (RFC 9110 §6.6.1).
///
/// - 2xx/3xx/4xx from a clock-equipped origin server MUST carry it;
/// - 1xx/5xx MAY carry it, and this server chooses to (a 5xx is the response an
///   operator correlates against a log line, so its clock is useful);
/// - 1xx is written outside the normal head path, so the helper says no there.

///|
test "a 2xx status gets an IMF-fixdate Date value" {
  let value = match date_header(200) {
    Some(v) => v
    None => fail("2xx must take Date")
  }
  assert_eq(value.length(), 29, msg=value)
  assert_true(value.has_suffix(" GMT"), msg=value)
  assert_true(parse_http_date(value) is Some(_), msg=value)
}

///|
test "3xx and 4xx take Date, and 5xx still does" {
  for code in [301, 304, 404, 405, 500, 503] {
    assert_true(date_header(code) is Some(_), msg="\{code}")
  }
}

///|
test "1xx does not take Date on the normal head path" {
  for code in [100, 101, 103] {
    assert_eq(date_header(code), None, msg="\{code}")
  }
}

///|
test "the Date value is the current clock" {
  // Integer-second floors are monotonic, so a boundary crossing between the
  // readings still brackets the formatted value; no fixed-second pin is
  // needed here.
  let before = @env.now().reinterpret_as_int64() / 1000L
  let value = match date_header(200) {
    Some(v) => v
    None => fail("expected a value")
  }
  let parsed = match parse_http_date(value) {
    Some(t) => t
    None => fail("not a date: \{value}")
  }
  let after = @env.now().reinterpret_as_int64() / 1000L
  assert_true(parsed >= before && parsed <= after, msg=value)
}
