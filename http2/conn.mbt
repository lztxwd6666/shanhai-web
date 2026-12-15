///|
/// Connection and stream state for one HTTP/2 connection (RFC 9113).
///
/// The design is a pure state machine: `feed` consumes bytes and produces
/// events; the caller turns events into responses and calls `send_*`. Keeping
/// the machine free of IO is what makes multiplexing testable — a test can
/// interleave frames for several streams and assert on the event order.
///
/// Flow control is enforced on receive (a peer that sends more than its window
/// is a connection error) and tracked on send (the caller must not write more
/// than `send_window`). Both directions start at 65535 bytes, the protocol
/// default.

///|
/// The protocol error a peer's input can cause. A connection error ends the
/// whole connection with `GOAWAY`; a stream error resets one stream.
/// Which is which is fixed by the RFC, not chosen.
#derive(Debug)
pub(all) suberror Http2Error {
  /// The peer sent bytes that are not a valid frame sequence.
  Connection(Int32, String)
  /// One stream is broken; the rest of the connection can continue.
  Stream(Int32, Int32, String)
}

///|
/// What the state machine produced from a buffer.
pub(all) enum Event {
  /// A request head arrived; `body` is empty until `Data` events follow.
  Headers(StreamRequest)
  /// Body bytes for a stream. `end` marks the last body event.
  Data(stream_id~ : Int32, data~ : Bytes, end~ : Bool)
  /// A stream was reset by the peer, or its body was abandoned.
  Reset(stream_id~ : Int32, error_code~ : Int32)
  /// The peer closed the connection; no further events follow.
  Goaway(last_stream_id~ : Int32, error_code~ : Int32)
  /// A `SETTINGS` frame needs an ACK.
  SettingsAck
  /// A `PING` needs its payload echoed.
  Ping(Bytes)
  /// A `WINDOW_UPDATE` raised a send window.
  WindowUpdate(stream_id~ : Int32)
}

///|
/// A request as HTTP/2 delivers it: pseudo-headers and regular headers,
/// already HPACK-decoded and validated.
pub(all) struct StreamRequest {
  stream_id : Int32
  verb : String
  /// The request target (`:path`), including any query string.
  target : String
  /// `:scheme`, `http` or `https`.
  scheme : String
  /// `:authority`, when the client supplied it.
  authority : String?
  /// Regular headers in the order they appeared, cookie fields with the
  /// `cookie` name.
  headers : Array[Field]
  /// Whether the request declared a body (`END_STREAM` absent on HEADERS).
  has_body : Bool
}

///|
/// One open stream.
struct Stream {
  /// Whether the peer has finished sending.
  mut remote_closed : Bool
  /// Whether the server has finished sending.
  mut local_closed : Bool
  /// Peer-to-server flow-control window, in bytes.
  mut recv_window : Int64
  /// Server-to-peer flow-control window, in bytes.
  mut send_window : Int64
}

///|
/// The connection-level state.
pub struct Http2Conn {
  /// The decoder is per connection: header blocks are compressed against the
  /// table the encoder and decoder build together, in order.
  decoder : Decoder
  /// Open streams keyed by id.
  streams : Map[Int32, Stream]
  /// The highest client-initiated stream id seen.
  mut last_stream_id : Int32
  /// Connection-level send window.
  mut send_window : Int64
  /// Connection-level receive window.
  mut recv_window : Int64
  /// The peer's `SETTINGS_MAX_FRAME_SIZE`.
  mut max_frame_size : Int32
  /// The peer's `SETTINGS_INITIAL_WINDOW_SIZE`, applied to new streams.
  mut initial_send_window : Int64
  /// `SETTINGS_MAX_CONCURRENT_STREAMS`.
  /// The inbound-stream concurrency limit we advertise and enforce. The peer's
  /// SETTINGS_MAX_CONCURRENT_STREAMS is a different value (it bounds streams we
  /// initiate) and does not change this.
  max_concurrent : Int32
  /// Set when the transport is gone. Response writers waiting on a flow-control
  /// window use this to stop instead of waiting for a WINDOW_UPDATE that can
  /// never arrive.
  mut closed : Bool
  /// Whether the client's preface has been seen.
  mut preface_done : Bool
  /// Whether a `GOAWAY` was sent or received.
  mut settings_received : Bool
  mut going_away : Bool
  /// A header block span: a `HEADERS` frame without `END_HEADERS` may be
  /// continued by `CONTINUATION` frames on the same stream.
  mut continuation : ContinuationState?
  /// The unparsed tail of the input buffer.
  mut buffer : @buffer.Buffer
}

///|
/// The state of a fragmented header block.
struct ContinuationState {
  stream_id : Int32
  flags : Int32
  /// The accumulated block fragment. Header blocks are bounded by the
  /// receiver's `SETTINGS_MAX_HEADER_LIST_SIZE`, so this cannot grow forever.
  block : @buffer.Buffer
}

///|
/// The HPACK-decoded block may not exceed this many bytes. A limit here is a
/// DoS control: without it a peer can force the server to allocate before the
/// block is validated.
pub let max_header_block : Int32 = 64 * 1024

///|
/// How many header bytes (name + value + 32) a request may declare.
pub let max_header_list_size : Int32 = 32 * 1024

///|
pub fn Http2Conn::new() -> Http2Conn {
  {
    decoder: Decoder::new(),
    streams: Map([]),
    last_stream_id: 0,
    send_window: 65535L,
    recv_window: 65535L,
    max_frame_size: default_max_frame_size,
    initial_send_window: 65535L,
    max_concurrent: 100,
    closed: false,
    preface_done: false,
    settings_received: false,
    going_away: false,
    continuation: None,
    buffer: @buffer.Buffer(),
  }
}

///|
/// The `SETTINGS` the server advertises.
pub fn server_settings() -> Array[Setting] {
  [
    { id: setting_max_concurrent_streams(), value: 100, },
    { id: setting_initial_window_size(), value: 65535, },
    { id: setting_max_frame_size(), value: default_max_frame_size, },
    { id: setting_enable_push(), value: 0, },
    { id: setting_max_header_list_size(), value: max_header_list_size, },
  ]
}

///|
/// Append bytes received from the peer.
pub fn Http2Conn::feed(self : Http2Conn, data : BytesView) -> Unit {
  self.buffer.write_bytesview(data)
}

///|
/// The number of unparsed bytes held.
pub fn Http2Conn::buffered(self : Http2Conn) -> Int32 {
  self.buffer.length()
}

///|
/// The peer's current `SETTINGS_MAX_FRAME_SIZE`.
pub fn Http2Conn::max_frame_size(self : Http2Conn) -> Int32 {
  self.max_frame_size
}

///|
/// Mark the connection as gone. Response writers waiting for a flow-control
/// window stop instead of waiting forever.
pub fn Http2Conn::mark_closed(self : Http2Conn) -> Unit {
  self.closed = true
}

///|
/// Whether the transport is gone.
pub fn Http2Conn::is_closed(self : Http2Conn) -> Bool {
  self.closed
}

///|
/// The highest client-initiated stream id seen.
pub fn Http2Conn::last_stream_id(self : Http2Conn) -> Int32 {
  self.last_stream_id
}

///|
/// Whether a non-ACK SETTINGS frame has been received and still needs an ACK.
///
/// The driver checks this after every `next` call and answers with an ACK before
/// doing anything else, because a client waits for the ACK on its first SETTINGS.
pub fn Http2Conn::take_settings_to_ack(self : Http2Conn) -> Bool {
  let pending = self.settings_received
  self.settings_received = false
  pending
}

///|
/// Note that `n` bytes of a request body were consumed, restoring the
/// connection receive window and, when `stream_id` is given, that stream's.
///
/// Returns the increments to advertise as `WINDOW_UPDATE` frames (connection,
/// stream), already clamped to the 65535 initial window. A server that never
/// replenishes stalls every client after the first 64 KiB.
pub fn Http2Conn::consume_received(
  self : Http2Conn,
  n : Int32,
  stream_id? : Int32,
) -> (Int32, Int32) {
  let delta = n.to_int64()
  let conn_room = 65535L - self.recv_window
  let conn_inc = if delta < conn_room { delta } else { conn_room }
  self.recv_window = self.recv_window + conn_inc
  let stream_inc = match stream_id {
    Some(id) =>
      match self.streams.get(id) {
        Some(stream) => {
          let room = 65535L - stream.recv_window
          let inc = if delta < room { delta } else { room }
          if inc > 0L {
            stream.recv_window = stream.recv_window + inc
            self.streams[id] = stream
          }
          inc
        }
        None => 0L
      }
    None => 0L
  }
  (conn_inc.to_int(), stream_inc.to_int())
}

///|
/// How many response-body bytes may be written on `stream_id` right now.
///
/// Send flow control is the minimum of the connection and stream windows
/// (RFC 9113 §6.9). Zero means the writer must wait for a `WINDOW_UPDATE`.
pub fn Http2Conn::send_credit(self : Http2Conn, stream_id : Int32) -> Int32 {
  let stream = match self.streams.get(stream_id) {
    Some(s) => s
    None => return 0
  }
  let w = if self.send_window < stream.send_window {
    self.send_window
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
/// Charge `n` bytes against the connection and stream send windows.
pub fn Http2Conn::consume_send(
  self : Http2Conn,
  stream_id : Int32,
  n : Int32,
) -> Unit {
  let delta = n.to_int64()
  self.send_window = self.send_window - delta
  match self.streams.get(stream_id) {
    Some(s) => {
      // `get` returns a copy; persist the decremented stream window.
      s.send_window = s.send_window - delta
      self.streams[stream_id] = s
    }
    None => ()
  }
}

///|
/// Mark the server side of a stream finished after its response was written.
///
/// Once both sides have finished, drop the stream so it stops counting against
/// the concurrency limit and stops retaining memory (RFC 9113 §5.1). Without
/// this, a connection wedges after `max_concurrent` completed requests.
pub fn Http2Conn::finish_stream(self : Http2Conn, stream_id : Int32) -> Unit {
  match self.streams.get(stream_id) {
    Some(stream) => {
      // `get` returns a copy for a struct value, so write the change back.
      stream.local_closed = true
      if stream.is_closed() {
        self.streams.remove(stream_id)
      } else {
        self.streams[stream_id] = stream
      }
    }
    None => ()
  }
}

///|
/// Pull the next event, or `None` when more bytes are needed.
///
/// The client preface is checked first: a connection whose first bytes are not
/// the HTTP/2 preface is not HTTP/2 at all, and is a connection error.
pub fn Http2Conn::next(self : Http2Conn) -> Event? raise Http2Error {
  for ;; {
    // A frame may be consumed without producing an application event (SETTINGS,
    // PING ACK). Keep parsing frames already buffered instead of returning
    // `None` and making the driver wait for bytes that are already here.
    if !self.preface_done {
      let data = self.buffer.to_bytes()
      let preface = client_preface()
      let n = if data.length() < preface.length() {
        data.length()
      } else {
        preface.length()
      }
      let mut i = 0
      while i < n {
        if data[i] != preface[i] {
          raise Connection(error_protocol(), "bad connection preface")
        }
        i = i + 1
      }
      if data.length() < preface.length() {
        return None
      }
      self.discard_prefix(preface.length())
      self.preface_done = true
    }
    let parsed = parse_frame(
      self.buffer.to_bytes(),
      // The frame size limit is the one *we* advertised (RFC 9113 §6.5.2): a peer
      // must not send a frame larger than our SETTINGS_MAX_FRAME_SIZE. The peer's
      // own SETTINGS_MAX_FRAME_SIZE governs frames *we* send, and is tracked
      // separately in `self.max_frame_size`.
      max_frame_size=default_max_frame_size,
    ) catch {
      FrameError::TooLarge(len) =>
        raise Connection(error_frame_size(), "frame of \{len} bytes")
      FrameError::Malformed(msg) => raise Connection(error_protocol(), msg)
      _ => return None
    }
    match parsed {
      Parsed::Incomplete => return None
      Parsed::Frame(frame, used) => {
        // A CONTINUATION must immediately follow the HEADERS that started it and
        // be on the same stream; any other frame in between is a connection error.
        if self.continuation is Some(cont) {
          let ok = frame.header.kind is FrameType::Continuation &&
            frame.header.stream_id == cont.stream_id
          if !ok {
            raise Connection(
              error_protocol(),
              "interleaved frame inside a header block",
            )
          }
        } else if frame.header.kind is FrameType::Continuation {
          raise Connection(error_protocol(), "CONTINUATION without HEADERS")
        }
        self.discard_prefix(used)
        let event = self.handle(frame)
        if frame.header.kind is FrameType::Settings &&
          (frame.header.flags & flag_ack()) == 0 {
          // A SETTINGS frame must be acknowledged promptly; a client waits for
          // the ACK before trusting its own settings take effect.
          self.settings_received = true
        }
        match event {
          Some(_) => return event
          None => continue
        }
      }
    }
  }
}

///|
fn Http2Conn::discard_prefix(self : Http2Conn, n : Int32) -> Unit {
  let rest = self.buffer.to_bytes()[n:]
  let fresh = @buffer.Buffer(capacity=rest.length())
  fresh.write_bytesview(rest)
  self.buffer = fresh
}

///|
fn Http2Conn::handle(
  self : Http2Conn,
  frame : Frame,
) -> Event? raise Http2Error {
  match frame.header.kind {
    FrameType::Data => self.on_data(frame)
    FrameType::Headers => self.on_headers(frame)
    FrameType::Continuation => self.on_continuation(frame)
    FrameType::Settings => self.on_settings(frame)
    FrameType::Priority => None
    // PRIORITY_UPDATE and other extensions are ignored when they are not known.
    FrameType::Unknown(_) => None
    FrameType::Ping =>
      if frame.header.stream_id != 0 {
        raise Connection(error_protocol(), "PING on a stream")
      } else if (frame.header.flags & 0x1) != 0 {
        None
      } else {
        guard frame.payload.length() == 8 else {
          raise Connection(error_frame_size(), "PING payload is not 8 bytes")
        }
        Some(Event::Ping(frame.payload))
      }
    FrameType::WindowUpdate =>
      if frame.header.stream_id == 0 {
        let increment = decode_u32(frame.payload) catch {
          _ => raise Connection(error_frame_size(), "WINDOW_UPDATE payload")
        }
        if increment == 0 {
          raise Connection(error_protocol(), "zero connection window increment")
        }
        self.send_window = self.send_window + increment.to_int64()
        Some(Event::WindowUpdate(stream_id=0))
      } else {
        match self.streams.get(frame.header.stream_id) {
          Some(stream) => {
            let increment = decode_u32(frame.payload) catch {
              _ =>
                raise Stream(
                  frame.header.stream_id,
                  error_frame_size(),
                  "WINDOW_UPDATE",
                )
            }
            if increment == 0 {
              raise Stream(
                frame.header.stream_id,
                error_protocol(),
                "zero window increment",
              )
            }
            stream.send_window = stream.send_window + increment.to_int64()
            // `get` returns a copy; persist the new window.
            self.streams[frame.header.stream_id] = stream
            Some(Event::WindowUpdate(stream_id=frame.header.stream_id))
          }
          None => None
        }
      }
    FrameType::RstStream =>
      match self.streams.get(frame.header.stream_id) {
        Some(stream) => {
          stream.remote_closed = true
          stream.local_closed = true
          self.streams.remove(frame.header.stream_id)
          let code = decode_u32(frame.payload) catch { _ => error_cancel() }
          Some(Event::Reset(stream_id=frame.header.stream_id, error_code=code))
        }
        None => None
      }
    FrameType::Goaway => {
      let info = decode_goaway(frame.payload) catch {
        _ => raise Connection(error_frame_size(), "GOAWAY payload")
      }
      self.going_away = true
      Some(
        Event::Goaway(
          last_stream_id=info.last_stream_id,
          error_code=info.error_code,
        ),
      )
    }
    FrameType::PushPromise =>
      // A client cannot push to a server.
      raise Connection(error_protocol(), "PUSH_PROMISE from a client")
  }
}

///|
fn Stream::is_closed(self : Stream) -> Bool {
  self.remote_closed && self.local_closed
}

///|
fn Http2Conn::on_data(
  self : Http2Conn,
  frame : Frame,
) -> Event? raise Http2Error {
  if frame.header.stream_id == 0 {
    raise Connection(error_protocol(), "DATA on stream 0")
  }
  let stream = match self.streams.get(frame.header.stream_id) {
    Some(s) => s
    None => raise Connection(error_protocol(), "DATA on an unknown stream")
  }
  let payload = payload_after_padding(frame) catch {
    _ => raise Connection(error_protocol(), "bad DATA padding")
  }
  // Receive flow control is connection-wide and per-stream; a peer that
  // overspends either window has broken the protocol.
  let n = payload.length().to_int64()
  self.recv_window = self.recv_window - n
  stream.recv_window = stream.recv_window - n
  if self.recv_window < 0L {
    raise Connection(
      error_flow_control(),
      "connection receive window exhausted",
    )
  }
  if stream.recv_window < 0L {
    raise Stream(
      frame.header.stream_id,
      error_flow_control(),
      "stream receive window exhausted",
    )
  }
  let end = (frame.header.flags & flag_end_stream()) != 0
  if end {
    stream.remote_closed = true
  }
  // `get` returned a copy, so persist the changed windows and remote_closed.
  self.streams[frame.header.stream_id] = stream
  // Keep the closed streams in the map until both sides finish so a late
  // WINDOW_UPDATE does not resurrect one; `is_closed` documents the state.
  ignore(stream.is_closed())
  Some(Event::Data(stream_id=frame.header.stream_id, data=payload, end~))
}

///|
/// Strip the pad length and padding from a padded frame body.
fn payload_after_padding(frame : Frame) -> Bytes raise FrameError {
  if (frame.header.flags & flag_padded()) == 0 {
    return frame.payload
  }
  guard frame.payload.length() >= 1 else {
    raise FrameError::Malformed("padded frame without a pad length")
  }
  let pad = frame.payload[0].to_int()
  guard 1 + pad <= frame.payload.length() else {
    raise FrameError::Malformed("padding longer than the frame")
  }
  frame.payload[1:frame.payload.length() - pad].to_owned()
}

///|
fn Http2Conn::on_headers(
  self : Http2Conn,
  frame : Frame,
) -> Event? raise Http2Error {
  let stream_id = frame.header.stream_id
  // RFC 9113 §5.1.1: a stream id with the high bit set, or 0, can never be a
  // client-initiated stream. Reject before anything else so no state is
  // created for it. (0 and the high bit are what an even id would need to be
  // legitimate, but this server never sends PUSH_PROMISE, so an even id is
  // caught by the odd check below.)
  if stream_id <= 0 {
    raise Connection(error_protocol(), "HEADERS on stream 0")
  }
  // A client-initiated stream id must be positive and odd; an even id is
  // server-initiated (PUSH_PROMISE), which this server never opens. Treating
  // it as a request would let the peer drive a stream the server owns.
  if stream_id % 2 == 0 {
    raise Connection(error_protocol(), "even stream id from the client")
  }
  // A client-initiated stream id must increase; reusing or lowering one is a
  // connection error, which also rules out request smuggling by id reuse.
  if stream_id <= self.last_stream_id {
    raise Connection(error_protocol(), "stream id did not increase")
  }
  if self.streams.length() >= self.max_concurrent {
    raise Stream(stream_id, error_refused_stream(), "concurrency limit")
  }
  self.last_stream_id = stream_id
  let fragment = payload_fragment(frame) catch {
    _ => raise Connection(error_protocol(), "bad HEADERS padding")
  }
  if (frame.header.flags & flag_end_headers()) != 0 {
    self.decode_headers(stream_id, frame.header.flags, fragment)
  } else {
    let block = @buffer.Buffer()
    block.write_bytesview(fragment)
    self.continuation = Some({ stream_id, flags: frame.header.flags, block, })
    None
  }
}

///|
/// The header block fragment of a HEADERS frame: padding and the optional
/// 5-byte priority field removed.
fn payload_fragment(frame : Frame) -> Bytes raise FrameError {
  let base = payload_after_padding(frame) catch {
    _ => raise FrameError::Malformed("padding")
  }
  if (frame.header.flags & flag_priority()) == 0 {
    return base
  }
  guard base.length() >= 5 else {
    raise FrameError::Malformed("HEADERS priority field truncated")
  }
  base[5:].to_owned()
}

///|
fn Http2Conn::on_continuation(
  self : Http2Conn,
  frame : Frame,
) -> Event? raise Http2Error {
  let cont = match self.continuation {
    Some(c) => c
    None => raise Connection(error_protocol(), "CONTINUATION outside a block")
  }
  cont.block.write_bytesview(frame.payload)
  // Reject as soon as the accumulated bytes pass the cap, before the block is
  // decoded and before more can be buffered. `decode_headers` re-checks the
  // final size, so this is the early memory bound, not a second policy.
  if cont.block.length() > max_header_block {
    raise Connection(error_compression(), "header block too large")
  }
  if (frame.header.flags & flag_end_headers()) != 0 {
    let block = cont.block.to_bytes()
    let flags = cont.flags
    let stream_id = cont.stream_id
    self.continuation = None
    self.decode_headers(stream_id, flags, block)
  } else {
    None
  }
}

///|
/// HPACK-decode a complete header block and turn it into a `Headers` event.
/// Both the `HEADERS`+`END_HEADERS` path and the `CONTINUATION` path reach this
/// function, so the 64 KiB block cap lives here once for both.
fn Http2Conn::decode_headers(
  self : Http2Conn,
  stream_id : Int32,
  flags : Int32,
  block : Bytes,
) -> Event? raise Http2Error {
  guard block.length() <= max_header_block else {
    raise Connection(error_compression(), "header block too large")
  }
  let fields = self.decoder.decode(block) catch {
    _ => raise Connection(error_compression(), "HPACK decode failed")
  }
  let request = match build_request(stream_id, fields, flags) {
    Some(r) => r
    None =>
      raise Stream(stream_id, error_protocol(), "malformed request headers")
  }
  let end = (flags & flag_end_stream()) != 0
  self.streams[stream_id] = {
    remote_closed: end,
    local_closed: false,
    // The peer's initial window governs how much it lets the server send.
    recv_window: 65535L,
    send_window: self.initial_send_window,
  }
  Some(Event::Headers(request))
}

///|
/// Turn decoded fields into a request, enforcing the HTTP/2 header rules:
/// pseudo-headers first, no uppercase names, no connection-specific headers.
fn build_request(
  stream_id : Int32,
  fields : Array[Field],
  _flags : Int32,
) -> StreamRequest? {
  let mut verb_text = ""
  let mut target = ""
  let mut scheme = ""
  let mut authority : String? = None
  let regular = []
  let mut seen_regular = false
  let mut size = 0
  for field in fields {
    size = size + field.name.length() + field.value.length() + 32
    if size > max_header_list_size {
      return None
    }
    let name = field.name
    if name.length() == 0 {
      return None
    }
    if name[0] == ':' {
      if seen_regular {
        return None
      }
      match name {
        ":method" => verb_text = field.value
        ":path" => target = field.value
        ":scheme" => scheme = field.value
        ":authority" => authority = Some(field.value)
        _ => return None
      }
    } else {
      seen_regular = true
      // HTTP/2 forbids uppercase field names on the wire.
      let mut has_upper = false
      for c in name {
        if c >= 'A' && c <= 'Z' {
          has_upper = true
        }
      }
      if has_upper {
        return None
      }
      match name {
        "connection"
        | "keep-alive"
        | "proxy-connection"
        | "transfer-encoding"
        | "upgrade" => return None
        _ => regular.push(field)
      }
    }
  }
  if verb_text.length() == 0 || target.length() == 0 {
    return None
  }
  if scheme.length() == 0 {
    return None
  }
  // CONNECT carries no :path; it is a proxy feature Shanhai does not serve.
  if verb_text == "CONNECT" {
    return None
  }
  Some({
    stream_id,
    verb: verb_text,
    target,
    scheme,
    authority,
    headers: regular,
    has_body: (_flags & flag_end_stream()) == 0,
  })
}

///|
fn Http2Conn::on_settings(
  self : Http2Conn,
  frame : Frame,
) -> Event? raise Http2Error {
  if frame.header.stream_id != 0 {
    raise Connection(error_protocol(), "SETTINGS on a stream")
  }
  if (frame.header.flags & flag_ack()) != 0 {
    guard frame.payload.length() == 0 else {
      raise Connection(error_frame_size(), "SETTINGS ACK with a payload")
    }
    return Some(Event::SettingsAck)
  }
  let settings = decode_settings(frame.payload) catch {
    _ => raise Connection(error_frame_size(), "SETTINGS payload")
  }
  for s in settings {
    if s.id == 0x2 {
      // A client can send ENABLE_PUSH with 0 or 1 (RFC 9113 §6.5.2).
      // This server accepts either value; it does not
      // push either way, so the value changes nothing here.
      if s.value != 0 && s.value != 1 {
        raise Connection(error_protocol(), "ENABLE_PUSH must be 0 or 1")
      }
    } else if s.id == 0x3 {
      // SETTINGS_MAX_CONCURRENT_STREAMS from the peer limits the streams *we*
      // may initiate. A server initiates none (no push here), so it must not
      // overwrite the limit it advertises and enforces on inbound streams.
      ()
    } else if s.id == 0x4 {
      // A change to the initial window applies to every open stream as a
      // delta, which is how a shrinking window is allowed.
      if s.value < 0 {
        raise Connection(error_flow_control(), "negative initial window")
      }
      let delta = s.value.to_int64() - self.initial_send_window
      self.initial_send_window = s.value.to_int64()
      // `values()` yields copies; collect the ids and write each one back.
      let ids = []
      for id, _ in self.streams {
        ids.push(id)
      }
      for id in ids {
        match self.streams.get(id) {
          Some(stream) => {
            stream.send_window = stream.send_window + delta
            self.streams[id] = stream
          }
          None => ()
        }
      }
    } else if s.id == 0x5 {
      if s.value < default_max_frame_size || s.value > max_frame_size_limit {
        raise Connection(error_protocol(), "bad SETTINGS_MAX_FRAME_SIZE")
      }
      self.max_frame_size = s.value
    }
  }
  None
}
