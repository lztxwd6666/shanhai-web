///|
async fn read_reload_files(paths : Array[String]) -> Array[Bytes]? {
  let snapshot = []
  for path in paths {
    let bytes = @fs.read_binary(path) catch { _ => return None }
    snapshot.push(bytes)
  }
  Some(snapshot)
}

///|
fn reload_scope(before : Array[Bytes], after : Array[Bytes]) -> String? {
  guard before.length() == after.length() &&
    (after.length() == 2 || after.length() == 4) else {
    return None
  }
  let primary = before[0] != after[0] || before[1] != after[1]
  let alternate = after.length() == 4 &&
    (before[2] != after[2] || before[3] != after[3])
  match (primary, alternate) {
    (true, true) => Some("both")
    (true, false) => Some("default")
    (false, true) => Some("alternate")
    (false, false) => None
  }
}

///|
/// Watch the registered certificate pairs, including the optional SNI host.
/// A failed reload leaves the currently serving context intact.
async fn watch_reload_files(
  ctx : @tls.Context,
  cert_path : String,
  key_path : String,
  paths : Array[String],
  interval_ms : Int32,
) -> Unit {
  let mut observed = read_reload_files(paths)
  let mut applied = observed
  for ;; {
    @async.sleep(interval_ms)
    guard read_reload_files(paths) is Some(snapshot) else { continue }
    if observed != Some(snapshot) {
      observed = Some(snapshot)
      let outcome = try {
        ctx.reload(cert_path, key_path)
        Ok(())
      } catch {
        err => Err(err)
      }
      match outcome {
        Ok(_) => {
          eprintln("TLS certificate reloaded")
          // The provider reloads paths. Do not attribute a change if the
          // files disagree with the snapshot after that read.
          if read_reload_files(paths) == Some(snapshot) {
            if applied is Some(previous) {
              if reload_scope(previous, snapshot) is Some(scope) {
                eprintln("TLS certificate reload scope: \{scope}")
              }
            }
            applied = Some(snapshot)
          } else {
            applied = None
          }
        }
        Err(_) => eprintln("TLS certificate reload failed; keeping previous")
      }
    }
  }
}

///|
async fn serve_https(
  app : @web.App,
  ctx : @tls.Context,
  config : @server.Config,
) -> Unit {
  @server.run_tls_with_context(app, ctx, config~) catch {
    @server.StartError(m) => startup_failed("server error: \{m}")
    err => startup_failed("server error: \{err.to_string()}")
  }
}

///|
// Only enabled by the isolated, authenticated shutdown example verifier.
fn with_drain_fixture(app : @web.App) -> @web.App raise {
  guard @env.get_env_var("SHANHAI_HTTPS_TEST_DRAIN_RELEASE") is Some(path) else {
    return app
  }
  app.get("/_fixture/drain", async fn(_req) {
    eprintln("HTTPS example drain handler dispatched")
    for _ in 0..<120 {
      if @fs.exists(path) {
        return @web.Response::text("hello over TLS")
      }
      @async.sleep(25)
    }
    @web.Response::text("fixture release timed out").status(503)
  })
}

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
  let args = @env.args()
  let check_config = args.length() == 2 && args[1] == "--check-config"
  let app = @web.App::new()
  let app = app.get("/", _req => @web.Response::text("hello over TLS")) catch {
    err =>
      setup_error(
        check_config,
        "route registration",
        "route registration failed: \{err}",
      )
  }
  let app = app.get("/health", _req => @web.Response::json({ "ok": true })) catch {
    err =>
      setup_error(
        check_config,
        "route registration",
        "route registration failed: \{err}",
      )
  }
  let app = with_drain_fixture(app) catch {
    err =>
      setup_error(
        check_config,
        "route registration",
        "fixture route registration failed: \{err}",
      )
  }
  let config = @server.Config::from_env(
    base=@server.Config::new(host="127.0.0.1", port=8443),
  ) catch {
    @server.StartError(message) =>
      setup_error(
        check_config,
        "server configuration",
        "bad configuration: \{message}",
      )
  }
  config.check_tcp_listener() catch {
    @server.StartError(message) =>
      setup_error(check_config, "TCP listener", "bad configuration: \{message}")
  }
  let (cert_path, key_path) = match
    (@env.get_env_var("SHANHAI_TLS_CERT"), @env.get_env_var("SHANHAI_TLS_KEY")) {
    (None, None) =>
      ("server/tls/test_fixtures/cert.pem", "server/tls/test_fixtures/key.pem")
    (Some(cert), Some(key)) if !cert.is_empty() && !key.is_empty() =>
      (cert, key)
    _ =>
      startup_failed(
        "set both SHANHAI_TLS_CERT and SHANHAI_TLS_KEY to nonempty paths",
      )
  }
  let ctx = @tls.Context::new(cert_path, key_path) catch {
    @tls.TlsError::BadCredentials(m) =>
      setup_error(
        check_config,
        "default credentials",
        "bad TLS credentials: \{m}",
      )
    @tls.TlsError::OpenSslUnavailable =>
      setup_error(
        check_config, "provider unavailable", "OpenSSL is not available on this host",
      )
    _ => setup_error(check_config, "TLS context", "cannot initialise TLS")
  }
  defer ctx.close()
  // `run_tls_with_context` serves with the context as given; ALPN is the
  // caller's choice. Without this the server never offers `h2`, so a client
  // that asks for HTTP/2 silently gets HTTP/1.1.
  if config.http2 {
    ctx.enable_h2() catch {
      _ => if check_config { setup_error(true, "HTTP/2 ALPN", "") }
    }
  }
  let watched_paths = [cert_path, key_path]
  match
    (
      @env.get_env_var("SHANHAI_SNI_NAME"),
      @env.get_env_var("SHANHAI_SNI_CERT"),
      @env.get_env_var("SHANHAI_SNI_KEY"),
    ) {
    (None, None, None) => ()
    (Some(name), Some(alt_cert), Some(alt_key)) => {
      ctx.add_host(name, alt_cert, alt_key) catch {
        @tls.TlsError::BadHost(m) =>
          setup_error(check_config, "SNI configuration", "bad SNI host: \{m}")
        _ =>
          setup_error(
            check_config, "SNI configuration", "cannot add SNI certificate",
          )
      }
      watched_paths.push(alt_cert)
      watched_paths.push(alt_key)
    }
    _ =>
      setup_error(
        check_config, "SNI configuration", "set SHANHAI_SNI_NAME, SHANHAI_SNI_CERT and SHANHAI_SNI_KEY together",
      )
  }
  match @env.get_env_var("SHANHAI_MTLS_CA") {
    Some(ca) =>
      ctx.require_client_cert(ca_file=ca) catch {
        @tls.TlsError::Protocol(m) =>
          setup_error(
            check_config,
            "client verification",
            "cannot enable client verification: \{m}",
          )
        _ =>
          setup_error(
            check_config, "client verification", "cannot enable client verification",
          )
      }
    None => ()
  }
  if check_config {
    let version = @tls.library_version().unwrap_or("unavailable")
    let sni = watched_paths.length() == 4
    let mtls = @env.get_env_var("SHANHAI_MTLS_CA") is Some(_)
    println(
      "HTTPS configuration checked: provider=\{version}; h2=\{config.http2}; sni=\{sni}; mtls=\{mtls}",
    )
    return
  }
  if @env.get_env_var("SHANHAI_TLS_REPORT_PROVIDER") is Some("1") {
    match @tls.library_version() {
      Some(release) => eprintln("Shanhai TLS adapter loaded: \{release}")
      None => eprintln("Shanhai TLS adapter release is unavailable")
    }
  }
  let reload_ms = match @env.get_env_var("SHANHAI_TLS_RELOAD_MS") {
    Some(value) => {
      let interval = @string.parse_int(value) catch { _ => 0 }
      if interval > 0 {
        Some(interval)
      } else {
        None
      }
    }
    None => None
  }
  match reload_ms {
    Some(interval_ms) =>
      @async.with_task_group(group => {
        group.spawn_bg(no_wait=true, allow_failure=true, () => {
          watch_reload_files(
            ctx, cert_path, key_path, watched_paths, interval_ms,
          )
        })
        serve_https(app, ctx, config)
      })
    None => serve_https(app, ctx, config)
  }
}

///|
fn[T] setup_error(check_config : Bool, stage : String, normal : String) -> T {
  if check_config {
    startup_failed("HTTPS configuration check failed: " + stage)
  } else {
    startup_failed(normal)
  }
}

///|
fn[T] startup_failed(message : String) -> T {
  eprintln(message)
  @env.exit(1)
}
