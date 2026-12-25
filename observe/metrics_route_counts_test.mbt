///|
async test "opt-in route counts group registered patterns without tracking misses" {
  for enabled in [false, true] {
    let registry = @observe.Registry::new()
    let layer = if enabled {
      @observe.metrics_with_route_counts(registry)
    } else {
      @observe.metrics(registry)
    }
    let app = @web.App::new()
      .wrap(layer)
      .group("/catalog")
      .get("/books/{isbn}", _ => @web.Response::text("book"))
      .get("/edition-\"deluxe\"", _ => @web.Response::text("edition"))
      .done()
    for
      (target, status) in [
        ("/catalog/books/9780141182803", 200),
        ("/catalog/books/9780141439518", 200),
        ("/catalog/edition-%22deluxe%22", 200),
        ("/missing-one", 404),
        ("/missing-two", 404),
      ] {
      let req = @web.Request::new(
        @http.Request::new(
          verb=@http.Get,
          target~,
          version=@http.Http11,
          headers=@http.Headers::new(),
          body=b"",
        ),
        [],
      )
      assert_eq(app.handle(req).inner().status().code, status)
    }
    let rendered = registry.render_prometheus()
    assert_true(
      rendered.contains(
        "shanhai_requests_total{method=\"GET\",status=\"2xx\"} 3\n",
      ),
    )
    assert_true(
      rendered.contains(
        "shanhai_requests_total{method=\"GET\",status=\"4xx\"} 2\n",
      ),
    )
    let routes = rendered
      .split("\n")
      .filter(line => line.has_prefix("shanhai_route_requests_total{"))
      .map(line => line.to_owned())
      .collect()
    if enabled {
      assert_eq(routes, [
        "shanhai_route_requests_total{route=\"/catalog/books/{isbn}\",status=\"2xx\"} 2",
        "shanhai_route_requests_total{route=\"/catalog/edition-\\\"deluxe\\\"\",status=\"2xx\"} 1",
      ])
    } else {
      assert_eq(routes, [])
    }
  }
}

///|
async test "dispatch request metrics use bounded method labels for registered extensions" {
  for route_counts in [false, true] {
    let registry = @observe.Registry::new()
    let layer = if route_counts {
      @observe.metrics_with_route_counts(registry)
    } else {
      @observe.metrics(registry)
    }
    let route = "/catalog/documents/{id}"
    let app = @web.App::new()
      .try_get(route, _ => @web.Response::text("document"))
      .try_route(@http.Method::Extension("PROPFIND"), route, _ => {
        @web.Response::text("metadata")
      })
      .wrap(layer)
    for
      (verb, expected) in [
        (@http.Method::Get, b"document"),
        (@http.Method::Extension("PROPFIND"), b"metadata"),
      ] {
      let req = @web.Request::new(
        @http.Request::new(
          verb~,
          target="/catalog/documents/7",
          version=@http.Http11,
          headers=@http.Headers::new(),
          body=b"",
        ),
        [],
      )
      let response = app.handle(req).inner()
      assert_eq(response.status().code, 200)
      assert_eq(response.body().bytes_of(), expected)
    }
    let text = registry.render_prometheus()
    assert_true(
      text.contains("shanhai_requests_total{method=\"GET\",status=\"2xx\"} 1\n"),
    )
    assert_true(
      text.contains(
        "shanhai_requests_total{method=\"OTHER\",status=\"2xx\"} 1\n",
      ),
    )
    assert_false(text.contains("method=\"PROPFIND\""))
    assert_eq(
      registry.counter_value(
        "shanhai_route_requests_total",
        labels="route=\"/catalog/documents/{id}\",status=\"2xx\"",
      ),
      if route_counts {
        2UL
      } else {
        0UL
      },
    )
  }
}
