///|
/// Split a SQL script at top-level semicolons, respecting single- and
/// double-quoted strings, line and block comments, and PostgreSQL dollar
/// quoting. Explicit E/e escape strings may continue across lines. Omit
/// empty and comment-only chunks; keep comments attached to real SQL.
///
/// Scanning happens over UTF-8 bytes: every delimiter this cares about is
/// ASCII, and copying bytes leaves non-ASCII text untouched.

///|
pub fn split_statements(sql : String) -> Array[String] {
  let bytes = @utf8.encode(sql)
  let out = []
  let buf = @buffer.Buffer()
  let mut has_sql = false
  let mut i = 0
  while i < bytes.length() {
    if bytes[i] == b';' {
      push_statement(out, buf, has_sql)
      buf.reset()
      has_sql = false
      i = i + 1
    } else {
      let (end, sql_piece) = script_piece(bytes, i)
      buf.write_bytesview(bytes[i:end])
      has_sql = has_sql || sql_piece
      i = end
    }
  }
  push_statement(out, buf, has_sql)
  out
}

///|
fn push_statement(
  out : Array[String],
  buf : @buffer.Buffer,
  has_sql : Bool,
) -> Unit {
  if has_sql {
    let sql = @utf8.decode_lossy(buf.to_bytes()).trim().to_owned()
    if !sql.is_empty() {
      out.push(sql)
    }
  }
}

///|
/// Read one whole quoted/commented token or one ordinary byte. Closed
/// comments and whitespace alone do not constitute SQL.
fn script_piece(bytes : Bytes, start : Int32) -> (Int32, Bool) {
  let c = bytes[start]
  if escape_prefix_at(bytes, start) {
    return (escape_string_end(bytes, start + 1), true)
  }
  if c == b'\'' || c == b'"' {
    return (quoted_end(bytes, start, c), true)
  }
  if start + 1 < bytes.length() {
    if c == b'-' && bytes[start + 1] == b'-' {
      return (line_comment_end(bytes, start + 2), false)
    }
    if c == b'/' && bytes[start + 1] == b'*' {
      return block_comment_end(bytes, start + 2)
    }
  }
  if c == b'$' && dollar_tag(bytes, start) is Some(tag) {
    return match find_bytes(bytes, start + tag.length(), tag) {
      Some(close) => (close + tag.length(), true)
      None => (bytes.length(), true)
    }
  }
  (start + 1, !script_space(c))
}

///|
/// Ordinary quotes double delimiters. Only explicit escape strings also
/// consume the byte immediately after a backslash.
fn quoted_end(
  bytes : Bytes,
  start : Int32,
  quote : Byte,
  escaped~ : Bool = false,
) -> Int32 {
  let mut i = start + 1
  while i < bytes.length() {
    let c = bytes[i]
    i = i + 1
    if escaped && c == b'\\' && i < bytes.length() {
      i = i + 1
    } else if c == quote {
      guard i < bytes.length() && bytes[i] == quote else { break }
      i = i + 1
    }
  }
  i
}

///|
fn script_space(c : Byte) -> Bool {
  c is (b' ' | b'\t' | b'\r' | b'\n' | b'\x0b' | b'\x0c')
}

///|
/// An E/e prefix is attached to its opening quote, not the previous name.
fn escape_prefix_at(bytes : Bytes, start : Int32) -> Bool {
  guard bytes[start] is (b'E' | b'e') &&
    start + 1 < bytes.length() &&
    bytes[start + 1] == b'\'' else {
    return false
  }
  start == 0 || !identifier_tail(bytes[start - 1])
}

///|
fn identifier_tail(c : Byte) -> Bool {
  (c >= b'A' && c <= b'Z') ||
  (c >= b'a' && c <= b'z') ||
  (c >= b'0' && c <= b'9') ||
  c == b'_' ||
  c == b'$' ||
  c >= b'\x80'
}

///|
fn escape_string_end(bytes : Bytes, quote : Int32) -> Int32 {
  let mut end = quoted_end(bytes, quote, b'\'', escaped=true)
  while continuation_quote(bytes, end) is Some(next) {
    end = quoted_end(bytes, next, b'\'', escaped=true)
  }
  end
}

///|
/// Adjacent escape strings share the E on the first line. PostgreSQL allows
/// line comments in the separator, but requires a newline and no block comment.
fn continuation_quote(bytes : Bytes, start : Int32) -> Int32? {
  let mut newline = false
  let mut i = start
  while i < bytes.length() {
    let c = bytes[i]
    if script_space(c) {
      newline = newline || c is (b'\r' | b'\n')
      i = i + 1
    } else if c == b'-' && i + 1 < bytes.length() && bytes[i + 1] == b'-' {
      i = line_comment_end(bytes, i + 2)
    } else {
      return if newline && c == b'\'' { Some(i) } else { None }
    }
  }
  None
}

///|
fn line_comment_end(bytes : Bytes, start : Int32) -> Int32 {
  let mut i = start
  while i < bytes.length() && !(bytes[i] is (b'\r' | b'\n')) {
    i = i + 1
  }
  i
}

///|
/// PostgreSQL block comments may nest. Keep an unfinished block so that
/// the server can report a syntax error instead of silently skipping it.
fn block_comment_end(bytes : Bytes, start : Int32) -> (Int32, Bool) {
  let mut depth = 1
  let mut i = start
  while i + 1 < bytes.length() {
    if bytes[i] == b'/' && bytes[i + 1] == b'*' {
      depth = depth + 1
      i = i + 2
    } else if bytes[i] == b'*' && bytes[i + 1] == b'/' {
      depth = depth - 1
      i = i + 2
      if depth == 0 {
        return (i, false)
      }
    } else {
      i = i + 1
    }
  }
  (bytes.length(), true)
}

///|
/// The `$tag$` delimiter starting at `start`, if this `$` begins one. Tags are
/// ASCII, so the result can be compared byte for byte.
fn dollar_tag(bytes : Bytes, start : Int32) -> Bytes? {
  let n = bytes.length()
  // PostgreSQL's tag follows identifier rules: it cannot start with a digit,
  // so `$1` is a parameter, not the opening of a dollar quote.
  if start + 1 >= n {
    return None
  }
  let first = bytes[start + 1]
  // `$$` is the empty tag and is valid.
  if first == b'$' {
    return Some(bytes[start:start + 2].to_owned())
  }
  if !((first >= b'a' && first <= b'z') ||
    (first >= b'A' && first <= b'Z') ||
    first == b'_') {
    return None
  }
  let mut i = start + 1
  while i < n && bytes[i] != b'$' {
    let c = bytes[i]
    let valid = (c >= b'a' && c <= b'z') ||
      (c >= b'A' && c <= b'Z') ||
      (c >= b'0' && c <= b'9') ||
      c == b'_'
    if !valid {
      return None
    }
    i = i + 1
  }
  if i < n && bytes[i] == b'$' {
    Some(bytes[start:i + 1].to_owned())
  } else {
    None
  }
}

///|
/// Find `needle` in `bytes` at or after `start`.
fn find_bytes(bytes : Bytes, start : Int32, needle : Bytes) -> Int32? {
  let n = bytes.length()
  let m = needle.length()
  if m == 0 {
    return Some(start)
  }
  let mut i = start
  while i + m <= n {
    let mut j = 0
    while j < m && bytes[i + j] == needle[j] {
      j = j + 1
    }
    if j == m {
      return Some(i)
    }
    i = i + 1
  }
  None
}

///|
/// Whether the text contains at most one statement.
pub fn is_single_statement(sql : String) -> Bool {
  split_statements(sql).length() <= 1
}

///|
test "the single-statement guard rejects a second statement" {
  assert_true(is_single_statement("select 1"))
  assert_true(is_single_statement("select 1;"))
  assert_true(is_single_statement("select 1;  "))
  assert_false(is_single_statement("select 1; select 2;"))
  assert_false(is_single_statement("select 1; select 2"))
}

///|
test "a semicolon inside a literal is not a statement separator" {
  let parts = split_statements("SELECT ';' AS semi")
  assert_eq(parts.length(), 1)
  assert_eq(parts[0], "SELECT ';' AS semi")
}

///|
test "two statements split" {
  let parts = split_statements("SELECT 1; SELECT 2;")
  assert_eq(parts.length(), 2)
  assert_eq(parts[0], "SELECT 1")
  assert_eq(parts[1], "SELECT 2")
}

///|
test "comments and dollar quotes hide semicolons" {
  let sql = "SELECT 1 -- a; comment\n; DO $$ BEGIN PERFORM 1; END $$;"
  let parts = split_statements(sql)
  assert_eq(parts.length(), 2)
  assert_eq(parts[1], "DO $$ BEGIN PERFORM 1; END $$")
}

///|
test "an escaped quote keeps the string open" {
  let parts = split_statements("SELECT 'it''s; fine'; SELECT 2")
  assert_eq(parts.length(), 2)
  assert_eq(parts[0], "SELECT 'it''s; fine'")
}

///|
test "a positional parameter is not a dollar quote" {
  let parts = split_statements("SELECT $1; SELECT $2")
  assert_eq(parts.length(), 2)
}
