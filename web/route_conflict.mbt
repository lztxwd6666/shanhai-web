///|
/// One route registration that no request can ever select.
///
/// `dead` and `shadower` keep the original pattern spelling (not the canonical
/// one), so the startup error names exactly what the application registered.
/// (`unreachable` itself is a MoonBit keyword, so the identifiers avoid it.)
priv struct ShadowedRoute {
  verb : String
  dead : String
  shadower : String
}

///|
/// Whether `outer` accepts every segment `inner` accepts.
///
/// A dynamic segment covers other single-segment captures, and a static
/// literal covers only the identical literal. A closed ASCII constraint
/// covers a literal when the canonical spelling satisfies that same runtime
/// constraint. The ASCII word class includes every decimal digit accepted by
/// the digits class. A catch-all is never compared segment by segment;
/// `segments_cover` handles it as a whole. A rule that is too eager here
/// would turn a reachable route into
/// a startup error, which is worse than missing a shadow.
fn segment_covers(outer : @router.Segment, inner : @router.Segment) -> Bool {
  match (outer, inner) {
    (@router.Segment::Static(a), @router.Segment::Static(b)) => a == b
    (@router.Segment::Dynamic(_), @router.Segment::Dynamic(_)) => true
    (@router.Segment::Dynamic(_), @router.Segment::Constrained(_, _)) => true
    (
      @router.Segment::Constrained(_, constraint),
      @router.Segment::Static(literal),
    ) => constraint.matches(literal)
    (
      @router.Segment::Constrained(_, restriction),
      @router.Segment::Constrained(_, other),
    ) =>
      restriction == other ||
      (
        restriction == @router.Constraint::Word &&
        other == @router.Constraint::Digits
      )
    _ => false
  }
}

///|
/// Whether every path matched by `inner` is also matched by `outer`.
///
/// `outer_catch_all` is true when `outer` ends in `{name:*}`. Such a catch-all
/// consumes the whole remainder, so `inner` only has to reach it; the segments
/// before it still have to be covered one by one. Without a catch-all the two
/// patterns must have the same shape.
fn segments_cover(
  outer : Array[@router.Segment],
  outer_catch_all : Bool,
  inner : Array[@router.Segment],
) -> Bool {
  let n = outer.length()
  if outer_catch_all {
    if inner.length() < n {
      return false
    }
  } else if inner.length() != n {
    return false
  }
  let compared = if outer_catch_all { n - 1 } else { n }
  for i in 0..<compared {
    if !segment_covers(outer[i], inner[i]) {
      return false
    }
  }
  true
}

///|
/// Registrations that an earlier, unguarded registration provably covers.
///
/// The analysis mirrors `App::resolve` without re-running the sort. Static
/// routes are resolved before every dynamic route, and dynamic routes with the
/// same leading static prefix are tried in registration order. A route is
/// reported only when those facts make it impossible for a request to select
/// it, so the result is a sufficient (not necessary) condition for deadness.
///
/// A guard is an opaque predicate: an earlier guarded route may reject a
/// request, so it never shadows anything. A guarded route can still be
/// shadowed by an earlier unguarded one.
fn App::shadowed_routes(self : App) -> Array[ShadowedRoute] {
  let routes = self.routes
  let n = routes.length()
  // `Pattern::segments` returns a copy; fetch each route's shape once so the
  // pair scan does not allocate O(n²) arrays.
  let segments : Array[Array[@router.Segment]] = []
  let catches : Array[Bool] = []
  let prefixes : Array[Int32] = []
  let canonicals : Array[String] = []
  for route in routes {
    segments.push(route.pattern.segments())
    catches.push(route.pattern.has_catch_all())
    prefixes.push(route.pattern.static_prefix_len())
    canonicals.push(route.pattern.canonical_source())
  }
  let out : Array[ShadowedRoute] = []
  for i in 0..<n {
    let route = routes[i]
    for q in 0..<i {
      let earlier = routes[q]
      // Exact method equality also separates `Extension("PURGE")` from
      // `Extension("PROPFIND")`; `verb_key` only puts them in one bucket.
      if earlier.verb != route.verb || !earlier.guards.is_empty() {
        continue
      }
      let covers = if route.pattern.is_dynamic() {
        // A dynamic route is tried after dynamic routes with a longer static
        // prefix and after same-prefix routes registered earlier. Covering a
        // dynamic pattern needs at least as long a static prefix, so only the
        // same-prefix, earlier-registered case can be both first and a cover.
        earlier.pattern.is_dynamic() &&
        prefixes[q] == prefixes[i] &&
        segments_cover(segments[q], catches[q], segments[i])
      } else {
        // A static pattern matches exactly one canonical path, and static
        // routes are tried before every dynamic route, so only an earlier
        // static registration for the same canonical path can cover it.
        !earlier.pattern.is_dynamic() && canonicals[q] == canonicals[i]
      }
      if covers {
        out.push({
          verb: route.verb.text(),
          dead: route.pattern.source(),
          shadower: earlier.pattern.source(),
        })
        break
      }
    }
  }
  out
}

///|
/// The startup error for unreachable registrations, or `None` when every
/// registration can serve a request.
///
/// Items follow registration order. Each route contributes at most one item,
/// naming the first earlier registration that covers it.
fn App::shadowed_message(self : App) -> String? {
  let shadowed = self.shadowed_routes()
  if shadowed.is_empty() {
    return None
  }
  let items : Array[String] = []
  for item in shadowed {
    items.push(
      "\{item.verb} \{item.dead} is unreachable: \{item.shadower} (registered earlier, no guards) matches every request it would",
    )
  }
  Some("unreachable route registrations: " + items.join("; "))
}
