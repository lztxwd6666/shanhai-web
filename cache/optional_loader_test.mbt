///|
async test "optional cache loader retries absence and caches an empty value" {
  let backend : &Cache = Lru::new(capacity=2)
  let calls = @ref.Ref(0)
  let load = async fn() -> Bytes? {
    @async.pause()
    calls.val += 1
    match calls.val {
      1 => None
      _ => Some(b"")
    }
  }
  assert_eq(get_or_load_optional(backend, "preview", ttl_s=0L, load), None)
  assert_eq(Cache::get(backend, "preview"), None)
  assert_eq(get_or_load_optional(backend, "preview", ttl_s=0L, load), Some(b""))
  assert_eq(Cache::get(backend, "preview"), Some(b""))
  assert_eq(get_or_load_optional(backend, "preview", ttl_s=0L, load), Some(b""))
  assert_eq(calls.val, 2)
}

///|
suberror PreviewUnavailable {
  NotPublished
}

///|
async test "optional cache loader preserves ordinary domain errors" {
  let cache = Lru::new()
  let rejected = try {
    ignore(
      get_or_load_optional(cache, "preview", ttl_s=0L, () => {
        @async.pause()
        raise PreviewUnavailable::NotPublished
      }),
    )
    false
  } catch {
    PreviewUnavailable::NotPublished => true
    err => raise err
  }
  assert_true(rejected)
  assert_eq(Cache::get(cache, "preview"), None)
}
