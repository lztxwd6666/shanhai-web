///|
/// Run one timed batch. Core supplies elapsed time in microseconds.
fn elapsed_us(iterations : Int32, body : () -> Unit) -> Double {
  let started = @bench.monotonic_clock_start()
  for _ in 0..<iterations {
    body()
  }
  @bench.monotonic_clock_end(started)
}

///|
fn readable_elapsed(elapsed_us : Double) -> Bool {
  elapsed_us.is_finite() && elapsed_us > 0.0
}

///|
/// Convert elapsed microseconds to integer nanoseconds/op and operations/sec.
fn sample_metrics(elapsed_us : Double, iterations : Int32) -> (Int64, Int64)? {
  guard readable_elapsed(elapsed_us) && iterations > 0 else { return None }
  let ops = iterations.to_double()
  let ns_per_op = elapsed_us * 1000.0 / ops
  let ops_per_sec = ops * 1000000.0 / elapsed_us
  // Do not print zero cost or saturated integer measurements.
  guard ns_per_op >= 1.0 &&
    ns_per_op < 9223372036854775808.0 &&
    ops_per_sec < 9223372036854775808.0 else {
    return None
  }
  Some((ns_per_op.to_int64(), ops_per_sec.to_int64()))
}

///|
/// Double short or unresolved batches, but never exceed the existing cap.
fn next_sample_iterations(elapsed_us : Double, iterations : Int32) -> Int32? {
  if iterations < 512000 &&
    (!readable_elapsed(elapsed_us) || elapsed_us < 5000.0) {
    Some((iterations * 2).min(512000))
  } else {
    None
  }
}
