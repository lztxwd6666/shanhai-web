///|
/// Accept connections until cancelled, then close the listening socket before
/// waiting for the accepted connections to drain.
///
/// `TcpServer::run_forever` closes its listener in a `defer` that runs after
/// the whole task group, which means during a drain the port stays bound: new
/// clients complete a TCP connect into the backlog and are never served. A
/// shutdown wants the opposite order — stop accepting first, then let the
/// connections that were already accepted reach a protocol boundary.
///
/// The listener is closed exactly once, here; each connection handler closes
/// its own socket. The concurrency cap is a semaphore acquired before
/// `accept`, matching `run_forever`: a peer beyond the cap waits in the
/// backlog instead of occupying a task.
async fn serve_connections(
  server : @socket.TcpServer,
  config : Config,
  handle : async (@socket.Tcp) -> Unit,
  on_admission_closed? : () -> Unit,
) -> Unit {
  // `serve_forever` also accepts a listener supplied by the caller. It
  // therefore needs this guard even though our own bind validates first.
  let limit = {
    errdefer server.close()
    check_listener_limits(config)
    @async.Semaphore(config.max_connections)
  }
  @async.with_task_group(group => {
    let outcome = @async.handle_cancellation(async fn() {
      for ;; {
        limit.acquire()
        let conn = server.accept() catch {
          _ => {
            // A failed accept is fatal for the loop; release the slot the
            // failed accept reserved and let the listener close below.
            limit.release()
            return
          }
        }
        group.spawn_bg(no_wait=true, allow_failure=true, () => {
          defer limit.release()
          handle(conn)
        })
      }
    })
    // Reached on cancellation (`None`) and when accepting failed (`Some`).
    // Either way the close happens in this coroutine, before the group starts
    // waiting for the accepted connections — that ordering is the point.
    ignore(outcome)
    server.close()
    // A paired supervisor must clear readiness and begin peer drain now,
    // not after the connection group finishes joining accepted handlers.
    if on_admission_closed is Some(notify) {
      notify()
    }
  })
}

///|
/// Validate direct configuration as strictly as the environment overrides.
/// In particular, never construct a semaphore with zero permits.
fn check_listener_limits(config : Config) -> Unit raise StartError {
  ignore(require_positive("max_connections", config.max_connections))
  ignore(require_positive("head_timeout_ms", config.head_timeout_ms))
  ignore(require_positive("body_timeout_ms", config.body_timeout_ms))
  ignore(require_positive("idle_timeout_ms", config.idle_timeout_ms))
}

///|
/// Parse the effective TCP address with the same limits for check and bind.
fn checked_tcp_address(config : Config) -> @socket.Addr raise StartError {
  check_listener_limits(config)
  @socket.Addr::parse("\{config.host}:\{config.port}") catch {
    _ =>
      raise StartError(
        "bad listen address: \{config.host}:\{config.port}; use numeric IPv4 (127.0.0.1) or bracketed IPv6 ([::1])",
      )
  }
}

///|
/// Check the numeric listen address, connection cap and read deadlines without
/// binding a socket. Success does not mean the address or port is available.
pub fn Config::check_tcp_listener(self : Config) -> Unit raise StartError {
  ignore(checked_tcp_address(self))
}

///|
/// Both TCP listeners report an invalid configuration before opening a port.
async fn bind_listener(config : Config) -> @socket.TcpServer raise StartError {
  let addr = checked_tcp_address(config)
  @socket.TcpServer(
    addr,
    reuse_addr=config.reuse_addr,
    reuse_port_lb=config.reuse_port,
  ) catch {
    _ => raise StartError("cannot bind \{config.host}:\{config.port}")
  }
}
