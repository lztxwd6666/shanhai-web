///|
/// A route table that resolves a path to the best matching pattern.
///
/// Matching precedence follows actix-web: static-only patterns are tried first
/// because a static pattern can never match where another static pattern
/// already failed, then dynamic patterns ranked by longest static prefix and
/// finally registration order.
///
/// The static/dynamic split and the dynamic ranking are computed when a route
/// is added, not when a request is resolved. The old implementation rebuilt
/// both on every lookup: it scanned the whole table twice, allocated a
/// candidate array, copied it, and insertion-sorted it per request.
pub struct Table[V] {
  entries : Array[Entry[V]]
  /// Entries with only static segments, in registration order.
  static_entries : Array[Entry[V]]
  /// Entries with at least one dynamic segment, pre-ranked.
  mut dynamic_entries : Array[Entry[V]]
}

///|
/// One registered pattern and its value.
pub struct Entry[V] {
  pattern : Pattern
  value : V
  /// Registration index; lower wins ties.
  order : Int32
}

///|
pub fn[V] Table::new() -> Table[V] {
  { entries: [], static_entries: [], dynamic_entries: [], }
}

///|
/// Register a pattern. Registration order is the tie-breaker.
pub fn[V] Table::add(self : Table[V], pattern : Pattern, value : V) -> Unit {
  let entry = { pattern, value, order: self.entries.length(), }
  self.entries.push(entry)
  if pattern.is_dynamic() {
    self.dynamic_entries.push(entry)
    self.dynamic_entries = rank(self.dynamic_entries)
  } else {
    self.static_entries.push(entry)
  }
}

///|
/// Resolve `path` to a value and its captured parameters.
pub fn[V] Table::resolve(
  self : Table[V],
  path : StringView,
  decode~ : (String) -> String? = s => Some(s),
) -> (V, Array[(String, String)])? {
  for entry in self.static_entries {
    match entry.pattern.match_path(path, decode~) {
      Some(params) => return Some((entry.value, params))
      None => ()
    }
  }
  for entry in self.dynamic_entries {
    match entry.pattern.match_path(path, decode~) {
      Some(params) => return Some((entry.value, params))
      None => ()
    }
  }
  None
}

///|
/// Order candidates: more leading static segments first, then registration order.
///
/// Called only from `add`, so its cost is paid once per registration.
fn[V] rank(candidates : Array[Entry[V]]) -> Array[Entry[V]] {
  let items = candidates.copy()
  let n = items.length()
  // Insertion sort keeps this dependency-free and stable; candidate lists are
  // small (a handful of dynamic routes per resource).
  let mut i = 1
  while i < n {
    let cur = items[i]
    let mut j = i
    while j > 0 {
      let prev = items[j - 1]
      let sa = prev.pattern.static_prefix_len()
      let sb = cur.pattern.static_prefix_len()
      let prev_before = if sa != sb { sa > sb } else { prev.order <= cur.order }
      if prev_before {
        break
      }
      items[j] = prev
      j = j - 1
    }
    items[j] = cur
    i = i + 1
  }
  items
}

///|
/// Iterate every registered entry in order.
pub fn[V] Table::each(self : Table[V], f : (Pattern, V) -> Unit) -> Unit {
  for entry in self.entries {
    f(entry.pattern, entry.value)
  }
}

///|
/// The number of registered routes.
pub fn[V] Table::length(self : Table[V]) -> Int32 {
  self.entries.length()
}

///|
test "static wins over dynamic" {
  let t : Table[String] = Table::new()
  t.add(compile_ok("/users/{id}"), "dynamic")
  t.add(compile_ok("/users/me"), "static")
  assert_eq(t.resolve("/users/me"), Some(("static", [])))
  assert_eq(t.resolve("/users/42"), Some(("dynamic", [("id", "42")])))
}

///|
test "longer static prefix wins" {
  let t : Table[String] = Table::new()
  t.add(compile_ok("/{a}/x"), "short")
  t.add(compile_ok("/users/{id}"), "longer")
  assert_eq(t.resolve("/users/x"), Some(("longer", [("id", "x")])))
}

///|
test "no match" {
  let t : Table[String] = Table::new()
  t.add(compile_ok("/a"), "a")
  assert_eq(t.resolve("/b"), None)
}

///|
test "ranking survives later registration" {
  let t : Table[String] = Table::new()
  t.add(compile_ok("/{a}/x"), "short")
  t.add(compile_ok("/a"), "static")
  t.add(compile_ok("/users/{id}"), "longer")
  assert_eq(t.resolve("/a"), Some(("static", [])))
  assert_eq(t.resolve("/users/x"), Some(("longer", [("id", "x")])))
  assert_eq(t.resolve("/z/x"), Some(("short", [("a", "z")])))
}

///|
/// Compile a pattern for tests.
fn compile_ok(source : String) -> Pattern raise {
  Pattern::compile(source) catch {
    _ => fail("pattern should compile: \\{source}")
  }
}
