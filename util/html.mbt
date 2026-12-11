///|
/// HTML text escaping: the five characters that end a text node or an
/// attribute value.
///
/// `template` applies this rule to every `Piece::Value`, and `files` applies it
/// to the names in a directory listing. Two copies of an escaping rule drift:
/// a character missed in one copy leaves that path injectable, so the rule
/// lives here and both packages call it.
pub fn escape_html(s : StringView) -> String {
  let out = @buffer.Buffer()
  for c in s {
    match c {
      '<' => out.write_string_utf8("&lt;")
      '>' => out.write_string_utf8("&gt;")
      '&' => out.write_string_utf8("&amp;")
      '"' => out.write_string_utf8("&quot;")
      '\'' => out.write_string_utf8("&#39;")
      _ => out.write_char_utf8(c)
    }
  }
  @utf8.decode_lossy(out.to_bytes())
}

///|
test "escape_html covers the five characters" {
  assert_eq(
    escape_html("<a href='x'>&\"</a>"),
    "&lt;a href=&#39;x&#39;&gt;&amp;&quot;&lt;/a&gt;",
  )
  assert_eq(escape_html("plain"), "plain")
}
