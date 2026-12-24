///|
/// A small but complete service: logging, CORS, compression, metrics, and a
/// signed session cookie.
async fn main {
  let app = @web.App::new()
  let app = app.get("/", _req => @web.Response::text("山海 middleware demo")) catch {
    _err => {
      eprintln("route registration failed")
      return
    }
  }
  // The reusable catalog group already has the same CORS policy as the app.
  let public_cors = @mw.cors(config=@mw.CorsConfig::permissive())
  let app = app
    .group("/catalog", layers=[public_cors])
    .try_get("", _req => {
      @web.Response::text("Shanhai catalog: 山海 books\n".repeat(32)).header(
        "ETag", "\"catalog-v1\"",
      )
    })
    .done()
  let documents = @resource.Pack::new([
    @resource.Entry::new(
      "guide.txt",
      "text/plain",
      @utf8.encode("Shanhai guide: collect and read.\n".repeat(32)),
    ),
  ])
  let app = app.try_get(
    "/assets/{name:*}",
    @resource.pack_handler(documents, prefix="/assets"),
  )
  let registry = @observe.Registry::new()
  let app = app.get("/metrics", _req => {
    @web.Response::bytes(@utf8.encode(registry.render_prometheus())).header(
      "Content-Type", "text/plain; version=0.0.4; charset=utf-8",
    )
  }) catch {
    _err => {
      eprintln("route registration failed")
      return
    }
  }
  let secret = @util.crypto_random(32).unwrap_or(
    @utf8.encode("dev-only-secret-please-change!!"),
  )
  let session = @mw.SessionConfig::new(secret~)
  let app = app
    .wrap(@mw.logger())
    .wrap(public_cors)
    // Outer layers run last on the response: evaluate the final encoded tag.
    .wrap(
      @web.Layer::new("catalog-revalidation", (req, next) => {
        let response = next.call_or_error(req)
        if req.path() == "/catalog" {
          response.revalidate_etag(req)
        } else {
          response
        }
      }),
    )
    .wrap(@mw.compress())
    .wrap(@mw.session(config=session))
    .wrap(@observe.metrics(registry))
  let config = @server.Config::from_env(
    base=@server.Config::new(host="127.0.0.1", port=8081),
  ) catch {
    err => {
      eprintln("bad configuration: \{err.to_string()}")
      return
    }
  }
  let config = config.request_observer(@observe.request_metrics(registry))
  @server.run(app, config~) catch {
    err => eprintln("server error: \{err}")
  }
}
