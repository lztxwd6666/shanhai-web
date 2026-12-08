///|
/// One row of a result set, ordered and duplicate-safe.
///
/// A `Map[String, Value]` was the original row type, but two joined tables both
/// named `id` collapse to one entry there. `Row` keeps every column in result
/// order and reads by name or by index, so `SELECT a.id, b.id` yields two
/// values.
pub struct Row {
  names : Array[String]
  values : Array[Value]
}

///|
/// Build a row from parallel name and value arrays. The caller must pass
/// arrays of equal length; a shorter names array yields empty names rather
/// than a panic, because rows come from a server.
pub fn Row::new(names : Array[String], values : Array[Value]) -> Row {
  // Keep the two arrays the same length: a public constructor must not hand a
  // reader a row whose name count and value count disagree.
  let n = if names.length() < values.length() {
    names.length()
  } else {
    values.length()
  }
  { names: names[:n].to_owned(), values: values[:n].to_owned(), }
}

///|
/// The number of columns.
pub fn Row::length(self : Row) -> Int32 {
  self.values.length()
}

///|
/// The column name at `i`, or `""` when out of range.
pub fn Row::name(self : Row, i : Int32) -> String {
  if i >= 0 && i < self.names.length() {
    self.names[i]
  } else {
    ""
  }
}

///|
/// The value at `i`, or `None` when out of range.
pub fn Row::at(self : Row, i : Int32) -> Value? {
  if i >= 0 && i < self.values.length() {
    Some(self.values[i])
  } else {
    None
  }
}

///|
/// The first value named `name`, or `None`. With duplicate names, use
/// `get_all`; `get` mirrors the old `Map` accessor for the common case.
pub fn Row::get(self : Row, name : String) -> Value? {
  for i in 0..<self.names.length() {
    if self.names[i] == name {
      return Some(self.values[i])
    }
  }
  None
}

///|
/// Every value named `name`, in column order.
pub fn Row::get_all(self : Row, name : String) -> Array[Value] {
  let out = []
  for i in 0..<self.names.length() {
    if self.names[i] == name {
      out.push(self.values[i])
    }
  }
  out
}

///|
/// The column names, in result order.
pub fn Row::names(self : Row) -> Array[String] {
  self.names.copy()
}

///|
/// The values, in result order.
pub fn Row::values(self : Row) -> Array[Value] {
  self.values.copy()
}

///|
/// A name-keyed view. Duplicate names collapse, so this is the compatibility
/// path, not the primary one.
pub fn Row::to_map(self : Row) -> Map[String, Value] {
  let out = Map([])
  for i in 0..<self.names.length() {
    out[self.names[i]] = self.values[i]
  }
  out
}

///|
/// Build a row from a map, in map iteration order. Used by adapters that only
/// have named values.
pub fn Row::from_map(map : Map[String, Value]) -> Row {
  let names = []
  let values = []
  for key in map.keys() {
    names.push(key)
    match map.get(key) {
      Some(value) => values.push(value)
      None => values.push(Null)
    }
  }
  { names, values, }
}

///|
test "duplicate names stay distinct" {
  let row = Row::new(["id", "id"], [Integer(1L), Integer(2L)])
  assert_eq(row.length(), 2)
  assert_eq(row.get("id"), Some(Integer(1L)))
  assert_eq(row.get_all("id"), [Integer(1L), Integer(2L)])
  assert_eq(row.at(1), Some(Integer(2L)))
  assert_eq(row.name(0), "id")
}

///|
test "missing columns are None, not a panic" {
  let row = Row::new(["a"], [Text("x")])
  assert_eq(row.get("b"), None)
  assert_eq(row.at(3), None)
  assert_eq(row.name(3), "")
}

///|
test "mismatched name and value arrays are normalised" {
  let row = Row::new(["a", "b"], [Integer(1L)])
  assert_eq(row.length(), 1)
  assert_eq(row.get("a"), Some(Integer(1L)))
  assert_eq(row.name(1), "")
}
