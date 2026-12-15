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
