///|
test "Date is sent on every status that may carry one" {
  // Non-1xx responses take a Date (RFC 9110 §6.6.1).
  assert_true(status_takes_date(200))
  assert_true(status_takes_date(204))
  assert_true(status_takes_date(304))
  assert_true(status_takes_date(404))
  assert_true(status_takes_date(500))
  // 1xx are written outside the head path; they do not take one here.
  assert_false(status_takes_date(100))
  assert_false(status_takes_date(103))
}

///|
test "the Date value is an IMF-fixdate" {
  let v = current_date_value()
  assert_true(v.has_suffix(" GMT"), msg=v)
  assert_true(v.contains(","), msg=v)
  assert_eq(v.length(), 29)
}
