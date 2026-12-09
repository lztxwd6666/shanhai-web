///|
/// One ranking rule, one implementation.
///
/// `web.App` orders dynamic routes by longest static prefix (registration order
/// breaks ties) so `/users/{id}` wins over `/{a}/x`. That comparator used to
/// live in `web/app.mbt::rank_routes` while `router.Table::rank` stated the same
/// rule again, and the two drifted: one broke ties on `a >= b`, the other on
/// `prev.order <= cur.order`.
///
/// `router.rank_by_static_prefix` is now the only comparator. `App` passes an
/// accessor; `router.Table` is gone because its only non-test call site was a
/// documentation snippet, and it would otherwise be a second route table.

///|
/// A generic entry shaped for `rank_by_static_prefix`: the pattern the rule
/// ranks by, plus the caller's payload.
pub struct RankEntry[T] {
  pattern : Pattern
  value : T
}

///|
pub fn[T] RankEntry::new(pattern : Pattern, value : T) -> RankEntry[T] {
  { pattern, value, }
}

///|
/// Order candidates: more leading static segments first, registration order
/// otherwise.
///
/// Insertion sort keeps this dependency-free and stable; a dynamic bucket holds
/// a handful of routes per resource, and `App` ranks a bucket once, not per
/// request. Equal prefixes keep the order they arrived in — breaking on `a > b`
/// reversed tied routes, which let a later public route shadow an earlier
/// guarded one of the same shape and skip its guard.
///
/// `prefix_of` is an accessor so `web.App` can rank its own `Route` values
/// without the router depending on the web package.
pub fn[T] rank_by_static_prefix(
  candidates : Array[T],
  prefix_of~ : (T) -> Int32,
) -> Array[T] {
  let items = candidates.copy()
  let n = items.length()
  let mut i = 1
  while i < n {
    let cur = items[i]
    let b = prefix_of(cur)
    let mut j = i
    while j > 0 {
      let prev = items[j - 1]
      // `prev` precedes `cur` in registration order on this pass, so `>=`
      // breaks on equal prefixes and keeps the sort stable.
      if prefix_of(prev) >= b {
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
test "more leading static segments wins" {
  let a = Pattern::compile("/{a}/x") catch { _ => fail("compile") }
  let b = Pattern::compile("/users/{id}") catch { _ => fail("compile") }
  let ranked = rank_by_static_prefix([a, b], prefix_of=p => {
    p.static_prefix_len()
  })
  assert_eq(ranked[0].source(), "/users/{id}")
  assert_eq(ranked[1].source(), "/{a}/x")
}

///|
test "equal prefixes keep registration order" {
  let a = Pattern::compile("/a/{x}") catch { _ => fail("compile") }
  let b = Pattern::compile("/a/{y}") catch { _ => fail("compile") }
  let ranked = rank_by_static_prefix([a, b], prefix_of=p => {
    p.static_prefix_len()
  })
  assert_eq(ranked[0].source(), "/a/{x}")
  assert_eq(ranked[1].source(), "/a/{y}")
}

///|
test "already ranked input is returned in the same order" {
  let a = Pattern::compile("/users/{id}") catch { _ => fail("compile") }
  let b = Pattern::compile("/{a}/x") catch { _ => fail("compile") }
  let ranked = rank_by_static_prefix([a, b], prefix_of=p => {
    p.static_prefix_len()
  })
  assert_eq(ranked[0].source(), "/users/{id}")
  assert_eq(ranked[1].source(), "/{a}/x")
}
