///|
/// White-box tests for the shape pre-check in `Pattern::match_path`.
///
/// The check exists to stop a long request target from making every candidate
/// route scan the whole path: a pattern without a catch-all can only match a
/// path with exactly its own segment count, so counting past that count is
/// wasted work.

///|
test "segment_count counts every separator" {
  assert_eq(segment_count("/"), 1)
  assert_eq(segment_count("/a"), 1)
  assert_eq(segment_count("/a/b"), 2)
  assert_eq(segment_count("/a/"), 2)
}

///|
test "segment_count_at_most bails out past the limit" {
  assert_eq(segment_count_at_most("/", 1), Some(1))
  assert_eq(segment_count_at_most("/a", 1), Some(1))
  assert_eq(segment_count_at_most("/a", 0), None)
  assert_eq(segment_count_at_most("/a/b", 1), None)
  assert_eq(segment_count_at_most("/a/b", 2), Some(2))
  assert_eq(segment_count_at_most("/a/", 2), Some(2))
}

///|
test "a path longer than the pattern cannot match" {
  let p = Pattern::compile("/api/v1/health") catch { _ => fail("compile") }
  let long = "/" + "x/".repeat(4000) + "y"
  assert_eq(p.match_path(long), None)
  // The short path is unchanged.
  assert_true(p.matches("/api/v1/health"))
}

///|
test "a catch-all still receives the whole remainder" {
  let p = Pattern::compile("/files/{p:*}") catch { _ => fail("compile") }
  let long = "/files/" + "x/".repeat(2000) + "y"
  match p.match_path(long) {
    Some(params) => {
      assert_eq(params.length(), 1)
      let (name, value) = params[0]
      assert_eq(name, "p")
      // The captured remainder is everything after `/files/`.
      assert_eq(value.length(), long.length() - "/files/".length())
    }
    None => fail("catch-all should match")
  }
}

///|
test "exact shape still matches and near misses still fail" {
  let p = Pattern::compile("/a/{b}") catch { _ => fail("compile") }
  assert_eq(p.match_path("/a/1"), Some([("b", "1")]))
  assert_eq(p.match_path("/a"), None)
  assert_eq(p.match_path("/a/"), None)
  assert_eq(p.match_path("/a/1/2"), None)
}

///|
test "segments returns a copy, not the compiled array" {
  let p = Pattern::compile("/a/{b}") catch { _ => fail("compile") }
  let segs = p.segments()
  segs.clear()
  segs.push(Segment::Static("corrupted"))
  // The compiled pattern is untouched: still two segments and still matches.
  assert_eq(p.segments().length(), 2)
  assert_eq(p.match_path("/a/1"), Some([("b", "1")]))
}
