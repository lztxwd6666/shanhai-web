///|
/// A TLS server that serves two names on one port.
///
/// The `context` and `host-router` modes give `alt.localhost` its own SNI
/// certificate. `context` uses one app and a `HostGuard` for `/alt/`;
/// `host-router` uses a separate app for the alternate host.
///
/// | Variable | Meaning |
/// |---|---|
/// | `VHOST_MODE` | `context` (shared app), `host-router` (separate apps), or `default` (one certificate) |
/// | `VHOST_PORT` | bind port |
/// | `VHOST_HOST` | bind address |
/// | `VHOST_CERT` / `VHOST_KEY` | the default certificate |
/// | `VHOST_ALT_CERT` / `VHOST_ALT_KEY` | the certificate of the second host |
/// | `VHOST_ALT_HOST` | the name of the second host |
async fn main {
  let app = @web.App::new()
  let app = app.get("/", req => {
    @web.Response::text("host=" + req.host().unwrap_or("none"))
  }) catch {
    err => {
      eprintln("route registration failed: \{err}")
      return
    }
  }
  // The second host is a route group behind a host guard: the route answers
  // only the requests that name it, and every other name gets a 404.
  let alt : &@web.Guard = @web.HostGuard::{ host: alt_host(), }
  let group = app.group("/alt", guards=[alt])
  let group = group.try_get("/", _ => @web.Response::text("alt host"))
  let app = group.done()
  // A slow route, so a client can see the server write in two parts.
  let app = app.get(
    "/slow",
    _ => {
      @web.Response::stream(async fn(sink) {
        @web.BodySink::write(sink, b"started")
        @async.sleep(500)
        @web.BodySink::write(sink, b"finished")
        @web.BodySink::end(sink)
      })
    },
    streaming=true,
  ) catch {
    err => {
      eprintln("route registration failed: \{err}")
      return
    }
  }
  let port = parse_port(@env.get_env_var("VHOST_PORT")) catch {
    Failure(message) => {
      eprintln("bad configuration: \{message}")
      @env.exit(1)
    }
  }
  let config = @server.Config::new(host=env_host(), port~)
  let cert = env_or("VHOST_CERT", "server/tls/test_fixtures/cert.pem")
  let key = env_or("VHOST_KEY", "server/tls/test_fixtures/key.pem")
  let mode = env_or("VHOST_MODE", "default")
  if mode == "wildcard-proof" {
    guard config.host == "127.0.0.1" else { @env.exit(1) }
    serve_wildcard_proof(config, cert, key) catch {
      _ => {
        eprintln("cannot start TLS wildcard proof")
        @env.exit(1)
      }
    }
    return
  }
  if mode == "context" || mode == "host-router" {
    serve_with_context(
      app,
      config,
      cert,
      key,
      host_router=mode == "host-router",
    )
  } else {
    @server.run_tls(app, cert, key, config~) catch {
      err => eprintln("server error: \{err}")
    }
  }
}

///|
/// A single certificate covers the ordinary fixture names. Only HTTP routing
/// changes between names; this mode has no SNI certificate callback.
async fn serve_wildcard_proof(
  config : @server.Config,
  cert : String,
  key : String,
) -> Unit {
  let ctx = @tls.Context::new(cert, key)
  defer ctx.close()
  ctx.enable_h2()
  let fallback = @web.App::new().try_get("/", _ => {
    @web.Response::text("default")
  })
  let catalog = @web.App::new().try_get("/", req => {
    @web.Response::text("catalog").header(
      "X-Wire-Protocol",
      req.wire_protocol().text(),
    )
  })
  let staff = @web.App::new().try_get("/", req => {
    @web.Response::text("staff").header(
      "X-Wire-Protocol",
      req.wire_protocol().text(),
    )
  })
  let router = @web.HostRouter::new(fallback)
    .with_wildcard_host("*.catalog.localhost", catalog)
    .with_host("staff.catalog.localhost", staff)
  @server.run_host_tls_with_context(router, ctx, config~)
}

///|
/// Serve with a context that carries a second certificate.
async fn serve_with_context(
  app : @web.App,
  config : @server.Config,
  cert : String,
  key : String,
  host_router~ : Bool,
) -> Unit {
  let ctx = @tls.Context::new(cert, key) catch {
    @tls.TlsError::BadCredentials(msg) => {
      eprintln("bad TLS credentials: \{msg}")
      return
    }
    @tls.TlsError::OpenSslUnavailable => {
      eprintln("OpenSSL is not available on this host")
      return
    }
    _ => {
      eprintln("cannot initialise TLS")
      return
    }
  }
  ctx.add_host(
    alt_host(),
    env_or("VHOST_ALT_CERT", "server/tls/test_fixtures/alt_cert.pem"),
    env_or("VHOST_ALT_KEY", "server/tls/test_fixtures/alt_key.pem"),
  ) catch {
    @tls.TlsError::BadHost(msg) => {
      eprintln("cannot register the second host: \{msg}")
      return
    }
    @tls.TlsError::BadCredentials(msg) => {
      eprintln("bad TLS credentials: \{msg}")
      return
    }
    _ => {
      eprintln("cannot register the second host")
      return
    }
  }
  // HTTP/2 over TLS is the caller's choice: the context is built here, so the
  // ALPN offer is set here too.
  ctx.enable_h2() catch {
    _ => ()
  }
  if host_router {
    defer ctx.close()
    let independently_routed = @web.App::new().try_get("/", _ => {
      @web.Response::text("host-router=" + alt_host())
    })
    let router = @web.HostRouter::new(app).with_host(
      alt_host(),
      independently_routed,
    ) catch {
      _ => {
        eprintln("cannot register the host application")
        return
      }
    }
    @server.run_host_tls_with_context(router, ctx, config~) catch {
      err => eprintln("server error: \{err.to_string()}")
    }
    return
  }
  @server.run_tls_with_context(app, ctx, config~) catch {
    err => eprintln("server error: \{err}")
  }
}

///|
fn alt_host() -> String {
  env_or("VHOST_ALT_HOST", "alt.localhost")
}

///|
fn env_or(name : String, fallback : String) -> String {
  match @env.get_env_var(name) {
    Some(value) if value.length() > 0 => value
    _ => fallback
  }
}

///|
fn env_host() -> String {
  env_or("VHOST_HOST", "127.0.0.1")
}

///|
fn parse_port(value : String?) -> Int32 raise Failure {
  match value {
    Some(value) =>
      @string.parse_int(value) catch {
        _ => raise Failure("VHOST_PORT is not a number: " + value)
      }
    None => 8443
  }
}
