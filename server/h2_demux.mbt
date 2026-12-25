///|
/// A single reader advances the connection's HPACK and flow-control state.
/// Each pending stream owns the route decision and cap selected by its own
/// request head. A slow upload cannot hold back dispatch of another stream.
priv struct H2Reader {
  select_app : (@web.Request) -> @web.App
  group : @async.TaskGroup
  conn : @http2.Http2Conn
  transport : &Transport
  lock : @async.Mutex
  windows : @async.Cond
  pending : Map[Int32, H2Incoming]
  mut highest_dispatched : Int32
  request_observer : @web.RequestObserver?
  response_write_observer : ((@web.WireProtocol, Int32, String?) -> Unit raise)?
  decorate_response : ((@web.Response) -> @web.Response)?
}

///|
/// Report one completed H2 stream outcome to the configured observer.
fn H2Reader::record_outcome(
  self : H2Reader,
  started : Int64,
  verb : String,
  path : String,
  status : Int32,
  kind : @web.RequestOutcomeKind,
  route_pattern : String?,
) -> Unit {
  match self.request_observer {
    Some(observer) =>
      call_request_observer(
        observer,
        make_request_outcome(
          started,
          verb,
          path,
          status,
          kind,
          route_pattern,
          self.transport.peer_addr(),
        ),
      )
    None => ()
  }
}

///|
async fn H2Reader::head(self : H2Reader, req : @http2.StreamRequest) -> Unit {
  let id = req.stream_id
  let started = @async.now()
  guard @http.Method::parse(req.verb) is Some(verb) else {
    self.reject(id, 400, "bad request", req.has_body)
    self.record_outcome(started, req.verb, req.target, 400, ParseError, None)
    return
  }
  let headers = request_headers(req)
  let probe = @web.Request::new(
    @http.Request::new(
      verb~,
      target=req.target,
      version=@http.Http11,
      headers~,
      body=b"",
    ),
    [],
  ).with_wire_protocol(@web.WireProtocol::Http2)
  if self.transport.peer_addr() is Some(peer) {
    probe.extensions().set(@web.PEER_ADDR_KEY, peer)
  }
  let app = (self.select_app)(probe)
  let matched = app.lookup(probe)
  let route_pattern = matched.route_pattern()
  let cap = matched.body_limit().unwrap_or(default_body_limit)
  let limit = if cap > max_buffered_body { max_buffered_body } else { cap }
  // RFC 9110 §10.1.1: a waiting sender needs an immediate final status
  // or permission to proceed. HTTP/2 uses END_STREAM, not Content-Length,
  // to decide whether there is still a body to read (RFC 9113 §8.1).
  match @http.expect_of(headers) {
    @http.Expect::None => ()
    @http.Expect::Unsupported(_) => {
      self.reject(id, 417, "", req.has_body)
      self.record_outcome(
        started,
        probe.verb().text(),
        probe.path(),
        417,
        ExpectationFailed,
        route_pattern,
      )
      return
    }
    @http.Expect::Continue =>
      if req.has_body {
        let framing = @http.framing_of(headers, is_request=true) catch {
          _ => {
            self.reject(id, 400, "", true)
            self.record_outcome(
              started,
              probe.verb().text(),
              probe.path(),
              400,
              ParseError,
              route_pattern,
            )
            return
          }
        }
        if framing is @http.Framing::Length(n) && n > limit {
          self.reject(id, 413, "", true)
          self.record_outcome(
            started,
            probe.verb().text(),
            probe.path(),
            413,
            BodyTooLarge,
            route_pattern,
          )
          return
        }
        lock_write(
          self.lock,
          self.transport,
          @http2.encode_headers(id, 100, [], end_stream=false),
        )
      }
  }
  if !req.has_body && !matched.is_streaming() {
    self.dispatch(id, app, probe, matched, started)
    return
  }
  let incoming : H2Incoming = {
    trailer_names: if matched.is_streaming() {
      None
    } else {
      requested_trailer_names(headers)
    },
    completion_fields: None,
    app,
    probe,
    matched,
    limit,
    received: 0L,
    buffer: @buffer.Buffer(),
    ready: @async.Cond::Cond(),
    ended: !req.has_body,
    failure: None,
    started,
  }
  if req.has_body {
    self.pending[id] = incoming
  }
  if matched.is_streaming() {
    self.dispatch(
      id,
      app,
      probe.with_payload(incoming.payload()),
      matched,
      started,
    )
  }
}

///|
fn H2Reader::capture_trailers(
  self : H2Reader,
  stream : Int32,
  fields : Array[@http2.Field],
) -> Unit {
  if self.pending.get(stream) is Some(incoming) &&
    incoming.trailer_names is Some(names) &&
    fields.length() == names.length() {
    incoming.completion_fields = collect_request_trailers(
      names,
      fields.map(field => (field.name, field.value)),
    )
  }
}

///|
async fn H2Reader::data(
  self : H2Reader,
  id : Int32,
  data : Bytes,
  end : Bool,
) -> Unit {
  // Credit all streams, including a frame already in flight when a
  // handler completed early. Padding is not part of the route byte cap.
  credit_h2_data(self.conn, self.transport, self.lock, id, data.length())
  guard self.pending.get(id) is Some(incoming) else {
    if end {
      self.conn.finish_stream(id)
    }
    return
  }
  let got = incoming.received + data.length().to_int64()
  if got > incoming.limit {
    self.pending.remove(id)
    if incoming.matched.is_streaming() {
      incoming.stop(@http.BodyError::TooLarge(limit=incoming.limit, got~))
    } else {
      self.reject(id, 413, "payload too large", !end)
      self.record_outcome(
        incoming.started,
        incoming.probe.verb().text(),
        incoming.probe.path(),
        413,
        BodyTooLarge,
        incoming.matched.route_pattern(),
      )
    }
    return
  }
  incoming.received = got
  incoming.buffer.write_bytesview(data)
  if end {
    self.pending.remove(id)
    incoming.ended = true
  }
  if incoming.matched.is_streaming() {
    incoming.ready.signal()
  } else if end {
    let buffered = incoming.probe.with_body(incoming.buffer.to_bytes())
    let request = if incoming.completion_fields is Some(fields) &&
      request_trailer_length_matches(
        buffered.inner().headers(),
        incoming.received,
      ) {
      buffered.with_completed_trailers(fields)
    } else {
      buffered
    }
    self.dispatch(id, incoming.app, request, incoming.matched, incoming.started)
  }
}

///|
/// Never dispatch a partial buffered body. Wake a streaming handler so
/// read_all can distinguish a failed exchange from a clean END_STREAM.
fn H2Reader::cancel_upload(self : H2Reader, id : Int32) -> Unit {
  if self.pending.remove_and_get(id) is Some(incoming) {
    incoming.stop(@http.BodyError::BadLength("request stream closed"))
  }
  self.windows.broadcast()
}

///|
fn H2Reader::stop_reading(self : H2Reader) -> Unit {
  for _, incoming in self.pending {
    incoming.stop(@http.BodyError::BadLength("unexpected EOF in request body"))
  }
  self.pending.clear()
  // A task waiting for credit cannot wait for group teardown: the group
  // itself is waiting for that task. Wake it as soon as reads stop.
  self.conn.mark_closed()
  self.windows.broadcast()
}

///|
fn H2Reader::dispatch(
  self : H2Reader,
  id : Int32,
  app : @web.App,
  request : @web.Request,
  matched : @web.Resolved,
  started : Int64,
) -> Unit {
  // Bodies can finish out of order. GOAWAY must cover every dispatched
  // stream, not just the one which happened to finish its upload last.
  if id > self.highest_dispatched {
    self.highest_dispatched = id
  }
  let outcome_verb = request.verb().text()
  let outcome_path = request.path()
  let route_pattern = matched.route_pattern()
  self.group.spawn_bg(no_wait=false, () => {
    guard self.conn.has_stream(id) else { return }
    let response = @async.protect_from_cancel(async fn() {
      app.handle_resolved(request, matched)
    })
    guard self.conn.has_stream(id) else { return }
    let response = prepare_trailer_response(response, request.verb(), None)
    let response = match self.decorate_response {
      Some(decorate) => decorate(response)
      None => response
    }
    let status = response.inner().status().code
    let written = self.respond(id, request.verb(), response)
    if self.response_write_observer is Some(_) {
      notify_response_write(
        self.response_write_observer,
        Http2,
        written,
        status,
        route_pattern,
      )
    }
    self.record_outcome(
      started,
      outcome_verb,
      outcome_path,
      status,
      Completed,
      route_pattern,
    )
    // An early response stops retaining an unread upload. The reader
    // still accounts for any remaining DATA until END_STREAM or reset.
    self.pending.remove(id)
  })
}

///|
async fn H2Reader::reject(
  self : H2Reader,
  id : Int32,
  code : Int32,
  reason : String,
  incomplete : Bool,
) -> Unit {
  // A final answer to Expect needs no DATA credit, even when the
  // peer chose a zero initial stream window.
  // Describe the same reason bytes the encoder will send, including a
  // zero-length reason on an early rejection.
  let body = @utf8.encode(reason)
  let (_, fields) = response_head(@web.Response::bytes(body).status(code))
  lock_write(
    self.lock,
    self.transport,
    @http2.encode_response(
      id,
      code,
      fields,
      body,
      max_frame_size=self.conn.max_frame_size(),
    ),
  )
  if incomplete {
    lock_write(
      self.lock,
      self.transport,
      @http2.rst_stream_frame(id, @http2.error_no_error()),
    )
  }
  self.conn.finish_stream(id)
}
