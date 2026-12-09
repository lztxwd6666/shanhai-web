///|
/// HTTPS in the smallest form Shanhai supports: one route, a PEM certificate,
/// and a PEM key.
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
  // Optional SNI and mutual-TLS settings, so the same example exercises both.
  // A real deployment reads these from its own configuration; the names are the
  // ones scripts/load/tls_sni_mtls.py sets.
  let sni = match @env.get_env_var("SHANHAI_SNI_NAME") {
    Some(name) =>
      Some(
        @tls.SniCert::new(
          name~,
          cert_path=@env.get_env_var("SHANHAI_SNI_CERT").unwrap_or(""),
          key_path=@env.get_env_var("SHANHAI_SNI_KEY").unwrap_or(""),
        ),
      )
    None => None
  }
  let mtls_ca = @env.get_env_var("SHANHAI_MTLS_CA")
  @server.run_tls(
    app,
    "server/tls/test_fixtures/cert.pem",
    "server/tls/test_fixtures/key.pem",
    config~,
    sni?,
    mtls_ca?,
  ) catch {
    @server.StartError(m) => eprintln("server error: \{m}")
    err => eprintln("server error: \{err.to_string()}")
  }
}
