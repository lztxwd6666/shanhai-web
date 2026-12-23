///|
/// Serve one application and certificate over HTTPS TCP and HTTP/3 UDP on
/// one numeric IPv4 address and port. Port 0 uses the TCP-selected port for
/// both. Neither transport serves requests until both are prepared and
/// bound; the TLS app advertises the owned HTTP/3 alternative while ready.
///
/// The optional callback receives the actual port once both owners start.
/// Each listener retains its own connection limit. Both stop under the same
/// configured shutdown deadline. This entry point has no TLS-only fallback.
/// Optional on_reload_ready supplies a live certificate replacement handle.
pub async fn run_https_with_h3(
  app : @web.App,
  cert_path : String,
  key_path : String,
  config~ : Config,
  on_ready~ : (Int32) -> Unit = _ => (),
  on_reload_ready? : (HttpsH3CertificateReload) -> Unit,
) -> Unit {
  run_https_h3_selecting(
    _ => app,
    () => require_valid_routes(app),
    cert_path,
    key_path,
    config,
    on_ready,
    on_reload_ready?,
    single_app=app,
  )
}

///|
/// Serve host-specific applications through the managed HTTPS and HTTP/3
/// pair. Both transports use the same existing HostRouter selection on the
/// request's parsed host or authority. Supply one certificate that covers
/// the intended host names; routing does not change TLS SNI, certificate
/// selection or client authentication. See run_https_with_h3 for readiness,
/// the shared port and coordinated shutdown.
pub async fn run_host_https_with_h3(
  router : @web.HostRouter,
  cert_path : String,
  key_path : String,
  config~ : Config,
  on_ready~ : (Int32) -> Unit = _ => (),
  on_reload_ready? : (HttpsH3CertificateReload) -> Unit,
) -> Unit {
  run_https_h3_selecting(
    req => router.app_for(req),
    () => check_https_h3_router(router),
    cert_path,
    key_path,
    config,
    on_ready,
    on_reload_ready?,
  )
}

///|
fn check_https_h3_router(router : @web.HostRouter) -> Unit raise StartError {
  router.check() catch {
    @web.HttpError::Internal(message) => raise StartError(message)
    _ => raise StartError("invalid host routes")
  }
}

///|
/// Installed provider versions reported by a bind-free managed preflight.
/// Unsupported version introspection is reported as "unknown". HTTP/2
/// configuration is separate from negotiation in a verified handshake.
pub struct HttpsH3Preflight {
  openssl_version : String
  libquiche_version : String
  h2_requested : Bool
  h2_configured : Bool
}

///|
/// Prepare and close the same TCP TLS and QUIC contexts used by the managed
/// listeners. Pass exactly one of app or router, plus their normal config
/// and certificate/key. This validates preparation, not socket binding,
/// readiness, or a handshake. Provider versions do not imply a support range.
pub fn check_https_h3(
  cert_path : String,
  key_path : String,
  config~ : Config,
  app? : @web.App,
  router? : @web.HostRouter,
) -> HttpsH3Preflight raise StartError {
  let validate = match (app, router) {
    (Some(app), None) => () => require_valid_routes(app)
    (None, Some(router)) => () => check_https_h3_router(router)
    _ =>
      raise StartError(
        "combined HTTPS/HTTP3 preflight requires one app or host router",
      )
  }
  let (tls, quic, h2_configured) = prepare_https_h3(
    validate, cert_path, key_path, config,
  )
  defer tls.close()
  defer quic.close()
  {
    openssl_version: safe_provider_version(
      @tls.library_version().unwrap_or("unknown"),
    ),
    libquiche_version: safe_provider_version(@quic.version()),
    h2_requested: config.http2,
    h2_configured,
  }
}

///|
/// Version strings are diagnostic text only; omit unsafe or unbounded
/// strings rather than echo paths or control characters in startup reports.
fn safe_provider_version(version : String) -> String {
  guard version.length() > 0 &&
    version.length() <= 80 &&
    version
    .iter()
    .all(ch => {
      (ch >= 'A' && ch <= 'Z') ||
      (ch >= 'a' && ch <= 'z') ||
      (ch >= '0' && ch <= '9') ||
      ch == ' ' ||
      ch == '.' ||
      ch == '+' ||
      ch == '-' ||
      ch == '_'
    }) else {
    return "unknown"
  }
  version
}

///|
fn prepare_https_h3(
  validate : () -> Unit raise StartError,
  cert_path : String,
  key_path : String,
  config : Config,
) -> (@tls.Context, @quic.Config, Bool) raise StartError {
  check_listener_limits(config)
  let addr = @socket.Addr::parse("\{config.host}:\{config.port}") catch {
    _ => raise StartError("combined HTTPS/HTTP3 requires numeric IPv4")
  }
  guard addr.ip is @socket.Ipv4(_) && !config.reuse_port else {
    raise StartError(
      "combined HTTPS/HTTP3 requires numeric IPv4 without reuse_port",
    )
  }
  validate()
  require_h3_provider()
  let (tls, h2_configured) = prepare_owned_tls(cert_path, key_path, config)
  errdefer tls.close()
  let quic = prepare_h3_config(cert_path, key_path, config)
  (tls, quic, h2_configured)
}

///|
async fn run_https_h3_selecting(
  select_app : (@web.Request) -> @web.App,
  validate : () -> Unit raise StartError,
  cert_path : String,
  key_path : String,
  config : Config,
  on_ready : (Int32) -> Unit,
  single_app? : @web.App,
  on_reload_ready? : (HttpsH3CertificateReload) -> Unit,
) -> Unit {
  let (tls, quic, h2_configured) = prepare_https_h3(
    validate, cert_path, key_path, config,
  )
  let reload = match on_reload_ready {
    Some(_) =>
      Some(HttpsH3CertificateReload::new(config, h2_configured, tls, quic))
    None => None
  }
  defer (match reload {
    Some(handle) => handle.close()
    None => {
      quic.close()
      tls.close()
    }
  })
  let tcp = bind_listener(config)
  // The TCP accept owner closes admission when it stops. This idempotent
  // owner-side cleanup also covers cancellation before that task starts.
  defer tcp.close()
  let port = tcp.local_addr().port.to_int()
  let udp = bind_h3_listener(config.host, port)
  defer udp.close()
  guard udp.port() == port && port > 0 else {
    raise StartError("combined HTTPS/HTTP3 listener ports do not agree")
  }
  serve_https_h3_pair(
    select_app,
    tls,
    tcp,
    quic,
    udp,
    config,
    port,
    on_ready,
    single_app?,
    reload?,
    on_reload_ready?,
  )
}

///|
async fn serve_https_h3_pair(
  select_app : (@web.Request) -> @web.App,
  tls : @tls.Context,
  tcp : @socket.TcpServer,
  quic : @quic.Config,
  udp : @quic.UdpServer,
  config : Config,
  port : Int32,
  on_ready : (Int32) -> Unit,
  single_app? : @web.App,
  reload? : HttpsH3CertificateReload,
  on_reload_ready? : (HttpsH3CertificateReload) -> Unit,
) -> Unit {
  let draining = @ref.Ref(false)
  let ready = @ref.Ref(false)
  let tcp_started = @ref.Ref(false)
  let tcp_task : @ref.Ref[@async.Task[Unit]?] = @ref.Ref(None)
  let shutdown_changed = @async.Cond()
  let done = @ref.Ref(false)
  let stop_started : @ref.Ref[@bench.Timestamp?] = @ref.Ref(None)
  let begin_stop = () => {
    if !draining.val {
      if reload is Some(handle) {
        handle.enabled = false
      }
      ready.val = false
      draining.val = true
      stop_started.val = Some(@bench.monotonic_clock_start())
      shutdown_changed.broadcast()
    }
  }
  let stop = () => {
    begin_stop()
    if tcp_started.val && tcp_task.val is Some(task) {
      task.cancel()
    }
  }
  let advertise = (response : @web.Response) => {
    if ready.val && response.inner().headers().get("alt-svc") is None {
      response.header("Alt-Svc", "h3=\":\{port}\"; ma=60")
    } else {
      response
    }
  }
  // Keep the existing app-wide layer order for the one-App entry point.
  // Host mode instead decorates the selected TCP response after dispatch:
  // no per-request App copies, duplicate host selection or re-run guards.
  let (select_tcp, tcp_response) = match single_app {
    Some(app) => {
      let tcp_app = app.wrap(
        @web.Layer::new("owned_http3_alternative", (req, next) => {
          advertise(next.call_or_error(req))
        }),
      )
      ((_ : @web.Request) => tcp_app, None)
    }
    None => (select_app, Some(advertise))
  }
  @async.with_task_group(outer => {
    if config.shutdown_timeout_ms > 0 {
      outer.spawn_bg(no_wait=true, () => {
        @async.protect_from_cancel(() => {
          while !draining.val && !done.val {
            shutdown_changed.wait()
          }
          if !done.val && stop_started.val is Some(start) {
            enforce_drain_budget(start, config.shutdown_timeout_ms, done, () => {
              @env.exit(1)
            })
          }
        })
      })
    }
    defer {
      done.val = true
      shutdown_changed.broadcast()
    }
    let pair = outer.spawn(no_wait=true, () => {
      @async.protect_from_cancel(() => {
        @async.with_task_group(group => {
          if draining.val {
            return
          }
          let stopped = @async.Cond::Cond()
          let workers = @ref.Ref(2)
          let started = @ref.Ref(0)
          let mark_started = () => {
            started.val += 1
            if started.val == 2 && !draining.val {
              ready.val = true
              on_ready(port)
              if reload is Some(handle) && on_reload_ready is Some(notify) {
                handle.enabled = true
                notify(handle)
              }
            }
          }
          let mark_stopped = () => {
            begin_stop()
            workers.val -= 1
            stopped.broadcast()
          }
          tcp_task.val = Some(
            group.spawn(allow_failure=true, () => {
              defer mark_stopped()
              if draining.val {
                return
              }
              tcp_started.val = true
              mark_started()
              // Notification runs in the TCP owner. Do not cancel it here:
              // the listener is already closed and its handlers are draining.
              serve_bound_tls(
                select_tcp,
                tls,
                config,
                tcp,
                on_admission_closed=begin_stop,
                decorate_response?=tcp_response,
                certificate_reload?=reload,
              )
            }),
          )
          group.spawn_bg(allow_failure=true, () => {
            defer {
              mark_stopped()
              stop()
            }
            if draining.val {
              return
            }
            mark_started()
            serve_bound_h3(
              select_app,
              udp,
              quic,
              config,
              draining,
              certificate_reload?=reload,
            )
          })
          while workers.val > 0 {
            stopped.wait()
          }
        })
      })
    })
    if @async.handle_cancellation(() => pair.wait()) is None {
      stop()
      @async.protect_from_cancel(() => pair.wait())
    }
  }) catch {
    _ => ()
  }
}
