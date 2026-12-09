///|
/// Whether a byte may appear in a header field name (RFC 9110 §5.6.2 token).
pub fn valid_field_name(name : StringView) -> Bool {
  guard name.length() > 0 && name.length() <= 256 else { return false }
  for c in name {
    guard is_token_char(c) else { return false }
  }
  true
}

///|
/// Whether a header field value is legal.
///
/// RFC 9110 §5.5 allows SP, HTAB, visible ASCII, and obs-text (0x80–0xFF); every
/// other control character is forbidden. Rejecting them here closes the
/// header-injection and request-smuggling classes that arise when a value is
/// copied to the wire unvalidated.
pub fn valid_field_value(value : StringView) -> Bool {
  for c in value {
    match c {
      // HTAB is the one control character a field value may carry.
      '\t' => ()
      '\r' | '\n' => return false
      _ => if c.to_int() < 0x20 || c.to_int() == 0x7f { return false }
    }
  }
  true
}

///|
/// Strip leading and trailing optional whitespace (SP / HTAB) from a value.
///
/// RFC 9110 §5.5 defines OWS as not part of the field value, so a recipient must
/// remove the whole run, not just one space.
pub fn trim_field_ows(value : StringView) -> StringView {
  let mut start = 0
  let mut end = value.length()
  while start < end && is_ows(value.code_unit_at(start)) {
    start = start + 1
  }
  while end > start && is_ows(value.code_unit_at(end - 1)) {
    end = end - 1
  }
  value[start:end]
}

///|
fn is_ows(c : UInt16) -> Bool {
  c == 0x20 || c == 0x09
}

///|
/// An ordered, case-insensitive header map.
///
/// Order is preserved because it appears on the wire, and duplicates are kept
/// because `Set-Cookie` and custom headers may legitimately repeat.
///
/// Names and values live in parallel arrays rather than an array of tuples. A
/// tuple is a heap object, so the old layout allocated one per header field on
/// every request; two array slots are not.
pub struct Headers {
  names : Array[String]
  values : Array[String]
  /// Lowercased name -> the indexes of its values in `names`/`values`.
  ///
  /// Built on the first lookup and updated by `add`/`add_unchecked` (an append
  /// leaves every existing index valid). `set` and `remove` rebuild the arrays,
  /// so they drop it. A request head asks `get`/`contains` several times (framing,
  /// expect, connection, content type), so a linear scan per question made the
  /// cost quadratic in the number of fields.
  ///
  /// White-box only: not part of the public surface, and a struct literal with
  /// only `names`/`values` still constructs a valid header set.
  mut index : Map[String, Array[Int32]]?
}

///|
pub fn Headers::new() -> Headers {
  { names: [], values: [], index: None, }
}

///|
/// Build the index from the current arrays, or return the existing one.
fn Headers::index_of(self : Headers) -> Map[String, Array[Int32]] {
  match self.index {
    Some(index) => index
    None => {
      let index : Map[String, Array[Int32]] = Map([])
      for i in 0..<self.names.length() {
        let key = @util.to_lower(self.names[i])
        let slots = match index.get(key) {
          Some(slots) => slots
          None => []
        }
        slots.push(i)
        index[key] = slots
      }
      self.index = Some(index)
      index
    }
  }
}

///|
/// The slots for `name` in insertion order, or an empty array.
fn Headers::slots(self : Headers, name : StringView) -> Array[Int32] {
  let index = self.index_of()
  match index.get(@util.to_lower(name)) {
    Some(slots) => slots
    None => []
  }
}

///|
/// Build a header set from name/value pairs.
///
/// Every field is validated, because this is the other path a handler could
/// use to smuggle an invalid name or a CR/LF-bearing value past `set`: the
/// serializer would drop it silently, so the handler would think it sent a
/// header the client never receives.
pub fn Headers::from_array(fields : Array[(String, String)]) -> Headers {
  let names = []
  let values = []
  for f in fields {
    let (name, value) = f
    if !valid_field_name(name) || !valid_field_value(value) {
      abort("Headers::from_array: invalid field \{name}")
    }
    names.push(name)
    values.push(value)
  }
  { names, values, index: None, }
}

///|
/// A copy of the header set.
pub fn Headers::copy(self : Headers) -> Headers {
  {
    names: self.names.copy(),
    values: self.values.copy(),
    // The index is an accelerator over mutable arrays; the copy rebuilds its
    // own on first use rather than aliasing one.
    index: None,
  }
}

///|
/// Append a field. The name is stored verbatim; lookups are case-insensitive.
///
/// A field name or value that cannot go on the wire is a programming error:
/// the serializer would skip it, so the handler believes it set a header that
/// the client never receives. That silent drop is the bug this guard removes.
/// Per CONVENTIONS.md §5, an internal invariant may abort while peer input may
/// not — and a header a handler builds is not peer input. The parser, which
/// does receive peer bytes, validates first and calls `add_unchecked`.
pub fn Headers::add(self : Headers, name : String, value : String) -> Unit {
  if !valid_field_name(name) || !valid_field_value(value) {
    abort(
      "Headers::add: invalid field (\{name}: value of \{value.length()} bytes)",
    )
  }
  self.push(name, value)
}

///|
/// Append a field and keep an existing index in step.
///
/// An append is the one mutation that leaves every other slot's position
/// unchanged, so the index (if it exists) is updated instead of dropped.
fn Headers::push(self : Headers, name : String, value : String) -> Unit {
  let slot = self.names.length()
  self.names.push(name)
  self.values.push(value)
  match self.index {
    Some(index) => {
      let key = @util.to_lower(name)
      let slots = match index.get(key) {
        Some(slots) => slots
        None => []
      }
      slots.push(slot)
      index[key] = slots
    }
    None => ()
  }
}

///|
/// Append a field without validating it.
///
/// Only the HTTP parser uses this: it has already rejected a bad name and
/// value with a typed `ParseError`, which is the correct outcome for peer
/// input. Every other caller goes through `add`.
pub fn Headers::add_unchecked(
  self : Headers,
  name : String,
  value : String,
) -> Unit {
  self.push(name, value)
}

///|
/// Replace every field with this name, or append when none exists.
pub fn Headers::set(self : Headers, name : String, value : String) -> Unit {
  if !valid_field_name(name) || !valid_field_value(value) {
    abort(
      "Headers::set: invalid field (\{name}: value of \{value.length()} bytes)",
    )
  }
  let kept_names = []
  let kept_values = []
  let mut replaced = false
  for i in 0..<self.names.length() {
    if ascii_eq_ignore_case(self.names[i], name) {
      // Replace at the first position and drop later case-variant duplicates.
      // Keeping them made `set` unable to override a header, and the stale
      // value still serialized to the wire for a downstream cache to apply.
      if !replaced {
        kept_names.push(self.names[i])
        kept_values.push(value)
        replaced = true
      }
    } else {
      kept_names.push(self.names[i])
      kept_values.push(self.values[i])
    }
  }
  if !replaced {
    kept_names.push(name)
    kept_values.push(value)
  }
  self.names.clear()
  self.values.clear()
  for i in 0..<kept_names.length() {
    self.names.push(kept_names[i])
    self.values.push(kept_values[i])
  }
  // The rebuild renumbered every slot.
  self.index = None
}

///|
/// Get the first value for a name, case-insensitively.
pub fn Headers::get(self : Headers, name : StringView) -> String? {
  match self.slots(name) {
    [] => None
    slots => Some(self.values[slots[0]])
  }
}

///|
/// Get every value for a name, in insertion order.
pub fn Headers::get_all(self : Headers, name : StringView) -> Array[String] {
  let out = []
  for slot in self.slots(name) {
    out.push(self.values[slot])
  }
  out
}

///|
/// Remove every field with a name; returns how many were removed.
pub fn Headers::remove(self : Headers, name : StringView) -> Int32 {
  let kept_names = []
  let kept_values = []
  let mut removed = 0
  for i in 0..<self.names.length() {
    if ascii_eq_ignore_case(self.names[i], name) {
      removed = removed + 1
    } else {
      kept_names.push(self.names[i])
      kept_values.push(self.values[i])
    }
  }
  self.names.clear()
  self.values.clear()
  for i in 0..<kept_names.length() {
    self.names.push(kept_names[i])
    self.values.push(kept_values[i])
  }
  // The rebuild renumbered every slot.
  self.index = None
  removed
}

///|
pub fn Headers::contains(self : Headers, name : StringView) -> Bool {
  self.get(name) is Some(_)
}

///|
pub fn Headers::length(self : Headers) -> Int32 {
  self.names.length()
}

///|
pub fn Headers::is_empty(self : Headers) -> Bool {
  self.names.is_empty()
}

///|
/// Iterate fields in insertion order.
pub fn Headers::each(self : Headers, f : (String, String) -> Unit) -> Unit {
  for i in 0..<self.names.length() {
    f(self.names[i], self.values[i])
  }
}

///|
/// Split a comma-separated field value into trimmed, non-empty tokens.
/// Quoted strings are not split; that is enough for the negotiation fields.
pub fn split_list(value : StringView) -> Array[String] {
  let out = []
  for part in value.split(",") {
    let t = part.trim()
    if t.length() > 0 {
      out.push(t.to_owned())
    }
  }
  out
}

///|
/// ASCII case-insensitive comparison without allocation.
pub fn ascii_eq_ignore_case(a : StringView, b : StringView) -> Bool {
  if a.length() != b.length() {
    return false
  }
  for i in 0..<a.length() {
    let ca = a.code_unit_at(i)
    let cb = b.code_unit_at(i)
    if lower_ascii(ca) != lower_ascii(cb) {
      return false
    }
  }
  true
}

///|
fn lower_ascii(c : UInt16) -> UInt16 {
  if c >= 65 && c <= 90 {
    c + 32
  } else {
    c
  }
}

///|
test "headers case insensitive" {
  let h = Headers::new()
  h.add("Content-Type", "text/plain")
  assert_eq(h.get("content-type"), Some("text/plain"))
  assert_eq(h.get("CONTENT-TYPE"), Some("text/plain"))
  assert_eq(h.get("missing"), None)
}

///|
test "headers preserve order and duplicates" {
  let h = Headers::new()
  h.add("Set-Cookie", "a=1")
  h.add("X-Custom", "b")
  h.add("Set-Cookie", "c=2")
  assert_eq(h.get_all("set-cookie"), ["a=1", "c=2"])
  assert_eq(h.length(), 3)
}

///|
test "headers set replaces every case variant" {
  let h = Headers::new()
  h.add("A", "1")
  h.add("a", "2")
  h.set("a", "3")
  // `set` replaces every field with the name, not just the first. Leaving the
  // second in place let a stale value reach the wire.
  assert_eq(h.get_all("a"), ["3"])
  assert_eq(h.length(), 1)
}

///|
test "headers set appends when absent" {
  let h = Headers::new()
  h.add("B", "1")
  h.set("A", "2")
  assert_eq(h.get("a"), Some("2"))
  assert_eq(h.length(), 2)
}

///|
test "headers from array" {
  let h = Headers::from_array([("A", "1"), ("B", "2")])
  assert_eq(h.get("a"), Some("1"))
  assert_eq(h.get("b"), Some("2"))
  assert_eq(h.length(), 2)
}

///|
test "header validation" {
  assert_true(valid_field_name("X-Forwarded-For"))
  assert_false(valid_field_name(""))
  assert_false(valid_field_name("Bad Header"))
  assert_false(valid_field_name("Bad\r\nHeader"))
  assert_true(valid_field_value("text/plain; charset=utf-8"))
  assert_false(valid_field_value("evil\r\nX: y"))
}

///|
test "split list" {
  assert_eq(split_list("gzip, deflate ,br"), ["gzip", "deflate", "br"])
  assert_eq(split_list(""), [])
}
