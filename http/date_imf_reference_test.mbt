///|
/// Reference vectors from Python datetime and email.utils.format_datetime.
test "IMF-fixdate agrees with independent Gregorian month-end vectors" {
  let cases : Array[(Int64, String)] = [
    (-2203891201L, "Wed, 28 Feb 1900 23:59:59 GMT"),
    (-2203891200L, "Thu, 01 Mar 1900 00:00:00 GMT"),
    (-2177452801L, "Mon, 31 Dec 1900 23:59:59 GMT"),
    (-2177452800L, "Tue, 01 Jan 1901 00:00:00 GMT"),
    (-26438401L, "Fri, 28 Feb 1969 23:59:59 GMT"),
    (-26438400L, "Sat, 01 Mar 1969 00:00:00 GMT"),
    (-1L, "Wed, 31 Dec 1969 23:59:59 GMT"),
    (0L, "Thu, 01 Jan 1970 00:00:00 GMT"),
    (5097599L, "Sat, 28 Feb 1970 23:59:59 GMT"),
    (5097600L, "Sun, 01 Mar 1970 00:00:00 GMT"),
    (31535999L, "Thu, 31 Dec 1970 23:59:59 GMT"),
    (31536000L, "Fri, 01 Jan 1971 00:00:00 GMT"),
    (951868799L, "Tue, 29 Feb 2000 23:59:59 GMT"),
    (951868800L, "Wed, 01 Mar 2000 00:00:00 GMT"),
    (978307199L, "Sun, 31 Dec 2000 23:59:59 GMT"),
    (978307200L, "Mon, 01 Jan 2001 00:00:00 GMT"),
    (4107542399L, "Sun, 28 Feb 2100 23:59:59 GMT"),
    (4107542400L, "Mon, 01 Mar 2100 00:00:00 GMT"),
    (4133980799L, "Fri, 31 Dec 2100 23:59:59 GMT"),
    (4133980800L, "Sat, 01 Jan 2101 00:00:00 GMT"),
  ]
  for pair in cases {
    let (epoch, wire) = pair
    assert_eq(@http.format_http_date(epoch), wire)
    assert_eq(@http.parse_http_date(wire), Some(epoch))
  }
}
