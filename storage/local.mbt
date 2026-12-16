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
/// The lexical check is component-based: a `..` segment is rejected outright,
/// and a leading `/` is stripped so a key is always relative to the root. That
/// is not sufficient on its own — a symlink inside the root resolves elsewhere
/// — so the caller verifies containment on the resolved path with
/// `contained_in` before touching it.
fn Local::path_of(self : Local, key : String) -> String raise StorageError {
  guard_dot_segments(key)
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
/// Reject an empty key or one with a `.`/`..` segment.
fn guard_dot_segments(key : String) -> Unit raise StorageError {
  if key.length() == 0 {
    raise StorageError::InvalidKey(key)
  }
  for seg in key.split("/") {
    if seg == "." || seg == ".." {
      raise StorageError::InvalidKey(key)
    }
  }
}

///|
/// Resolve `path` and verify it is the root or beneath it.
///
/// Both sides are passed through `realpath`, so a symbolic link inside the root
/// that points outside it is rejected. A `path` that does not exist yet is
/// resolved through its nearest existing ancestor: a key with directories is
/// created under the root, so a missing tail cannot escape, and a symlinked
/// ancestor is still caught. The three outcomes are distinct — resolved and
/// contained, resolved and outside, or missing — and only a missing tail is
/// probed further: a resolved path that is outside stays outside.
async fn contained_in(root : String, path : String) -> Bool {
  let root_real = @fs.realpath(root) catch { _ => return false }
  let prefix = if root_real.has_suffix("/") {
    root_real
  } else {
    root_real + "/"
  }
  let resolved : String? = Some(@fs.realpath(path)) catch { _ => None }
  if resolved is Some(real) {
    return real == root_real || real.has_prefix(prefix)
  }
  // The path does not exist: resolve the deepest existing ancestor. The
  // missing remainder is created, not followed.
  let mut probe = path
  while probe.length() > 0 {
    match rfind(probe, "/") {
      Some(i) if i > 0 => {
        probe = probe[:i].to_owned()
        let ancestor : String? = Some(@fs.realpath(probe)) catch { _ => None }
        if ancestor is Some(real) {
          return real == root_real || real.has_prefix(prefix)
        }
      }
      _ => return false
    }
  }
  false
}

///|
/// The path of `key`, refusing one that resolves outside the root.
async fn Local::contained_path(
  self : Local,
  key : String,
) -> String raise StorageError {
  let path = self.path_of(key)
  let contained = contained_in(self.root, path) catch { _ => false }
  if !contained {
    raise StorageError::InvalidKey(key)
  }
  path
}

///|
pub impl Storage for Local with fn put(self, key, data) {
  let path = self.contained_path(key)
  // Ensure the parent directory exists; an object key may contain one.
  ensure_parent(path)
  @fs.write_binary(path, data) catch {
    _ => raise StorageError::Refused("cannot write " + path)
  }
}

///|
pub impl Storage for Local with fn get(self, key) {
  let path = self.contained_path(key)
  read_local_object(path, () => @fs.read_binary(path))
}

///|
async fn read_local_object(
  path : String,
  read : async () -> Bytes,
) -> Bytes? raise StorageError {
  Some(read()) catch {
    @os_error.OsError(NotFound, ..) => None
    _ => raise StorageError::Refused("cannot read " + path)
  }
}

///|
pub impl Storage for Local with fn delete(self, key) {
  let path = self.contained_path(key)
  // remove itself is noncancellable; honor any pending cancellation first.
  if @async.is_being_cancelled() {
    @async.pause()
  }
  @fs.remove(path, allow_missing=true) catch {
    _ => raise StorageError::Refused("cannot remove " + path)
  }
}

///|
pub impl Storage for Local with fn list(self, prefix) {
  let dir = self.root
  let entries = @fs.readdir(dir, include_hidden=true, sort=false) catch {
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
  // String's default comparison is length-first, not lexical.
  out.mut_view().stable_sort_by(String::lexical_compare)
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

///|
/// A symlink inside the root that points outside it must not be followed.
///
/// `path_of` is a lexical check; a link created before the request still
/// resolves elsewhere. Containment is verified on the resolved path, so a read
/// through the link is refused, a write through it is refused, and a delete
/// through it does not remove the target.
async test "a symlink inside the root cannot escape it" {
  let root = @fs.tmpdir(prefix="shanhai-storage-link-root-") catch {
    _ => fail("tmpdir")
  }
  let outside = @fs.tmpdir(prefix="shanhai-storage-link-outside-") catch {
    _ => fail("tmpdir")
  }
  @fs.write_text(outside + "/secret.txt", "outside-secret") catch {
    _ => fail("write secret")
  }
  let link = root + "/leak.txt"
  @fs.symlink(target=outside + "/secret.txt", link)
  let s = Local::new(root~)
  // Every access is refused with a typed error, not a generic failure.
  let get_refused = try {
    ignore(Storage::get(s, "leak.txt"))
    false
  } catch {
    StorageError::InvalidKey(_) => true
    _ => false
  }
  let put_refused = try {
    Storage::put(s, "leak.txt", b"overwritten")
    false
  } catch {
    StorageError::InvalidKey(_) => true
    _ => false
  }
  let delete_refused = try {
    Storage::delete(s, "leak.txt")
    false
  } catch {
    StorageError::InvalidKey(_) => true
    _ => false
  }
  assert_true(get_refused)
  assert_true(put_refused)
  assert_true(delete_refused)
  // The target is untouched: still the original content, still present.
  assert_eq(
    @fs.read_text(outside + "/secret.txt") catch {
      _ => fail("read")
    },
    "outside-secret",
  )
}
