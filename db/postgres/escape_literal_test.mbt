///|
test "PostgreSQL E and e string constants keep backslash escapes and quoted semicolons" {
  for
    sql in [
      "SELECT E'it\\'s; fine' AS note", "SELECT e'path\\\\leaf; ready' AS note",
      "SELECT coalesce(E'it\\'s; fine', '') AS note", "SELECT E'it''s; fine' AS note",
    ] {
    assert_eq(split_statements(sql + "; -- done"), [sql])
    assert_true(is_single_statement(sql))
  }
}

///|
test "PostgreSQL escape string continuations carry the first literal's quoting mode" {
  for join in ["\n", "\r\n", "  -- next line\n  ", "\n\t-- note\r"] {
    let sql = "SELECT E'first '" + join + "'it\\'s; next' AS note"
    assert_eq(split_statements(sql + ";"), [sql])
  }
}

///|
test "ordinary PostgreSQL literals keep standard-conforming backslashes" {
  let sql = "SELECT 'trailing backslash\\' AS note"
  assert_eq(split_statements(sql + "; -- done"), [sql])
  assert_eq(split_statements("SELECT 1; SELECT 2"), ["SELECT 1", "SELECT 2"])
}
