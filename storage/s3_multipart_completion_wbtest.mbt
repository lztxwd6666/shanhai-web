///|
fn multipart_refusal(status : Int32, body : Bytes) -> String? raise {
  try check_multipart_completion(status, body) catch {
    StorageError::Refused(message) => Some(message)
    error => raise error
  } noraise {
    _ => None
  }
}

///|
test "S3 completion recognizes an error document after HTTP success and whitespace" {
  let error = b" \r\n\t<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<Error><Code>InternalError</Code><Message>Storage could not complete the upload.</Message></Error>"
  assert_eq(
    multipart_refusal(200, error),
    Some("CompleteMultipartUpload: error in successful HTTP response"),
  )
  assert_eq(
    multipart_refusal(
      200, b"\n<Error xmlns=\"http://s3.amazonaws.com/doc/2006-03-01/\"><Code>InternalError</Code></Error>",
    ),
    Some("CompleteMultipartUpload: error in successful HTTP response"),
  )
}

///|
test "S3 completion retains success, empty compatibility and existing HTTP errors" {
  let success = b" \n<?xml version=\"1.0\"?>\n<CompleteMultipartUploadResult><Key>report &lt;Error&gt;.txt</Key></CompleteMultipartUploadResult>"
  assert_eq(multipart_refusal(200, success), None)
  assert_eq(multipart_refusal(200, b""), None)
  assert_eq(multipart_refusal(200, b"<ErrorDetails/>"), None)
  assert_eq(
    multipart_refusal(503, b"temporary failure"),
    Some("CompleteMultipartUpload -> 503: temporary failure"),
  )
}
