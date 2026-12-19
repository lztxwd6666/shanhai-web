///|
async fn read_reload_file(path : String) -> Bytes? {
  let bytes = @fs.read_binary(path) catch { _ => return None }
  Some(bytes)
}

///|
/// Poll the configured certificate and key files and call the context's atomic
/// reload when their contents change. A failed read or reload is reported and
/// the previous certificate remains active; the loop keeps polling.
async fn watch_reload_files(
  ctx : @tls.Context,
  cert_path : String,
  key_path : String,
  interval_ms : Int32,
) -> Unit {
  let mut last_cert = read_reload_file(cert_path)
  let mut last_key = read_reload_file(key_path)
  for ;; {
    @async.sleep(interval_ms)
    let cert = read_reload_file(cert_path)
    let key = read_reload_file(key_path)
    match (cert, key) {
      (Some(cert_bytes), Some(key_bytes)) => {
        let changed = match (last_cert, last_key) {
          (Some(prev_cert), Some(prev_key)) =>
            prev_cert != cert_bytes || prev_key != key_bytes
          _ => true
        }
        if changed {
          last_cert = Some(cert_bytes)
          last_key = Some(key_bytes)
          let outcome = try {
            ctx.reload(cert_path, key_path)
            Ok(())
          } catch {
            err => Err(err)
          }
          match outcome {
            Ok(_) => eprintln("TLS certificate reloaded")
            Err(_) =>
              eprintln("TLS certificate reload failed; keeping previous")
          }
        }
      }
      _ => ()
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
    @server.StartError(m) => eprintln("server error: \{m}")
    err => eprintln("server error: \{err.to_string()}")
  }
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
  let cert_path = "server/tls/test_fixtures/cert.pem"
  let key_path = "server/tls/test_fixtures/key.pem"
  let ctx = @tls.Context::new(cert_path, key_path) catch {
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
          watch_reload_files(ctx, cert_path, key_path, interval_ms)
        })
        serve_https(app, ctx, config)
      })
    None => serve_https(app, ctx, config)
  }
}
