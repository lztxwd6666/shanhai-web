///|
/// One SQLite value, as it crosses the driver boundary.
///
/// `Text` and `Blob` own their bytes: the driver copies out of the statement's
/// buffer, so a value survives `finalize` and `reset`.
#derive(Eq, Debug)
pub(all) enum Value {
  Null
  Integer(Int64)
  Real(Double)
  Text(String)
  Blob(Bytes)
}

///|
/// The type tag SQLite reports for a column, before conversion.
#derive(Eq, Debug)
pub(all) enum ColumnKind {
  Int
  Float
  Str
  Bytes
  NullKind
}

///|
pub fn ColumnKind::of(code : Int32) -> ColumnKind {
  match code {
    1 => Int
    2 => Float
    3 => Str
    4 => Bytes
    _ => NullKind
  }
}

///|
pub fn Value::type_name(self : Value) -> String {
  match self {
    Null => "null"
    Integer(_) => "integer"
    Real(_) => "real"
    Text(_) => "text"
    Blob(_) => "blob"
  }
}

///|
/// Interpret a value as an integer, accepting a text-encoded integer.
///
/// A real is accepted only when it is finite and integral: silently returning
/// `1` for `1.9` (or `0` for NaN) hides a schema or query error instead of
/// reporting it.
pub fn Value::as_int(self : Value) -> Int64? {
  match self {
    Integer(v) => Some(v)
    Real(v) =>
      if v.is_finite() &&
        v == v.trunc() &&
        v >= -9223372036854775808.0 &&
        v < 9223372036854775808.0 {
        Some(v.to_int64())
      } else {
        None
      }
    Text(t) => Some(@string.parse_int64(t)) catch { _ => None }
    _ => None
  }
}

///|
/// Interpret a value as a boolean. SQL booleans arrive as booleans on some
/// drivers, as 0/1 on others, and as `t`/`f` or `true`/`false` in text.
pub fn Value::as_bool(self : Value) -> Bool? {
  match self {
    Integer(0L) => Some(false)
    Integer(1L) => Some(true)
    Text(t) =>
      match t {
        "t" | "true" | "1" => Some(true)
        "f" | "false" | "0" => Some(false)
        _ => None
      }
    _ => None
  }
}

///|
/// Interpret a value as a double, accepting an integer or numeric text.
pub fn Value::as_double(self : Value) -> Double? {
  match self {
    Real(v) => Some(v)
    Integer(v) => Some(v.to_double())
    Text(t) => Some(@string.parse_double(t)) catch { _ => None }
    _ => None
  }
}

///|
/// Interpret a value as text; blobs and null yield `None`.
pub fn Value::as_text(self : Value) -> String? {
  match self {
    Text(t) => Some(t)
    Integer(v) => Some(v.to_string())
    Real(v) => Some(v.to_string())
    _ => None
  }
}

///|
/// Interpret a value as blob bytes.
pub fn Value::as_blob(self : Value) -> Bytes? {
  match self {
    Blob(b) => Some(b)
    Text(t) => Some(@utf8.encode(t))
    _ => None
  }
}

///|
/// Interpret a value as JSON, if its text parses.
pub fn Value::as_json(self : Value) -> @json.Json? {
  match self.as_text() {
    Some(t) => Some(@json.parse(t)) catch { _ => None }
    None => None
  }
}

///|
test "value conversions" {
  assert_eq(Integer(42L).as_int(), Some(42L))
  assert_eq(Text("7").as_int(), Some(7L))
  assert_eq(Real(1.5).as_double(), Some(1.5))
  assert_eq(Integer(3L).as_double(), Some(3.0))
  assert_eq(Text("hi").as_text(), Some("hi"))
  assert_eq(Blob(b"xy").as_blob(), Some(b"xy"))
  assert_eq(Null.as_text(), None)
  assert_eq(Text("{").as_json(), None)
  assert_eq(
    Text("{\"a\":1}").as_json(),
    Some(@json.Json::object(Map([("a", @json.Json::number(1.0))]))),
  )
}

///|
test "column kind" {
  assert_eq(ColumnKind::of(1), Int)
  assert_eq(ColumnKind::of(5), NullKind)
}
