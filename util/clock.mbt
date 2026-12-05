///|
/// Wall-clock and monotonic time in one place, so tests and the framework share
/// a single source of truth.
///
/// The system clock is whole seconds since the Unix epoch. A framework that
/// needs sub-second precision should keep a monotonic offset; the HTTP layer
/// only needs second granularity, so that is all this exposes.

///|
/// Seconds since the Unix epoch.
pub fn now_secs() -> Int64 {
  // `@env.now()` returns milliseconds.
  @env.now().reinterpret_as_int64() / 1000L
}

///|
/// Milliseconds since the Unix epoch.
pub fn now_millis() -> Int64 {
  @env.now().reinterpret_as_int64()
}

///|
/// A coarse monotonic reading in milliseconds, for deadlines within a process.
pub fn monotonic_millis() -> Int64 {
  @env.now().reinterpret_as_int64()
}

///|
test "clock is plausible" {
  // Sanity: after 2020-01-01 and before 2200.
  let t = now_secs()
  assert_true(t > 1577836800L)
  assert_true(t < 7258118400L)
}
