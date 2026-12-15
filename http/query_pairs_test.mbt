///|
test "serialize decoded filters with repeated fields in order" {
  let pairs = [("tag", "art & design"), ("tag", "C++"), ("sort by", "name")]
  let query = Query::from_pairs(pairs)
  pairs.clear()
  let encoded = query.to_string()
  assert_eq(encoded, "tag=art%20%26%20design&tag=C%2B%2B&sort%20by=name")
  let decoded = Query::parse(encoded)
  assert_eq(decoded.get_all("tag"), ["art & design", "C++"])
  assert_eq(decoded.get("sort by"), Some("name"))
}
