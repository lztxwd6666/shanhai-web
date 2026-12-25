///|
/// HTTP/3 over QUIC, served on the same certificates as `examples/https`.
///
/// `run_h3` needs libquiche at run time (`SHANHAI_QUICHE_LIB` points at a built
/// `libquiche.so`). Without it the process exits with a clear error rather than
/// silently serving only HTTP/1.x.
async fn main {
  let args = @env.args()
  let check_config = args.length() == 2 && args[1] == "--check-config"
  if !check_config && @env.get_env_var("SHANHAI_QUIC_DEBUG") is Some(_) {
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
      require_comparison_titles(items)
      @web.Response::json({ "titles": Json::array(items.map(Json::string)) })
    },
    body_limit=1024L,
  )
  let app = app.try_post(
    "/catalog/streamed-comparison",
    req => {
      guard req.body_stream() is Some(_) else {
        raise @web.HttpError::Internal("expected HTTP/3 form payload")
      }
      let items = req.form_stream(limit=512L).get_all("item")
      require_comparison_titles(items)
      let receipt : Json = {
        "titles": Json::array(items.map(Json::string)),
        "count": Json::number(items.length().to_double()),
      }
      @web.Response::json(receipt)
    },
    streaming=true,
    body_limit=512L,
  )
  let app = app.try_post(
    "/catalog/attachment-preview",
    req => preview_attachment(req),
    body_limit=4096L,
  )
  let app = with_demo_comparison_receipt(app)
  let app = app.try_get("/grouped-response", _ => {
    @web.Response::stream(
      async fn(sink) {
        @async.with_task_group(group => {
          let apple = group.spawn(() => sink.write(b"apple\n"))
          let pear = group.spawn(() => sink.write(b"pear\n"))
          apple.wait()
          pear.wait()
        })
        sink.end()
      },
      length=11L,
    ).header("Content-Type", "text/plain")
  })
  let assets = @resource.Pack::new([
    @resource.Entry::new("guide.txt", "text/plain", b"Shanhai HTTP/3 asset\n"),
  ])
  let app = with_demo_preferences(with_demo_events(app)).try_get(
    "/assets/{path:*}",
    @resource.pack_handler(assets, prefix="/assets"),
  )
  let discovery_demo = check_config ||
    @env.get_env_var("SHANHAI_H3_DISCOVERY_DEMO") is Some("1")
  let config = @server.Config::from_env(
    base=@server.Config::new(
      host="127.0.0.1",
      port=if discovery_demo { 0 } else { 8085 },
    ),
  ) catch {
    err => {
      if check_config {
        eprintln("combined HTTPS/H3 configuration is invalid")
      } else {
        eprintln("bad configuration: \{err.to_string()}")
      }
      @env.exit(1)
    }
  }
  let app = if @env.get_env_var("SHANHAI_H3_UPLOAD_PROOF") is Some("1") {
    guard config.host == "127.0.0.1" else {
      eprintln("upload proof requires IPv4 loopback")
      @env.exit(1)
    }
    with_upload_proof(app)
  } else {
    app
  }
  let app = if @env.get_env_var("SHANHAI_H3_DRAIN_RELEASE") is Some(release) {
    guard config.host == "127.0.0.1" else { @env.exit(1) }
    app.try_get("/_fixture/drain", _ => {
      eprintln("HTTP/3 report handler dispatched")
      while !@fs.exists(release) {
        @async.sleep(10)
      }
      @web.Response::text("catalog report complete")
    })
  } else {
    app
  }
  if !check_config && @env.get_env_var("SHANHAI_H3_HOST_PROOF") is Some("1") {
    guard config.host == "127.0.0.1" else { @env.exit(1) }
    let router = fixture_host_router(label => host_proof_app(label)) catch {
      _ => @env.exit(1)
    }
    @server.run_host_h3(
      router,
      "server/tls/test_fixtures/cert.pem",
      "server/tls/test_fixtures/key.pem",
      config=config.request_observer(outcome => log_h3_outcome(outcome)),
    )
    return
  }
  if discovery_demo {
    run_discovery_demo(config, check_config) catch {
      _ => {
        if check_config {
          eprintln("combined HTTPS/H3 configuration could not be prepared")
        } else {
          eprintln("HTTP/3 discovery demo could not serve both transports")
        }
        @env.exit(1)
      }
    }
    return
  }
  let config = config.request_observer(outcome => log_h3_outcome(outcome))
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
fn log_h3_outcome(outcome : @web.RequestOutcome) -> Unit {
  eprintln(
    "h3 outcome \{outcome.outcome.label()} \{outcome.verb} \{outcome.path} \{outcome.status}",
  )
}

///|
/// Demonstrate one origin over both transports in the owned local fixture.
async fn run_discovery_demo(
  config : @server.Config,
  check_config : Bool,
) -> Unit {
  guard config.host == "127.0.0.1" else {
    raise Failure("discovery demo requires IPv4 loopback")
  }
  let cert_path = "server/tls/test_fixtures/cert.pem"
  let key_path = "server/tls/test_fixtures/key.pem"
  if @env.get_env_var("SHANHAI_H3_COMBINED_HOSTS") is Some("1") {
    let release = @env.get_env_var("SHANHAI_H3_DRAIN_RELEASE")
    let router = fixture_host_router(label => {
      let app = host_proof_app(label, clear_alt_svc=label == "alternate")
      match release {
        Some(release) =>
          app.try_get("/_fixture/drain", req => {
            eprintln(
              "combined report dispatched \{req.wire_protocol().text()} \{label}",
            )
            while !@fs.exists(release) {
              @async.sleep(10)
            }
            @web.Response::text(label + " report complete")
          })
        None => app
      }
    })
    if check_config {
      let info = @server.check_https_h3(cert_path, key_path, config~, router~)
      print_combined_preflight(info)
      return
    }
    @server.run_host_https_with_h3(router, cert_path, key_path, config~, on_ready=port => {
      eprintln("combined HTTPS/H3 ready port=\{port}")
    })
    return
  }
  let app = @web.App::new()
    .try_get("/", _ => {
      @web.Response::text("hello from the same origin")
      .header("Connection", "X-Demo-Hop")
      .header("Connection", "keep-alive, x-Other-Hop")
      .header("X-Demo-Hop", "local note")
      .header("X-Other-Hop", "local preference")
      .header("X-Demo-Receipt", "visible")
    })
    .try_get("/catalog", _ => @web.Response::text("live catalog"))
    .try_get("/catalog/local-policy", _ => @web.Response::text("local catalog"))
    .wrap(
      @web.Layer::new("catalog_cache", (req, next) => {
        if req.verb() is @http.Get && req.path() == "/catalog" {
          // A cache hit answers without entering the handler.
          @web.Response::text("cached catalog")
        } else {
          let response = next.call_or_error(req)
          if req.path() == "/catalog/local-policy" {
            response.header("Alt-Svc", "clear")
          } else {
            response
          }
        }
      }),
    )
  let app = app.try_post(
    "/report-completion",
    req => {
      let rows = match req.completed_trailers() {
        Some([("x-report-rows", rows)]) => rows
        _ => "absent"
      }
      let initial = req.header("x-report-rows").unwrap_or("absent")
      let body = @utf8.decode(req.body())
      @web.Response::text(
        body + "trailers=" + rows + "\ninitial=" + initial + "\n",
      )
    },
    body_limit=64L,
  )
  let app = app.try_get("/report", req => {
    let mut rows = 0
    @web.Response::stream_with_trailers(
      async fn(sink) {
        sink.write(b"catalog: available\n")
        rows += 1
        sink.write(b"archive: available\n")
        rows += 1
        sink.end()
      },
      names=["x-report-rows"],
      complete=() => {
        eprintln("report trailers completed \{req.wire_protocol().text()}")
        [("x-report-rows", rows.to_string())]
      },
    ).header("content-type", "text/plain; charset=utf-8")
  })
  let app = if @env.get_env_var("SHANHAI_H3_DRAIN_RELEASE") is Some(release) {
    app.try_get("/_fixture/drain", req => {
      eprintln("combined report dispatched \{req.wire_protocol().text()}")
      while !@fs.exists(release) {
        @async.sleep(10)
      }
      @web.Response::text("catalog report complete")
    })
  } else {
    app
  }
  let config = if @env.get_env_var("SHANHAI_REPORT_WRITE_PROOF") is Some("1") {
    config
    .request_observer(outcome => {
      eprintln(
        "legacy report \{outcome.outcome.label()} \{outcome.status} \{outcome.path}",
      )
    })
    .response_write_observer((wire, status, pattern) => {
      eprintln(
        "local report write \{wire.text()} \{status} \{pattern.unwrap_or("")}",
      )
    })
  } else {
    config
  }
  if check_config {
    let info = @server.check_https_h3(cert_path, key_path, config~, app~)
    print_combined_preflight(info)
    return
  }
  if @env.get_env_var("SHANHAI_H3_ROTATE_PROOF") is Some("1") {
    run_certificate_rotation_proof(app, config, cert_path, key_path)
    return
  }
  @server.run_https_with_h3(app, cert_path, key_path, config~, on_ready=port => {
    eprintln("combined HTTPS/H3 ready port=\{port}")
  })
}

///|
/// A private, loopback-only fixture trigger, not a network management endpoint.
async fn run_certificate_rotation_proof(
  app : @web.App,
  config : @server.Config,
  cert_path : String,
  key_path : String,
) -> Unit {
  let mut live : @server.HttpsH3CertificateReload? = None
  @async.with_task_group(group => {
    group.spawn_bg(no_wait=true, () => {
      while live is None || !@fs.exists("replace-fixture-pair") {
        @async.sleep(10)
      }
      guard live is Some(reload) else { return }
      reload.replace("replacement.pem", "replacement.key")
      eprintln("combined replacement published")
    })
    @server.run_https_with_h3(
      app,
      cert_path,
      key_path,
      config~,
      on_ready=port => eprintln("combined HTTPS/H3 ready port=\{port}"),
      on_reload_ready=handle => live = Some(handle),
    )
  })
}

///|
fn print_combined_preflight(info : @server.HttpsH3Preflight) -> Unit {
  println("combined HTTPS/H3 prepared (no listeners)")
  println("openssl=\{info.openssl_version}")
  println("libquiche=\{info.libquiche_version}")
  println("h2_requested=\{info.h2_requested}")
  println("h2_configured=\{info.h2_configured}")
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

///|
/// An inline catalog preview: report metadata and bytes without storing a file.
fn preview_attachment(req : @web.Request) -> @web.Response raise {
  let parts = req.multipart(
    limits=@http.MultipartLimits::new(
      parts=2,
      part_bytes=1024,
      total_bytes=2048L,
    ),
  )
  attachment_receipt(parts)
}

///|
fn attachment_receipt(parts : Array[@http.Part]) -> @web.Response raise {
  guard parts is [title, attachment] &&
    title.name == "title" &&
    title.filename is None &&
    attachment.name == "attachment" &&
    attachment.filename is Some(filename) &&
    attachment.content_type is Some(content_type) else {
    raise @web.HttpError::BadRequest("expected title and one attachment")
  }
  let title_text = @utf8.decode(title.data) catch {
    _ => raise @web.HttpError::BadRequest("expected UTF-8 title")
  }
  let bytes = attachment.data
    .iter()
    .map(b => Json::number(b.to_int().to_double()))
    .collect()
  @web.Response::json({
    "title": Json::string(title_text),
    "filename": Json::string(filename),
    "content_type": Json::string(content_type),
    "bytes": Json::array(bytes),
  })
}

///|
/// The form sends readers to a bookmarkable, read-only comparison receipt.
fn with_demo_comparison_receipt(app : @web.App) -> @web.App {
  app
  .try_post(
    "/catalog/comparison-receipt",
    req => {
      let items = req.form().get_all("item")
      require_comparison_titles(items)
      let query = @http.Query::from_pairs(items.map(item => ("item", item)))
      @web.Response::see_other(
        "/catalog/comparison-receipt?" + query.to_string(),
      )
    },
    body_limit=1024L,
  )
  .try_get("/catalog/comparison-receipt", req => {
    let items = req.query().get_all("item")
    require_comparison_titles(items)
    @web.Response::json({ "titles": Json::array(items.map(Json::string)) })
  })
}

///|
fn require_comparison_titles(
  items : Array[String],
) -> Unit raise @web.HttpError {
  guard items.length() == 2 && items.all(item => !item.is_empty()) else {
    raise @web.HttpError::BadRequest("choose two catalog titles")
  }
}

///|
fn with_upload_proof(app : @web.App) -> @web.App {
  let app = app.try_post(
    "/catalog/streamed-attachment-preview",
    async fn(req) {
      guard req.body_stream() is Some(body) &&
        req.header("content-type") is Some(content_type) else {
        raise @web.HttpError::BadRequest("expected streaming multipart form")
      }
      let reader = @web.MultipartReader::new(
        body,
        content_type,
        limits=@http.MultipartLimits::new(
          parts=2,
          part_bytes=1024,
          total_bytes=2048L,
        ),
      )
      guard reader.next() is Some(title) && title.name == "title" else {
        raise @web.HttpError::BadRequest("expected a title first")
      }
      eprintln("h3 upload proof decoded multipart title")
      guard reader.next() is Some(attachment) && reader.next() is None else {
        raise @web.HttpError::BadRequest("expected one attachment")
      }
      // Multipart closes at its final delimiter; finish the transport read too.
      while body.read() is Some(_) {

      }
      attachment_receipt([title, attachment])
    },
    streaming=true,
    body_limit=4096L,
  )
  let app = app.try_post(
    "/catalog/upload-proof",
    async fn(req) {
      guard req.body_stream() is Some(body) else {
        raise @web.HttpError::Internal("expected HTTP/3 upload stream")
      }
      let mut prefix = ""
      while prefix.length() < 6 {
        guard body.read(max_len=6 - prefix.length()) is Some(bytes) else {
          raise @web.HttpError::BadRequest("incomplete title prefix")
        }
        prefix += @utf8.decode(bytes)
      }
      guard prefix == "title=" else {
        raise @web.HttpError::BadRequest("expected a title")
      }
      // The owned peer cannot send its suffix or FIN until this observer fires.
      eprintln("h3 upload proof consumed prefix")
      let rest = body.read_all(limit=64L)
      let form = @http.Query::parse(prefix + @utf8.decode(rest))
      @web.Response::json({ "title": form.get("title").unwrap_or("") })
    },
    streaming=true,
    body_limit=64L,
  )
  app.try_post(
    "/catalog/import-decision",
    async fn(req) {
      guard req.body_stream() is Some(body) else {
        raise @web.HttpError::Internal("expected HTTP/3 upload stream")
      }
      let decision = "decision=skip&"
      let mut prefix = ""
      while prefix.length() < decision.length() {
        guard body.read(max_len=decision.length() - prefix.length())
          is Some(bytes) else {
          raise @web.HttpError::BadRequest("incomplete import decision")
        }
        prefix += @utf8.decode(bytes)
      }
      guard prefix == decision else {
        raise @web.HttpError::BadRequest("expected an explicit skip decision")
      }
      // An explicit opt-out completes the import decision without reading
      // the optional title. The receipt is written independently afterward.
      @web.Response::stream(
        async fn(sink) {
          @async.sleep(120)
          sink.write(b"import skipped\n")
          sink.end()
        },
        length=15L,
      ).header("Content-Type", "text/plain")
    },
    streaming=true,
    body_limit=64L,
  )
}

///|
fn fixture_host_router(
  make_app : (String) -> @web.App,
) -> @web.HostRouter raise @web.HostRouteError {
  @web.HostRouter::new(make_app("main"))
  .with_host("alt.localhost", make_app("alternate"))
  .with_wildcard_host("*.catalog.localhost", make_app("catalog"))
  .with_host("staff.catalog.localhost", make_app("staff"))
}

///|
fn host_proof_app(label : String, clear_alt_svc~ : Bool = false) -> @web.App {
  let mut accepted_uploads = 0
  @web.App::new()
  .try_get("/catalog", req => {
    let response = @web.Response::text(label)
      .header("X-Wire-Protocol", req.wire_protocol().text())
      .header("X-Catalog-Receipts", accepted_uploads.to_string())
    if clear_alt_svc {
      response.header("Alt-Svc", "clear")
    } else {
      response
    }
  })
  .try_post(
    "/catalog",
    req => {
      guard req.body_stream() is Some(body) else {
        raise @web.HttpError::Internal("expected streaming upload")
      }
      let receipt = label + ":" + @utf8.decode(body.read_all(limit=64L))
      accepted_uploads += 1
      @web.Response::text(receipt).header(
        "X-Wire-Protocol",
        req.wire_protocol().text(),
      )
    },
    streaming=true,
    body_limit=64L,
  )
}
