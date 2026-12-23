///|
priv enum H3Continue {
  ContinueQueued
  ContinueBlocked
  ContinueSent
}

///|
/// A recognized upload may request an interim head when its declared length
/// fits the cap, or when a bounded streaming request is still open and leaves
/// the length unspecified.
fn PendingRequest::wants_continue(
  self : PendingRequest,
  more_frames : Bool?,
) -> Bool {
  guard self.route is Some((_, req, matched)) &&
    matched.route_pattern() is Some(_) &&
    req.verb() is (@http.Post | @http.Put | @http.Patch) &&
    more_frames != Some(false) else {
    return false
  }
  let headers = req.inner().headers()
  guard headers.get_all("expect") is [_] && @http.expect_of(headers) is Continue else {
    return false
  }
  match headers.get_all("content-length") {
    [] => more_frames == Some(true) && self.inbound is Some(_) && self.cap > 0L
    [raw] if !raw.is_empty() && raw.iter().all(ch => '0' <= ch && ch <= '9') => {
      let length = @string.parse_int64(raw) catch { _ => return false }
      length > 0L && length <= self.cap
    }
    _ => false
  }
}

///|
/// Advance initial informational heads before final worker commands. The UDP
/// owner is the only task calling the provider.
fn H3Connection::advance_continue(self : H3Connection, retry : Bool) -> Bool {
  guard !self.continues.is_empty() else { return false }
  let mut wrote = false
  let changed : Array[(Int64, H3Continue)] = []
  let failed : Array[Int64] = []
  for stream, state in self.continues {
    guard state is ContinueQueued || (retry && state is ContinueBlocked) else {
      continue
    }
    let sent = self.conn.try_send_response(
      stream,
      [(":status", "100")],
      fin=false,
    ) catch {
      _ => {
        failed.push(stream)
        continue
      }
    }
    changed.push((stream, if sent { ContinueSent } else { ContinueBlocked }))
    wrote = wrote || sent
  }
  for entry in changed {
    self.continues[entry.0] = entry.1
  }
  for stream in failed {
    self.continues.remove(stream)
    if self.pending.get(stream) is Some({ inbound: Some(input), .. }) {
      input.close()
    }
    self.pending.remove(stream)
    if self.outbound.get(stream) is Some(out) {
      out.close()
    }
    if self.workers.get(stream) is Some(task) {
      task.cancel()
    }
    self.conn.stop_request_body(stream) catch {
      _ => ()
    }
    self.conn.cancel_response(stream)
    wrote = true
  }
  wrote
}
