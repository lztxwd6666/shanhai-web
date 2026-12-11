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
/// Seconds since the Unix epoch.
///
/// Cookie expiry, cache TTLs, and the `Date`/`Last-Modified` headers all work
/// in whole seconds, so this is the one place the division happens.
pub fn now_secs() -> Int64 {
  now_millis() / 1000L
}

///|
test "clock is plausible" {
  // Sanity: after 2020-01-01 and before 2200.
  let t = now_secs()
  assert_true(t > 1577836800L)
  assert_true(t < 7258118400L)
}

///|
/// An AWS timestamp: `YYYYMMDDTHHMMSSZ`, in UTC.
///
/// SigV4 signs the exact text, so this is derived from the epoch rather than
/// from a locale-dependent formatter.
pub fn now_amz() -> String {
  amz_of(now_secs())
}

///|
/// Format an epoch-second count as `YYYYMMDDTHHMMSSZ`.
pub fn amz_of(secs : Int64) -> String {
  let days = div_floor(secs, 86400L)
  let rem = secs - days * 86400L
  let (year, month, day) = civil_of_days(days)
  let hour = rem / 3600L
  let minute = rem % 3600L / 60L
  let second = rem % 60L
  let out = @buffer.Buffer()
  pad4(out, year)
  pad2(out, month)
  pad2(out, day)
  out.write_string_utf8("T")
  pad2(out, hour.to_int())
  pad2(out, minute.to_int())
  pad2(out, second.to_int())
  out.write_string_utf8("Z")
  @utf8.decode_lossy(out.to_bytes())
}

///|
fn div_floor(a : Int64, b : Int64) -> Int64 {
  let q = a / b
  if a % b != 0L && (a < 0L) != (b < 0L) {
    q - 1L
  } else {
    q
  }
}

///|
/// 719468 is the days from 0000-03-01 to 1970-01-01 in the civil algorithm.
let civil_epoch_days : Int64 = 719468L

///|
fn civil_of_days(days : Int64) -> (Int32, Int32, Int32) {
  let z = days + civil_epoch_days
  let era = div_floor(z, 146097L)
  let doe = z - era * 146097L
  let yoe = (doe - doe / 1460L + doe / 36524L - doe / 146096L) / 365L
  let y = yoe + era * 400L
  let doy = doe - (365L * yoe + yoe / 4L - yoe / 100L)
  let mp = (5L * doy + 2L) / 153L
  let d = doy - (153L * mp + 2L) / 5L + 1L
  let m = if mp < 10L { mp + 3L } else { mp - 9L }
  let year = if m <= 2L { y + 1L } else { y }
  (year.to_int(), m.to_int(), d.to_int())
}

///|
fn pad2(buf : @buffer.Buffer, n : Int32) -> Unit {
  if n < 10 {
    buf.write_byte(b'0')
  }
  buf.write_string_utf8(n.to_string())
}

///|
fn pad4(buf : @buffer.Buffer, n : Int32) -> Unit {
  if n < 1000 {
    buf.write_byte(b'0')
  }
  if n < 100 {
    buf.write_byte(b'0')
  }
  if n < 10 {
    buf.write_byte(b'0')
  }
  buf.write_string_utf8(n.to_string())
}

///|
test "amz timestamp matches the civil calendar" {
  // 2013-05-24T00:00:00Z
  assert_eq(amz_of(1369353600L), "20130524T000000Z")
  // Epoch.
  assert_eq(amz_of(0L), "19700101T000000Z")
}

///|
test "amz round trips a known instant" {
  // 2026-12-05T00:00:00Z
  assert_eq(amz_of(1796428800L), "20261205T000000Z")
}
