///|
/// Serve one application and certificate over HTTPS TCP and HTTP/3 UDP on
/// one numeric IPv4 address and port. Port 0 uses the TCP-selected port for
/// both. Neither transport serves requests until both are prepared and
/// bound; the TLS app advertises the owned HTTP/3 alternative while ready.
///
/// The optional callback receives the actual port once both owners start.
/// Each listener retains its own connection limit. Both stop under the same
/// configured shutdown deadline. This entry point has no TLS-only fallback.
pub async fn run_https_with_h3(
  app : @web.App,
  cert_path : String,
  key_path : String,
  config~ : Config,
  on_ready~ : (Int32) -> Unit = _ => (),
) -> Unit {
  run_https_h3_selecting(
    _ => app,
    () => require_valid_routes(app),
    cert_path,
    key_path,
    config,
    on_ready,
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
) -> Unit {
  run_https_h3_selecting(
    req => router.app_for(req),
    () => {
      router.check() catch {
        @web.HttpError::Internal(message) => raise StartError(message)
        _ => raise StartError("invalid host routes")
      }
    },
    cert_path,
    key_path,
    config,
    on_ready,
  )
}

///|
async fn run_https_h3_selecting(
  select_app : (@web.Request) -> @web.App,
  validate : () -> Unit raise,
  cert_path : String,
  key_path : String,
  config : Config,
  on_ready : (Int32) -> Unit,
  single_app? : @web.App,
) -> Unit {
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
  let tls = prepare_owned_tls(cert_path, key_path, config)
  defer tls.close()
  let quic = prepare_h3_config(cert_path, key_path, config)
  defer quic.close()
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
            serve_bound_h3(select_app, udp, quic, config, draining)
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
