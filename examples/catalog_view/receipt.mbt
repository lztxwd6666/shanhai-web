///|
fn receipt_preview() -> @web.Handler raise {
  @web.representations([
    (
      "text/html",
      _ => @web.Response::html("<main><h1>Catalog receipt preview</h1></main>"),
    ),
    (
      "text/plain",
      req => {
        let edition = req.query().get("edition").unwrap_or("")
        guard edition == "spring" else {
          raise @web.HttpError::NotFound("Catalog receipt not available")
        }
        @web.Response::text("Catalog receipt: spring")
      },
    ),
  ])
}
