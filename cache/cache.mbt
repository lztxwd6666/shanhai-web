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
/// A caller already being cancelled does not start a backend read.
pub async fn[C : Cache] get_or_load(
  cache : C,
  key : String,
  ttl_s~ : Int64,
  load : async () -> Bytes,
) -> Bytes {
  preserve_cache_cancellation()
  let cached = cache.get(key)
  preserve_cache_cancellation()
  match cached {
    Some(hit) => hit
    None => {
      let value = load()
      preserve_cache_cancellation()
      cache.set(key, value, ttl_s~)
      preserve_cache_cancellation()
      value
    }
  }
}

///|
/// Read through the cache when the loader may not have a value.
/// Cache present values, including empty bytes. An absent result is not
/// cached, so a later miss runs the loader again. Errors propagate just as
/// with get_or_load, and simultaneous misses are not coalesced. Pending
/// cancellation is checked before reading and between stages.
pub async fn[C : Cache] get_or_load_optional(
  cache : C,
  key : String,
  ttl_s~ : Int64,
  load : async () -> Bytes?,
) -> Bytes? {
  preserve_cache_cancellation()
  let cached = cache.get(key)
  preserve_cache_cancellation()
  match cached {
    Some(hit) => Some(hit)
    None => {
      let loaded = load()
      preserve_cache_cancellation()
      match loaded {
        None => None
        Some(value) => {
          cache.set(key, value, ttl_s~)
          preserve_cache_cancellation()
          Some(value)
        }
      }
    }
  }
}

///|
/// A backend or loader can catch cancellation to finish cleanup. Preserve
/// the pending cancellation before doing more work or returning success.
async fn preserve_cache_cancellation() -> Unit noraise {
  if @async.is_being_cancelled() {
    @async.pause()
  }
}
