///|
/// A route table that resolves a path to the best matching pattern.
///
/// Matching precedence follows actix-web: routes are tested in registration
/// order, and the first pattern whose segments match wins. Static segments cost
/// nothing to compare; dynamic and catch-all patterns are only attempted after
/// static ones fail, because a static pattern can never match where a
/// conflicting static pattern already failed.
pub struct Table[V] {
  entries : Array[Entry[V]]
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
  { entries: [], }
}

///|
/// Register a pattern. Registration order is the tie-breaker.
pub fn[V] Table::add(self : Table[V], pattern : Pattern, value : V) -> Unit {
  self.entries.push({ pattern, value, order: self.entries.length(), })
}

///|
/// Resolve `path` to a value and its captured parameters.
pub fn[V] Table::resolve(
  self : Table[V],
  path : StringView,
  decode~ : (String) -> String? = s => Some(s),
) -> (V, Array[(String, String)])? {
  // First pass: static-only patterns, in registration order.
  for entry in self.entries {
    if !has_dynamic(entry.pattern) {
      match entry.pattern.match_path(path, decode~) {
        Some(params) => return Some((entry.value, params))
        None => ()
      }
    }
  }
  // Second pass: dynamic patterns, ranked by longest static prefix, then order.
  let candidates = []
  for entry in self.entries {
    if has_dynamic(entry.pattern) {
      candidates.push(entry)
    }
  }
  let ranked = rank(candidates)
  for entry in ranked {
    match entry.pattern.match_path(path, decode~) {
      Some(params) => return Some((entry.value, params))
      None => ()
    }
  }
  None
}

///|
/// Order candidates: more leading static segments first, then registration order.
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
      let sa = static_prefix_len(prev.pattern)
      let sb = static_prefix_len(cur.pattern)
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
fn has_dynamic(pattern : Pattern) -> Bool {
  for seg in pattern.segments() {
    match seg {
      Static(_) => ()
      _ => return true
    }
  }
  false
}

///|
/// How many leading static segments the pattern has.
fn static_prefix_len(pattern : Pattern) -> Int32 {
  let mut n = 0
  for seg in pattern.segments() {
    match seg {
      Static(_) => n = n + 1
      _ => break
    }
  }
  n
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
/// Compile a pattern for tests.
fn compile_ok(source : String) -> Pattern raise {
  Pattern::compile(source) catch {
    _ => fail("pattern should compile: \\{source}")
  }
}
