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
/// `Conn` state machine works over plaintext and TLS. The callback owns the
/// reader and writer until return; finish its child tasks before returning.
/// Normal return has a 1000 ms cooperative grace for Close 1000 and the
/// peer reply. A handler error attempts only a bounded Close 1000 if open;
/// cancellation instead attempts a bounded best-effort Close 1001 if open.
/// Neither error nor cancellation waits for a reply.
pub fn accept(
  req : @web.Request,
  key : String,
  deflate? : PerMessageDeflate,
  on_open : async (Conn) -> Unit,
) -> @web.Response {
  accept_response(upgrade_response(req, key, deflate?), deflate, on_open)
}

///|
/// Upgrade using the first server-preferred token present in the client's offers.
///
/// Matching is case-sensitive across all Sec-WebSocket-Protocol fields.
/// Only HTTP tokens in `supported` are eligible. With no match, the handshake
/// omits the protocol header and the callback receives `None`. Use `accept`
/// for an endpoint that does not negotiate any application subprotocol.
/// As with `accept`, validate the incoming request before passing its key.
/// The callback return and cancellation close-grace behavior is the same.
pub fn accept_with_protocols(
  req : @web.Request,
  key : String,
  supported~ : Array[String],
  deflate? : PerMessageDeflate,
  on_open : async (Conn, String?) -> Unit,
) -> @web.Response {
  let offers = req.inner().headers().get_all("sec-websocket-protocol")
  let selected = select_server_protocol(supported, offers)
  let response = upgrade_response(req, key, deflate?)
  let response = match selected {
    Some(token) => response.header("Sec-WebSocket-Protocol", token)
    None => response
  }
  accept_response(response, deflate, async fn(conn) { on_open(conn, selected) })
}

///|
fn select_server_protocol(
  supported : Array[String],
  offers : Array[String],
) -> String? {
  for candidate in supported {
    if @http.is_token(candidate) {
      for field in offers {
        for offered in @http.split_list(field) {
          if offered == candidate {
            return Some(candidate)
          }
        }
      }
    }
  }
  None
}

///|
fn accept_response(
  response : @web.Response,
  deflate : PerMessageDeflate?,
  on_open : async (Conn) -> Unit,
) -> @web.Response {
  response.upgrade(async fn(sink, read) {
    // The upgrade gives a `BodySink` for writes and a raw reader for bytes.
    // `Conn` wants a `(Int32) -> Bytes?` read and a `Bytes -> Unit` write.
    let write = async fn(data : Bytes) { @web.BodySink::write(sink, data) }
    let conn = Conn::new(read=async fn(_max_len) { read() }, write~)
    // Once the takeover returns, the server driver releases the transport;
    // no retained application handle may start another frame.
    defer {
      conn.close_state = Closed
    }
    match deflate {
      Some(config) => conn.enable_deflate(config~)
      None => ()
    }
    // `on_open` owns the reader and writer until it returns. Only a
    // successful return receives the normal peer-reply grace. Business
    // errors keep the best-effort 1000 write; cancellation attempts 1001.
    // Returning from an already-closed connection does neither.
    let outcome = @async.handle_cancellation(async fn() {
      on_open(conn) catch {
        _ => {
          if @async.is_being_cancelled() {
            @async.pause()
          }
          return false
        }
      }
      true
    })
    match outcome {
      Some(normal) =>
        if @async.handle_cancellation(() => conn.finish_returned_handler(normal))
          is None {
          conn.finish_cancelled_handler()
        }
      None => conn.finish_cancelled_handler()
    }
  })
}
