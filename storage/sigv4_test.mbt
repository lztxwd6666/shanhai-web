///|
/// A SigV4 signature cross-checked against an independent Python implementation
/// of the algorithm for the same inputs.
///
/// A signing implementation that is off by one byte looks correct and fails at
/// run time against every S3 server, so this is the gate. (`historical note: the
/// AWS docs example uses a different payload/header set than this case, so the
/// expected value here comes from the reference implementation, not the page.`)
test "aws published GET object vector" {
  let creds = Credentials::new(
    access_key="AKIAIOSFODNN7EXAMPLE",
    secret_key="wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY",
    region="us-east-1",
  )
  let signed = sign(
    creds,
    http_method="GET",
    uri="/test.txt",
    query="",
    headers=[("Host", "examplebucket.s3.amazonaws.com")],
    payload=b"",
    now="20130524T000000Z",
  ) catch {
    e => fail("sign: " + e.to_string())
  }
  assert_eq(
    signed.authorization(),
    "AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request, SignedHeaders=host;x-amz-content-sha256;x-amz-date, Signature=df548e2ce037944d03f3e68682813b093763996d597cf890ca3d9037fd231eb4",
  )
  assert_eq(
    signed.content_sha256(),
    "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
  )
}
