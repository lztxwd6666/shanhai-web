///|
/// HTTP-date formatting and parsing (RFC 9110 §5.6.7).
///
/// HTTP requires IMF-fixdate (`Sun, 06 Nov 1994 08:49:37 GMT`) on the wire.
/// Shanhai parses all three historical formats a client may send and always
/// writes IMF-fixdate.
///
/// Dates are represented as whole seconds since the Unix epoch (UTC).

///|
const SECONDS_PER_DAY : Int64 = 86400

///|
const EPOCH_UNIX_DAYS : Int64 = 719468 // days from 0000-03-01 to 1970-01-01 (civil algorithm offsets the year by 400)

///|
let month_names : Array[String] = [
  "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
]

///|
let day_names : Array[String] = [
  "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat",
]

///|
/// Split `t` into days since the civil epoch (1970-01-01) and seconds within the day.
pub fn split_epoch(t : Int64) -> (Int64, Int64) {
  let days = floor_div(t, SECONDS_PER_DAY)
  let secs = t - days * SECONDS_PER_DAY
  (days, secs)
}

///|
/// Floor division for possibly negative values (pre-epoch times).
pub fn floor_div(a : Int64, b : Int64) -> Int64 {
  let q = a / b
  if a % b != 0 && (a < 0) != (b < 0) {
    q - 1
  } else {
    q
  }
}

///|
/// The weekday index (0 = Sunday) for a number of days since 1970-01-01.
pub fn weekday_index(days : Int64) -> Int32 {
  // 1970-01-01 was a Thursday (index 4).
  ((days % 7 + 7 + 4) % 7).to_int()
}

///|
/// Convert days since 1970-01-01 into (year, month, day).
pub fn civil_from_days(days : Int64) -> (Int32, Int32, Int32) {
  let z = days + EPOCH_UNIX_DAYS
  let era = floor_div(z, 146097)
  let doe = z - era * 146097
  let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
  let y = yoe + era * 400
  let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
  let mp = (5L * doy + 2L) / 153L
  let d = doy - (153L * mp + 2L) / 5L + 1
  let m = if mp < 10L { mp + 3L } else { mp - 9L }
  let year = if m <= 2L { y + 1L } else { y }
  (year.to_int(), m.to_int(), d.to_int())
}

///|
/// Convert a calendar date to days since 1970-01-01.
pub fn days_from_civil(year : Int64, month : Int64, day : Int64) -> Int64 {
  let y = if month <= 2 { year - 1 } else { year }
  let era = floor_div(y, 400L)
  let yoe = y - era * 400L
  let mp = if month > 2L { month - 3L } else { month + 9L }
  let doy = (153L * mp + 2L) / 5L + day - 1L
  let doe = yoe * 365L + yoe / 4L - yoe / 100L + doy
  era * 146097L + doe - EPOCH_UNIX_DAYS
}

///|
/// Format seconds since the epoch as an IMF-fixdate.
pub fn format_http_date(t : Int64) -> String {
  let (days, secs) = split_epoch(t)
  let (year, month, day) = civil_from_days(days)
  let wd = weekday_index(days)
  let hour = (secs / 3600).to_int()
  let minute = (secs % 3600 / 60).to_int()
  let second = (secs % 60).to_int()
  let out = @buffer.Buffer()
  out.write_string_utf8(day_names[wd])
  out.write_string_utf8(", ")
  pad2(out, day)
  out.write_string_utf8(" ")
  out.write_string_utf8(month_names[month - 1])
  out.write_string_utf8(" ")
  out.write_string_utf8(year.to_string())
  out.write_string_utf8(" ")
  pad2(out, hour)
  out.write_string_utf8(":")
  pad2(out, minute)
  out.write_string_utf8(":")
  pad2(out, second)
  out.write_string_utf8(" GMT")
  @utf8.decode_lossy(out.to_bytes())
}

///|
fn pad2(buf : @buffer.Buffer, n : Int32) -> Unit {
  if n < 10 {
    buf.write_byte(b'0')
  }
  buf.write_string_utf8(n.to_string())
}

///|
/// Parse an HTTP-date in IMF-fixdate, RFC 850, or asctime format.
/// Only RFC 850 dates use the current time to resolve their two-digit year.
pub fn parse_http_date(text : StringView) -> Int64? {
  parse_http_date_with_clock(text, current_epoch_secs)
}

///|
fn current_epoch_secs() -> Int64 {
  @env.now().reinterpret_as_int64() / 1000L
}

///|
/// Parse an HTTP-date with an explicit receive time in UTC epoch seconds.
/// RFC 850 resolves to the latest matching year no more than 50 calendar
/// years after that instant. IMF-fixdate and asctime ignore the receive time.
pub fn parse_http_date_at(text : StringView, received_at~ : Int64) -> Int64? {
  parse_http_date_with_clock(text, () => received_at)
}

///|
fn parse_http_date_with_clock(
  text : StringView,
  received_at : () -> Int64,
) -> Int64? {
  let t = text.trim()
  match t.find(",") {
    Some(comma) => {
      let after = t[comma + 1:].trim()
      // RFC 850 has a hyphen in its date (`06-Nov-94`), IMF-fixdate spaces.
      match after.find("-") {
        Some(_) => parse_rfc850_date(after, received_at())
        None => parse_imf_fixdate(after)
      }
    }
    None => parse_asctime(t)
  }
}

///|
fn parse_imf_fixdate(s : StringView) -> Int64? {
  // `06 Nov 1994 08:49:37 GMT`
  let parts = s.split(" ")
  let fields = []
  for p in parts {
    if p.length() > 0 {
      fields.push(p)
    }
  }
  if fields.length() != 5 {
    return None
  }
  let day = match parse_uint(fields[0]) {
    Some(v) => v
    None => return None
  }
  let month = match month_index(fields[1]) {
    Some(v) => v
    None => return None
  }
  let year = match parse_uint(fields[2]) {
    Some(v) => v
    None => return None
  }
  if !valid_calendar_day(year, month, day) {
    return None
  }
  let (h, m, sec) = match parse_time(fields[3]) {
    Some(v) => v
    None => return None
  }
  if !ascii_eq(fields[4], "GMT") {
    return None
  }
  Some(
    days_from_civil(year, month.to_int64(), day) * SECONDS_PER_DAY +
    (h * 3600 + m * 60 + sec),
  )
}

///|
fn parse_rfc850_date(s : StringView, received_at : Int64) -> Int64? {
  // `Sunday, 06-Nov-94 08:49:37 GMT` (the weekday was removed by the caller)
  let parts = s.split(" ")
  let fields = []
  for p in parts {
    if p.length() > 0 {
      fields.push(p)
    }
  }
  if fields.length() != 3 {
    return None
  }
  let date_parts = fields[0].split("-")
  let date_fields = []
  for p in date_parts {
    date_fields.push(p)
  }
  if date_fields.length() != 3 {
    return None
  }
  let day = match parse_uint(date_fields[0]) {
    Some(v) => v
    None => return None
  }
  let month = match month_index(date_fields[1]) {
    Some(v) => v
    None => return None
  }
  let year2 = match parse_uint(date_fields[2]) {
    Some(v) => v
    None => return None
  }
  let (h, m, sec) = match parse_time(fields[1]) {
    Some(v) => v
    None => return None
  }
  if !ascii_eq(fields[2], "GMT") {
    return None
  }
  let secs = h * 3600 + m * 60 + sec
  let (received_days, received_secs) = split_epoch(received_at)
  let (received_year, received_month, received_day) = civil_from_days(
    received_days,
  )
  let limit_year = received_year.to_int64() + 50L
  let candidate = floor_div(limit_year - year2, 100L) * 100L + year2
  // The century rollover only needs a tie-break in the limit year. Use the
  // full UTC date and time, so exactly 50 years is still accepted.
  let past_limit = month > received_month ||
    (
      month == received_month &&
      (
        day > received_day.to_int64() ||
        (day == received_day.to_int64() && secs > received_secs)
      )
    )
  let year = if candidate == limit_year && past_limit {
    candidate - 100L
  } else {
    candidate
  }
  if !valid_calendar_day(year, month, day) {
    return None
  }
  Some(days_from_civil(year, month.to_int64(), day) * SECONDS_PER_DAY + secs)
}

///|
fn parse_asctime(t : StringView) -> Int64? {
  // `Sun Nov  6 08:49:37 1994`
  let parts = t.split(" ")
  let all = []
  for p in parts {
    if p.length() > 0 {
      all.push(p)
    }
  }
  if all.length() < 5 {
    return None
  }
  let fields = all[all.length() - 4:]
  let month = match month_index(fields[0]) {
    Some(v) => v
    None => return None
  }
  let day = match parse_uint(fields[1]) {
    Some(v) => v
    None => return None
  }
  let (h, m, sec) = match parse_time(fields[2]) {
    Some(v) => v
    None => return None
  }
  let year = match parse_uint(fields[3]) {
    Some(v) => v
    None => return None
  }
  if !valid_calendar_day(year, month, day) {
    return None
  }
  Some(
    days_from_civil(year, month.to_int64(), day) * SECONDS_PER_DAY +
    (h * 3600 + m * 60 + sec),
  )
}

///|
/// Do not let civil-day arithmetic roll a mistyped date into a later month.
/// The parser resolves RFC 850's two-digit year before checking leap days.
fn valid_calendar_day(year : Int64, month : Int32, day : Int64) -> Bool {
  let last = match month {
    2 =>
      if year % 4L == 0L && (year % 100L != 0L || year % 400L == 0L) {
        29L
      } else {
        28L
      }
    4 | 6 | 9 | 11 => 30L
    _ => 31L
  }
  day >= 1L && day <= last
}

///|
fn month_index(name : StringView) -> Int32? {
  for i in 0..<12 {
    if ascii_eq(name, month_names[i]) {
      return Some(i + 1)
    }
  }
  None
}

///|
fn parse_uint(s : StringView) -> Int64? {
  if s.length() == 0 {
    return None
  }
  let mut acc : Int64 = 0
  for c in s {
    match c {
      '0'..<='9' => acc = acc * 10 + (c.to_int() - '0'.to_int()).to_int64()
      _ => return None
    }
  }
  Some(acc)
}

///|
fn parse_time(s : StringView) -> (Int64, Int64, Int64)? {
  let parts = s.split(":").collect()
  if parts.length() != 3 {
    return None
  }
  let h = match parse_uint(parts[0]) {
    Some(v) => v
    None => return None
  }
  let m = match parse_uint(parts[1]) {
    Some(v) => v
    None => return None
  }
  let sec = match parse_uint(parts[2]) {
    Some(v) => v
    None => return None
  }
  if h > 23 || m > 59 || sec > 60 {
    return None
  }
  Some((h, m, sec))
}

///|
fn ascii_eq(a : StringView, b : StringView) -> Bool {
  if a.length() != b.length() {
    return false
  }
  for i in 0..<a.length() {
    if a.code_unit_at(i) != b.code_unit_at(i) {
      return false
    }
  }
  true
}

///|
/// The `Date` field value for a response with this status, or `None` when the
/// normal response path must not add one.
///
/// RFC 9110 §6.6.1: an origin server with a clock MUST send `Date` on 2xx, 3xx,
/// and 4xx responses; it MAY send it on 1xx and 5xx. 1xx is written outside the
/// normal head path (an interim response has no Date of its own to add), so only
/// 1xx is excluded here. The value is civil time on the wire, so it comes from
/// the wall clock.
///
/// This is the single place the rule lives: the HTTP/1.x serializer writes it
/// directly and the HTTP/2 and HTTP/3 field lists call it before adding the
/// field, because each protocol owns its own header encoding.
pub fn date_header(status_code : Int32) -> String? {
  if status_code < 200 {
    None
  } else {
    Some(format_http_date(current_epoch_secs()))
  }
}

///|
test "format epoch" {
  assert_eq(format_http_date(0), "Thu, 01 Jan 1970 00:00:00 GMT")
  assert_eq(format_http_date(784111777), "Sun, 06 Nov 1994 08:49:37 GMT")
}

///|
test "roundtrip dates" {
  for t in [0L, 784111777L, 1700000000L, 2000000000L] {
    let text = format_http_date(t)
    assert_eq(parse_http_date(text), Some(t))
  }
}

///|
test "parse rfc850" {
  let t = parse_http_date_at(
    "Sunday, 06-Nov-94 08:49:37 GMT",
    received_at=1797336000L,
  )
  assert_eq(t, Some(784111777))
}

///|
test "parse asctime" {
  let t = parse_http_date("Sun Nov  6 08:49:37 1994")
  assert_eq(t, Some(784111777))
}

///|
test "parse rejects garbage" {
  assert_eq(parse_http_date("not a date"), None)
  assert_eq(parse_http_date("Sun, 32 Nov 1994 08:49:37 GMT"), None)
}

///|
test "civil roundtrip" {
  for days in [0L, 10000L, -1000L, 20000L] {
    let (y, m, d) = civil_from_days(days)
    assert_eq(days_from_civil(y.to_int64(), m.to_int64(), d.to_int64()), days)
  }
}
