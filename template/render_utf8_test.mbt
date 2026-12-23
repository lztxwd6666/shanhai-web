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

///|
test "template chunks preserve ordered escaping and canonical bytes" {
  let page = Template::concat([
    Template::new([Piece::Text("<a href=\"/catalog?title=")]),
    Template::new([
      Piece::ValueIn(Context::Url, "Café & 東京"),
      Piece::Text("\">"),
      Piece::Text(""),
      Piece::Value("Café 🚀 & 東京"),
      Piece::Trusted("</a>"),
    ]),
  ])
  let chunks = page.render_chunks()
  assert_eq(chunks.next(), Some(b"<a href=\"/catalog?title="))
  let joined = @buffer.Buffer()
  joined.write_bytesview(b"<a href=\"/catalog?title=")
  let mut count = 1
  while chunks.next() is Some(chunk) {
    assert_false(chunk.is_empty())
    joined.write_bytesview(chunk)
    count += 1
  }
  assert_eq(count, 5)
  assert_eq(joined.to_bytes(), page.render_utf8())
  assert_eq(Template::new([]).render_chunks().next(), None)
}

///|
test "captured template chunks stay stable when the original pieces change" {
  let page = Template::new([
    Piece::Text("<p>"),
    Piece::Value("Café & Tea"),
    Piece::Text("</p>"),
  ])
  let chunks = page.render_chunks()
  assert_eq(chunks.next(), Some(b"<p>"))
  page.pieces[1] = Piece::Value("Field Notes")
  assert_eq(chunks.next(), Some(@utf8.encode("Café &amp; Tea")))
  page.pieces.clear()
  assert_eq(chunks.next(), Some(b"</p>"))
  assert_eq(chunks.next(), None)
}
