///|
/// White-box tests for the S3 request builder: the object path, the Host
/// header, the canonical request that is signed, and the URL that is sent.
///
/// SigV4 signs text, not semantics: a key that is not encoded the same way in
/// the path and in the canonical URI fails against every server, and a key that
/// is not encoded at all can inject a query or fragment into the URL. These
/// tests pin the exact bytes.

///|
/// A path-style client, as MinIO is configured.
fn path_style_s3() -> S3 {
  S3::new({
    endpoint: "http://127.0.0.1:9000",
    bucket: "test-bucket",
    region: "us-east-1",
    access_key: "AKIAIOSFODNN7EXAMPLE",
    secret_key: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY",
    path_style: true,
  })
}

///|
test "object_path percent-encodes each key segment" {
  let s3 = path_style_s3()
  let key = "a b+c%/d?e#f"
  let path = S3::object_path(s3, key) catch { _ => fail("encode") }
  assert_eq(path, "/test-bucket/a%20b%2Bc%25/d%3Fe%23f")
  // Non-ASCII is UTF-8 then percent-encoded byte by byte.
  let path = S3::object_path(s3, "café/é.txt") catch { _ => fail("encode") }
  assert_eq(path, "/test-bucket/caf%C3%A9/%C3%A9.txt")
}

///|
test "object_path keeps path separators and unescapes nothing" {
  let s3 = path_style_s3()
  // A key that already looks encoded is data, not an escape: `%` is encoded.
  let path = S3::object_path(s3, "already%20encoded") catch {
    _ => fail("encode")
  }
  assert_eq(path, "/test-bucket/already%2520encoded")
  // Empty and dot segments are rejected rather than normalized.
  assert_true(is_invalid_key(s3, "a/../b"))
  assert_true(is_invalid_key(s3, "./a"))
  assert_true(is_invalid_key(s3, ""))
}

///|
fn is_invalid_key(s3 : S3, key : String) -> Bool {
  try {
    ignore(S3::object_path(s3, key))
    false
  } catch {
    StorageError::InvalidKey(_) => true
    _ => false
  }
}
