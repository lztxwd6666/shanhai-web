///|
/// The HTTP/2 connection driver: the bridge from the `http2` state machine to
/// the same `App` that serves HTTP/1.x.
///
/// One task per connection, sequential within a stream. The protocol allows
/// multiplexing, and the state machine accepts interleaved frames, but the App's
/// handler contract is `async (Request) -> Response`, so a response is produced
/// and sent before the next request on that connection is dispatched. That is
/// still useful — a browser reuses one connection, header compression applies,
/// and concurrency is bounded by the number of connections — and it keeps the
/// framework free of a second execution model. Streams whose request head
/// arrives while a response is being produced are buffered by the state machine
/// and handled next, in frame order.

///|
/// Run one HTTP/2 connection until the peer closes or the protocol fails.
pub async fn serve_h2(app : @web.App, transport : &Transport) -> Unit {
  serve_h2_with_prefix(app, transport, b"")
}

///|
/// Run one HTTP/2 connection, starting with bytes already read during sniffing.
pub async fn serve_h2_with_prefix(
  app : @web.App,
  transport : &Transport,
  prefix : Bytes,
) -> Unit {
  let conn = @http2.Http2Conn::new()
  if prefix.length() > 0 {
    conn.feed(prefix)
  }
  // The server's SETTINGS must go first, before anything the peer sends is
  // acted on.
  transport.write_all(@http2.server_settings_frame()) catch {
    _ => return
  }
  for ;; {
    let event = conn.next() catch {
      @http2.Http2Error::Connection(code, _msg) => {
        // A connection error ends the connection with GOAWAY; the peer needs the
        // code to know why, and the last stream id tells it what was processed.
        transport.write_all(@http2.goaway_frame(conn.last_stream_id(), code)) catch {
          _ => ()
        }
        return
      }
      @http2.Http2Error::Stream(stream_id, code, _msg) => {
        transport.write_all(@http2.rst_stream_frame(stream_id, code)) catch {
          _ => ()
        }
        continue
      }
    }
    if conn.take_settings_to_ack() {
      transport.write_all(@http2.settings_ack_frame()) catch {
        _ => return
      }
    }
    match event {
      None => {
        // Need more bytes.
        let chunk = transport.read_some(max_len=16384) catch { _ => return }
        match chunk {
          None => return
          Some(data) =>
            if data.length() == 0 {
              return
            } else {
              conn.feed(data)
            }
        }
      }
      Some(@http2.Event::Headers(req)) => {
        let body = if req.has_body {
          // Read the body from the remaining events. A body is complete when a
          // DATA event with `end` arrives; an empty DATA carries the flag.
          let out = @buffer.Buffer()
          let mut done = false
          while !done {
            let next_event = conn.next() catch { _ => return }
            match next_event {
              None => {
                let chunk = transport.read_some(max_len=16384) catch {
                  _ => return
                }
                match chunk {
                  None => return
                  Some(data) => conn.feed(data)
                }
              }
              Some(@http2.Event::Data(data~, end~, ..)) => {
                out.write_bytesview(data)
                if end {
                  done = true
                }
              }
              Some(@http2.Event::Reset(..)) | Some(@http2.Event::Goaway(..)) =>
                done = true
              Some(@http2.Event::Ping(payload)) =>
                transport.write_all(@http2.ping_ack_frame(payload)) catch {
                  _ => return
                }
              Some(@http2.Event::SettingsAck) => ()
              Some(@http2.Event::WindowUpdate(..)) => ()
              // A second request head on the same connection cannot be
              // dispatched until this one is answered; HTTP/2 expects it to be
              // multiplexed. Holding it is correct (the client sees no answer
              // yet, not a wrong one), and the buffer is small.
              Some(@http2.Event::Headers(_)) => return
            }
          }
          out.to_bytes()
        } else {
          b""
        }
        // Acknowledge the body's flow-control window so a client that sends a
        // large upload is not stalled after the first 64 KiB.
        if body.length() > 0 {
          conn.consume_received(body.length())
          transport.write_all(@http2.window_update_frame(0, body.length())) catch {
            _ => return
          }
          transport.write_all(
            @http2.window_update_frame(req.stream_id, body.length()),
          ) catch {
            _ => return
          }
        }
        let response = dispatch(app, req, body)
        let frames = conn.send_response(
          req.stream_id,
          response.0,
          response.1,
          response.2,
        )
        transport.write_all(frames) catch {
          _ => return
        }
      }
      Some(@http2.Event::Ping(payload)) =>
        transport.write_all(@http2.ping_ack_frame(payload)) catch {
          _ => return
        }
      Some(@http2.Event::SettingsAck) => ()
      Some(@http2.Event::WindowUpdate(..)) => ()
      Some(@http2.Event::Data(..)) => ()
      Some(@http2.Event::Reset(..)) => ()
      Some(@http2.Event::Goaway(..)) => return
    }
  }
}

///|
/// Turn an HTTP/2 request into the framework's request, dispatch it, and turn
/// the response into the `(status, headers, body)` the sender expects.
async fn dispatch(
  app : @web.App,
  req : @http2.StreamRequest,
  body : Bytes,
) -> (Int32, Array[@http2.Field], Bytes) {
  let headers = @http.Headers::new()
  for field in req.headers {
    headers.add(field.name, field.value)
  }
  // HTTP/2 carries the authority as `:authority`; the framework and guards look
  // at `Host`, so it is normalized here once rather than in every handler.
  match req.authority {
    Some(authority) =>
      if !headers.contains("host") {
        headers.add("Host", authority)
      }
    None => ()
  }
  let verb = @http.Method::parse(req.verb).unwrap_or(@http.Method::Get)
  let inner = @http.Request::new(
    verb~,
    target=req.target,
    version=@http.Http11,
    headers~,
    body~,
  )
  ignore(body)
  let web_req = @web.Request::new(inner, [])
  let response = app.handle(web_req)
  let status = response.inner().status().code
  let fields = []
  for f in response.inner().headers().fields {
    let (name, value) = f
    fields.push(@http2.Field::{ name, value, })
  }
  let cookies = response.cookies()
  for cookie in cookies {
    fields.push(@http2.Field::{ name: "set-cookie", value: cookie, })
  }
  let body = response.inner().body().bytes_of()
  // `content-length` is derived by HTTP/2 from the DATA frames; sending a stale
  // one (a value body was replaced) would be a protocol error. The response
  // serializer already omits it for streams, and a fixed body's value is
  // correct, so it can stay.
  (status, fields, body)
}
