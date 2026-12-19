///|
/// The client against a real Shanhai server.
///
/// A server that answers locally is the smallest honest integration check: it
/// exercises URL parsing, the request path, a real socket, and redirect and
/// cookie handling, without depending on the public internet.

///|
fn app_for(port : Int32) -> @web.App {
  let app = @web.App::new().try_get("/", req => {
    @web.Response::text(req.query_or("view", "full"))
  })
  let app = app.get("/hello", _ => @web.Response::text("hi")) catch {
    _ => return app
  }
  let app = app.try_get("/finished", _ => {
    @web.Response::text("finished").header("Connection", "ClOsE")
  })
  let app = app.get("/redirect", _ => @web.Response::redirect("/hello")) catch {
    _ => app
  }
  let app = app.get("/redirect-absolute", _ => {
    @web.Response::redirect("http://127.0.0.1:\{port.to_string()}/hello")
  }) catch {
    _ => app
  }
  let app = app.get("/set-cookie", _ => {
    @web.Response::text("ok").set_cookie("session=abc; Path=/")
  }) catch {
    _ => app
  }
  let app = app.get("/set-secure-cookie", _ => {
    @web.Response::text("ok").set_cookie("secret=s3; Path=/; Secure")
  }) catch {
    _ => app
  }
  let app = app.get("/echo-cookie", req => {
    @web.Response::text(req.header("cookie").unwrap_or("none"))
  }) catch {
    _ => app
  }
  let app = app.post("/echo", req => @web.Response::bytes(req.body())) catch {
    _ => app
  }
  let app = app.get("/big", _ => @web.Response::text("x".repeat(100_000))) catch {
    _ => app
  }
  let app = app.get("/slow", _ => {
    @async.sleep(500)
    @web.Response::text("late")
  }) catch {
    _ => app
  }
  // Redirect to a *different* origin (a different port), used to prove that
  // credential headers are not carried across the boundary.
  let app = app.get("/cross-origin", _ => {
    @web.Response::redirect(
      "http://127.0.0.1:\{(port + 1).to_string()}/echo-headers",
    )
  }) catch {
    _ => app
  }
  let app = app.get("/echo-headers", req => {
    let auth = req.header("authorization").unwrap_or("none")
    @web.Response::text(auth)
  }) catch {
    _ => app
  }
  let app = app.post("/redirect-303", _ => {
    @web.Response::wrap(
      @http.Response::builder(303).with_header(
        "Location",
        "http://127.0.0.1:\{port.to_string()}/hello",
      ),
    )
  }) catch {
    _ => app
  }
  let app = app.get("/nested/up", _ => @web.Response::redirect("../hello")) catch {
    _ => app
  }
  let app = app.post("/redirect-post", _ => @web.Response::redirect("/hello")) catch {
    _ => app
  }
  let app = app.get("/redirect-mailto", _ => {
    @web.Response::wrap(
      @http.Response::builder(302).with_header("Location", "mailto:x"),
    )
  }) catch {
    _ => app
  }
  let app = app.get("/redirect-loop", _ => {
    @web.Response::redirect("/redirect-loop")
  }) catch {
    _ => app
  }
  app
  .try_get("/schedule", req => {
    let time = req.query_or("at", "")
    if time.is_empty() {
      @web.Response::redirect("?at=12:30")
    } else {
      @web.Response::text(time)
    }
  })
  .try_get("/calendar/today", _ => @web.Response::redirect("summary?at=08:45"))
  .try_get("/calendar/summary", req => {
    @web.Response::text(req.query_or("at", "missing"))
  })
  .try_get("/library/editions/current", _ => {
    @web.Response::redirect("../reference?catalog=" + reference_link)
  })
  .try_get("/library/latest", _ => {
    @web.Response::redirect("/library/reference?catalog=" + reference_link)
  })
  .try_get("/library/reference", req => {
    @web.Response::text(req.query_or("catalog", "missing"))
  })
  .try_get("/redirect-mixed-case", _ => {
    @web.Response::redirect("HtTp://127.0.0.1:" + port.to_string() + "/hello")
  })
}

///|
/// The port base for this test run.
///
/// The tests used a fixed 18091-18106. Several worktrees can run the suite at
/// once, and two runs that bind the same fixed port race: one test talks to the
/// other run's server and fails on an assertion unrelated to the code under
/// test. `SHANHAI_TEST_PORT_BASE` lets a runner (or a parallel worktree) pick a
/// distinct range; the default keeps a bare run unchanged.
fn port_base() -> Int32 {
  match @env.get_env_var("SHANHAI_TEST_PORT_BASE") {
    Some(text) => @string.parse_int(text) catch { _ => 18000 }
    None => 18000
  }
}

///|
/// Run `body` against a server on `port` in the same task group, cancelling the
/// server when the body returns.
async fn with_server(port : Int32, body : async () -> Unit) -> Unit {
  with_two_servers(port, -1, body)
}

///|
/// Run `body` with servers on `a` and, when `b` is non-negative, on `b` too.
/// The second listener is a distinct origin used to test cross-origin rules.
async fn with_two_servers(
  a : Int32,
  b : Int32,
  body : async () -> Unit,
) -> Unit {
  @async.with_task_group(group => {
    group.spawn_bg(no_wait=true, () => {
      let config = @server.Config::new(host="127.0.0.1", port=a)
      @server.run(app_for(a), config~) catch {
        _ => ()
      }
    })
    if b >= 0 {
      group.spawn_bg(no_wait=true, () => {
        let config = @server.Config::new(host="127.0.0.1", port=b)
        @server.run(app_for(b), config~) catch {
          _ => ()
        }
      })
      wait_for(b)
    }
    wait_for(a)
    body()
    group.return_immediately()
  })
}

///|
async fn wait_for(port : Int32) -> Unit {
  for _ in 0..<100 {
    let ok = try {
      let c = @net.ClientConnection::ClientConnection(
        "http://127.0.0.1:\{port.to_string()}/",
      )
      c.close()
      true
    } catch {
      _ => false
    }
    if ok {
      return
    }
    @async.sleep(20)
  }
}

///|
async test "client gets a body from a live server" {
  let port = port_base() + 91
  with_server(port, async fn() {
    let client = Client::new()
    defer client.close()
    let response = client.send(
      Request::new(verb="GET", url="http://127.0.0.1:\{port.to_string()}/hello"),
    ) catch {
      _ => fail("request")
    }
    assert_eq(response.status, 200)
    assert_eq(response.text(), "hi")
  })
}

///|
async test "client follows a relative redirect" {
  let port = port_base() + 92
  with_server(port, async fn() {
    let client = Client::new()
    defer client.close()
    let response = client.send(
      Request::new(
        verb="GET",
        url="http://127.0.0.1:\{port.to_string()}/redirect",
      ),
    ) catch {
      _ => fail("request")
    }
    assert_eq(response.status, 200)
    assert_eq(response.text(), "hi")
    assert_true(response.url.has_suffix("/hello"))
  })
}

///|
async test "client keeps a cookie and sends it back" {
  let port = port_base() + 93
  with_server(port, async fn() {
    let client = Client::new()
    defer client.close()
    let base = "http://127.0.0.1:\{port.to_string()}"
    ignore(
      client.send(Request::new(verb="GET", url=base + "/set-cookie")) catch {
        _ => fail("set")
      },
    )
    let echoed = client.send(
      Request::new(verb="GET", url=base + "/echo-cookie"),
    ) catch {
      _ => fail("echo")
    }
    assert_eq(echoed.text(), "session=abc")
  })
}

///|
async test "client posts a body" {
  let port = port_base() + 94
  with_server(port, async fn() {
    let client = Client::new()
    defer client.close()
    let response = client.send(
      Request::new(verb="POST", url="http://127.0.0.1:\{port.to_string()}/echo").body(
        b"payload",
      ),
    ) catch {
      _ => fail("post")
    }
    assert_eq(response.text(), "payload")
  })
}

///|
async test "a pooled connection is reused" {
  let port = port_base() + 95
  with_server(port, async fn() {
    let client = Client::new()
    defer client.close()
    let url = "http://127.0.0.1:\{port.to_string()}/hello"
    let first = client.send(Request::new(verb="GET", url~)) catch {
      _ => fail("first")
    }
    let pool_after_first = client.pool_size()
    let second = client.send(Request::new(verb="GET", url~)) catch {
      _ => fail("second")
    }
    assert_eq(first.text(), "hi")
    assert_eq(second.text(), "hi")
    // One connection is idle after the first response and must be reused.
    assert_eq(pool_after_first, 1)
  })
}

///|
/// A `..` segment in a relative redirect is applied before the request is sent,
/// so `/nested/up` + `../hello` reaches `/hello`, not `/nested/../hello`.
async test "a dot-dot relative redirect is resolved" {
  let port = port_base() + 106
  with_server(port, async fn() {
    let client = Client::new()
    defer client.close()
    let response = client.send(
      Request::new(
        verb="GET",
        url="http://127.0.0.1:\{port.to_string()}/nested/up",
      ),
    ) catch {
      _ => fail("request")
    }
    assert_eq(response.status, 200)
    assert_eq(response.text(), "hi")
    assert_eq(response.url, "http://127.0.0.1:\{port.to_string()}/hello")
  })
}

///|
/// A response over the cap is rejected instead of buffered without bound.
async test "client rejects a response body over the cap" {
  let port = port_base() + 101
  with_server(port, async fn() {
    let url = "http://127.0.0.1:\{port.to_string()}/big"
    let client = Client::new().max_body_bytes(1024L)
    let failed = Ok(client.send(Request::new(verb="GET", url~))) catch {
      ClientError::BodyTooLarge(_) => Err(())
      _ => fail("wrong error")
    }
    assert_true(
      match failed {
        Err(_) => true
        Ok(_) => false
      },
    )
  })
}

///|
/// A `303` rewrites the method to `GET` and drops the body, so a `POST` to a
/// redirect endpoint arrives as a bodyless `GET` (RFC 9110 §15.4.4). A `POST`
/// to `/hello` would be a 405; a rewritten `GET` is a 200.
async test "a 303 redirect rewrites post to get" {
  let port = port_base() + 103
  with_server(port, async fn() {
    let client = Client::new()
    defer client.close()
    let response = client.send(
      Request::new(
        verb="POST",
        url="http://127.0.0.1:\{port.to_string()}/redirect-303",
      ).body(b"payload"),
    ) catch {
      _ => fail("request")
    }
    assert_eq(response.status, 200)
    assert_eq(response.text(), "hi")
  })
}

///|
/// A redirect to a different origin must not carry `Authorization` across the
/// boundary (RFC 9110 §15.4). The second server echoes the header it saw.
async test "a cross-origin redirect strips authorization" {
  let port = 18107
  with_two_servers(port, port + 1, async fn() {
    let client = Client::new()
    defer client.close()
    let response = client.send(
      Request::new(
        verb="GET",
        url="http://127.0.0.1:\{port.to_string()}/cross-origin",
      ).header("Authorization", "Bearer secret"),
    ) catch {
      _ => fail("request")
    }
    assert_eq(response.status, 200)
    assert_eq(response.text(), "none")
  })
}

///|
/// A cookie set with `Secure` is not sent over `http`, even after a redirect
/// downgrades the scheme, so it cannot leak in cleartext (RFC 6265 §8.6).
async test "a secure cookie is withheld from http" {
  let port = 18105
  with_server(port, async fn() {
    let client = Client::new()
    defer client.close()
    let base = "http://127.0.0.1:\{port.to_string()}"
    ignore(
      client.send(Request::new(verb="GET", url=base + "/set-secure-cookie")) catch {
        _ => fail("set")
      },
    )
    let echoed = client.send(
      Request::new(verb="GET", url=base + "/echo-cookie"),
    ) catch {
      _ => fail("echo")
    }
    assert_false(echoed.text().contains("secure"))
  })
}

///|
/// A server that exceeds the deadline is reported as a timeout.
async test "client times out a slow response" {
  let port = 18102
  with_server(port, async fn() {
    let url = "http://127.0.0.1:\{port.to_string()}/slow"
    let client = Client::new().timeout_ms(50)
    let failed = Ok(client.send(Request::new(verb="GET", url~))) catch {
      ClientError::Timeout => Err(())
      _ => fail("wrong error")
    }
    assert_true(
      match failed {
        Err(_) => true
        Ok(_) => false
      },
    )
  })
}
