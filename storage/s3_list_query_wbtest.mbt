///|
test "S3 list query preserves the common simple and empty prefix spelling" {
  assert_eq(s3_list_query(""), "list-type=2&prefix=")
  assert_eq(s3_list_query("reports-2026"), "list-type=2&prefix=reports-2026")
}

///|
test "S3 list query encodes decoded object key prefixes as one value" {
  for
    (prefix, expected) in [
      (
        "team plans/東京+2026", "list-type=2&prefix=team%20plans%2F%E6%9D%B1%E4%BA%AC%2B2026",
      ),
      ("reports/literal%20", "list-type=2&prefix=reports%2Fliteral%2520"),
    ] {
    let query = s3_list_query(prefix)
    assert_eq(query, expected)
    // Canonicalization sees the same encoded query used in the request URL.
    assert_eq(canonical_query(query), query)
  }
}
