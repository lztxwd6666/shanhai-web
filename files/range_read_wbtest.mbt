///|
async test "a buffered range fails if its file ends early or cannot open" {
  let root = @fs.tmpdir(prefix="shanhai-range-read-")
  defer @fs.remove(root, recursive=true)
  let path = root + "/report.txt"
  @fs.write_binary(path, b"ok")
  assert_eq(read_slice(path, 0L, 2L), b"ok")
  for candidate in [path, root + "/missing.txt"] {
    let failed = try {
      ignore(read_slice(candidate, 0L, 4L))
      false
    } catch {
      _ => true
    }
    assert_true(failed, msg="a failed range read returned bytes")
  }
}

///|
async test "a multipart range fails when a later part ends early" {
  let root = @fs.tmpdir(prefix="shanhai-multipart-read-")
  defer @fs.remove(root, recursive=true)
  let path = root + "/report.txt"
  @fs.write_binary(path, b"ok")
  let ranges : Array[ByteRange] = [
    { start: 0L, end: 1L, },
    { start: 2L, end: 4L, },
  ]
  let failed = try {
    ignore(multipart_byteranges(path, ranges, 4L))
    false
  } catch {
    _ => true
  }
  assert_true(failed, msg="a multipart response included an unreadable part")
}
