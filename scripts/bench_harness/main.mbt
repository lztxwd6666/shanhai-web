///|
/// A tiny, dependency-free benchmark harness.
///
/// `moon bench` on the current toolchain does not run test-block benchmarks, so
/// this executable loops each case a fixed number of times and prints
/// nanoseconds per operation. It is deliberately simple: the goal is a number
/// that can be compared across commits, not a statistics suite.
fn measure(label : String, iterations : Int32, body : () -> Unit) -> Unit {
  // Warm up so the first allocation does not dominate.
  for _ in 0..<1000 {
    body()
  }
  let start = @env.now().reinterpret_as_int64()
  for _ in 0..<iterations {
    body()
  }
  let elapsed_ms = @env.now().reinterpret_as_int64() - start
  let ops = iterations.to_int64()
  if elapsed_ms <= 0 {
    println("\{label}: <1ms for \{ops} ops")
  } else {
    let ns_per_op = elapsed_ms * 1000000 / ops
    let ops_per_sec = ops * 1000 / elapsed_ms
    println("\{label}: \{ns_per_op} ns/op  (\{ops_per_sec} ops/s)")
  }
}

///|
let request_line : Bytes = b"GET /users/42/posts?page=2&limit=20 HTTP/1.1\r\nHost: example.com\r\nAccept: application/json\r\nContent-Type: application/json\r\nAuthorization: Bearer abcdef\r\nUser-Agent: bench/1.0\r\nAccept-Encoding: gzip, deflate\r\nConnection: keep-alive\r\n\r\n"

///|
fn main {
  println("== shanhai benchmarks ==")
  scaling_main()
  index_scaling_main()
  measure("http.parse_head", 20000, () => {
    let r = @http.parse_head(request_line, limits=@http.default_limits) catch {
      _ => @http.Parsed::Incomplete
    }
    ignore(r)
  })
  measure("http.header_lookup", 200000, () => {
    let h = @http.Headers::new()
    h.add("Content-Type", "application/json")
    h.add("Accept", "*/*")
    h.add("Host", "example.com")
    ignore(h.get("content-type"))
  })
  measure("http.chunked_decode", 50000, () => {
    let raw = b"5\r\nhello\r\n6\r\n world\r\n0\r\n\r\n"
    let r = @http.decode_chunked(raw, max_body=1024) catch {
      _ => @http.Chunked::Incomplete(b"", 0)
    }
    ignore(r)
  })
  let dynamic = @router.Pattern::compile("/users/{id}/posts/{rest:*}") catch {
    _ => return
  }
  measure("router.match_dynamic", 100000, () => {
    ignore(dynamic.match_path("/users/42/posts/2026/12"))
  })
  let fixed = @router.Pattern::compile("/api/v1/health") catch { _ => return }
  measure("router.match_static", 200000, () => {
    ignore(fixed.match_path("/api/v1/health"))
  })
  measure("http.format_date", 50000, () => {
    ignore(@http.format_http_date(1764979200L))
  })
  // End-to-end routing over a realistic table: two dozen static routes ahead of
  // the dynamic one. The old resolver scanned all of them twice per request.
  let mut app = @web.App::new()
  let patterns = [
    "/", "/health", "/metrics", "/api/v1/users", "/api/v1/users/me", "/api/v1/posts",
    "/api/v1/posts/latest", "/api/v1/comments", "/api/v1/tags", "/api/v1/search",
    "/api/v1/feed", "/api/v1/notifications", "/api/v1/settings", "/api/v1/admin",
    "/api/v1/admin/stats", "/api/v1/admin/users", "/static/app.css", "/static/app.js",
    "/favicon.ico",
  ]
  for p in patterns {
    app = app.get(p, _ => @web.Response::text("ok")) catch { _ => app }
  }
  app = app.get("/api/v1/users/{id}/posts", _ => @web.Response::text("ok")) catch {
    _ => app
  }
  let lookup = @http.parse_head(
    b"GET /api/v1/users/42/posts HTTP/1.1\r\nHost: a\r\n\r\n",
    limits=@http.default_limits,
  ) catch {
    _ => @http.Parsed::Incomplete
  }
  match lookup {
    @http.Parsed::Complete(req, _) => {
      let web_req = @web.Request::new(req, [])
      measure("web.resolve_dynamic_24_routes", 50000, () => {
        ignore(app.resolve(web_req, @http.Method::Get))
      })
    }
    _ => ()
  }
}
