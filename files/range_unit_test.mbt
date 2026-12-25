///|
test "byte range unit uses ASCII-insensitive spelling" {
  let expected = parse("bytes=2-5", 10)
  assert_true(expected is Some(_))
  for unit in ["Bytes", "BYTES", "bYtEs"] {
    assert_eq(parse(unit + "=2-5", 10), expected)
  }
  // This is only a spelling correction, not a new range unit.
  assert_eq(parse("items=2-5", 10), None)
}

///|
async test "disk range responses are identical for conventional and mixed-case byte units" {
  let dir = @fs.tmpdir(prefix="shanhai-range-unit-")
  defer @fs.remove(dir, recursive=true)
  @fs.write_binary(dir + "/data.txt", b"0123456789")
  for threshold in [4L, 0L] {
    let handler = files({
      ..FilesConfig::new(dir),
      stream_threshold: threshold,
    })
    for unit in ["bytes", "Bytes", "BYTES"] {
      let range = Some(unit + "=2-5")
      let partial = handler(asset_request(Get, range))
      assert_eq(partial.inner().status().code, 206)
      assert_eq(
        partial.inner().headers().get("content-range"),
        Some("bytes 2-5/10"),
      )
      assert_eq(partial.content_length(), Some(4L))
      let actual = if partial.is_streaming() {
        drain(partial).bytes.to_bytes()
      } else {
        partial.inner().body().bytes_of()
      }
      assert_eq(actual, b"2345")
      let head = handler(asset_request(Head, range))
      assert_eq(head.inner().status().code, 200)
      assert_eq(head.content_length(), Some(10L))
      assert_eq(head.inner().headers().get("content-range"), None)
      assert_eq(head.inner().wire_body(Head), b"")
    }
  }
}
