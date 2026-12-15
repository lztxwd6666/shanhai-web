///|
async fn assert_disabled_file_ranges(
  stream_threshold : Int64,
  streaming : Bool,
) -> Unit {
  let root = @fs.tmpdir(prefix="shanhai-range-advertisement-")
  defer @fs.remove(root, recursive=true)
  let full = b"0123456789"
  @fs.write_binary(root + "/data.txt", full)
  let config = { ..FilesConfig::new(root), stream_threshold, }
  let enabled = files(config)
  let range = Some("bytes=2-5")
  let partial = enabled(asset_request(Get, range))
  assert_eq(partial.inner().status().code, 206)
  assert_eq(partial.inner().headers().get("accept-ranges"), Some("bytes"))
  assert_eq(
    partial.inner().headers().get("content-range"),
    Some("bytes 2-5/10"),
  )
  let enabled_head = enabled(asset_request(Head, None))
  assert_eq(enabled_head.inner().headers().get("accept-ranges"), Some("bytes"))

  let handler = files({ ..config, ranges: false, })
  let ranged = handler(asset_request(Get, range))
  assert_eq(ranged.inner().status().code, 200)
  assert_eq(ranged.inner().headers().get("content-range"), None)
  assert_eq(ranged.is_streaming(), streaming)
  let body = if ranged.is_streaming() {
    drain(ranged).bytes.to_bytes()
  } else {
    ranged.inner().body().bytes_of()
  }
  assert_eq(body, full)
  assert_eq(ranged.inner().headers().get("accept-ranges"), Some("none"))

  let head = handler(asset_request(Head, None))
  assert_eq(head.inner().status().code, 200)
  assert_eq(head.inner().wire_body(Head), b"")
  assert_eq(head.inner().headers().get("accept-ranges"), Some("none"))
  for field in ["content-type", "etag", "last-modified"] {
    let expected = enabled_head.inner().headers().get(field)
    assert_true(expected is Some(_), msg=field)
    assert_eq(ranged.inner().headers().get(field), expected)
    assert_eq(head.inner().headers().get(field), expected)
  }
}

///|
async test "a buffered file does not advertise disabled ranges" {
  assert_disabled_file_ranges(10L, false)
}

///|
async test "a streamed file does not advertise disabled ranges" {
  assert_disabled_file_ranges(0L, true)
}
