///|
/// HTTPS in the smallest form Shanhai supports: one route, a PEM certificate,
/// and a PEM key.
///
/// A deployment that serves several host names registers each with
/// `@tls.Context::add_host` and starts the server with `run_tls_with_context`.
/// The environment does that here so the example covers SNI and mutual TLS:
///
/// - `SHANHAI_SNI_NAME` / `SHANHAI_SNI_CERT` / `SHANHAI_SNI_KEY` add a second
///   host's certificate;
/// - `SHANHAI_MTLS_CA` requires a client certificate signed by that CA.
async fn main {
  let app = @web.App::new()
  let app = app.get("/", _req => @web.Response::text("hello over TLS")) catch {
    err => {
      eprintln("route registration failed: \{err}")
      return
    }
  }
  let app = app.get("/health", _req => @web.Response::json({ "ok": true })) catch {
    err => {
      eprintln("route registration failed: \{err}")
      return
    }
  }
  let config = @server.Config::from_env(
    base=@server.Config::new(host="127.0.0.1", port=8443),
  ) catch {
    err => {
      eprintln("bad configuration: \{err.to_string()}")
      return
    }
  }
  let ctx = @tls.Context::new(
    "server/tls/test_fixtures/cert.pem", "server/tls/test_fixtures/key.pem",
  ) catch {
    @tls.TlsError::BadCredentials(m) => {
      eprintln("bad TLS credentials: \{m}")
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
  defer ctx.close()
  // `run_tls_with_context` serves with the context as given; ALPN is the
  // caller's choice. Without this the server never offers `h2`, so a client
  // that asks for HTTP/2 silently gets HTTP/1.1.
  if config.http2 {
    ctx.enable_h2() catch {
      _ => ()
    }
  }
  match @env.get_env_var("SHANHAI_SNI_NAME") {
    Some(name) =>
      ctx.add_host(
        name,
        @env.get_env_var("SHANHAI_SNI_CERT").unwrap_or(""),
        @env.get_env_var("SHANHAI_SNI_KEY").unwrap_or(""),
      ) catch {
        @tls.TlsError::BadHost(m) => {
          eprintln("bad SNI host: \{m}")
          return
        }
        _ => {
          eprintln("cannot add SNI certificate")
          return
        }
      }
    None => ()
  }
  match @env.get_env_var("SHANHAI_MTLS_CA") {
    Some(ca) =>
      ctx.require_client_cert(ca_file=ca) catch {
        @tls.TlsError::Protocol(m) => {
          eprintln("cannot enable client verification: \{m}")
          return
        }
        _ => {
          eprintln("cannot enable client verification")
          return
        }
      }
    None => ()
  }
  if @env.get_env_var("SHANHAI_TLS_REPORT_PROVIDER") is Some("1") {
    match @tls.library_version() {
      Some(release) => eprintln("Shanhai TLS adapter loaded: \{release}")
      None => eprintln("Shanhai TLS adapter release is unavailable")
    }
  }
  @server.run_tls_with_context(app, ctx, config~) catch {
    @server.StartError(m) => eprintln("server error: \{m}")
    err => eprintln("server error: \{err.to_string()}")
  }
}
