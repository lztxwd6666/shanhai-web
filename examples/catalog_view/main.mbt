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
fn with_browse(app : @web.App) -> @web.App raise {
  let path = "/catalog/shelves/{section}/{item:*}"
  let detail = "/catalog/items/{id:\\d+}"
  let app = app
    .try_get(path, req => {
      let section = req.param("section").unwrap_or("")
      let item = req.param("item").unwrap_or("")
      @web.Response::text("Shelf: " + section + "; Item: " + item)
    })
    .name_route_with_tail("shelf", @http.Get, path)
    .try_get(detail, req => {
      let page = @template.Template::new([
        @template.Piece::Text("<main><h1>Catalog item "),
        @template.Piece::Value(req.param("id").unwrap_or("")),
        @template.Piece::Text("</h1></main>"),
      ])
      @web.Response::html(page.render())
    })
    .name_route("catalog_item", @http.Get, detail)
    .try_get("/catalog/items/new", _ => {
      @web.Response::html("<main><h1>New catalog item</h1></main>")
    })
  let href = app.url_for_with_tail(
    "shelf",
    params=Map([("section", "new books")]),
    tail=["été", "Volume 1"],
  )
  let item_href = app.url_for("catalog_item", params=Map([("id", "42")]))
  let page = @template.Template::new([
    @template.Piece::Text("<main><a href=\""),
    @template.Piece::Value(href),
    @template.Piece::Text("\">Browse featured volume</a> <a href=\""),
    @template.Piece::Value(item_href),
    @template.Piece::Text("\">View catalog item 42</a></main>"),
  ])
  app.try_get("/catalog/browse", _ => @web.Response::html(page.render()))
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
  let app = @web.App::new()
    .with_trailing_slash_redirect()
    .try_get("/catalog", _ => @web.Response::html(index.render()))
    .try_get("/catalog/specials", _ => @web.Response::html(specials.render()))
    .try_get("/catalog/preview", preview)
    .try_get("/catalog/summary", req => {
      let edition = req.query().get("edition").unwrap_or("current")
      @web.Response::text("Catalog edition: " + edition)
    })
  with_browse(app)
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
