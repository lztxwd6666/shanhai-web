///|
fn with_archive_routes(app : @web.App) -> @web.App {
  app
  .try_get("/catalog/collections/{section}/archive/2027", req => {
    @web.Response::text(
      "Featured archive: " + req.param("section").unwrap_or("") + "/2027",
    )
  })
  .try_get("/catalog/collections/{section}/archive/{year:\\d+}", req => {
    @web.Response::text(
      "Archive: " +
      req.param("section").unwrap_or("") +
      "/" +
      req.param("year").unwrap_or(""),
    )
  })
  .try_get("/catalog/collections/{section}/archive/overview", req => {
    @web.Response::text(
      "Archive overview: " + req.param("section").unwrap_or(""),
    )
  })
}
