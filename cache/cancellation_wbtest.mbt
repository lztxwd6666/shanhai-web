///|
priv struct CancellationCache {
  read : async () -> Bytes?
  write : async (Bytes) -> Unit
}

///|
impl Cache for CancellationCache with fn get(self, _key) {
  (self.read)()
}

///|
impl Cache for CancellationCache with fn set(self, _key, value, ttl_s~) {
  ignore(ttl_s)
  (self.write)(value)
}

///|
impl Cache for CancellationCache with fn delete(_self, _key) {

}

///|
async fn run_cache_load(
  optional : Bool,
  backend : CancellationCache,
  load : async () -> Bytes,
) -> Unit {
  if optional {
    ignore(get_or_load_optional(backend, "key", ttl_s=5L, () => Some(load())))
  } else {
    ignore(get_or_load(backend, "key", ttl_s=5L, load))
  }
}

///|
async test "cache cancellation after read cleanup does not start the loader" {
  for optional in [false, true] {
    let started = @async.Queue(kind=Unbounded)
    let never : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
    let cleaned = @ref.Ref(false)
    let called = @ref.Ref(false)
    let backend = CancellationCache::{
      read: async fn() {
        started.put(())
        if @async.handle_cancellation(() => never.get()) is None {
          cleaned.val = true
        }
        None
      },
      write: _ => (),
    }
    @async.with_task_group(group => {
      let worker = group.spawn(allow_failure=true, () => {
        run_cache_load(optional, backend, () => {
          called.val = true
          b"loaded"
        })
      })
      started.get()
      worker.cancel()
    })
    assert_true(cleaned.val)
    assert_false(called.val)
  }
}

///|
async test "cache cancellation after loader cleanup does not store the result" {
  for optional in [false, true] {
    let started = @async.Queue(kind=Unbounded)
    let never : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
    let cleaned = @ref.Ref(false)
    let wrote = @ref.Ref(false)
    let backend = CancellationCache::{
      read: () => None,
      write: _ => wrote.val = true,
    }
    @async.with_task_group(group => {
      let worker = group.spawn(allow_failure=true, () => {
        run_cache_load(optional, backend, () => {
          started.put(())
          if @async.handle_cancellation(() => never.get()) is None {
            cleaned.val = true
          }
          b"loaded"
        })
      })
      started.get()
      worker.cancel()
    })
    assert_true(cleaned.val)
    assert_false(wrote.val)
  }
}

///|
async test "cache cancellation after store cleanup does not return ordinary success" {
  for optional in [false, true] {
    let started = @async.Queue(kind=Unbounded)
    let never : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
    let cleaned = @ref.Ref(false)
    let returned = @ref.Ref(false)
    let backend = CancellationCache::{
      read: () => None,
      write: async fn(_value) {
        started.put(())
        if @async.handle_cancellation(() => never.get()) is None {
          cleaned.val = true
        }
      },
    }
    @async.with_task_group(group => {
      let worker = group.spawn(allow_failure=true, () => {
        run_cache_load(optional, backend, () => b"loaded")
        returned.val = true
      })
      started.get()
      worker.cancel()
    })
    assert_true(cleaned.val)
    assert_false(returned.val)
  }
}

///|
async test "pending cancellation on entry never starts a backend read" {
  for optional in [false, true] {
    let started = @async.Queue(kind=Unbounded)
    let parked : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
    let mut entered = false
    let mut returned = false
    let mut reads = 0
    let backend = CancellationCache::{
      read: () => {
        reads += 1
        Some(b"hit")
      },
      write: _ => fail("unexpected cache write"),
    }
    @async.with_task_group(group => {
      let worker = group.spawn(allow_failure=true, () => {
        started.put(())
        if @async.handle_cancellation(() => parked.get()) is None {
          entered = true
          run_cache_load(optional, backend, () => fail("unexpected loader"))
          returned = true
        }
      })
      started.get()
      worker.cancel()
    })
    assert_true(entered)
    assert_false(returned)
    assert_eq(reads, 0)
  }
}
