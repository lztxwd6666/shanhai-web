///|
/// The response head for HTTP/3: `:status` first, connection-specific fields
/// dropped, cookies as `set-cookie`, and no `content-length` on a bodyless
/// status (RFC 9114 §4, RFC 9110 §8.6).
fn h3_response_head(
  response : @web.Response,
) -> (Array[(String, String)], Int32) {
  let status = response.inner().status().code
  let headers : Array[(String, String)] = [(":status", status.to_string())]
  let source = response.inner().headers()
  let hop_names = response_hop_names(source)
  source.each(fn(name, value) {
    if is_nominated_response_hop(name, hop_names) {
      return
    }
    let lower = @util.to_lower(name)
    match lower {
      "connection"
      | "keep-alive"
      | "proxy-connection"
      | "transfer-encoding"
      | "te"
      | "content-length"
      | "upgrade" => ()
      _ => headers.push((lower, value))
    }
  })
  for cookie in response.cookies() {
    headers.push(("set-cookie", cookie))
  }
  // HEAD describes the GET representation. Never forward a stale field
  // when the producer or the buffered bytes determine the actual length.
  let length = if response.is_streaming() {
    response.stream_length()
  } else {
    response.content_length()
  }
  if response.inner().status().allows_body() && length is Some(n) && n >= 0L {
    headers.push(("content-length", n.to_string()))
  }
  // Date is a MUST for non-1xx responses (RFC 9110 §6.6.1); the HTTP/1.x
  // serializer adds it, HTTP/3 builds its own field list.
  let mut has_date = false
  for h in headers {
    if h.0 == "date" {
      has_date = true
    }
  }
  if !has_date {
    match @http.date_header(status) {
      Some(value) => headers.push(("date", value))
      None => ()
    }
  }
  (headers, status)
}

///|
/// Stream-local writes preserve the unsent suffix while the shared UDP loop
/// receives credit and ACKs (RFC 9000 §4, quiche h3::Connection::send_body).
async fn H3Outbound::write_chunk(self : H3Outbound, data : Bytes) -> Unit {
  let mut offset = 0
  while offset < data.length() {
    // Bound copies into the FFI even when the peer grants only a small window.
    let stop = offset + (data.length() - offset).min(16384)
    let accepted = self.submit(Body(data[offset:stop], false))
    guard accepted > 0 else {
      raise Failure("HTTP/3 response made no progress")
    }
    offset = offset + accepted
  }
}

///|
/// Do not FIN until the producer has returned successfully, even if it
/// explicitly ended its sink. Failed producers reset just this stream.

///|
/// The outcome metadata an HTTP/3 request contributes when its response is
/// completed: verb, path, matched route pattern, and outcome classification.
fn PendingRequest::outcome_meta(
  self : PendingRequest,
) -> (String, String, String?, @web.RequestOutcomeKind) {
  let (verb, path, route_pattern) = match self.route {
    Some((_, request, matched)) =>
      (request.verb().text(), request.path(), matched.route_pattern())
    None => (self.method_text, self.path_text, None)
  }
  let kind : @web.RequestOutcomeKind = if self.route is None {
    ParseError
  } else if self.overflow {
    BodyTooLarge
  } else {
    Completed
  }
  (verb, path, route_pattern, kind)
}

///|
/// Report one completed HTTP/3 response to an observer, if configured.
fn record_h3_completion(
  observer : @web.RequestObserver?,
  started : Int64,
  verb : String,
  path : String,
  status : Int32,
  kind : @web.RequestOutcomeKind,
  route_pattern : String?,
) -> Unit {
  match observer {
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
          None,
        ),
      )
    None => ()
  }
}

///|
async fn write_h3_response(
  out : H3Outbound,
  observer : @web.RequestObserver?,
  pending : PendingRequest,
  response_write_observer? : (@web.WireProtocol, Int32, String?) -> Unit raise,
) -> Unit {
  let (outcome_verb, outcome_path, route_pattern, outcome_kind) = pending.outcome_meta()
  let (verb, response) = pending.dispatch()
  let response = prepare_trailer_response(
    response,
    verb,
    if out.supports_trailers {
      None
    } else {
      Some(501)
    },
  )
  let status = response.inner().status().code
  let (headers, _) = h3_response_head(response)
  let payload = response.inner().wire_body(verb)
  let has_body = if response.is_streaming() {
    should_run_producer(verb, response.inner().status())
  } else {
    payload.length() > 0
  }
  ignore(out.submit(Head(headers, !has_body)))
  if !has_body {
    if response_write_observer is Some(_) && outcome_kind is Completed {
      notify_response_write(
        response_write_observer,
        Http3,
        Confirmed,
        status,
        route_pattern,
      )
    }
    record_h3_completion(
      observer,
      pending.started,
      outcome_verb,
      outcome_path,
      status,
      outcome_kind,
      route_pattern,
    )
    return
  }
  match response.take_stream() {
    Some(produce) => {
      let sink : H3Sink = {
        out,
        lock: @async.Mutex(),
        expected: response.stream_length(),
        written: 0L,
        failed: false,
        ended: false,
      }
      if response.trailers() is Some(trailers) {
        let writer = TrailerSink::new(sink)
        produce(writer)
        guard writer.seal() && !sink.failed else {
          raise Failure("incomplete HTTP/3 stream")
        }
        ignore(out.submit(Trailers(trailers.finish())))
      } else {
        produce(sink)
      }
      if sink.failed || (sink.expected is Some(n) && n != sink.written) {
        raise Failure("incomplete HTTP/3 stream")
      }
    }
    None => out.write_chunk(payload)
  }
  if response.trailers() is None {
    ignore(out.submit(Body(b""[:], true)))
  }
  if response_write_observer is Some(_) && outcome_kind is Completed {
    notify_response_write(
      response_write_observer,
      Http3,
      Confirmed,
      status,
      route_pattern,
    )
  }
  record_h3_completion(
    observer,
    pending.started,
    outcome_verb,
    outcome_path,
    status,
    outcome_kind,
    route_pattern,
  )
}

///|
struct H3Sink {
  out : H3Outbound
  lock : @async.Mutex
  expected : Int64?
  mut written : Int64
  mut failed : Bool
  mut ended : Bool
}

///|
pub impl @web.BodySink for H3Sink with fn write(self, data) {
  self.lock.acquire()
  defer self.lock.release()
  if self.ended || data.length() == 0 {
    return
  }
  if self.expected is Some(n) && data.length().to_int64() > n - self.written {
    self.failed = true
    raise Failure("HTTP/3 stream exceeded its declared length")
  }
  errdefer {
    self.failed = true
  }
  self.out.write_chunk(data)
  self.written = self.written + data.length().to_int64()
}

///|
pub impl @web.BodySink for H3Sink with fn end(self) {
  self.lock.acquire()
  defer self.lock.release()
  self.ended = true
}
