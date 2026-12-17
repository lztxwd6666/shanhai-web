///|
async test "representation handler runs only the selected response policy and adds Vary" {
  let calls : Array[String] = []
  let configured : Array[(String, Handler)] = [
    (
      "application/json",
      _ => {
        calls.push("json")
        Response::json("report").vary("*")
      },
    ),
    (
      "text/html",
      _ => {
        calls.push("html")
        Response::html("<p>Report</p>").status(202).vary("Accept-Language")
      },
    ),
  ]
  let report = representations(configured)
  let with_fallback = representations(configured, fallback=_ => {
    calls.push("fallback")
    Response::text("choose a report format").status(400).vary("Origin")
  })
  configured.clear()
  let app = App::new()
    .try_get("/report", report)
    .try_get("/custom", with_fallback)
  for
    (target, offer, status, vary, content_type) in [
      (
        "/report",
        "text/html",
        202,
        "Accept-Language, Accept",
        Some("text/html; charset=utf-8"),
      ),
      ("/report", "application/json", 200, "*", Some("application/json")),
      ("/report", "image/png", 406, "Accept", None),
      ("/custom", "image/png", 400, "Origin, Accept", None),
    ] {
    let headers = @http.Headers::new()
    headers.add("Accept", offer)
    let req = Request::new(
      @http.Request::new(verb=Get, target~, version=Http11, headers~, body=b""),
      [],
    )
    let response = app.handle(req).inner()
    assert_eq(response.status().code, status)
    assert_eq(response.headers().get("Vary"), Some(vary))
    if content_type is Some(expected) {
      assert_eq(response.headers().get("Content-Type"), Some(expected))
    }
  }
  assert_eq(calls, ["html", "json", "fallback"])
}

///|
test "duplicate representation offers are reported at configuration time" {
  let respond : Handler = _ => Response::html("report")
  let duplicate = try {
    ignore(representations([("text/html", respond), ("TEXT/HTML", respond)]))
    false
  } catch {
    RepresentationError::DuplicateOffer("TEXT/HTML") => true
    err => raise err
  }
  assert_true(duplicate)
}
