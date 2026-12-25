///|
fn with_archive_routes(app : @web.App) -> @web.App raise {
  let year_pattern = "/catalog/collections/{section}/archive/{year:\\d+}"
  guard @web.DecimalParamGuard::for_pattern(year_pattern, "year") is Some(year) else {
    raise Failure("expected a single archive year capture")
  }
  app
  .try_get("/catalog/collections/{section}/archive/2027", req => {
    @web.Response::text(
      "Featured archive: " + req.param("section").unwrap_or("") + "/2027",
    )
  })
  .try_get(
    year_pattern,
    req => {
      @web.Response::text(
        "Archive: " +
        req.param("section").unwrap_or("") +
        "/" +
        req.param("year").unwrap_or(""),
      )
    },
    guards=[year],
  )
  .try_get("/catalog/collections/{section}/archive/overview", req => {
    @web.Response::text(
      "Archive overview: " + req.param("section").unwrap_or(""),
    )
  })
}
