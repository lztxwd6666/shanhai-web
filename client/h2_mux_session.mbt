///|
priv struct H2MuxSession {
  lease : HttpsClientLease
  io_lock : @async.Mutex
  read_lock : @async.Mutex
  decoder : @http2.Decoder
  mut plain : @buffer.Buffer
  mut pending_wire : Bytes?
  streams : Map[Int32, H2MuxStream]
  upload_pulls : Map[Int32, () -> Unit]
  mut next_stream : Int32
  mut active_streams : Int32
  // Includes the handoff interval before a borrower allocates a stream.
  mut pool_borrowers : Int32
  // Includes idle probes and readers queued on read_lock without a stream.
  mut read_owners : Int32
  mut peer : @http2.ClientPeerSettings
  mut conn_send_window : Int64
  mut closed : Bool
  mut released : Bool
  mut close_reason : H2MuxIssue?
  // Present after GOAWAY. Its cutoff is applied to the active streams on receipt.
  mut peer_goaway_code : Int32?
  mut pending_head_frames : Array[@http2.Frame]?
  mut pending_head_id : Int32
}

///|
fn H2MuxSession::new(lease : HttpsClientLease) -> H2MuxSession {
  {
    lease,
    io_lock: @async.Mutex::Mutex(),
    read_lock: @async.Mutex::Mutex(),
    decoder: @http2.Decoder::new(),
    plain: @buffer.Buffer(),
    pending_wire: None,
    streams: Map([]),
    upload_pulls: Map([]),
    next_stream: 1,
    active_streams: 0,
    pool_borrowers: 0,
    read_owners: 0,
    peer: @http2.ClientPeerSettings::new(),
    conn_send_window: 65535L,
    closed: false,
    released: false,
    close_reason: None,
    peer_goaway_code: None,
    pending_head_frames: None,
    pending_head_id: 0,
  }
}

///|
fn H2MuxSession::close_issue(self : H2MuxSession) -> H2MuxIssue {
  match self.close_reason {
    Some(issue) => issue
    None => MuxClosed
  }
}

///|
fn H2MuxSession::release_if_done(self : H2MuxSession) -> Unit {
  if !self.usable() &&
    self.active_streams == 0 &&
    self.pool_borrowers == 0 &&
    self.read_owners == 0 &&
    !self.released {
    self.released = true
    self.lease.close()
  }
}

///|
fn H2MuxSession::release_pool_borrower(self : H2MuxSession) -> Unit {
  self.pool_borrowers -= 1
  self.release_if_done()
}

///|
fn H2MuxSession::release_read_owner(self : H2MuxSession) -> Unit {
  self.read_owners -= 1
  self.release_if_done()
}

///|
/// A peer GOAWAY retires admission, not streams the peer accepted. Their
/// owners release the old lease after all streams, borrowers and readers
/// leave (RFC 9113 §6.8).
fn H2MuxSession::retire_from_pool(self : H2MuxSession) -> Unit {
  if self.peer_goaway_code is Some(_) {
    self.release_if_done()
  } else {
    self.abort_session(MuxClosed)
  }
}

///|
/// Close the transport and fail every active stream. The TLS handle stays
/// alive until all stream, pool and read owners leave or return.
fn H2MuxSession::abort_session(self : H2MuxSession, issue : H2MuxIssue) -> Unit {
  if !self.closed {
    self.closed = true
    self.close_reason = Some(issue)
    for id, stream in self.streams {
      if stream.failure is None {
        stream.failure = Some(issue)
        self.streams[id] = stream
      }
    }
    self.lease.raw.close()
  }
  self.release_if_done()
}

///|
fn H2MuxSession::protocol_fail(
  self : H2MuxSession,
  message : String,
) -> H2MuxError {
  let issue = H2MuxIssue::MuxProtocol(message)
  self.abort_session(issue)
  H2MuxError::MuxIssue(issue)
}

///|
async fn H2MuxSession::send_rst_quiet(self : H2MuxSession, id : Int32) -> Unit {
  if self.closed {
    return
  }
  self.write_bytes(@http2.rst_stream_frame(id, @http2.error_cancel())) catch {
    _ => ()
  }
}

///|
async fn H2MuxSession::probe(self : H2MuxSession) -> Bool raise H2MuxError {
  self.read_owners += 1
  defer self.release_read_owner()
  self.read_lock.acquire()
  defer self.read_lock.release()
  guard self.usable() && self.active_streams == 0 else { return false }
  let token = b"shanhai!"
  let out = @buffer.Buffer()
  @http2.encode_frame(out, Ping, 0, 0, token[:])
  self.write_bytes(out.to_bytes())
  for _ in 0..<16 {
    let frame = self.read_frame()
    if frame.header.kind is Ping &&
      frame.header.stream_id == 0 &&
      frame.payload == token &&
      (frame.header.flags & @http2.flag_ack()) != 0 {
      return self.usable()
    }
    self.handle_frame(frame)
    if !self.usable() {
      return false
    }
  }
  false
}

///|
fn H2MuxSession::usable(self : H2MuxSession) -> Bool {
  !self.closed && self.peer_goaway_code is None
}

///|
fn H2MuxSession::max_concurrent(self : H2MuxSession) -> Int32 {
  match self.peer.max_concurrent_streams {
    Some(value) => {
      let n = value.reinterpret_as_int()
      if n <= 0 {
        0
      } else if n > 100 {
        100
      } else {
        n
      }
    }
    None => 100
  }
}

///|
async fn H2MuxSession::open(
  lease : HttpsClientLease,
) -> H2MuxSession raise H2MuxError {
  let session = H2MuxSession::new(lease)
  let mut handed_off = false
  defer (if !handed_off { session.abort_session(MuxClosed) })
  try {
    session.write_bytes(@http2.client_start_bytes())
    session.receive_server_preface()
    handed_off = true
    session
  } catch {
    MuxIssue(issue) => {
      session.abort_session(issue)
      raise H2MuxError::MuxIssue(issue)
    }
    MuxFrame(_) => {
      let issue = MuxProtocol("HTTP/2 startup frame failed")
      session.abort_session(issue)
      raise H2MuxError::MuxIssue(issue)
    }
  }
}

///|
async fn H2MuxSession::receive_server_preface(
  self : H2MuxSession,
) -> Unit raise H2MuxError {
  let first = self.read_frame()
  // The server preface is one non-ACK connection SETTINGS, not a search
  // through subsequent frames (RFC 9113 §3.4).
  guard first.header.kind is Settings &&
    first.header.stream_id == 0 &&
    (first.header.flags & @http2.flag_ack()) == 0 else {
    raise self.protocol_fail("expected initial server SETTINGS")
  }
  self.handle_frame(first)
}

///|
async fn H2MuxSession::pump_one_frame(
  self : H2MuxSession,
  still_needed~ : () -> Bool = () => true,
  after_dispatch? : (@http2.Frame) -> Unit,
) -> Unit raise H2MuxError {
  self.read_owners += 1
  defer self.release_read_owner()
  self.read_lock.acquire()
  defer self.read_lock.release()
  guard still_needed() else { return }
  guard !self.closed && !self.released else {
    raise H2MuxError::MuxIssue(self.close_issue())
  }
  let frame = self.read_frame()
  // Once extracted from the shared buffer, this frame belongs to the
  // pump until dispatch (including any control response) has finished.
  protect_mux_frame(() => self.handle_frame(frame))
  if after_dispatch is Some(observe) {
    observe(frame)
  }
  @async.pause()
}

///|
fn H2MuxSession::send_credit(
  self : H2MuxSession,
  stream : H2MuxStream,
) -> Int32 {
  let w = if self.conn_send_window < stream.send_window {
    self.conn_send_window
  } else {
    stream.send_window
  }
  if w <= 0L {
    0
  } else if w > 2147483647L {
    2147483647
  } else {
    w.to_int()
  }
}

///|
async fn H2MuxSession::start_stream(
  self : H2MuxSession,
  origin : Url,
  verb : @http.Method,
  upload : (Bytes, String)?,
  accept : String?,
  max_body_bytes : Int32,
  get_fields~ : Array[(String, String)] = [],
  pull_response~ : Bool = false,
) -> H2MuxStream raise H2MuxError {
  self.wait_slot()
  let id = self.allocate_stream_id()
  let head_bytes = encode_mux_request_head(
    origin,
    id,
    verb,
    upload,
    accept,
    get_fields~,
  )
  let upload_bytes = match upload {
    Some((body, _)) => body
    None => b""
  }
  let upload_present = match upload {
    Some((body, _)) => body.length() > 0
    None => false
  }
  let stream : H2MuxStream = {
    id,
    verb,
    max_body_bytes,
    head: None,
    body: @buffer.Buffer(),
    body_len: 0,
    pull_response,
    delivery: None,
    complete: false,
    failure: None,
    send_window: self.peer.initial_window_size.to_int64(),
    upload: upload_bytes,
    upload_offset: 0,
    upload_present,
    head_bytes,
    head_sent: false,
    upload_stream: None,
    content_length: None,
    upload_done: false,
    upload_total: 0L,
    pending_chunk: b"",
    pending_offset: 0,
  }
  self.streams[id] = stream
  self.active_streams += 1
  stream
}

///|
async fn H2MuxSession::wait_slot(self : H2MuxSession) -> Unit raise H2MuxError {
  for ;; {
    guard !self.closed else { raise H2MuxError::MuxIssue(self.close_issue()) }
    if self.peer_goaway_code is Some(code) {
      raise H2MuxError::MuxIssue(MuxGoaway(code))
    }
    if self.active_streams < self.max_concurrent() {
      return
    }
    if self.active_streams == 0 {
      // A preceding reader may have processed SETTINGS or GOAWAY while
      // this admission waited for the lock. Never read on its stale state.
      self.pump_one_frame(still_needed=() => {
        self.usable() && self.active_streams == 0 && self.max_concurrent() == 0
      })
    } else {
      @async.sleep(1)
    }
  }
}

///|
fn H2MuxSession::allocate_stream_id(
  self : H2MuxSession,
) -> Int32 raise H2MuxError {
  let id = self.next_stream
  guard id > 0 && id <= 2147483647 else {
    let issue = H2MuxIssue::MuxProtocol("stream id exhausted")
    self.abort_session(issue)
    raise H2MuxError::MuxIssue(issue)
  }
  self.next_stream += 2
  id
}

///|
async fn H2MuxSession::start_upload_stream(
  self : H2MuxSession,
  origin : Url,
  content_type : String,
  content_length : Int64?,
  next_chunk : async () -> Bytes?,
  accept : String?,
  max_body_bytes : Int32,
  cookie? : String,
  verb~ : @http.Method = @http.Post,
  pull_response~ : Bool = false,
  authorization? : String,
) -> H2MuxStream raise H2MuxError {
  self.wait_slot()
  let id = self.allocate_stream_id()
  let head_bytes = encode_mux_upload_head(
    origin,
    id,
    content_type,
    content_length,
    accept,
    cookie?,
    verb~,
    authorization?,
  )
  let stream : H2MuxStream = {
    id,
    verb,
    max_body_bytes,
    head: None,
    body: @buffer.Buffer(),
    body_len: 0,
    pull_response,
    delivery: None,
    complete: false,
    failure: None,
    send_window: self.peer.initial_window_size.to_int64(),
    upload: b"",
    upload_offset: 0,
    upload_present: false,
    head_bytes,
    head_sent: false,
    upload_stream: Some(next_chunk),
    content_length,
    upload_done: false,
    upload_total: 0L,
    pending_chunk: b"",
    pending_offset: 0,
  }
  self.streams[id] = stream
  self.active_streams += 1
  stream
}

///|
fn H2MuxSession::leave_stream(self : H2MuxSession, id : Int32) -> Unit {
  if self.streams.contains(id) {
    self.streams.remove(id)
    if self.active_streams > 0 {
      self.active_streams -= 1
    }
  }
  self.release_if_done()
}

///|
fn h2_upload_can_pull(
  credit : Int32,
  content_length : Int64?,
  uploaded : Int64,
  unknown_lookahead : Bool,
) -> Bool {
  credit > 0 ||
  content_length == Some(uploaded) ||
  (unknown_lookahead && content_length is None)
}

///|
async fn H2MuxSession::drive_stream(
  self : H2MuxSession,
  origin : Url,
  stream : H2MuxStream,
  group? : @async.TaskGroup,
  fully_written? : Ref[Bool],
  unknown_lookahead~ : Bool = false,
) -> Response raise H2MuxError {
  let id = stream.id
  let stream = stream
  defer {
    if self.streams.get(id) is Some(current) &&
      current.failure is None &&
      (
        !current.complete ||
        (current.upload_stream is Some(_) && !current.upload_done)
      ) {
      @async.protect_from_cancel(async fn() { self.send_rst_quiet(id) }) catch {
        _ => ()
      }
    }
    self.leave_stream(id)
  }
  self.drive_stream_state(stream, group?, unknown_lookahead~)
  let finished = match self.streams.get(id) {
    Some(finished) => finished
    None => raise H2MuxError::MuxIssue(MuxProtocol("stream disappeared"))
  }
  match finished.failure {
    Some(issue) => raise H2MuxError::MuxIssue(issue)
    None => {
      guard finished.head is Some(head) else {
        raise H2MuxError::MuxIssue(MuxProtocol("missing response head"))
      }
      if fully_written is Some(flag) {
        flag.val = finished.complete &&
          finished.upload_done &&
          finished.content_length.map_or(true, expected => {
            expected == finished.upload_total
          }) &&
          finished.pending_chunk.is_empty()
      }
      {
        status: head.status,
        headers: head.fields.map(field => (field.name, field.value)),
        body: finished.body.to_bytes(),
        url: origin.to_string(),
      }
    }
  }
}

///|
/// Drive ordinary exchanges to completion, or stop a private upload before
/// transferring that same live stream to the response consumer.
async fn H2MuxSession::drive_stream_state(
  self : H2MuxSession,
  stream : H2MuxStream,
  group? : @async.TaskGroup,
  unknown_lookahead~ : Bool = false,
  stop_after_upload~ : Bool = false,
) -> Unit raise H2MuxError {
  let id = stream.id
  if !stream.head_sent {
    self.write_bytes(stream.head_bytes)
    stream.head_sent = true
    self.streams[id] = stream
  }
  for ;; {
    let current = match self.streams.get(id) {
      Some(current) => current
      None => raise H2MuxError::MuxIssue(MuxProtocol("stream disappeared"))
    }
    if current.complete ||
      current.failure is Some(_) ||
      (stop_after_upload && (current.upload_done || current.head is Some(_))) {
      break
    }
    if current.upload_stream is Some(producer) {
      if !current.upload_done && current.head is None {
        if current.pending_offset < current.pending_chunk.length() {
          let credit = self.send_credit(current)
          if credit > 0 {
            let remaining = current.pending_chunk.length() -
              current.pending_offset
            let chunk = remaining.min(credit).min(self.peer.max_frame_size)
            let end = current.pending_offset + chunk
            let frame = @http2.encode_data(
              id,
              current.pending_chunk[current.pending_offset:end],
              end_stream=false,
            )
            self.conn_send_window -= chunk.to_int64()
            current.send_window -= chunk.to_int64()
            current.pending_offset = end
            current.upload_total += chunk.to_int64()
            if current.pending_offset == current.pending_chunk.length() {
              current.pending_chunk = b""
              current.pending_offset = 0
            }
            self.streams[id] = current
            self.write_bytes(frame)
            @async.pause()
            continue
          }
        } else {
          let credit = self.send_credit(current)
          // Empty END_STREAM takes no credit. Only negotiated unknown-length
          // uploads may look ahead at zero credit, and only with no pending
          // chunk. A returned chunk stays in the existing pending slot.
          if h2_upload_can_pull(
              credit,
              current.content_length,
              current.upload_total,
              unknown_lookahead,
            ) {
            guard group is Some(group) else {
              raise H2MuxError::MuxIssue(
                MuxProtocol("missing upload task group"),
              )
            }
            let next = self.pull_mux_upload(group, current, producer)
            let latest = match self.streams.get(id) {
              Some(latest) => latest
              None =>
                raise H2MuxError::MuxIssue(MuxProtocol("stream disappeared"))
            }
            if latest.head is Some(_) ||
              latest.complete ||
              latest.failure is Some(_) {
              continue
            }
            match next {
              Some(chunk) => {
                if chunk.is_empty() {
                  @async.pause()
                  continue
                }
                if latest.content_length is Some(expected) &&
                  chunk.length().to_int64() > expected - latest.upload_total {
                  latest.failure = Some(
                    MuxProtocol("streaming upload length mismatch"),
                  )
                  self.streams[id] = latest
                  self.send_rst_quiet(id) catch {
                    _ => ()
                  }
                  continue
                }
                latest.pending_chunk = chunk
                latest.pending_offset = 0
                self.streams[id] = latest
                continue
              }
              None => {
                match latest.content_length {
                  Some(expected) =>
                    if latest.upload_total != expected {
                      latest.failure = Some(
                        MuxProtocol("streaming upload length mismatch"),
                      )
                      self.streams[id] = latest
                      self.send_rst_quiet(id) catch {
                        _ => ()
                      }
                      continue
                    }
                  None => ()
                }
                self.write_bytes(@http2.encode_data(id, b"", end_stream=true))
                latest.upload_done = true
                self.streams[id] = latest
                continue
              }
            }
          }
        }
      }
    } else if current.has_upload() {
      let remaining = current.upload.length() - current.upload_offset
      let credit = self.send_credit(current)
      if credit > 0 {
        let chunk = remaining.min(credit).min(self.peer.max_frame_size)
        let end = current.upload_offset + chunk
        let end_stream = end == current.upload.length()
        let frame = @http2.encode_data(
          id,
          current.upload[current.upload_offset:end],
          end_stream~,
        )
        self.conn_send_window -= chunk.to_int64()
        current.send_window -= chunk.to_int64()
        current.upload_offset = end
        self.streams[id] = current
        self.write_bytes(frame)
        @async.pause()
        continue
      }
    }
    self.pump_one_frame(still_needed=() => {
      !current.complete &&
      current.failure is None &&
      (!stop_after_upload || (!current.upload_done && current.head is None))
    })
  }
}

///|
// Frame dispatch may run in a sibling request. Its final-head callback
// cancels the pull, not the request task or the shared frame reader.
async fn H2MuxSession::pull_mux_upload(
  self : H2MuxSession,
  group : @async.TaskGroup,
  stream : H2MuxStream,
  producer : async () -> Bytes?,
) -> Bytes? raise H2MuxError {
  let pull = group.spawn(no_wait=true, allow_failure=true, producer)
  self.upload_pulls.set(stream.id, () => pull.cancel())
  let read = group.spawn(no_wait=true, allow_failure=true, () => {
    while stream.head is None && stream.failure is None {
      self.pump_one_frame() catch {
        MuxIssue(issue) => {
          stream.failure = Some(issue)
          pull.cancel()
        }
        MuxFrame(_) => {
          stream.failure = Some(
            MuxProtocol("HTTP/2 frame error while uploading"),
          )
          pull.cancel()
        }
      }
    }
  })
  defer {
    self.upload_pulls.remove(stream.id)
    read.cancel()
    pull.cancel()
  }
  pull.wait() catch {
    @async.WaitedTaskAlreadyCancelled if stream.head is Some(_) ||
      stream.failure is Some(_) => None
    _ => {
      if @async.is_being_cancelled() {
        @async.pause()
      }
      raise H2MuxError::MuxIssue(
        MuxProtocol("streaming upload producer failed"),
      )
    }
  }
}

///|
async fn H2MuxSession::exchange(
  self : H2MuxSession,
  origin : Url,
  verb : @http.Method,
  upload : (Bytes, String)?,
  accept : String?,
  max_body_bytes : Int32,
  get_fields~ : Array[(String, String)] = [],
) -> Response raise ClientError {
  try {
    let stream = self.start_stream(
      origin,
      verb,
      upload,
      accept,
      max_body_bytes,
      get_fields~,
    )
    self.drive_stream(origin, stream)
  } catch {
    MuxIssue(issue) => raise issue.client_error()
    MuxFrame(_) => raise ClientError::Io("HTTP/2 frame error")
  }
}

///|
async fn H2MuxSession::exchange_upload(
  self : H2MuxSession,
  origin : Url,
  content_type : String,
  content_length : Int64?,
  next_chunk : async () -> Bytes?,
  accept : String?,
  max_body_bytes : Int32,
  cookie? : String,
  verb~ : @http.Method = @http.Post,
  fully_written? : Ref[Bool],
  unknown_lookahead~ : Bool = false,
  authorization? : String,
) -> Response raise ClientError {
  try {
    let stream = self.start_upload_stream(
      origin,
      content_type,
      content_length,
      next_chunk,
      accept,
      max_body_bytes,
      cookie?,
      verb~,
      authorization?,
    )
    let result = Ref(None)
    @async.with_task_group(group => {
      result.val = Some(
        self.drive_stream(
          origin,
          stream,
          group~,
          fully_written?,
          unknown_lookahead~,
        ),
      )
    })
    guard result.val is Some(response) else {
      raise H2MuxError::MuxIssue(MuxProtocol("upload did not complete"))
    }
    response
  } catch {
    MuxIssue(issue) => raise issue.client_error()
    MuxFrame(_) => raise ClientError::Io("HTTP/2 frame error")
    _ => {
      if @async.is_being_cancelled() {
        @async.pause()
      }
      raise ClientError::Io("HTTP/2 upload task failed")
    }
  }
}

///|
/// Cold upload never publishes a session until its exchange group has left.
fn H2MuxSession::cold_upload_quiescent(self : H2MuxSession) -> Bool {
  self.usable() &&
  self.active_streams == 0 &&
  self.streams.is_empty() &&
  self.upload_pulls.is_empty() &&
  self.plain.length() == 0 &&
  self.pending_wire is None &&
  self.pending_head_frames is None &&
  verified_h2_pending(self.lease.handle) == 0 &&
  self.lease.direct_read_quiescent() &&
  self.lease.direct_h1_socket_state() == 1
}

///|
async fn H2MuxSession::handle_frame(
  self : H2MuxSession,
  frame : @http2.Frame,
) -> Unit raise H2MuxError {
  let header = frame.header
  match header.kind {
    Settings => {
      guard header.stream_id == 0 else {
        raise self.protocol_fail("SETTINGS on a stream")
      }
      if (header.flags & @http2.flag_ack()) != 0 {
        guard frame.payload.is_empty() else {
          raise self.protocol_fail("nonempty SETTINGS ACK")
        }
        return
      }
      let entries = @http2.decode_settings(frame.payload[:]) catch {
        err => raise H2MuxError::MuxFrame(err)
      }
      let old_initial = self.peer.initial_window_size.to_int64()
      let next = self.peer.apply(entries) catch {
        _ => raise self.protocol_fail("invalid peer settings")
      }
      let delta = next.initial_window_size.to_int64() - old_initial
      self.peer = next
      if delta != 0L {
        for id, stream in self.streams {
          stream.send_window = stream.send_window + delta
          self.streams[id] = stream
        }
      }
      self.write_bytes(@http2.settings_ack_frame())
    }
    Ping => {
      guard header.stream_id == 0 && frame.payload.length() == 8 else {
        raise self.protocol_fail("invalid PING")
      }
      if (header.flags & @http2.flag_ack()) == 0 {
        self.write_bytes(@http2.ping_ack_frame(frame.payload))
      }
    }
    WindowUpdate => {
      let increment = @http2.decode_u32(frame.payload[:]) catch {
        err => raise H2MuxError::MuxFrame(err)
      }
      guard increment > 0 else {
        raise self.protocol_fail("zero WINDOW_UPDATE")
      }
      if header.stream_id == 0 {
        self.conn_send_window += increment.to_int64()
        guard self.conn_send_window <= 2147483647L else {
          raise self.protocol_fail("connection send window overflow")
        }
      } else if self.streams.get(header.stream_id) is Some(stream) {
        stream.send_window += increment.to_int64()
        guard stream.send_window <= 2147483647L else {
          raise self.protocol_fail("stream send window overflow")
        }
        self.streams[header.stream_id] = stream
      }
    }
    Goaway => {
      guard header.stream_id == 0 else {
        raise self.protocol_fail("GOAWAY on a stream")
      }
      let goaway = @http2.decode_goaway(frame.payload[:]) catch {
        err => raise H2MuxError::MuxFrame(err)
      }
      self.peer_goaway_code = Some(goaway.error_code)
      for id, stream in self.streams {
        if id > goaway.last_stream_id && stream.failure is None {
          stream.failure = Some(MuxGoaway(goaway.error_code))
          self.streams[id] = stream
        }
      }
      self.release_if_done()
    }
    RstStream => {
      let code = @http2.decode_u32(frame.payload[:]) catch {
        err => raise H2MuxError::MuxFrame(err)
      }
      if self.streams.get(header.stream_id) is Some(stream) {
        if stream.failure is None {
          stream.failure = Some(MuxReset(code))
          self.streams[header.stream_id] = stream
        }
      }
    }
    Headers | Continuation => self.accept_header_frame(frame)
    Data => self.accept_data_frame(frame)
    PushPromise => raise self.protocol_fail("server push is disabled")
    Priority => ()
    Unknown(_) => ()
  }
}

///|
fn H2MuxSession::accept_header_frame(
  self : H2MuxSession,
  frame : @http2.Frame,
) -> Unit raise H2MuxError {
  let header = frame.header
  guard header.stream_id > 0 && (header.stream_id & 1) == 1 else {
    raise self.protocol_fail("response HEADERS on an invalid stream")
  }
  match header.kind {
    Headers => {
      guard self.pending_head_frames is None else {
        raise self.protocol_fail("interleaved header block")
      }
      self.pending_head_frames = Some([frame])
      self.pending_head_id = header.stream_id
    }
    Continuation =>
      match self.pending_head_frames {
        Some(frames) if self.pending_head_id == header.stream_id => {
          guard frames.length() < 4096 else {
            raise self.protocol_fail("too many CONTINUATION frames")
          }
          frames.push(frame)
          self.pending_head_frames = Some(frames)
        }
        _ => raise self.protocol_fail("unexpected CONTINUATION")
      }
    _ => raise self.protocol_fail("unexpected field frame")
  }
  if (header.flags & @http2.flag_end_headers()) != 0 {
    let frames = match self.pending_head_frames {
      Some(frames) => frames
      None => raise self.protocol_fail("missing header block")
    }
    self.pending_head_frames = None
    let stream_id = self.pending_head_id
    let end_stream = (frames[0].header.flags & @http2.flag_end_stream()) != 0
    let block = header_block_bytes(frames) catch {
      _ => raise self.protocol_fail("invalid response HEADERS payload")
    }
    guard block.length() <= 65536 else {
      raise self.protocol_fail("response header block too large")
    }
    let fields = self.decoder.decode(block[:]) catch {
      _ => raise self.protocol_fail("invalid response HPACK block")
    }
    self.apply_response_fields(stream_id, fields, end_stream)
  }
}

///|
fn header_block_bytes(frames : Array[@http2.Frame]) -> Bytes raise H2MuxError {
  let out = @buffer.Buffer()
  for i in 0..<frames.length() {
    let frame = frames[i]
    if i == 0 {
      let payload = frame.payload
      let base = if (frame.header.flags & @http2.flag_padded()) != 0 {
        guard payload.length() >= 1 else {
          raise H2MuxError::MuxIssue(MuxProtocol("padded HEADERS missing pad"))
        }
        let pad = payload[0].to_int()
        guard 1 + pad <= payload.length() else {
          raise H2MuxError::MuxIssue(MuxProtocol("HEADERS padding overflow"))
        }
        payload[1:payload.length() - pad]
      } else {
        payload[:]
      }
      let fragment = if (frame.header.flags & @http2.flag_priority()) != 0 {
        guard base.length() >= 5 else {
          raise H2MuxError::MuxIssue(MuxProtocol("HEADERS priority truncated"))
        }
        base[5:]
      } else {
        base
      }
      out.write_bytesview(fragment)
    } else {
      out.write_bytesview(frame.payload)
    }
  }
  out.to_bytes()
}

///|
fn H2MuxSession::apply_response_fields(
  self : H2MuxSession,
  stream_id : Int32,
  fields : Array[@http2.Field],
  end_stream : Bool,
) -> Unit raise H2MuxError {
  match self.streams.get(stream_id) {
    None => ()
    Some(stream) =>
      if stream.head is None {
        match @http2.parse_client_response_head(fields) {
          None => raise self.protocol_fail("invalid response head")
          Some(head) =>
            if head.status < 200 {
              guard !end_stream else {
                raise self.protocol_fail("informational response ended stream")
              }
            } else {
              stream.head = Some(head)
              if self.upload_pulls.get(stream_id) is Some(cancel) {
                cancel()
              }
              if end_stream {
                stream.complete = true
                if response_length_error(stream, head) {
                  stream.failure = Some(MuxProtocol("response length mismatch"))
                }
              }
              self.streams[stream_id] = stream
            }
        }
      } else {
        guard end_stream else {
          raise self.protocol_fail("trailers without END_STREAM")
        }
        for field in fields {
          guard !field.name.has_prefix(":") &&
            @http.valid_field_name(field.name) &&
            @http.valid_field_value(field.value) &&
            @util.to_lower(field.name) == field.name else {
            raise self.protocol_fail("invalid response trailer")
          }
        }
        stream.complete = true
        self.streams[stream_id] = stream
      }
  }
}

///|
async fn H2MuxSession::accept_data_frame(
  self : H2MuxSession,
  frame : @http2.Frame,
) -> Unit raise H2MuxError {
  let data = @http2.decode_client_response_data(frame) catch {
    err => raise H2MuxError::MuxFrame(err)
  }
  let id = data.stream_id
  let mut reset = false
  let mut defer_credit = false
  match self.streams.get(id) {
    None => ()
    Some(stream) =>
      if stream.failure is None {
        guard stream.head is Some(head) else {
          raise self.protocol_fail("DATA before response head")
        }
        if stream.body_len > stream.max_body_bytes - data.body.length() {
          stream.failure = Some(
            MuxBodyTooLarge(stream.max_body_bytes.to_int64()),
          )
          reset = true
          self.streams[id] = stream
        } else {
          if stream.pull_response {
            // A private response reader drains this single slot outside the
            // frame lock before pumping another frame or granting credit.
            guard stream.delivery is None else {
              raise self.protocol_fail(
                "response frame delivery slot is occupied",
              )
            }
            stream.delivery = Some((data.body, data.flow_control_bytes))
            defer_credit = true
          } else {
            stream.body.write_bytesview(data.body)
          }
          stream.body_len += data.body.length()
          if data.end_stream {
            stream.complete = true
            if response_length_error(stream, head) {
              stream.failure = Some(MuxProtocol("response length mismatch"))
            }
          }
          self.streams[id] = stream
        }
      }
  }
  let flow = data.flow_control_bytes
  if flow > 0 && !defer_credit {
    let out = @buffer.Buffer()
    out.write_bytesview(@http2.window_update_frame(0, flow))
    if self.streams.get(id) is Some(stream) &&
      !(stream.failure is Some(H2MuxIssue::MuxBodyTooLarge(_))) {
      out.write_bytesview(@http2.window_update_frame(id, flow))
    }
    self.write_bytes(out.to_bytes())
  }
  if reset {
    self.write_bytes(@http2.rst_stream_frame(id, @http2.error_cancel()))
  }
}
