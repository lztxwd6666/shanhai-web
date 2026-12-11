///|
/// Split a SQL script at top-level semicolons, respecting single- and
/// double-quoted strings, line and block comments, and PostgreSQL dollar
/// quoting.
///
/// The simple-query guard used to reject any semicolon in the statement body,
/// so `SELECT ';'` was refused even though it is one statement. The splitter
/// is also the honest primitive a migration runner needs.
///
/// Scanning happens over UTF-8 bytes: every delimiter this cares about is
/// ASCII, and copying bytes leaves non-ASCII text untouched.

///|
pub fn split_statements(sql : String) -> Array[String] {
  let bytes = @utf8.encode(sql)
  let n = bytes.length()
  let out = []
  let buf = @buffer.Buffer()
  let mut i = 0
  while i < n {
    let c = bytes[i]
    // Single-quoted string: '' is an escaped quote.
    if c == b'\'' {
      buf.write_byte(c)
      i = i + 1
      while i < n {
        let d = bytes[i]
        buf.write_byte(d)
        i = i + 1
        if d == b'\'' {
          if i < n && bytes[i] == b'\'' {
            buf.write_byte(bytes[i])
            i = i + 1
          } else {
            break
          }
        }
      }
      continue
    }
    // Double-quoted identifier: "" is an escaped quote.
    if c == b'"' {
      buf.write_byte(c)
      i = i + 1
      while i < n {
        let d = bytes[i]
        buf.write_byte(d)
        i = i + 1
        if d == b'"' {
          if i < n && bytes[i] == b'"' {
            buf.write_byte(bytes[i])
            i = i + 1
          } else {
            break
          }
        }
      }
      continue
    }
    // Line comment.
    if c == b'-' && i + 1 < n && bytes[i + 1] == b'-' {
      while i < n && bytes[i] != b'\n' {
        buf.write_byte(bytes[i])
        i = i + 1
      }
      continue
    }
    // Block comment, which PostgreSQL allows to nest.
    if c == b'/' && i + 1 < n && bytes[i + 1] == b'*' {
      let mut depth = 1
      buf.write_byte(bytes[i])
      buf.write_byte(bytes[i + 1])
      i = i + 2
      while i < n && depth > 0 {
        if i + 1 < n && bytes[i] == b'/' && bytes[i + 1] == b'*' {
          depth = depth + 1
          buf.write_byte(bytes[i])
          buf.write_byte(bytes[i + 1])
          i = i + 2
        } else if i + 1 < n && bytes[i] == b'*' && bytes[i + 1] == b'/' {
          depth = depth - 1
          buf.write_byte(bytes[i])
          buf.write_byte(bytes[i + 1])
          i = i + 2
        } else {
          buf.write_byte(bytes[i])
          i = i + 1
        }
      }
      continue
    }
    // Dollar-quoted string: $tag$ ... $tag$.
    if c == b'$' {
      match dollar_tag(bytes, i) {
        Some(tag) =>
          match find_bytes(bytes, i + tag.length(), tag) {
            Some(close) => {
              let end = close + tag.length()
              buf.write_bytesview(bytes[i:end])
              i = end
              continue
            }
            None => {
              // Unclosed: copy the rest; the server reports the syntax error
              // rather than the client inventing one.
              buf.write_bytesview(bytes[i:])
              i = n
              continue
            }
          }
        None => ()
      }
    }
    if c == b';' {
      let statement = @utf8.decode_lossy(buf.to_bytes()).trim().to_owned()
      if statement.length() > 0 {
        out.push(statement)
      }
      buf.reset()
      i = i + 1
      continue
    }
    buf.write_byte(c)
    i = i + 1
  }
  let tail = @utf8.decode_lossy(buf.to_bytes()).trim().to_owned()
  if tail.length() > 0 {
    out.push(tail)
  }
  out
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
