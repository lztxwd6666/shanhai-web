///|
/// Keep receiving packets briefly after the last admitted exchange so queued
/// final bytes are not retired merely because the app finished. This is a
/// grace period, not proof of delivery or a substitute for the hard deadline.
const H3_DRAIN_GRACE_MS : Int64 = 250L

///|
/// During drain last_admitted is frozen. Requests on already allocated lower
/// QUIC streams can finish opening below the same exclusive GOAWAY cutoff.
fn H3Connection::drain_cutoff(self : H3Connection) -> Int64? {
  if self.last_admitted <= 0x3ffffffffffffff8L {
    Some(self.last_admitted + 4L)
  } else {
    None
  }
}

///|
fn h3_progress_drain(
  active : Map[String, H3Connection],
  initials : Map[String, H3Connection],
) -> Unit {
  let retired = []
  for state in active.values() {
    if state.conn.is_closed() ||
      (
        !state.conn.h3_ready() &&
        state.pending.is_empty() &&
        state.workers.is_empty()
      ) {
      retired.push(state)
      continue
    }
    if !state.goaway_complete {
      // The server cutoff is exclusive: keep every request already admitted.
      // There is no representable cutoff above the largest valid request ID.
      if state.drain_cutoff() is Some(cutoff) {
        state.goaway_complete = state.conn.try_send_goaway(cutoff) catch {
          _ => true // An older provider may omit GOAWAY; still drain locally.
        }
      } else {
        state.goaway_complete = true
      }
      state.flush()
    }
    if state.pending.is_empty() && state.workers.is_empty() {
      if state.conn.is_draining() {
        retired.push(state)
      } else if state.quiet_since is Some(since) {
        let elapsed = @bench.monotonic_clock_end(since)
        state.quiet_sweeps += 1
        if elapsed >= H3_DRAIN_GRACE_MS.to_double() * 1000 ||
          (elapsed.is_nan() && state.quiet_sweeps >= 50) {
          retired.push(state)
        }
      } else {
        state.quiet_since = Some(@bench.monotonic_clock_start())
      }
    }
  }
  for state in retired {
    h3_release(state, active, initials)
  }
}
