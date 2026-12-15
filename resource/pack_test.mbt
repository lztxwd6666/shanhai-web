///|
/// A small entry set shared by the pack tests.
fn sample_entries() -> Array[Entry] {
  [
    Entry::new("b.txt", "text/plain; charset=utf-8", b"bb"),
    Entry::new("a.css", "text/css; charset=utf-8", b"aa"),
    Entry::new("c/d.json", "application/json", b"cc"),
  ]
}

///|
test "items are sorted and inputs are copied" {
  let input = sample_entries()
  let pack = Pack::new(input)
  assert_eq(pack.items().map(fn(e) { e.path }), ["a.css", "b.txt", "c/d.json"])
  input.push(Entry::new("z.txt", "text/plain; charset=utf-8", b"z"))
  assert_eq(pack.items().length(), 3)
}

///|
test "items result is a copy" {
  let pack = Pack::new(sample_entries())
  pack.items().push(Entry::new("z.txt", "text/plain; charset=utf-8", b"z"))
  assert_eq(pack.items().length(), 3)
  assert_true(pack.get("z.txt") is None)
}

///|
test "get tolerates one leading slash and nothing more" {
  let pack = Pack::new(sample_entries())
  assert_true(pack.get("a.css") is Some(_))
  assert_true(pack.get("/a.css") is Some(_))
  assert_true(pack.get("//a.css") is None)
  assert_true(pack.get("/nope") is None)
}

///|
test "duplicate paths keep their identity" {
  let single = Pack::new([Entry::new("a", "text/plain", b"one")])
  let doubled = Pack::new([
    Entry::new("a", "text/plain", b"one"),
    Entry::new("a", "text/plain", b"two"),
  ])
  assert_true(doubled.digest() != single.digest())
  assert_eq(doubled.get("a").unwrap().content, b"one")
  assert_eq(doubled.items().length(), 2)
}

///|
test "pack length counts stored entries without taking an items snapshot" {
  assert_eq(Pack::new([]).length(), 0)
  let input = [
    Entry::new("notes.txt", "text/plain", b"first"),
    Entry::new("notes.txt", "text/plain", b"second"),
  ]
  let pack = Pack::new(input)
  assert_eq(pack.length(), 2)
  input.clear()
  pack.items().clear()
  assert_eq(pack.length(), 2)
  assert_eq(pack.get("notes.txt").unwrap().content, b"first")
}
