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
