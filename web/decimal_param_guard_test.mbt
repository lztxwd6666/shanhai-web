///|
async test "decimal route parameter guard preserves ordinary captures" {
  let decimal : &Guard = DecimalParamGuard("id")
  let app = App::new()
    .try_get(
      "/reports/{id}",
      req => Response::text(req.param("id").unwrap_or("missing")),
      guards=[decimal],
    )
    .try_get("/reports/latest", _ => Response::text("latest"))
    .try_get("/archives/{year}", _ => Response::text("archive"), guards=[
      decimal,
    ])
  for
    (target, status, text) in [
      ("/reports/007", 200, Some("007")),
      ("/reports/12345678901234567890", 200, Some("12345678901234567890")),
      ("/reports/latest", 200, Some("latest")),
      ("/reports/draft", 404, None),
      ("/archives/2026", 404, None),
    ] {
    let req = Request::new(
      @http.Request::new(
        verb=Get,
        target~,
        version=Http11,
        headers=@http.Headers::new(),
        body=b"",
      ),
      [],
    )
    let response = app.handle(req).inner()
    assert_eq(response.status().code, status)
    if text is Some(expected) {
      assert_eq(response.body().bytes_of(), @utf8.encode(expected))
    }
  }
}
