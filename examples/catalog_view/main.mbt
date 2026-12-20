///|
fn literal(markup : String) -> @template.Template {
  @template.Template::new([@template.Piece::Text(markup)])
}

///|
fn card(label : String) -> @template.Template {
  @template.Template::new([
    @template.Piece::Text("<article>"),
    @template.Piece::Value(label),
    @template.Piece::Text("</article>"),
  ])
}

///|
fn catalog_app() -> @web.App raise {
  let layout = @template.TemplateLayout::new([
    @template.LayoutPart::Fragment(literal("<main><h1>")),
    @template.LayoutPart::Slot("title", literal("Catalog")),
    @template.LayoutPart::Fragment(literal("</h1>")),
    @template.LayoutPart::Slot("body", literal("")),
    @template.LayoutPart::Fragment(
      literal("<footer>Catalog demo</footer></main>"),
    ),
  ])
  let featured = card("Café & Tea")
  let index = layout.compose(
    slots=Map([
      (
        "body",
        @template.Template::join(
          [featured, card("Field Notes")],
          separator=literal("<hr>"),
        ),
      ),
    ]),
  )
  let specials = layout.compose(
    slots=Map([("title", literal("Specials")), ("body", featured)]),
  )
  let preview = @web.representations([
    ("text/html", _ => @web.Response::html(index.render())),
    (
      "text/plain",
      _ => @web.Response::text("Catalog: Café & Tea, Field Notes"),
    ),
  ])
  @web.App::new()
  .with_trailing_slash_redirect()
  .try_get("/catalog", _ => @web.Response::html(index.render()))
  .try_get("/catalog/specials", _ => @web.Response::html(specials.render()))
  .try_get("/catalog/preview", preview)
  .try_get("/catalog/summary", req => {
    let edition = req.query().get("edition").unwrap_or("current")
    @web.Response::text("Catalog edition: " + edition)
  })
}

///|
async fn main {
  try {
    let app = catalog_app()
    let config = @server.Config::from_env(base=@server.Config::new())
    @server.run_with(app, config~)
  } catch {
    err => {
      eprintln("catalog error: " + err.to_string())
      @env.exit(1)
    }
  }
}
