///|
/// The S3 client against the local MinIO, skipped when it is not reachable.
///
/// MinIO rejects a signature that is one byte off, so a pass here proves the
/// whole signing and request path, not just the codec.
fn local_s3() -> S3 {
  S3::new(
    S3Config::minio(
      endpoint="http://127.0.0.1:9000",
      bucket="shanhai-test",
      access_key="minio-local-access",
      secret_key="minio-local-secret-change-me",
    ),
  )
}

///|
async test "put, get, delete against MinIO" {
  let s3 = local_s3()
  let now = @util.now_amz()
  let key = "probe/hello.txt"
  let payload = b"hello from shanhai"
  // A failure to reach the server is a skip, not a failure: the suite runs on
  // machines without MinIO.
  let reachable = try {
    let _ = @http.get("http://127.0.0.1:9000/minio/health/live")
    true
  } catch {
    _ => false
  }
  if !reachable {
    return
  }
  S3::put(s3, key, payload, now~) catch {
    e => fail("put: " + StorageError::to_string(e))
  }
  let got = S3::get(s3, key, now~) catch {
    e => fail("get: " + StorageError::to_string(e))
  }
  assert_eq(got, Some(payload))
  S3::delete(s3, key, now~) catch {
    e => fail("delete: " + StorageError::to_string(e))
  }
  assert_eq(
    S3::get(s3, key, now~) catch {
      _ => fail("get after delete")
    },
    None,
  )
}

///|
/// A key with characters that are not safe in a URL path: space, `+`, `%`,
/// `?`, `#`, and a non-ASCII byte.
///
/// MinIO derives the signature over the request target it receives, so a pass
/// proves the encoded path is signed and sent as the same bytes. A key with a
/// raw space or `?` would not even reach the object: the `?` would start a
/// query and the space would split the request line.
async test "a key needing encoding round trips against MinIO" {
  let s3 = local_s3()
  let now = @util.now_amz()
  let reachable = try {
    let _ = @http.get("http://127.0.0.1:9000/minio/health/live")
    true
  } catch {
    _ => false
  }
  if !reachable {
    return
  }
  let key = "probe/a b+c%/d?e#f/café.txt"
  let payload = b"encoded key"
  S3::put(s3, key, payload, now~) catch {
    e => fail("put: " + StorageError::to_string(e))
  }
  assert_eq(S3::get(s3, key, now~) catch { _ => fail("get") }, Some(payload))
  S3::delete(s3, key, now~) catch {
    _ => fail("delete")
  }
  assert_eq(S3::get(s3, key, now~) catch { _ => fail("get2") }, None)
}
