///|
test "reusable template layout uses defaults and preserves inserted escaping" {
  let parts = [
    LayoutPart::Fragment(Template::new([Piece::Text("<main>")])),
    LayoutPart::Slot("body", Template::new([Piece::Value("Welcome")])),
    LayoutPart::Fragment(Template::new([Piece::Text("</main>")])),
  ]
  let layout = TemplateLayout::new(parts)
  parts.clear()
  assert_eq(layout.compose().render(), "<main>Welcome</main>")
  let body = Template::new([
    Piece::Text("<h1>"),
    Piece::Value("A & B"),
    Piece::Text("</h1>"),
  ])
  assert_eq(
    layout.compose(slots=Map([("body", body)])).render(),
    "<main><h1>A &amp; B</h1></main>",
  )
  assert_eq(layout.compose().render(), "<main>Welcome</main>")
}

///|
test "layout reports duplicate or unknown slot names" {
  let fragment = Template::new([Piece::Text("Welcome")])
  let duplicate = try {
    ignore(
      TemplateLayout::new([
        LayoutPart::Slot("body", fragment),
        LayoutPart::Slot("body", fragment),
      ]),
    )
    false
  } catch {
    LayoutError::DuplicateSlot("body") => true
    err => raise err
  }
  assert_true(duplicate)
  let layout = TemplateLayout::new([LayoutPart::Slot("body", fragment)])
  let unknown = try {
    ignore(layout.compose(slots=Map([("footer", fragment)])))
    false
  } catch {
    LayoutError::UnknownSlot("footer") => true
    err => raise err
  }
  assert_true(unknown)
}
