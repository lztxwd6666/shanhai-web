///|
/// Keep the business validation contract independent of translated feedback.
fn with_suggestions(app : @web.App) -> @web.App raise {
  let catalog = @i18n.Catalog::new(default="en", locales=[
    ("en", [("title.length", "Enter a title between 1 and 120 characters.")]),
    ("fr", [("title.length", "Saisissez un titre de 1 à 120 caractères.")]),
  ])
  let preview_contract = @validation.JsonObjectContract::new(
    [
      { name: "title", kind: String, required: false, },
      { name: "tag", kind: Array, required: false, },
    ],
    rules=Map([
      (
        "tag",
        @validation.JsonFieldRule::Array(
          @validation.JsonArrayRule::new(
            min=1,
            max=4,
            items=@validation.JsonFieldRule::Kind(String),
          ),
        ),
      ),
    ]),
  )
  let suggestions = app.group("/catalog/suggestions", layers=[
    @i18n.layer(catalog),
  ])
  suggestions
  .try_post(
    "/submit",
    req => {
      let title = req.form().get("title").unwrap_or("").trim().to_owned()
      if @validation.string_length(["title"], title, min=1, max=120)
        is Some(error) {
        let locale = catalog.locale_of(req)
        return @web.Response::json(
          @validation.errors_to_json([error], message=_ => {
            catalog.message(locale, "title.length")
          }),
        ).status(422)
      }
      @web.Response::json({ "status": "received", "title": title })
    },
    body_limit=1024L,
  )
  .try_post(
    "/preview",
    req => {
      let form = req.validate_form_stream(preview_contract, limit=512L)
      let title = match @validation.json_at(["title"], form) {
        Some(@json.String(value)) => value.trim().to_owned()
        _ => ""
      }
      if @validation.string_length(["title"], title, min=1, max=120)
        is Some(error) {
        return @web.Response::json(@validation.errors_to_json([error])).status(
          422,
        )
      }
      let receipt : Json = match @validation.json_at(["tag"], form) {
        Some(tags) => { "status": "previewed", "title": title, "tags": tags }
        None => { "status": "previewed", "title": title }
      }
      @web.Response::json(receipt)
    },
    body_limit=512L,
    streaming=true,
  )
  .done()
}
