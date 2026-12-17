///|
test "templates retain their pieces when a caller reuses the list" {
  let pieces = [Piece::Text("<li>"), Piece::Value("Aiko"), Piece::Text("</li>")]
  let first = Template::new(pieces)
  pieces[1] = Piece::Value("Maya")
  let second = Template::new(pieces)
  assert_eq(first.render(), "<li>Aiko</li>")

  pieces.clear()
  assert_eq(first.render(), "<li>Aiko</li>")
  assert_eq(second.render(), "<li>Maya</li>")
}

///|
test "template fragments compose without turning markup into visible text" {
  let label = Template::new([
    Piece::Text("<strong>"),
    Piece::Value("R&D"),
    Piece::Text("</strong>"),
  ])
  let parts = [
    Template::new([Piece::Text("<p>")]),
    label,
    Template::new([Piece::Text("</p>")]),
  ]
  let view = Template::concat(parts)
  parts.clear()
  assert_eq(view.render(), "<p><strong>R&amp;D</strong></p>")
  assert_eq(label.render(), "<strong>R&amp;D</strong>")
  assert_eq(Template::concat([]).render(), "")
}

///|
test "composition keeps each piece's explicitly chosen context" {
  let link = Template::new([
    Piece::Text("<a href=\"/search?q="),
    Piece::ValueIn(Context::Url, "North Shore"),
    Piece::Text("\">Find</a>"),
  ])
  let view = Template::concat([
    Template::new([Piece::Text("<nav>")]),
    link,
    Template::new([Piece::Text("</nav>")]),
  ])
  assert_eq(
    view.render(),
    "<nav><a href=\"/search?q=North%20Shore\">Find</a></nav>",
  )
}

///|
test "joining partials inserts escaped separators only between fragments" {
  let divider = Template::new([Piece::Value(" & ")])
  let first = Template::new([
    Piece::Text("<b>"),
    Piece::Value("茶"),
    Piece::Text("</b>"),
  ])
  let fragments = [first, Template::new([Piece::Value("Café")])]
  let joined = Template::join(fragments, separator=divider)
  fragments.clear()
  assert_eq(joined.render(), "<b>茶</b> &amp; Café")
  assert_eq(Template::join([first], separator=divider).render(), "<b>茶</b>")
  assert_eq(Template::join([], separator=divider).render(), "")
}
