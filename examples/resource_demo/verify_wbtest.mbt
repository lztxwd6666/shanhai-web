///|
async fn verify_failure(pack : @resource.Pack, root : String) -> String? {
  try {
    verify(pack, root)
    None
  } catch {
    Failure(message) => Some(message)
    err => raise err
  }
}

///|
async test "verify detects a newly added nested source file omitted from the pack" {
  let root = @fs.tmpdir(prefix="shanhai-pack-verify-")
  defer @fs.remove(root, recursive=true)
  @fs.write_binary(root + "/app.css", b"body {}")
  @fs.write_binary(root + "/.hidden", b"not packed")
  @fs.mkdir(root + "/.cache")
  @fs.write_binary(root + "/.cache/ignored.txt", b"not packed")
  @fs.mkdir(root + "/nested")
  let pack = @resource.Pack::new([
    @resource.Entry::new("app.css", "text/css", b"body {}"),
  ])
  verify(pack, root)
  @fs.write_binary(root + "/nested/new.txt", b"new file")
  assert_eq(
    verify_failure(pack, root),
    Some("unpacked source asset: nested/new.txt"),
  )
}

///|
async test "verify still detects changed bytes and removed source files" {
  let root = @fs.tmpdir(prefix="shanhai-pack-verify-")
  defer @fs.remove(root, recursive=true)
  @fs.write_binary(root + "/app.css", b"body { color: black }")
  let pack = @resource.Pack::new([
    @resource.Entry::new("app.css", "text/css", b"body {}"),
  ])
  assert_eq(verify_failure(pack, root), Some("content mismatch for app.css"))
  @fs.remove(root + "/app.css")
  assert_eq(verify_failure(pack, root), Some("missing source asset: app.css"))
}

///|
async test "verify rejects source links without following them" {
  let workdir = @fs.tmpdir(prefix="shanhai-pack-verify-")
  defer @fs.remove(workdir, recursive=true)
  let root = workdir + "/assets"
  @fs.mkdir(root)
  @fs.write_binary(root + "/app.css", b"body {}")
  let pack = @resource.Pack::new([
    @resource.Entry::new("app.css", "text/css", b"body {}"),
  ])
  @fs.symlink(root + "/alias.css", target=root + "/app.css")
  assert_eq(
    verify_failure(pack, root),
    Some("not a regular source asset: alias.css"),
  )
  let root_link = workdir + "/root-alias"
  @fs.symlink(root_link, target=root)
  assert_eq(
    verify_failure(pack, root_link),
    Some("source is not a directory: \{root_link}"),
  )
}
