///|
fn asset_request(verb : @http.Method, range : String?) -> @web.Request {
  let headers = @http.Headers::new()
  if range is Some(value) {
    headers.add("Range", value)
  }
  @web.Request::new(
    @http.Request::new(
      verb~,
      target="/data.txt",
      version=@http.Http11,
      headers~,
      body=b"",
    ),
    [],
  )
}

///|
async test "head reports the full regular file even when get would be ranged" {
  let dir = @fs.tmpdir(prefix="shanhai-files-head-")
  defer @fs.remove(dir, recursive=true)
  @fs.write_binary(dir + "/data.txt", b"0123456789")
  let metadata = []
  for threshold in [10L, 0L] {
    let handler = files({
      ..FilesConfig::new(dir),
      stream_threshold: threshold,
    })
    let range = Some("bytes=2-5")
    let get = handler(asset_request(Get, range))
    assert_eq(get.inner().status().code, 206)
    assert_eq(get.inner().headers().get("content-range"), Some("bytes 2-5/10"))
    if threshold == 0L {
      assert_eq(get.stream_length(), Some(4L))
    } else {
      assert_eq(get.inner().body().bytes_of(), b"2345")
    }

    let full = handler(asset_request(Head, None))
    let head = handler(asset_request(Head, range))
    let inner = head.inner()
    let length = if head.is_streaming() {
      head.stream_length()
    } else {
      inner.content_length()
    }
    metadata.push(
      (inner.status().code, length, inner.headers().get("content-range")),
    )
    assert_eq(inner.headers().get("etag"), full.inner().headers().get("etag"))
    assert_eq(inner.wire_body(Head), b"")
  }
  assert_eq(metadata, [(200, Some(10L), None), (200, Some(10L), None)])
}
