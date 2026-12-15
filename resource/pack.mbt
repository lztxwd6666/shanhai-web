///|
/// An embedded resource pack: entries sorted by `path` plus one identity for
/// the whole build.
///
/// The fields stay private so the sorted-order invariant holds: `Pack::new`
/// copies and sorts its input, and nothing outside this package can rewrite
/// `items` afterwards.
pub struct Pack {
  priv items : Array[Entry]
  priv digest : String
}

///|
/// Build a pack from entries.
///
/// The input is copied and sorted by `path`; `digest` is computed once here, so
/// `Pack::digest` is O(1). Order of the input does not change the result for
/// distinct paths. Not a raising function, so a generated top-level `let` can
/// call it.
pub fn Pack::new(items : Array[Entry]) -> Pack {
  let sorted = items.copy()
  sorted.mut_view().stable_sort_by(fn(a, b) { a.path.compare(b.path) })
  let hash = @util.Sha256::new()
  for entry in sorted {
    hash.update(@utf8.encode(entry.path))
    hash.update(b"\x00")
    hash.update(@utf8.encode(entry.content_type))
    hash.update(b"\x00")
    hash.update(@utf8.encode(entry.content_digest))
    hash.update(b"\x00")
  }
  { items: sorted, digest: @util.hex(hash.finalize()), }
}

///|
/// Look up one entry by its canonical path.
///
/// One leading `/` is tolerated (`"/a.css"` and `"a.css"` are the same entry);
/// `//` is not collapsed. The search is a lower-bound binary search over the
/// sorted entries, so it is O(log n) and a duplicated path resolves to the
/// first of its occurrences.
pub fn Pack::get(self : Pack, path : StringView) -> Entry? {
  let target = if path.has_prefix("/") { path[1:] } else { path }
  let mut low = 0
  let mut high = self.items.length()
  while low < high {
    let middle = (low + high) / 2
    if StringView::compare(self.items[middle].path, target) < 0 {
      low = middle + 1
    } else {
      high = middle
    }
  }
  if low < self.items.length() &&
    StringView::compare(self.items[low].path, target) == 0 {
    Some(self.items[low])
  } else {
    None
  }
}

///|
/// Number of stored entries, including duplicates, without copying them.
pub fn Pack::length(self : Pack) -> Int32 {
  self.items.length()
}

///|
/// Every entry in path order, as a copy.
///
/// A caller may sort or modify the result without touching the pack, matching
/// the copy convention of `web.Request::params`.
pub fn Pack::items(self : Pack) -> Array[Entry] {
  self.items.copy()
}

///|
/// The pack identity: lowercase hex SHA-256 over every entry's path, media
/// type, and content digest, in path order. O(1).
pub fn Pack::digest(self : Pack) -> String {
  self.digest
}
