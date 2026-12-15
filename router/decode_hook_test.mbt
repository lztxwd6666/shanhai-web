///|
/// A resolver can try sibling patterns with the same leading captures. Only
/// the winning shape should expose candidate values to a caller's decoder.
test "a later literal mismatch does not invoke the decoder" {
  let pattern = Pattern::compile("/teams/{team}/members/{id}")
  let seen : Array[String] = []
  let decode = fn(s : String) {
    seen.push(s)
    Some(s)
  }
  assert_eq(pattern.match_path("/teams/blue/events/12", decode~), None)
  assert_eq(seen, [])
  assert_eq(
    pattern.match_path("/teams/blue/members/12", decode~),
    Some([("team", "blue"), ("id", "12")]),
  )
  assert_eq(seen, ["blue", "12"])
}

///|
test "an empty required capture does not decode an earlier one" {
  let pattern = Pattern::compile("/shops/{shop}/items/{item}")
  let seen : Array[String] = []
  let result = pattern.match_path("/shops/books/items/", decode=s => {
    seen.push(s)
    Some(s)
  })
  assert_eq(result, None)
  assert_eq(seen, [])
}

///|
test "a matching catch-all decodes the whole remainder once in capture order" {
  let pattern = Pattern::compile("/teams/{team}/files/{path:*}")
  let seen : Array[String] = []
  let decode = fn(s : String) {
    seen.push(s)
    Some(s.to_upper())
  }
  assert_eq(pattern.match_path("/teams/blue/notes/plan", decode~), None)
  assert_eq(seen, [])
  assert_eq(
    pattern.match_path("/teams/blue/files/q1/report", decode~),
    Some([("team", "BLUE"), ("path", "Q1/REPORT")]),
  )
  assert_eq(
    pattern.match_path("/teams/red/files/", decode~),
    Some([("team", "RED"), ("path", "")]),
  )
  assert_eq(seen, ["blue", "q1/report", "red", ""])
}

///|
test "decoder rejection stops before later captures" {
  let pattern = Pattern::compile("/teams/{team}/members/{id}")
  let seen : Array[String] = []
  let result = pattern.match_path("/teams/blue/members/12", decode=s => {
    seen.push(s)
    None
  })
  assert_eq(result, None)
  assert_eq(seen, ["blue"])
}

///|
test "capture offsets follow canonical literals in a path view" {
  let pattern = Pattern::compile("/café/{shop}/daily specials/{item}/")
  let request = "GET /caf%C3%A9/blue/daily%20specials/tea/ HTTP/1.1"
  let path = request[4:request.length() - 9]
  assert_true(pattern.matches(path))
  assert_eq(pattern.match_path(path), Some([("shop", "blue"), ("item", "tea")]))
  let missing_slash = path[:path.length() - 1]
  assert_false(pattern.matches(missing_slash))
  assert_eq(pattern.match_path(missing_slash), None)
}
