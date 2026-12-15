///|
/// SETTINGS can arrive in a batch or between DATA frames. A change to
/// INITIAL_WINDOW_SIZE can also unblock waiting response writers.
async fn ack_h2_settings(
  conn : @http2.Http2Conn,
  transport : &Transport,
  lock : @async.Mutex,
  windows : @async.Cond,
) -> Unit {
  while conn.take_settings_to_ack() {
    lock_write(lock, transport, @http2.settings_ack_frame())
    windows.broadcast()
  }
}

///|
/// Return credit for a consumed frame to both flow-control windows. Padding
/// counts on the wire but does not contribute to the application's body cap.
async fn credit_h2_data(
  conn : @http2.Http2Conn,
  transport : &Transport,
  lock : @async.Mutex,
  id : Int32,
  n : Int32,
) -> Unit {
  let (conn_inc, stream_inc) = conn.consume_received(n, stream_id=id)
  if conn_inc == 0 && stream_inc == 0 {
    return
  }
  let update = @buffer.Buffer()
  if conn_inc > 0 {
    update.write_bytesview(@http2.window_update_frame(0, conn_inc))
  }
  if stream_inc > 0 {
    update.write_bytesview(@http2.window_update_frame(id, stream_inc))
  }
  lock_write(lock, transport, update.to_bytes())
}

///|
/// All response DATA, including ordinary buffered bodies, shares the same
/// connection credit. An unlocked check is only a hint: another task can
/// write, or the peer can change SETTINGS, while we queue for the mutex.
async fn H2Sink::send(
  self : H2Sink,
  data : BytesView,
  end_stream~ : Bool,
) -> Bool {
  let id = self.stream_id
  let mut offset = 0
  while offset < data.length() {
    if self.conn.send_credit(id) <= 0 {
      if self.conn.is_closed() || !self.conn.has_stream(id) {
        return false
      }
      // Wait outside both the lock and cancellation shield. The reader
      // signals on WINDOW_UPDATE, SETTINGS, reset and connection shutdown.
      self.cond.wait()
      continue
    }
    let sent = @async.protect_from_cancel(async fn() {
      self.lock.acquire()
      defer self.lock.release()
      let allowed = min_i32(
        self.conn.send_credit(id),
        self.conn.max_frame_size(),
      )
      let n = min_i32(allowed, data.length() - offset)
      guard n > 0 else { return 0 }
      let next = offset + n
      let frame = @http2.encode_data(
        id,
        data[offset:next],
        end_stream=end_stream && next == data.length(),
      )
      // Reserve before suspending on a transport write (RFC 9113 §6.9).
      self.conn.consume_send(id, n)
      self.transport.write_all(frame) catch {
        _ => return -1
      }
      n
    })
    guard sent >= 0 else { return false }
    offset = offset + sent
  }
  true
}
