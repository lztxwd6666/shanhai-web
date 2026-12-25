///|
#derive(@json.ToJson)
struct CatalogSelection {
  limit : Int32
  available : Bool
}

///|
#derive(@json.ToJson)
struct ReservationQuote {
  quantity : Int32
  gift_wrap : Bool
  total_cents : Int32
}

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
  let edition = "/catalog/items/{slug:\\w+}"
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
    .try_get(edition, req => {
      let page = @template.Template::new([
        @template.Piece::Text("<main><h1>Catalog edition "),
        @template.Piece::Value(req.param("slug").unwrap_or("")),
        @template.Piece::Text("</h1></main>"),
      ])
      @web.Response::html(page.render())
    })
    .name_route("catalog_edition", @http.Get, edition)
    .try_get("/catalog/items/new", _ => {
      @web.Response::html("<main><h1>New catalog item</h1></main>")
    })
  let href = @template.safe_url_href(
    app.url_for_with_tail("shelf", params=Map([("section", "new books")]), tail=[
      "été", "Volume 1",
    ]),
  )
  let item_href = app.url_for("catalog_item", params=Map([("id", "0042")]))
  let edition_href = app.url_for(
    "catalog_edition",
    params=Map([("slug", "oak_2")]),
  )
  let summary_href = @template.safe_url_href(
    app.url_for("catalog_summary") + "?edition=summer%20%26%20winter&copy",
  )
  let page = @template.Template::new([
    @template.Piece::Text("<main><a href=\""),
    @template.Piece::Value(href),
    @template.Piece::Text("\">Browse featured volume</a> <a href=\""),
    @template.Piece::Value(item_href),
    @template.Piece::Text("\">View catalog item 0042</a> <a href=\""),
    @template.Piece::Value(edition_href),
    @template.Piece::Text("\">View catalog edition oak_2</a> <a href=\""),
    @template.Piece::Value(summary_href),
    @template.Piece::Text("\">Edition summary</a></main>"),
  ])
  app.try_get("/catalog/browse", _ => @web.Response::html(page.render()))
}

///|
fn search_form(query : String) -> @template.Template {
  @template.Template::new([
    @template.Piece::Text(
      "<form action=\"/catalog/search\" method=\"get\"><label>Title <input name=\"q\" value=\"",
    ),
    @template.Piece::Value(query),
    @template.Piece::Text("\"></label><button>Search</button></form>"),
  ])
}

///|
fn search_page(
  layout : @template.TemplateLayout,
  titles : Array[String],
  query : String,
) -> @web.Response raise {
  let matches = titles
    .filter(title => query.is_empty() || title.contains(query))
    .map(card)
  let results = if matches.is_empty() {
    literal("<p>No matching titles.</p>")
  } else {
    @template.Template::join(matches, separator=literal("<hr>"))
  }
  let page = layout.compose(
    slots=Map([
      ("title", literal("Search catalog")),
      ("body", @template.Template::concat([search_form(query), results])),
    ]),
  )
  @web.Response::html(page.render())
}

///|
fn comparison_select(
  label : String,
  titles : Array[String],
) -> @template.Template {
  let options = titles.map(title => {
    @template.Template::new([
      @template.Piece::Text("<option value=\""),
      @template.Piece::Value(title),
      @template.Piece::Text("\">"),
      @template.Piece::Value(title),
      @template.Piece::Text("</option>"),
    ])
  })
  @template.Template::concat([
    @template.Template::new([
      @template.Piece::Text("<label>"),
      @template.Piece::Value(label),
      @template.Piece::Text(" <select name=\"item\">"),
    ]),
    @template.Template::concat(options),
    literal("</select></label>"),
  ])
}

///|
fn comparison_form(titles : Array[String]) -> @template.Template {
  @template.Template::concat([
    literal("<form action=\"/catalog/compare\" method=\"post\">"),
    comparison_select("First title", titles),
    comparison_select("Second title", titles),
    literal("<button>Compare</button></form>"),
  ])
}

///|
fn comparison_page(
  layout : @template.TemplateLayout,
  body : @template.Template,
) -> @web.Response raise {
  let page = layout.compose(
    slots=Map([("title", literal("Compare catalog titles")), ("body", body)]),
  )
  @web.Response::html(page.render())
}

///|
fn validate_comparison(
  items : Array[String],
  titles : Array[String],
) -> Unit raise {
  guard items.length() == 2 && items.all(title => titles.contains(title)) else {
    raise @web.HttpError::BadRequest("choose two catalog titles")
  }
}

///|
fn with_comparison(
  app : @web.App,
  layout : @template.TemplateLayout,
  titles : Array[String],
) -> @web.App {
  app
  .try_get("/catalog/compare", req => {
    let items = req.query().get_all("item")
    if items.is_empty() {
      return comparison_page(layout, comparison_form(titles))
    }
    validate_comparison(items, titles)
    comparison_page(
      layout,
      @template.Template::join(items.map(card), separator=literal("<hr>")),
    )
  })
  .try_post(
    "/catalog/compare",
    req => {
      let items = req.form().get_all("item")
      validate_comparison(items, titles)
      let query = @http.Query::from_pairs(items.map(item => ("item", item)))
      @web.Response::see_other("/catalog/compare?" + query.to_string())
    },
    body_limit=1024L,
  )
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
  let titles = ["Café & Tea", "Field Notes"]
  let featured = card(titles[0])
  let index = layout.compose(
    slots=Map([
      (
        "body",
        @template.Template::join(titles.map(card), separator=literal("<hr>")),
      ),
    ]),
  )
  let specials = layout.compose(
    slots=Map([("title", literal("Specials")), ("body", featured)]),
  )
  let preview = @web.representations([
    (
      "text/html",
      _ => {
        @web.Response::html(index.render())
        .header("ETag", "\"catalog-html-書架-v1\"")
        .header("Last-Modified", "Sat, 19 Dec 2026 12:00:00 GMT")
      },
    ),
    (
      "text/plain",
      _ => {
        @web.Response::text("Catalog: Café & Tea, Field Notes").header(
          "ETag", "\"catalog-text-v1\"",
        )
      },
    ),
  ])
  let app = @web.App::new()
    .with_trailing_slash_redirect()
    .try_get("/catalog", _ => @web.Response::html(index.render()))
    .try_get("/catalog/stream", _ => {
      @web.Response::stream(async fn(sink) {
        let chunks = index.render_chunks()
        while chunks.next() is Some(chunk) {
          @web.BodySink::write(sink, chunk)
        }
      }).header("Content-Type", "text/html; charset=utf-8")
    })
    .try_get("/catalog/specials", req => {
      @web.Response::html(specials.render())
      .header("Last-Modified", "Sat, 19 Dec 2026 12:00:00 GMT")
      .header("Cache-Control", "public, max-age=0")
      .revalidate_freshness(req)
    })
    .try_get("/catalog/search", req => {
      let query = req.query().get("q").unwrap_or("")
      search_page(layout, titles, query)
    })
    .try_get("/catalog/preview", req => preview(req).revalidate_freshness(req))
    .try_get("/catalog/receipt", receipt_preview())
    .try_get("/catalog/selection", req => {
      let limit : Int32 = req.query_typed("limit")
      let available : Bool = req.query_typed("available")
      guard limit >= 1 && limit <= 20 else {
        raise @web.HttpError::BadRequest("limit must be between 1 and 20")
      }
      let receipt : CatalogSelection = { limit, available, }
      @web.Response::json(receipt)
    })
    .try_post(
      "/catalog/reservations/quote",
      req => {
        let quantity : Int32 = req.form_typed("quantity")
        let gift_wrap : Bool = req.form_typed("gift_wrap")
        guard quantity >= 1 && quantity <= 20 else {
          raise @web.HttpError::BadRequest("quantity must be between 1 and 20")
        }
        let total_cents = quantity * 1800 + (if gift_wrap { 250 } else { 0 })
        let quote : ReservationQuote = { quantity, gift_wrap, total_cents, }
        @web.Response::json(quote)
      },
      body_limit=256L,
    )
    .try_get("/catalog/summary", req => {
      let edition = req.query().get("edition").unwrap_or("current")
      @web.Response::text("Catalog edition: " + edition)
    })
    .name_route("catalog_summary", @http.Get, "/catalog/summary")
  with_suggestions(
    with_archive_routes(with_browse(with_comparison(app, layout, titles))),
  )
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
