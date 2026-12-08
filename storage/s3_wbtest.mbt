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

///|
/// A virtual-hosted client, as AWS is configured.
fn virtual_s3() -> S3 {
  S3::new({
    endpoint: "https://s3.amazonaws.com",
    bucket: "test-bucket",
    region: "us-east-1",
    access_key: "AKIAIOSFODNN7EXAMPLE",
    secret_key: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY",
    path_style: false,
  })
}

///|
/// Both addressing styles build the object path, the Host header, and the URL
/// in their own shape, and the signed path matches the wire path.
test "virtual-hosted and path-style agree on the signed path" {
  let key = "a b+c%/d?e#f"
  let path = path_style_s3()
  let hosted = virtual_s3()
  assert_eq(S3::host(path), "127.0.0.1:9000")
  assert_eq(S3::host(hosted), "test-bucket.s3.amazonaws.com")
  let path_canonical = S3::object_path(path, key) catch { _ => fail("p") }
  assert_eq(path_canonical, "/test-bucket/a%20b%2Bc%25/d%3Fe%23f")
  assert_eq(
    S3::url(path, path_canonical, ""),
    "http://127.0.0.1:9000/test-bucket/a%20b%2Bc%25/d%3Fe%23f",
  )
  let hosted_canonical = S3::object_path(hosted, key) catch { _ => fail("h") }
  assert_eq(hosted_canonical, "/a%20b%2Bc%25/d%3Fe%23f")
  // The bucket lives in the hostname, not the path.
  assert_eq(
    S3::url(hosted, hosted_canonical, ""),
    "https://test-bucket.s3.amazonaws.com/a%20b%2Bc%25/d%3Fe%23f",
  )
}

///|
/// The canonical request for each style: `Host` is the authority of the URL,
/// and the URI is the same encoded path.
test "canonical request differs by addressing style" {
  let key = "a b+c%/d?e#f"
  let now = "20261208T000000Z"
  let path = path_style_s3()
  let hosted = virtual_s3()
  let path_headers = S3::sign_request(
    path,
    "PUT",
    S3::object_path(path, key) catch {
      _ => fail("p")
    },
    "",
    [],
    b"hello",
    now,
  ) catch {
    _ => fail("sign p")
  }
  let hosted_headers = S3::sign_request(
    hosted,
    "PUT",
    S3::object_path(hosted, key) catch {
      _ => fail("h")
    },
    "",
    [],
    b"hello",
    now,
  ) catch {
    _ => fail("sign h")
  }
  let get = fn(
    headers : Map[@http.CaseInsensitiveString, String],
    name : String,
  ) {
    headers.get(@http.CaseInsensitiveString(name))
  }
  assert_eq(get(path_headers, "Host"), Some("127.0.0.1:9000"))
  assert_eq(get(hosted_headers, "Host"), Some("test-bucket.s3.amazonaws.com"))
  // Signatures computed independently for these exact inputs. A different
  // path or Host would produce a different signature.
  assert_eq(
    get(path_headers, "Authorization"),
    Some(
      "AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20261208/us-east-1/s3/aws4_request, SignedHeaders=host;x-amz-content-sha256;x-amz-date, Signature=60a77d9a6ce3b99bd7882a93f03b5ece1ce6f0784e9ac27b4298aae8319c8387",
    ),
  )
  assert_eq(
    get(hosted_headers, "Authorization"),
    Some(
      "AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20261208/us-east-1/s3/aws4_request, SignedHeaders=host;x-amz-content-sha256;x-amz-date, Signature=787a7fd9000d08de4c4576ad542a5ef85a4b6a7bbe5fd7efee47983684f02820",
    ),
  )
}

///|
/// A presigned URL carries the same host and signed path as a header-signed
/// request, in both addressing styles.
test "presigned URL uses the addressing style" {
  let key = "a b+c%/d?e#f"
  let now = "20261208T000000Z"
  let path = path_style_s3()
  let hosted = virtual_s3()
  let path_url = S3::presign_get(path, key, now~, expires_s=3600) catch {
    _ => fail("presign p")
  }
  let hosted_url = S3::presign_get(hosted, key, now~, expires_s=3600) catch {
    _ => fail("presign h")
  }
  assert_true(
    path_url
    .url()
    .has_prefix(
      "http://127.0.0.1:9000/test-bucket/a%20b%2Bc%25/d%3Fe%23f?X-Amz-Algorithm=",
    ),
  )
  assert_true(
    hosted_url
    .url()
    .has_prefix(
      "https://test-bucket.s3.amazonaws.com/a%20b%2Bc%25/d%3Fe%23f?X-Amz-Algorithm=",
    ),
  )
  // The signatures differ because the host and path do.
  assert_not_eq(path_url.url(), hosted_url.url())
}
