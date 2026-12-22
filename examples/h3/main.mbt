///|
/// HTTP/3 over QUIC, served on the same certificates as `examples/https`.
///
/// `run_h3` needs libquiche at run time (`SHANHAI_QUICHE_LIB` points at a built
/// `libquiche.so`). Without it the process exits with a clear error rather than
/// silently serving only HTTP/1.x.
async fn main {
  if @env.get_env_var("SHANHAI_QUIC_DEBUG") is Some(_) {
    @quic.enable_debug_logging()
  }
  let app = @web.App::new()
  let app = app.get("/", _req => @web.Response::text("hello over h3")) catch {
    err => {
      eprintln("route registration failed: \{err}")
      @env.exit(1)
    }
  }
  let app = app.get("/users/{id}", req => {
    @web.Response::json({
      "id": req.param("id").unwrap_or(""),
      "greeting": "welcome over QUIC",
    })
  }) catch {
    err => {
      eprintln("route registration failed: \{err}")
      @env.exit(1)
    }
  }
  // Buffered binary uploads and streamed responses use the same app.
  let app = app.try_post(
    "/echo",
    req => {
      @web.Response::bytes(req.body()).header(
        "Content-Type", "application/octet-stream",
      )
    },
    body_limit=256L * 1024L,
  )
  let app = app.try_post(
    "/catalog/compare",
    req => {
      let items = req.form().get_all("item")
      guard items.length() == 2 && items.all(item => !item.is_empty()) else {
        raise @web.HttpError::BadRequest("choose two catalog titles")
      }
      @web.Response::json({ "titles": Json::array(items.map(Json::string)) })
    },
    body_limit=1024L,
  )
  let assets = @resource.Pack::new([
    @resource.Entry::new("guide.txt", "text/plain", b"Shanhai HTTP/3 asset\n"),
  ])
  let app = with_demo_preferences(with_demo_events(app)).try_get(
    "/assets/{path:*}",
    @resource.pack_handler(assets, prefix="/assets"),
  )
  let config = @server.Config::from_env(
    base=@server.Config::new(host="127.0.0.1", port=8085),
  ) catch {
    err => {
      eprintln("bad configuration: \{err.to_string()}")
      @env.exit(1)
    }
  }
  let config = config.request_observer(outcome => {
    eprintln(
      "h3 outcome \{outcome.outcome.label()} \{outcome.verb} \{outcome.path} \{outcome.status}",
    )
  })
  @server.run_h3(
    app,
    "server/tls/test_fixtures/cert.pem",
    "server/tls/test_fixtures/key.pem",
    config~,
  ) catch {
    err => {
      match err {
        @server.StartError::StartError(m) => eprintln("server error: " + m)
        _ => eprintln("server error: " + err.to_string())
      }
      @env.exit(1)
    }
  }
}

///|
fn with_demo_events(app : @web.App) -> @web.App {
  app.try_get("/events", req => {
    let resume_from = @sse.last_event_id(req)
    if resume_from is Some("2") {
      return @web.Response::new(204)
    }
    @sse.response(async fn(stream) {
      if resume_from is None {
        stream.send(@sse.Event::new(id="1", data="start"))
        @async.sleep(500)
      }
      stream.send(@sse.Event::new(id="2", data="done"))
    })
  })
}

///|
// Demonstrate independent, non-sensitive preferences across HTTP/3 requests.
fn with_demo_preferences(app : @web.App) -> @web.App {
  app
  .try_get("/preferences/defaults", _req => {
    @web.Response::text("preferences initialized")
    .set_cookie("lang=zh; Path=/preferences")
    .set_cookie("theme=dark; Path=/preferences")
  })
  .try_get("/preferences", req => {
    let lang = req.cookie("lang").unwrap_or("unset")
    let theme = req.cookie("theme").unwrap_or("unset")
    @web.Response::text("lang=\{lang}; theme=\{theme}")
  })
}
