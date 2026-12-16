///|
test "serialize decoded filters with repeated fields in order" {
  let pairs = [("tag", "art & design"), ("tag", "C++"), ("sort by", "name")]
  let query = Query::from_pairs(pairs)
  pairs.clear()
  let encoded = query.to_string()
  assert_eq(encoded, "tag=art%20%26%20design&tag=C%2B%2B&sort%20by=name")
  let decoded = Query::parse(encoded)
  assert_eq(decoded.get_all("tag"), ["art & design", "C++"])
  assert_eq(decoded.get("sort by"), Some("name"))
}

///|
test "query decoding distinguishes spaces from literal plus signs" {
  let query = Query::parse(
    "tag=Caf%C3%A9+tea&tag=東京+%2B+100%25&sort+by=name",
  )
  assert_eq(query.get_all("tag"), ["Café tea", "東京 + 100%"])
  assert_eq(query.get("sort by"), Some("name"))
  assert_eq(percent_decode("a+b%2Bc"), "a+b+c")
}

///|
test "form decoding preserves component error details" {
  let form_error = try {
    ignore(form_decode("Café+100%"))
    None
  } catch {
    error => Some(error)
  }
  let path_error = try {
    ignore(percent_decode("Café+100%"))
    None
  } catch {
    error => Some(error)
  }
  let utf8_error = try {
    ignore(form_decode("Caf%C3"))
    None
  } catch {
    error => Some(error)
  }
  assert_true(form_error is Some(UriError::BadEscape("Café 100%")))
  assert_true(path_error is Some(UriError::BadEscape("Café+100%")))
  assert_true(utf8_error is Some(UriError::BadUtf8))
}
