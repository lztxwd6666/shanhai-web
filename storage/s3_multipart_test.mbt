///|
/// Multipart upload and presigned URLs against the local MinIO.
///
/// Both are the S3 features a real upload flow needs, and both are easy to get
/// subtly wrong (part ordering, the `uploads` query, the signed query string).
/// A pass against MinIO proves the wire format; a unit test alone could not.

///|
fn live_s3() -> S3 {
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
async fn minio_up() -> Bool {
  let reachable = try {
    let _ = @http.get("http://127.0.0.1:9000/minio/health/live")
    true
  } catch {
    _ => false
  }
  reachable
}

///|
async test "multipart upload assembles the parts in order" {
  if !minio_up() {
    return
  }
  let s3 = live_s3()
  let now = @util.now_amz()
  let key = "probe/multipart.bin"
  let upload = S3::create_multipart(s3, key, now~) catch {
    e => fail("create: " + StorageError::to_string(e))
  }
  assert_true(upload.upload_id().length() > 0)
  // S3 requires every part except the last to be at least 5 MiB, so the first
  // part is that size and the second is the small tail. Uploaded out of order,
  // they must still concatenate 1 then 2.
  let big = Bytes::from_array(FixedArray::make(5 * 1024 * 1024, b'a'))
  MultipartUpload::upload_part(s3, upload, 2, b"world", now~) catch {
    e => fail("part 2: " + StorageError::to_string(e))
  }
  MultipartUpload::upload_part(s3, upload, 1, big, now~) catch {
    e => fail("part 1: " + StorageError::to_string(e))
  }
  MultipartUpload::complete(s3, upload, now~) catch {
    e => fail("complete: " + StorageError::to_string(e))
  }
  let got = S3::get(s3, key, now~) catch { _ => fail("get") }
  let expected = @buffer.Buffer()
  expected.write_bytesview(big)
  expected.write_bytesview(b"world")
  assert_eq(got, Some(expected.to_bytes()))
  S3::delete(s3, key, now~) catch {
    _ => fail("delete")
  }
}

///|
async test "an aborted multipart upload leaves no object" {
  if !minio_up() {
    return
  }
  let s3 = live_s3()
  let now = @util.now_amz()
  let key = "probe/aborted.bin"
  let upload = S3::create_multipart(s3, key, now~) catch { _ => fail("create") }
  MultipartUpload::upload_part(s3, upload, 1, b"discarded", now~) catch {
    _ => fail("part")
  }
  MultipartUpload::abort(s3, upload, now~) catch {
    _ => fail("abort")
  }
  assert_eq(S3::get(s3, key, now~) catch { _ => fail("get") }, None)
}

///|
async test "a presigned GET downloads an object" {
  if !minio_up() {
    return
  }
  let s3 = live_s3()
  let now = @util.now_amz()
  let key = "probe/presigned.txt"
  let payload = b"presigned"
  S3::put(s3, key, payload, now~) catch {
    _ => fail("put")
  }
  let signed = s3.presign_get(key, now~, expires_s=300) catch {
    e => fail("presign: " + StorageError::to_string(e))
  }
  // Fetch the URL with no Authorization header at all: the signature is in the
  // query string, which is what makes it usable from a browser.
  let (response, body) = @http.get(signed.url()) catch {
    e => fail("presigned get failed: " + e.to_string())
  }
  assert_eq(response.code, 200)
  assert_eq(body.binary(), payload)
  S3::delete(s3, key, now~) catch {
    _ => fail("delete")
  }
}

///|
async test "a presigned PUT uploads an object" {
  if !minio_up() {
    return
  }
  let s3 = live_s3()
  let now = @util.now_amz()
  let key = "probe/presigned-put.txt"
  let signed = s3.presign_put(key, now~, expires_s=300) catch {
    _ => fail("presign")
  }
  // A browser PUT: no headers beyond the URL itself.
  let body = "uploaded via presigned url"
  let headers : Map[@http.CaseInsensitiveString, String] = Map([])
  headers[@http.CaseInsensitiveString("Content-Length")] = body
    .length()
    .to_string()
  let (response, _) = @http.Client::Client().put_text(
    signed.url(),
    body,
    extra_headers=headers,
  ) catch {
    e => fail("presigned put failed: " + e.to_string())
  }
  assert_eq(response.code, 200)
  let got = S3::get(s3, key, now~) catch { _ => fail("get") }
  assert_eq(got, Some(b"uploaded via presigned url"))
  S3::delete(s3, key, now~) catch {
    _ => fail("delete")
  }
}

///|
test "xml_tag extracts an UploadId" {
  let xml = "<InitiateMultipartUploadResult><Bucket>b</Bucket><Key>k</Key><UploadId>abc123</UploadId></InitiateMultipartUploadResult>"
  assert_eq(xml_tag(xml, "UploadId"), Some("abc123"))
  assert_eq(xml_tag(xml, "Key"), Some("k"))
  assert_eq(xml_tag(xml, "Missing"), None)
}

///|
async test "S3 works through the Storage trait, including list" {
  if !minio_up() {
    return
  }
  let s3 = live_s3()
  let store : &Storage = s3
  Storage::put(store, "probe/trait/a.txt", b"one")
  Storage::put(store, "probe/trait/b.txt", b"two")
  assert_eq(Storage::get(store, "probe/trait/a.txt"), Some(b"one"))
  let keys = Storage::list(store, "probe/trait/")
  assert_true(keys.contains("probe/trait/a.txt"))
  assert_true(keys.contains("probe/trait/b.txt"))
  Storage::delete(store, "probe/trait/a.txt")
  Storage::delete(store, "probe/trait/b.txt")
  assert_eq(Storage::get(store, "probe/trait/a.txt"), None)
}
