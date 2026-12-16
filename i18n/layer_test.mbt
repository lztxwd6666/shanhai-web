///|
/// Blackbox tests for the negotiation layer: request-scoped locale, response
/// labels, and interaction with explicit overrides.

///|
fn lc_cat(
  default : String,
  locales : Array[(String, Array[(String, String)])],
) -> Catalog {
  Catalog::new(default~, locales~) catch {
    _ => abort("catalog construction failed")
  }
}

///|
fn lc_tag(text : String) -> LanguageTag {
  match LanguageTag::parse(text) {
    Some(tag) => tag
    None => abort("invalid tag in test: " + text)
  }
}

///|
fn lc_headers(pairs : Array[(String, String)]) -> @http.Headers {
  let headers = @http.Headers::new()
  for pair in pairs {
    let (name, value) = pair
    headers.add(name, value)
  }
  headers
}

///|
fn lc_request(
  verb : @http.Method,
  target : String,
  headers : @http.Headers,
) -> @web.Request {
  @web.Request::new(
    @http.Request::new(verb~, target~, version=@http.Http11, headers~, body=b""),
    [],
  )
}

///|
fn lc_app(catalog : Catalog, handler : @web.Handler) -> @web.App {
  let app = @web.App::new()
  let app = app.get("/known", handler) catch {
    _ => abort("route registration failed")
  }
  app.wrap(layer(catalog))
}

///|
fn lc_header(response : @web.Response, name : StringView) -> String? {
  response.inner().headers().get(name)
}

///|
fn lc_headers_of(response : @web.Response, name : StringView) -> Array[String] {
  response.inner().headers().get_all(name)
}

///|
async test "the layer records the negotiated locale before the handler" {
  let catalog = lc_cat("en", [("en", []), ("zh", [])])
  let seen = []
  let app = lc_app(catalog, req => {
    seen.push(catalog.locale_of(req).text())
    @web.Response::text("ok")
  })
  let response = app.handle(
    lc_request(
      @http.Get,
      "/known",
      lc_headers([("Accept-Language", "zh-CN, en;q=0.5")]),
    ),
  )
  assert_eq(seen, ["zh"])
  assert_eq(lc_header(response, "content-language"), Some("zh"))
}

///|
async test "the layer sets Content-Language and Vary" {
  let catalog = lc_cat("en", [("en", []), ("zh", [])])
  let app = lc_app(catalog, _ => @web.Response::text("ok"))
  let response = app.handle(
    lc_request(@http.Get, "/known", lc_headers([("Accept-Language", "zh")])),
  )
  assert_eq(lc_header(response, "content-language"), Some("zh"))
  assert_eq(lc_header(response, "vary"), Some("Accept-Language"))
}

///|
async test "no Accept-Language uses the default locale" {
  let catalog = lc_cat("en", [("en", []), ("zh", [])])
  let seen = []
  let app = lc_app(catalog, req => {
    seen.push(catalog.locale_of(req).text())
    @web.Response::text("ok")
  })
  let response = app.handle(lc_request(@http.Get, "/known", lc_headers([])))
  assert_eq(seen, ["en"])
  assert_eq(lc_header(response, "content-language"), Some("en"))
}

///|
async test "a handler-set Content-Language is preserved" {
  let catalog = lc_cat("en", [("en", []), ("ja", [])])
  let app = lc_app(catalog, _ => {
    @web.Response::text("ok").header("Content-Language", "ja")
  })
  let response = app.handle(
    lc_request(@http.Get, "/known", lc_headers([("Accept-Language", "en")])),
  )
  assert_eq(lc_header(response, "content-language"), Some("ja"))
}

///|
async test "an existing Vary token is not duplicated" {
  let catalog = lc_cat("en", [("en", []), ("zh", [])])
  let app = lc_app(catalog, _ => {
    @web.Response::text("ok").header("Vary", "Origin, Accept-Language")
  })
  let response = app.handle(
    lc_request(@http.Get, "/known", lc_headers([("Accept-Language", "zh")])),
  )
  assert_eq(lc_headers_of(response, "vary").length(), 1)
  assert_eq(lc_headers_of(response, "vary")[0], "Origin, Accept-Language")
}

///|
async test "an unrelated Vary field still gets Accept-Language" {
  let catalog = lc_cat("en", [("en", []), ("zh", [])])
  let app = lc_app(catalog, _ => {
    @web.Response::text("ok").header("Vary", "Origin")
  })
  let response = app.handle(
    lc_request(@http.Get, "/known", lc_headers([("Accept-Language", "zh")])),
  )
  let vary = lc_headers_of(response, "vary")
  assert_eq(vary, ["Origin, Accept-Language"])
}

///|
async test "a bodyless status gets Vary but no Content-Language" {
  let catalog = lc_cat("en", [("en", []), ("zh", [])])
  let app = lc_app(catalog, _ => @web.Response::no_content())
  let response = app.handle(
    lc_request(@http.Get, "/known", lc_headers([("Accept-Language", "zh")])),
  )
  assert_eq(response.inner().status().code, 204)
  assert_true(lc_header(response, "vary") is Some(_))
  assert_eq(lc_header(response, "content-language"), None)
}

///|
async test "a raised error still carries the layer headers" {
  let catalog = lc_cat("en", [("en", []), ("zh", [])])
  let app = lc_app(catalog, _ => raise @web.HttpError::NotFound("nope"))
  let response = app.handle(
    lc_request(@http.Get, "/known", lc_headers([("Accept-Language", "zh")])),
  )
  assert_eq(response.inner().status().code, 404)
  assert_eq(lc_header(response, "content-language"), Some("zh"))
  assert_eq(lc_header(response, "vary"), Some("Accept-Language"))
}

///|
async test "an explicit locale is not overwritten by negotiation" {
  let catalog = lc_cat("ja", [("ja", []), ("zh", [])])
  let ja = lc_tag("ja")
  let outer = @web.Layer::new("pref", (req, next) => {
    set_locale(req, ja)
    next.call_or_error(req)
  })
  let seen = []
  let app = @web.App::new()
  let app = app.get("/known", req => {
    seen.push(catalog.locale_of(req).text())
    @web.Response::text("ok")
  }) catch {
    _ => abort("route registration failed")
  }
  let app = app.wrap(outer).wrap(layer(catalog))
  let response = app.handle(
    lc_request(@http.Get, "/known", lc_headers([("Accept-Language", "zh")])),
  )
  assert_eq(seen, ["ja"])
  assert_eq(lc_header(response, "content-language"), Some("ja"))
}

///|
async test "a locale chosen inside the handler labels the response" {
  let catalog = lc_cat("ja", [("ja", []), ("zh", [])])
  let ja = lc_tag("ja")
  let app = lc_app(catalog, req => {
    set_locale(req, ja)
    @web.Response::text("ok")
  })
  let response = app.handle(
    lc_request(@http.Get, "/known", lc_headers([("Accept-Language", "zh")])),
  )
  assert_eq(lc_header(response, "content-language"), Some("ja"))
}

///|
async test "an unparseable saved locale records the negotiated fallback" {
  let catalog = lc_cat("ja", [("ja", []), ("zh", [])])
  let seen = []
  let app = lc_app(catalog, req => {
    seen.push((req.extensions().get(LOCALE_KEY), catalog.locale_of(req).text()))
    @web.Response::text("ok")
  })
  let req = lc_request(
    @http.Get,
    "/known",
    lc_headers([("Accept-Language", "zh")]),
  )
  // Simulate a stale preference saved in an underscore-delimited locale format.
  req.extensions().set(LOCALE_KEY, "en_US")
  let response = app.handle(req)
  assert_eq(seen, [(Some("zh"), "zh")])
  assert_eq(lc_header(response, "content-language"), Some("zh"))
}

///|
async test "duplicate Accept-Language fields are merged, not first-only" {
  let catalog = lc_cat("en", [("en", []), ("zh", [])])
  let seen = []
  let app = lc_app(catalog, req => {
    seen.push(catalog.locale_of(req).text())
    @web.Response::text("ok")
  })
  let headers = @http.Headers::new()
  headers.add("Accept-Language", "de")
  headers.add("Accept-Language", "zh")
  let req = lc_request(@http.Get, "/known", headers)
  // The framework accessor still returns only the first field…
  assert_eq(req.header("accept-language"), Some("de"))
  // …but negotiation sees the second one too.
  let response = app.handle(req)
  assert_eq(seen, ["zh"])
  assert_eq(lc_header(response, "content-language"), Some("zh"))
}

///|
async test "router-synthesized answers still carry the layer headers" {
  let catalog = lc_cat("en", [("en", []), ("zh", [])])
  let app = lc_app(catalog, _ => @web.Response::text("ok"))
  let headers = lc_headers([("Accept-Language", "zh")])
  let not_found = app.handle(lc_request(@http.Get, "/missing", headers))
  assert_eq(not_found.inner().status().code, 404)
  assert_eq(lc_header(not_found, "vary"), Some("Accept-Language"))
  assert_eq(lc_header(not_found, "content-language"), Some("zh"))
  let not_allowed = app.handle(lc_request(@http.Post, "/known", headers))
  assert_eq(not_allowed.inner().status().code, 405)
  assert_true(lc_header(not_allowed, "allow") is Some(_))
  assert_eq(lc_header(not_allowed, "content-language"), Some("zh"))
  let bad_request = app.handle(lc_request(@http.Get, "/a/%zz", headers))
  assert_eq(bad_request.inner().status().code, 400)
  assert_eq(lc_header(bad_request, "vary"), Some("Accept-Language"))
  assert_eq(lc_header(bad_request, "content-language"), Some("zh"))
}

///|
async test "interleaved requests keep their own locale" {
  let catalog = lc_cat("en", [("en", []), ("zh", [])])
  let seen = []
  let app = lc_app(catalog, req => {
    let before = catalog.locale_of(req).text()
    // Yield so a second request runs between the two reads.
    @async.pause()
    let after = catalog.locale_of(req).text()
    seen.push(before + ":" + after)
    @web.Response::text(after)
  })
  let responses = @async.all([
    async fn() {
      app.handle(
        lc_request(@http.Get, "/known", lc_headers([("Accept-Language", "zh")])),
      )
    },
    async fn() {
      app.handle(
        lc_request(@http.Get, "/known", lc_headers([("Accept-Language", "en")])),
      )
    },
  ])
  assert_eq(seen.length(), 2)
  let mut saw_zh = false
  let mut saw_en = false
  for record in seen {
    if record == "zh:zh" {
      saw_zh = true
    }
    if record == "en:en" {
      saw_en = true
    }
  }
  assert_true(saw_zh)
  assert_true(saw_en)
  assert_eq(lc_header(responses[0], "content-language"), Some("zh"))
  assert_eq(lc_header(responses[1], "content-language"), Some("en"))
}

///|
async test "a locale outside the catalog is returned as-is and falls back to the default chain" {
  let catalog = lc_cat("ja", [
    ("ja", [("hello", "こんにちは")]),
    ("zh", []),
  ])
  let en_us = lc_tag("en-US")
  let seen = []
  let app = lc_app(catalog, req => {
    set_locale(req, en_us)
    let locale = catalog.locale_of(req)
    let message = catalog.message(locale, "hello").unwrap_or("")
    seen.push(locale.text() + ":" + message)
    @web.Response::text("ok")
  })
  let response = app.handle(lc_request(@http.Get, "/known", lc_headers([])))
  assert_eq(seen, ["en-us:こんにちは"])
  assert_eq(lc_header(response, "content-language"), Some("en-us"))
}

///|
async test "locale selection preserves wildcard cache variation" {
  let catalog = lc_cat("en", [("en", [])])
  let app = lc_app(catalog, _ => @web.Response::text("ok").header("Vary", "*"))
  let response = app.handle(lc_request(@http.Get, "/known", lc_headers([])))
  assert_eq(lc_headers_of(response, "vary"), ["*"])
}

///|
test "locale_of negotiates before the layer without changing request state" {
  let catalog = lc_cat("en", [("en", []), ("zh", [])])
  let request = lc_request(
    @http.Get,
    "/known",
    lc_headers([
      ("Accept-Language", "en;q=0.4"),
      ("Accept-Language", "zh;q=0.9"),
    ]),
  )
  assert_eq(catalog.locale_of(request).text(), "zh")
  assert_eq(request.extensions().get(LOCALE_KEY), None)
}

///|
async test "a later refusal can select the parent of an exact catalog match" {
  let catalog = lc_cat("en", [("en", []), ("fr-CA", []), ("fr", [])])
  let app = lc_app(catalog, req => {
    @web.Response::text(catalog.locale_of(req).text())
  })
  let headers = lc_headers([
    ("Accept-Language", "FR-ca, en;q=0.8"),
    ("Accept-Language", "fr-ca;q=0"),
  ])
  let response = app.handle(lc_request(@http.Get, "/known", headers))
  assert_eq(lc_header(response, "content-language"), Some("fr"))
  assert_eq(response.inner().wire_body(@http.Get), b"fr")
}

///|
async test "ordered language fallbacks honor the default and later refusals" {
  let catalog = lc_cat("de", [
    ("en", []),
    ("fr-CA", []),
    ("fr-CH", []),
    ("fr-FR", []),
    ("de", []),
  ])
  let app = lc_app(catalog, req => {
    @web.Response::text(catalog.locale_of(req).text())
  })
  for
    (preferences, refusal, expected) in [
      ("*, en;q=0.5", "", "de"),
      ("*, en;q=0.5", "de;q=0, fr-CA;q=0", "fr-ch"),
      ("fr, en;q=0.5", "fr-CA;q=0", "fr-ch"),
      ("*, fr;q=0.8, en;q=0.5", "de;q=0", "fr-ca"),
    ] {
    let headers = lc_headers([
      ("Accept-Language", preferences),
      ("Accept-Language", refusal),
    ])
    let response = app.handle(lc_request(@http.Get, "/known", headers))
    assert_eq(lc_header(response, "content-language"), Some(expected))
  }
}
