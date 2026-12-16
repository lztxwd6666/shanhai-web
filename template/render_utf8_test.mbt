///|
test "render UTF-8 preserves markup, non-ASCII text and inline escaping" {
  let page = Template::new([
    Piece::Text("<a href=\"/q?name="),
    Piece::ValueIn(Context::Url, "é🚀"),
    Piece::Text("\">"),
    Piece::Value("Café 🚀 & 東京"),
    Piece::Trusted("</a>"),
  ])
  let expected = b"<a href=\"/q?name=%C3%A9%F0%9F%9A%80\">Caf\xc3\xa9 \xf0\x9f\x9a\x80 &amp; \xe6\x9d\xb1\xe4\xba\xac</a>"
  assert_eq(page.render_utf8(), expected)
  assert_eq(@utf8.decode(page.render_utf8()), page.render())
  assert_eq(Template::new([]).render_utf8(), b"")
}

///|
test "render UTF-8 follows existing lossy rendering for unpaired UTF-16" {
  let invalid = String::from_array([
    (0xD800).unsafe_to_char(),
    'A',
    (0xDC00).unsafe_to_char(),
  ])
  let page = Template::new([
    Piece::Text(invalid),
    Piece::Value(invalid),
    Piece::Trusted(invalid),
  ])
  assert_eq(page.render_utf8(), @utf8.encode(page.render()))
  assert_eq(@utf8.decode(page.render_utf8()), page.render())
}
