///|
test "multipart query keeps simple opaque upload IDs unchanged" {
  assert_eq(multipart_query("batch-7"), "uploadId=batch-7")
  assert_eq(
    multipart_query("batch-7", part_number=3),
    "partNumber=3&uploadId=batch-7",
  )
}

///|
test "multipart query preserves ordinary opaque ID punctuation" {
  let id = "batch+7/2="
  for
    (part, expected) in [
      (None, "uploadId=batch%2B7%2F2%3D"),
      (Some(3), "partNumber=3&uploadId=batch%2B7%2F2%3D"),
    ] {
    let query = multipart_query(id, part_number?=part)
    assert_eq(query, expected)
    assert_eq(canonical_query(query), query)
    guard query.find("uploadId=") is Some(index) else {
      fail("missing upload ID")
    }
    assert_eq(percent_decode(query[index + "uploadId=".length():]), id)
  }
}
