///|
async test "a fresh storage root supports the documented round trip" {
  let workdir = @fs.tmpdir(prefix="shanhai-storage-example-")
  defer @fs.remove(workdir, recursive=true)
  let root = workdir + "/new/uploads"
  assert_false(@fs.exists(root))
  let app = routes(prepare_local_store(root))
  let get = @testkit.TestRequest::new(@http.Get, "/files/hello.txt")
  let missing = get.send(app)
  assert_eq(missing.status(), 404)
  let saved = @testkit.TestRequest::new(@http.Put, "/files/hello.txt")
    .with_body(b"hello storage")
    .send(app)
  assert_eq(saved.status(), 204)
  let reopened = routes(prepare_local_store(root))
  let found = get.send(reopened)
  assert_eq(found.status(), 200)
  assert_eq(found.body(), b"hello storage")
}

///|
async test "storage root setup rejects a regular file without replacing it" {
  let workdir = @fs.tmpdir(prefix="shanhai-storage-example-")
  defer @fs.remove(workdir, recursive=true)
  let root = workdir + "/uploads"
  @fs.write_binary(root, b"unchanged")
  let failed = try {
    ignore(prepare_local_store(root))
    false
  } catch {
    _ => true
  }
  assert_true(failed)
  assert_eq(@fs.read_binary(root), b"unchanged")
}
