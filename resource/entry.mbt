///|
/// One embedded resource: its canonical relative path, media type, bytes, and
/// content digest.
///
/// The fields are readable from other packages, but the struct cannot be
/// constructed with a literal: `Entry::new` is the only way to build one, so
/// `content` and `content_digest` cannot disagree. `content` is an immutable
/// `Bytes`, and `content_digest` is derived from it at construction.
pub struct Entry {
  /// Canonical relative path: no leading `/`, `/`-separated, no `.` or `..`
  /// segment.
  path : String
  /// The media type recorded at generation time.
  content_type : String
  /// The resource bytes.
  content : Bytes
  /// Lowercase hex SHA-256 of `content`.
  content_digest : String
}

///|
/// Build an entry and derive its content digest.
///
/// Not a raising function, so a generated top-level `let` can call it.
pub fn Entry::new(
  path : String,
  content_type : String,
  content : Bytes,
) -> Entry {
  {
    path,
    content_type,
    content,
    content_digest: @util.hex(@util.sha256(content)),
  }
}
