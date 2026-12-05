///|
/// Object storage behind one interface.
///
/// A service stores uploads, avatars, exports, and backups somewhere that is not
/// the application's local disk. The trait is deliberately narrow — put, get,
/// delete, and a listing — because that is the whole surface a handler needs and
/// because every backend (filesystem, S3, MinIO, R2) can honour exactly that.
///
/// Presigning and multipart upload are S3-specific and live on the S3 client, not
/// here: a local filesystem cannot do either.
pub(open) trait Storage {
  /// Write an object, replacing any existing one.
  async fn put(self : Self, key : String, data : BytesView) -> Unit
  /// Read an object; `None` when it does not exist.
  async fn get(self : Self, key : String) -> Bytes?
  /// Remove an object; removing a missing one is not an error.
  async fn delete(self : Self, key : String) -> Unit
  /// List keys under a prefix, lexicographically ordered.
  async fn list(self : Self, prefix : String) -> Array[String]
}

///|
/// Storage errors.
#derive(Debug)
pub(all) suberror StorageError {
  /// The backend could not be reached.
  Unavailable(String)
  /// The backend rejected the request.
  Refused(String)
  /// The object does not exist.
  NotFound
  /// A key escaped its root (filesystem backend only).
  InvalidKey(String)
}

///|
pub fn StorageError::to_string(self : StorageError) -> String {
  match self {
    Unavailable(m) => "unavailable: " + m
    Refused(m) => "refused: " + m
    NotFound => "not found"
    InvalidKey(k) => "invalid key: " + k
  }
}

///|
pub impl Show for StorageError with fn output(self, logger) {
  logger.write_string(StorageError::to_string(self))
}
