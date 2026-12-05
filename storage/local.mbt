///|
/// Object storage on a local directory.
///
/// This backend exists so the `Storage` interface is testable without a server,
/// and so a deployment that has a disk does not need an object store. Keys are
/// mapped to paths under one root, and a key that would escape the root is
/// rejected — the same containment rule the static-file server uses.
pub struct Local {
  root : String
}

///|
pub fn Local::new(root~ : String) -> Local {
  { root, }
}

///|
/// Resolve a key to a path, rejecting anything that could leave `root`.
///
/// The check is component-based: a `..` segment is rejected outright, and a
/// leading `/` is stripped so a key is always relative to the root.
fn Local::path_of(self : Local, key : String) -> String raise StorageError {
  if key.length() == 0 {
    raise StorageError::InvalidKey(key)
  }
  for seg in key.split("/") {
    if seg == ".." {
      raise StorageError::InvalidKey(key)
    }
  }
  if key.contains("\\") || key.contains("\u{0}") {
    raise StorageError::InvalidKey(key)
  }
  let relative = if key.has_prefix("/") { key[1:].to_owned() } else { key }
  if self.root.has_suffix("/") {
    self.root + relative
  } else {
    self.root + "/" + relative
  }
}

///|
pub impl Storage for Local with fn put(self, key, data) {
  let path = self.path_of(key)
  // Ensure the parent directory exists; an object key may contain one.
  ensure_parent(path)
  @fs.write_binary(path, data) catch {
    _ => raise StorageError::Refused("cannot write " + path)
  }
}

///|
pub impl Storage for Local with fn get(self, key) {
  let path = self.path_of(key)
  let exists = @fs.exists(path) catch { _ => false }
  if !exists {
    return None
  }
  Some(@fs.read_binary(path)) catch {
    _ => raise StorageError::Refused("cannot read " + path)
  }
}

///|
pub impl Storage for Local with fn delete(self, key) {
  let path = self.path_of(key)
  let exists = @fs.exists(path) catch { _ => false }
  if exists {
    @fs.remove(path) catch {
      _ => raise StorageError::Refused("cannot remove " + path)
    }
  }
}

///|
pub impl Storage for Local with fn list(self, prefix) {
  let dir = self.root
  let entries = @fs.readdir(dir, include_hidden=true, sort=true) catch {
    _ => raise StorageError::Unavailable("cannot read " + dir)
  }
  // Only top-level entries are listed: a recursive walk would need to descend
  // and re-join, which is the S3 client's job when it lists by prefix.
  let out = []
  for name in entries {
    if name.has_prefix(prefix) {
      out.push(name)
    }
  }
  out
}

///|
/// Create the parent directory of a path when it has one.
async fn ensure_parent(path : String) -> Unit {
  // The last `/` splits the directory; a path with none lives at the root.
  let cut = match rfind(path, "/") {
    Some(i) => i
    None => return
  }
  let dir = path[:cut]
  if dir.length() == 0 {
    return
  }
  @fs.mkdir(dir, recursive=true, allow_existing=true) catch {
    _ => ()
  }
}

///|
/// The last index of `needle`, scanning backwards.
fn rfind(haystack : String, needle : StringView) -> Int32? {
  if needle.length() == 0 || haystack.length() < needle.length() {
    return None
  }
  let mut i = haystack.length() - needle.length()
  while i >= 0 {
    if haystack[i:i + needle.length()] == needle {
      return Some(i)
    }
    i = i - 1
  }
  None
}

///|
async test "local storage round trip" {
  let dir = @fs.tmpdir(prefix="shanhai-storage-") catch { _ => return }
  @fs.mkdir(dir, recursive=true, allow_existing=true) catch {
    _ => return
  }
  let s = Local::new(root=dir)
  Storage::put(s, "a/b.txt", b"hello") catch {
    _ => fail("put")
  }
  assert_eq(
    Storage::get(s, "a/b.txt") catch {
      _ => fail("get")
    },
    Some(b"hello"),
  )
  Storage::delete(s, "a/b.txt") catch {
    _ => fail("del")
  }
  assert_eq(Storage::get(s, "a/b.txt") catch { _ => fail("get2") }, None)
}

///|
async test "a traversal key is rejected" {
  let s = Local::new(root="/tmp")
  let r = try {
    ignore(Storage::get(s, "../etc/passwd"))
    false
  } catch {
    _ => true
  }
  assert_true(r)
}
