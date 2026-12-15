///|
/// A cache the framework and an application share.
///
/// The trait exists so a service can swap a single-process LRU for a shared
/// Redis without touching a handler. Keys are namespaced by the application and
/// include a schema version, so a deploy invalidates old entries without a
/// flush of the shared store.
pub(open) trait Cache {
  /// Read a value. `None` on a miss.
  async fn get(self : Self, key : String) -> Bytes?
  /// Write a value with a lifetime in seconds; `0` means no expiry.
  async fn set(self : Self, key : String, value : Bytes, ttl_s~ : Int64) -> Unit
  /// Remove a key.
  async fn delete(self : Self, key : String) -> Unit
}

///|
/// Read through the cache: return the cached value, or compute and store it.
///
/// The loader runs at most once per miss per caller; stampede protection across
/// callers is a pool/lock concern and belongs to the backend, not here.
pub async fn[C : Cache] get_or_load(
  cache : C,
  key : String,
  ttl_s~ : Int64,
  load : async () -> Bytes,
) -> Bytes {
  match cache.get(key) {
    Some(hit) => hit
    None => {
      let value = load()
      cache.set(key, value, ttl_s~)
      value
    }
  }
}

///|
/// Read through the cache when the loader may not have a value.
/// Cache present values, including empty bytes. An absent result is not
/// cached, so a later miss runs the loader again. Errors propagate just as
/// with get_or_load, and simultaneous misses are not coalesced.
pub async fn[C : Cache] get_or_load_optional(
  cache : C,
  key : String,
  ttl_s~ : Int64,
  load : async () -> Bytes?,
) -> Bytes? {
  match cache.get(key) {
    Some(hit) => Some(hit)
    None =>
      match load() {
        None => None
        Some(value) => {
          cache.set(key, value, ttl_s~)
          Some(value)
        }
      }
  }
}
