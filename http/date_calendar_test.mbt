///|
test "HTTP date formats reject calendar typos instead of rolling into March or May" {
  let received_at = 1709251200L // 2024-03-01 00:00:00 UTC
  let values = [
    "Wed, 29 Feb 2023 08:00:00 GMT", "Wednesday, 29-Feb-23 08:00:00 GMT", "Wed Feb 29 08:00:00 2023",
    "Tue, 31 Apr 2024 08:00:00 GMT", "Tuesday, 31-Apr-24 08:00:00 GMT", "Tue Apr 31 08:00:00 2024",
  ]
  let results = values.map(text => @http.parse_http_date_at(text, received_at~))
  assert_eq(results, [None, None, None, None, None, None])
}

///|
test "HTTP date formats retain real leap days and leap seconds" {
  let received_at = 1709251200L
  for
    text in [
      "Thu, 29 Feb 2024 00:00:00 GMT", "Thursday, 29-Feb-24 00:00:00 GMT", "Thu Feb 29 00:00:00 2024",
    ] {
    assert_eq(@http.parse_http_date_at(text, received_at~), Some(1709164800L))
  }
  assert_eq(
    @http.parse_http_date_at("Sat, 31 Dec 2016 23:59:60 GMT", received_at~),
    Some(1483228800L),
  )
}

///|
test "Gregorian century rules distinguish 1900 from 2000" {
  let received_at = 1709251200L
  assert_eq(
    @http.parse_http_date_at("Wed, 29 Feb 1900 00:00:00 GMT", received_at~),
    None,
  )
  assert_eq(
    @http.parse_http_date_at("Tue, 29 Feb 2000 00:00:00 GMT", received_at~),
    Some(951782400L),
  )
  assert_eq(
    @http.parse_http_date_at("Tuesday, 29-Feb-00 00:00:00 GMT", received_at~),
    Some(951782400L),
  )
}
