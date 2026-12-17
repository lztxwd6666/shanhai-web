///|
test "nested layout composition keeps same-named slots scoped to their layout" {
  let inner = TemplateLayout::new([
    LayoutPart::Fragment(Template::new([Piece::Text("<aside>")])),
    LayoutPart::Slot("body", Template::new([Piece::Value("No updates")])),
    LayoutPart::Fragment(Template::new([Piece::Text("</aside>")])),
  ])
  let outer = TemplateLayout::new([
    LayoutPart::Fragment(Template::new([Piece::Text("<main>")])),
    LayoutPart::Slot("body", Template::new([Piece::Value("Home")])),
    LayoutPart::Fragment(Template::new([Piece::Text("</main>")])),
  ])
  let default_panel = inner.compose()
  let content = Template::new([Piece::Value("Maps & trails")])
  let updated_panel = inner.compose(slots=Map([("body", content)]))
  assert_eq(
    outer.compose(slots=Map([("body", default_panel)])).render(),
    "<main><aside>No updates</aside></main>",
  )
  assert_eq(
    outer.compose(slots=Map([("body", updated_panel)])).render(),
    "<main><aside>Maps &amp; trails</aside></main>",
  )
  assert_eq(outer.compose().render(), "<main>Home</main>")
  assert_eq(inner.compose().render(), "<aside>No updates</aside>")
}
