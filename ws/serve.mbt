///|
/// Serving a WebSocket from a Shanhai handler.
///
/// The handler validates the upgrade, asks for `permessage-deflate` if the
/// client offered it, and returns a response whose takeover runs the connection
/// loop. `serve` is that loop, written once so an application does not have to
/// re-derive it.
///
/// ```moonbit
/// fn chat(req : @web.Request) -> @web.Response {
///   let key = @ws.validate(req) catch {
///     _ => return @web.Response::text("bad").status(400)
///   }
///   let deflate = @ws.negotiate(req)
///   @ws.accept(req, key, deflate?=deflate, async fn(conn) {
///     while conn.recv() is Some(message) {
///       let text = message.text().unwrap_or("")
///       conn.send_text("echo: " + text)
///     }
///   })
/// }
/// ```

///|
/// The 101 response plus a takeover that runs `on_open(conn)`.
///
/// `deflate` is the negotiated extension, or `None`. The connection's read and
/// write callbacks are the upgraded connection's raw byte stream, so the same
/// `Conn` state machine works over plaintext and TLS.
pub fn accept(
  req : @web.Request,
  key : String,
  deflate? : PerMessageDeflate,
  on_open : async (Conn) -> Unit,
) -> @web.Response {
  let response = upgrade_response(req, key, deflate?)
  response.upgrade(async fn(sink, read) {
    // The upgrade gives a `BodySink` for writes and a raw reader for bytes.
    // `Conn` wants a `(Int32) -> Bytes?` read and a `Bytes -> Unit` write.
    let write = async fn(data : Bytes) { @web.BodySink::write(sink, data) }
    let conn = Conn::new(read=async fn(_max_len) { read() }, write~)
    match deflate {
      Some(config) => conn.enable_deflate(config~)
      None => ()
    }
    // `on_open` is application work. A business error ends the socket
    // normally (1000); a cancellation is not an error and means the server is
    // going away, so the peer gets 1001. The close frame is written under
    // `protect_from_cancel`: the socket is already cancelled, and the whole
    // point is that this frame still goes out.
    let outcome = @async.handle_cancellation(async fn() {
      on_open(conn) catch {
        _ => ()
      }
    })
    match outcome {
      Some(_) =>
        @async.protect_from_cancel(async fn() { conn.close() catch { _ => () } })
      None =>
        @async.protect_from_cancel(async fn() {
          conn.fail(1001) catch {
            _ => ()
          }
        })
    }
  })
}
