///|
/// Containment: a path under the serving root must not escape it through a
/// symbolic link. `sanitize` rejects `..`, but that is a lexical check; a
/// symlink inside the root resolves elsewhere, so containment has to be
/// verified on the resolved path.

///|
/// Build a GET request for `path`.
fn symlink_req(path : String) -> @web.Request {
  @web.Request::new(
    @http.Request::new(
      verb=Get,
      target=path,
      version=@http.Http11,
      headers=@http.Headers::new(),
      body=b"",
    ),
    [],
  )
}

///|
async test "a symlink inside the root that points outside it is forbidden" {
  let root = @fs.tmpdir(prefix="shanhai-symlink-root-")
  @fs.mkdir(root, recursive=true) catch {
    _ => ()
  }
  let outside = @fs.tmpdir(prefix="shanhai-symlink-outside-")
  @fs.mkdir(outside, recursive=true) catch {
    _ => ()
  }
  let secret = outside + "/secret.txt"
  @fs.write_text(secret, "outside-secret") catch {
    _ => fail("write secret")
  }
  // A relative target keeps the fixture portable across temp roots.
  let link = root + "/leak.txt"
  @fs.symlink(target=secret, link)
  let handler = files(FilesConfig::new(root))
  let res = handler(symlink_req("/leak.txt"))
  assert_eq(res.inner().status().code, 403)
  @fs.remove(link) catch {
    _ => ()
  }
}

///|
async test "a regular file inside the root is still served" {
  let root = @fs.tmpdir(prefix="shanhai-symlink-ok-")
  @fs.mkdir(root, recursive=true) catch {
    _ => ()
  }
  @fs.write_text(root + "/plain.txt", "plain") catch {
    _ => fail("write")
  }
  let handler = files(FilesConfig::new(root))
  let res = handler(symlink_req("/plain.txt"))
  assert_eq(res.inner().status().code, 200)
}

///|
async test "a symlink that stays inside the root is served" {
  let root = @fs.tmpdir(prefix="shanhai-symlink-inside-")
  @fs.mkdir(root, recursive=true) catch {
    _ => ()
  }
  @fs.write_text(root + "/real.txt", "inside") catch {
    _ => fail("write")
  }
  let link = root + "/alias.txt"
  @fs.symlink(target=root + "/real.txt", link)
  let handler = files(FilesConfig::new(root))
  let res = handler(symlink_req("/alias.txt"))
  assert_eq(res.inner().status().code, 200)
  @fs.remove(link) catch {
    _ => ()
  }
}
