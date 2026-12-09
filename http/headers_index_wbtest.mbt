///|
/// White-box tests for the case-insensitive header index.
///
/// `Headers` keeps names and values in parallel arrays for wire order, and the
/// index is only a lookup accelerator. These tests pin the two properties the
/// optimizer must not break: the index is built lazily, and every mutation
/// that can change the set of names invalidates or updates it.

///|
test "the index is built lazily, on the first lookup" {
  let h = Headers::new()
  h.add("Content-Type", "text/plain")
  // Registration alone must not pay for a map.
  assert_true(h.index is None, msg="index built before any lookup")
  assert_eq(h.get("content-type"), Some("text/plain"))
  assert_true(h.index is Some(_), msg="index not built by get")
}

///|
test "an append updates an already-built index" {
  let h = Headers::new()
  h.add("A", "1")
  ignore(h.get("a"))
  h.add("B", "2")
  // The append is visible through the existing index; a stale index would
  // answer None here until some other mutation rebuilt it.
  assert_eq(h.get("b"), Some("2"))
  assert_eq(h.get("a"), Some("1"))
}

///|
test "set invalidates the index" {
  let h = Headers::new()
  h.add("A", "1")
  h.add("a", "2")
  ignore(h.get("a"))
  h.set("a", "3")
  // The stale index would still point at the two old slots (one of them now
  // out of range after `set` rebuilt the arrays), so this must be rebuilt.
  assert_eq(h.get_all("a"), ["3"])
  assert_eq(h.get("A"), Some("3"))
  assert_eq(h.length(), 1)
}

///|
test "remove invalidates the index" {
  let h = Headers::new()
  h.add("A", "1")
  h.add("B", "2")
  ignore(h.get("a"))
  assert_eq(h.remove("a"), 1)
  // A stale bucket would index past the shortened array or return the value
  // that is now at that position for another name.
  assert_eq(h.get("a"), None)
  assert_eq(h.get("b"), Some("2"))
  assert_eq(h.length(), 1)
}

///|
test "a copy starts with no shared index" {
  let h = Headers::new()
  h.add("A", "1")
  ignore(h.get("a"))
  let c = h.copy()
  assert_true(c.index is None, msg="copy shared the source index")
  c.add("B", "2")
  // The copy's append must not reach the original's index or arrays.
  assert_eq(h.get("b"), None)
  assert_eq(c.get("b"), Some("2"))
}

///|
test "the index keeps duplicate values in insertion order" {
  let h = Headers::new()
  h.add("Set-Cookie", "a=1")
  h.add("X", "x")
  h.add("set-cookie", "b=2")
  ignore(h.get("set-cookie"))
  h.add("SET-COOKIE", "c=3")
  assert_eq(h.get_all("set-cookie"), ["a=1", "b=2", "c=3"])
  assert_eq(h.get("set-cookie"), Some("a=1"))
}

///|
/// The index must answer exactly what the old linear scan did: a brute-force
/// oracle over the same arrays makes a mismatch unambiguous.
fn linear_get(h : Headers, name : StringView) -> String? {
  for i in 0..<h.names.length() {
    if ascii_eq_ignore_case(h.names[i], name) {
      return Some(h.values[i])
    }
  }
  None
}

///|
fn linear_get_all(h : Headers, name : StringView) -> Array[String] {
  let out = []
  for i in 0..<h.names.length() {
    if ascii_eq_ignore_case(h.names[i], name) {
      out.push(h.values[i])
    }
  }
  out
}

///|
test "indexed lookups agree with a linear scan" {
  let h = Headers::new()
  let names = ["Content-Type", "X-A", "content-type", "X-B", "X-A", "Date"]
  for i in 0..<names.length() {
    h.add(names[i], "v\{i}")
  }
  for name in names {
    assert_eq(h.get(name), linear_get(h, name), msg=name)
    assert_eq(h.get_all(name), linear_get_all(h, name), msg=name)
  }
  assert_eq(h.get("x-a"), Some("v1"))
  assert_eq(h.get_all("x-a"), ["v1", "v4"])
  // A name that differs by more than case is still a miss.
  assert_eq(h.get("X-AA"), None)
}
