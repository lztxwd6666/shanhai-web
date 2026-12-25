///|
/// White-box tests for the route-conflict analysis.
///
/// The cover predicate is the risk surface: a false positive turns a reachable
/// route into a startup error. The table below pins every segment-kind
/// combination the analysis accepts or rejects, and the soundness test checks
/// that every accepted pair really matches the paths the inner pattern matches.

///|
fn rcw_pattern(source : String) -> @router.Pattern raise {
  @router.Pattern::compile(source) catch {
    _ => fail("compile \{source}")
  }
}

///|
fn rcw_covers(outer : String, inner : String) -> Bool raise {
  let outer_pattern = rcw_pattern(outer)
  let inner_pattern = rcw_pattern(inner)
  segments_cover(
    outer_pattern.segments(),
    outer_pattern.has_catch_all(),
    inner_pattern.segments(),
  )
}

///|
fn rcw_constraint_sample(constraint : @router.Constraint) -> String {
  match constraint {
    @router.Constraint::Digits => "1"
    @router.Constraint::Word => "x"
  }
}

///|
/// Concrete paths matched by `segments`.
///
/// A catch-all gets two samples: a remainder with a segment and an empty
/// remainder (the trailing-slash form).
fn rcw_samples(segments : Array[@router.Segment]) -> Array[String] {
  let mut partials : Array[String] = [""]
  for segment in segments {
    let next : Array[String] = []
    for partial in partials {
      match segment {
        @router.Segment::Static(text) =>
          next.push(
            if partial.length() == 0 {
              text
            } else {
              partial + "/" + text
            },
          )
        @router.Segment::Dynamic(_) =>
          next.push(if partial.length() == 0 { "x" } else { partial + "/x" })
        @router.Segment::Constrained(_, constraint) => {
          let sample = rcw_constraint_sample(constraint)
          next.push(
            if partial.length() == 0 {
              sample
            } else {
              partial + "/" + sample
            },
          )
        }
        @router.Segment::CatchAll(_) => {
          next.push(if partial.length() == 0 { "x" } else { partial + "/x" })
          next.push(if partial.length() == 0 { "" } else { partial + "/" })
        }
      }
    }
    partials = next
  }
  let out : Array[String] = []
  for partial in partials {
    out.push("/" + partial)
  }
  out
}

///|
test "segment_covers follows the conservative kind table" {
  let cases : Array[(@router.Segment, @router.Segment, Bool)] = [
    (@router.Segment::Static("a"), @router.Segment::Static("a"), true),
    (@router.Segment::Static("a"), @router.Segment::Static("b"), false),
    (@router.Segment::Static("a"), @router.Segment::Dynamic("x"), false),
    (@router.Segment::Static(""), @router.Segment::Dynamic("x"), false),
    (@router.Segment::Dynamic("x"), @router.Segment::Static("a"), false),
    (@router.Segment::Dynamic("x"), @router.Segment::Dynamic("y"), true),
    (
      @router.Segment::Dynamic("x"),
      @router.Segment::Constrained("y", Digits),
      true,
    ),
    (
      @router.Segment::Constrained("x", Digits),
      @router.Segment::Static("2027"),
      true,
    ),
    (
      @router.Segment::Constrained("x", Digits),
      @router.Segment::Static("overview"),
      false,
    ),
    (
      @router.Segment::Constrained("x", Word),
      @router.Segment::Static("new_edition"),
      true,
    ),
    (
      @router.Segment::Constrained("x", Word),
      @router.Segment::Static("new-edition"),
      false,
    ),
    (
      @router.Segment::Constrained("x", Word),
      @router.Segment::Static(""),
      false,
    ),
    (
      @router.Segment::Constrained("x", Word),
      @router.Segment::Static("Caf%C3%A9"),
      false,
    ),
    (
      @router.Segment::Constrained("x", Digits),
      @router.Segment::Dynamic("y"),
      false,
    ),
    (
      @router.Segment::Constrained("x", Digits),
      @router.Segment::Constrained("y", Digits),
      true,
    ),
    (
      @router.Segment::Constrained("x", Digits),
      @router.Segment::Constrained("y", Word),
      false,
    ),
    (
      @router.Segment::Static("1"),
      @router.Segment::Constrained("x", Digits),
      false,
    ),
  ]
  let mut index = 0
  for case in cases {
    let (outer, inner, expected) = case
    assert_eq(segment_covers(outer, inner), expected, msg="case \{index}")
    index = index + 1
  }
}

///|
test "segments_cover follows the conservative shape rules" {
  let cases : Array[(String, String, Bool)] = [
    ("/", "/", true),
    ("/", "/a", false),
    ("/a", "/a", true),
    ("/a", "/a/", false),
    ("/a/", "/a/", true),
    ("/a/", "/a", false),
    ("/a", "/b", false),
    ("/a/b", "/a/b", true),
    ("/a/b", "/a/c", false),
    ("/a/b", "/a", false),
    ("/a/{x}", "/a/{y}", true),
    ("/a/{x}", "/a/b", false),
    ("/a/b", "/a/{x}", false),
    ("/a/{x}", "/a/{y:\\d+}", true),
    ("/a/{x:\\d+}", "/a/{y}", false),
    ("/a/{x:\\d+}", "/a/{y:\\d+}", true),
    ("/a/{x:\\d+}", "/a/{y:\\w+}", false),
    ("/a/{x}/b", "/a/{y}/b", true),
    ("/a/{x}/{year:\\d+}", "/a/{y}/2027", true),
    ("/a/{x}/{year:\\d+}", "/a/{y}/overview", false),
    ("/a/{x}/{slug:\\w+}", "/a/{y}/new_edition", true),
    ("/a/{x}/b", "/a/{y}/c", false),
    ("/a/{x}/{y}", "/a/{u}/{v}", true),
    // A later static segment is not covered by an earlier dynamic one: the
    // task's rule is "same shape", and reporting this pair would be an
    // overreach (`/a/{y}/{z}` can match `/a/x/other`).
    ("/a/{y}/{z}", "/a/{x}/c", false),
    ("/a/{x:*}", "/a", false),
    ("/a/{x:*}", "/a/{y}", true),
    ("/a/{x:*}", "/a/{y}/b", true),
    ("/a/{x:*}", "/a/{y}/c", true),
    ("/a/{x:*}", "/a/b", true),
    ("/a/b/{x:*}", "/a/{y}", false),
    ("/a/{x}/{p:*}", "/a/{y}/c", true),
    ("/a/{x}/{p:*}", "/a/{y}/{z}", true),
    ("/a/{x}", "/a/{y:*}", false),
    ("/{x}", "/a", false),
    ("/{x:*}", "/", true),
    ("/{x:*}", "/a/b", true),
  ]
  for case in cases {
    let (outer, inner, expected) = case
    assert_eq(rcw_covers(outer, inner), expected, msg="\{outer} vs \{inner}")
  }
}

///|
test "every covered pair matches the inner pattern's samples" {
  let pairs : Array[(String, String)] = [
    ("/", "/"),
    ("/a", "/a"),
    ("/a/b", "/a/b"),
    ("/a/{x}", "/a/{y}"),
    ("/a/{x}/b", "/a/{y}/b"),
    ("/a/{x}/{year:\\d+}", "/a/{y}/2027"),
    ("/a/{x}/{slug:\\w+}", "/a/{y}/new_edition"),
    ("/a/{x}/{y}", "/a/{u}/{v}"),
    ("/a/{x:*}", "/a/{y}"),
    ("/a/{x:*}", "/a/{y}/b"),
    ("/a/{x:*}", "/a/b"),
    ("/a/{x}/{p:*}", "/a/{y}/c"),
    ("/{x:*}", "/"),
    ("/{x:*}", "/a/b"),
  ]
  for pair in pairs {
    let (outer_source, inner_source) = pair
    let outer = rcw_pattern(outer_source)
    let inner = rcw_pattern(inner_source)
    assert_true(
      segments_cover(outer.segments(), outer.has_catch_all(), inner.segments()),
      msg="\{outer_source} should cover \{inner_source}",
    )
    // The dead-route check relies on a cover also having a shorter-or-equal
    // static prefix: the runtime tries longer prefixes first, so only equal
    // prefixes can mean "tried first and covers".
    assert_true(
      outer.static_prefix_len() <= inner.static_prefix_len(),
      msg="prefix of \{outer_source} must not exceed \{inner_source}",
    )
    for sample in rcw_samples(inner.segments()) {
      assert_true(
        outer.matches(sample),
        msg="\{outer_source} should match \{sample} (sample of \{inner_source})",
      )
    }
  }
}

///|
test "shadowed_routes names the first earlier registration" {
  let app = App::new()
  let app = app.get("/dup", _ => Response::text("a")) catch {
    _ => fail("route 1")
  }
  let app = app.get("/dup", _ => Response::text("b")) catch {
    _ => fail("route 2")
  }
  let shadowed = app.shadowed_routes()
  assert_eq(shadowed.length(), 1)
  assert_eq(shadowed[0].verb, "GET")
  assert_eq(shadowed[0].dead, "/dup")
  assert_eq(shadowed[0].shadower, "/dup")
}

///|
test "shadowed_message is None for a servable table" {
  let app = App::new()
  let app = app.get("/a/{x}", _ => Response::text("dynamic")) catch {
    _ => fail("route 1")
  }
  let app = app.get("/a/b/{y}", _ => Response::text("nested")) catch {
    _ => fail("route 2")
  }
  assert_eq(app.shadowed_message(), None)
}

///|
/// The decisive conservative case: an earlier dynamic segment does not cover a
/// later static one, so the route stays reachable (`/a/x/c` is not matched by
/// `/a/{y}/{z}` with the same meaning, but deciding that needs a full
/// intersection test this analysis deliberately does not do).
test "a dynamic segment does not cover a static segment" {
  let app = App::new()
  let app = app.get("/a/{y}/{z}", _ => Response::text("dynamic")) catch {
    _ => fail("route 1")
  }
  let app = app.get("/a/{x}/c", _ => Response::text("static tail")) catch {
    _ => fail("route 2")
  }
  assert_eq(app.shadowed_message(), None)
}

///|
test "a catch-all with a dynamic prefix covers later same-prefix shapes" {
  let app = App::new()
  let app = app.get("/a/{x}/{p:*}", _ => Response::text("files")) catch {
    _ => fail("route 1")
  }
  let app = app.get("/a/{y}/c", _ => Response::text("tail")) catch {
    _ => fail("route 2")
  }
  assert_eq(
    app.shadowed_message(),
    Some(
      "unreachable route registrations: GET /a/{y}/c is unreachable: /a/{x}/{p:*} (registered earlier, no guards) matches every request it would",
    ),
  )
}

///|
test "static routes are never compared across canonical spellings" {
  let app = App::new()
  let app = app.get("/a", _ => Response::text("no slash")) catch {
    _ => fail("route 1")
  }
  let app = app.get("/a/", _ => Response::text("slash")) catch {
    _ => fail("route 2")
  }
  assert_eq(app.shadowed_message(), None)
}
