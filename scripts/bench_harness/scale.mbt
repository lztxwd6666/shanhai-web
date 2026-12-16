///|
/// A/B the old matcher against the new one at realistic route counts.
///
/// Every registered route is tried until one matches. For a request that hits a
/// late route, the old code allocated one `Array[StringView]` per attempt plus a
/// copy of the candidate list and an insertion sort; the new one allocates only
/// the capture list of the winning route.
fn scaling_main() -> Unit {
  println("-- resolver scaling (min of 3 runs, ns/op) --")
  for n in [10, 100, 500, 2000] {
    let patterns : Array[@router.Pattern] = []
    for i in 0..<n {
      patterns.push(compile("/static/\{i}"))
    }
    let dynamic = compile("/api/users/{id}")
    let path : StringView = "/api/users/42"
    let new_best = best_of(3, () => {
      for p in patterns {
        ignore(p.match_path(path))
      }
      ignore(dynamic.match_path(path))
    })
    let old_best = best_of(3, () => {
      let ident = fn(s : String) { Some(s) }
      for p in patterns {
        ignore(legacy_match_path(p, path, ident))
      }
      ignore(legacy_match_path(dynamic, path, ident))
    })
    println(
      "routes=\{n}: old=\{old_best} new=\{new_best} ratio=\{speedup(old_best, new_best)}",
    )
  }
}

///|
fn compile(source : String) -> @router.Pattern {
  @router.Pattern::compile(source) catch {
    _ => abort("bad pattern")
  }
}

///|
/// A zero timestamp delta means the clock could not resolve this sample,
/// not that a request took zero time. In particular, never divide by it.
fn speedup(old : Int64, current : Int64) -> String {
  if old <= 0L || current <= 0L {
    "n/a"
  } else {
    "\{old / current}x"
  }
}

///|
/// Aim for repeatable batches of at least five milliseconds.
/// Compare per-operation costs, since two samples may use different counts.
/// The ceiling also bounds work on a host whose clock fails to advance.
fn best_of(runs : Int32, body : () -> Unit) -> Int64 {
  let mut best = 0L
  let mut iterations = 2000
  for _ in 0..<runs {
    for _ in 0..<200 {
      body()
    }
    for ;; {
      let elapsed = elapsed_us(iterations, body)
      if next_sample_iterations(elapsed, iterations) is Some(next) {
        iterations = next
        continue
      }
      if sample_metrics(elapsed, iterations) is Some((ns, _)) &&
        (best == 0L || ns < best) {
        best = ns
      }
      break
    }
  }
  best
}

///|
/// The same A/B, but through `App::resolve` so the O(1) index is included.
fn index_scaling_main() -> Unit {
  println("-- app.resolve vs linear scan (min of 3 runs, ns/op) --")
  for n in [10, 100, 500, 2000] {
    let mut app = @web.App::new()
    for i in 0..<n {
      app = app.get("/static/\{i}", _ => @web.Response::text("ok")) catch {
        _ => app
      }
    }
    app = app.get("/api/users/{id}", _ => @web.Response::text("ok")) catch {
      _ => app
    }
    let inner = @http.parse_head(
      b"GET /api/users/42 HTTP/1.1\r\nHost: a\r\n\r\n",
      limits=@http.default_limits,
    ) catch {
      _ => @http.Parsed::Incomplete
    }
    match inner {
      @http.Parsed::Complete(req, _) => {
        let web_req = @web.Request::new(req, [])
        let new_best = best_of(3, () => {
          ignore(app.resolve(web_req, @http.Method::Get))
        })
        println("routes=\{n}: app.resolve=\{new_best}ns")
      }
      _ => ()
    }
  }
}
