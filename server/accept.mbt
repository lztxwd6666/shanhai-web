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
) -> Unit {
  let limit = @async.Semaphore(config.max_connections)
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
  })
}
