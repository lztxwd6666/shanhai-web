///|
/// The client against a real Shanhai server.
///
/// A server that answers locally is the smallest honest integration check: it
/// exercises URL parsing, the request path, a real socket, and redirect and
/// cookie handling, without depending on the public internet.

///|
fn app_for(port : Int32) -> @web.App {
  let app = @web.App::new()
  let app = app.get("/hello", _ => @web.Response::text("hi")) catch {
    _ => return app
  }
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
  app
}

///|
/// Run `body` against a server on `port` in the same task group, cancelling the
/// server when the body returns.
async fn with_server(port : Int32, body : async () -> Unit) -> Unit {
  @async.with_task_group(group => {
    group.spawn_bg(no_wait=true, () => {
      let config = @server.Config::new(host="127.0.0.1", port~)
      @server.run(app_for(port), config~) catch {
        _ => ()
      }
    })
    wait_for(port)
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
  let port = 18091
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
  let port = 18092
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
  let port = 18093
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
  let port = 18094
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
  let port = 18095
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
/// A response over the cap is rejected instead of buffered without bound.
async test "client rejects a response body over the cap" {
  let port = 18101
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
