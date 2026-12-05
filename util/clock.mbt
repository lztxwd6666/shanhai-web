///|
/// Wall-clock time.
///
/// The framework needs exactly one reading: elapsed milliseconds for the access
/// log. Anything more (monotonic clocks, sub-second timers) belongs to the async
/// runtime, which already provides it.

///|
/// Milliseconds since the Unix epoch.
pub fn now_millis() -> Int64 {
  @env.now().reinterpret_as_int64()
}

///|
test "clock is plausible" {
  // Sanity: after 2020-01-01 and before 2200.
  let t = now_millis() / 1000L
  assert_true(t > 1577836800L)
  assert_true(t < 7258118400L)
}
