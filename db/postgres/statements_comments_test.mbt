///|
test "PostgreSQL splitter ignores empty and comment-only chunks but keeps comments with SQL" {
  for
    fragment in [
      " -- a comment\n", "/* a note */ ; -- end", "/* nested /* middle ; */ end */; \t\r\n",
      " ; -- note\n ; /* another note */ ;",
    ] {
    assert_eq(split_statements(fragment), [])
    assert_true(is_single_statement(fragment))
  }
  assert_eq(split_statements("  SELECT 7; -- a trailing note"), ["SELECT 7"])
  assert_eq(split_statements("SELECT 7; /* a comment */"), ["SELECT 7"])
  assert_eq(split_statements("-- before\rSELECT 7 /* within ; */; -- after"), [
    "-- before\rSELECT 7 /* within ; */",
  ])
  assert_eq(
    split_statements("SELECT 1; /* before ; */ SELECT 2; /* after */"),
    ["SELECT 1", "/* before ; */ SELECT 2"],
  )
  assert_false(
    is_single_statement("SELECT 1; /* between */ SELECT 2; -- after"),
  )
}

///|
test "PostgreSQL splitter keeps unfinished block comments for server diagnostics" {
  assert_eq(split_statements("/* unfinished"), ["/* unfinished"])
  assert_eq(split_statements("SELECT 7; /* unfinished"), [
    "SELECT 7", "/* unfinished",
  ])
}
