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
