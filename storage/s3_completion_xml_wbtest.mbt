///|
test "complete multipart XML preserves ordinary ETag values in part order" {
  let parts = [(2, "\"rev&2\""), (1, "\"a1b2\"")]
  let expected =
    #|<CompleteMultipartUpload><Part><PartNumber>1</PartNumber><ETag>"a1b2"</ETag></Part><Part><PartNumber>2</PartNumber><ETag>"rev&amp;2"</ETag></Part></CompleteMultipartUpload>
  assert_eq(multipart_completion_xml(parts), @utf8.encode(expected))
  assert_eq(parts, [(2, "\"rev&2\""), (1, "\"a1b2\"")])
}
