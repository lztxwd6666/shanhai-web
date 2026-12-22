///|
let h2_once_default_window : Int32 = 65535

///|
let h2_once_large_window : Int32 = 1048576

///|
/// Typed outcomes of a single caller-owned cleartext HTTP/2 exchange.
#derive(Debug)
pub(all) suberror Http2GetOnceError {
  InvalidOptions
  InvalidOrigin
  UnsupportedPeer
  BudgetExceeded
  UnexpectedEof
  InvalidReadSize
  Timeout
  IoFailed
  Frame(@http2.FrameError)
  Protocol(@http2.Http2Error)
  /// The peer stopped before this request could finish; no retry was attempted.
  PeerGoaway(last_stream_id~ : Int32, error_code~ : Int32)
}

///|
/// Send one bodyless GET on a fresh caller-owned, prior-knowledge HTTP/2
/// byte stream. The caller must close it after either outcome. There is no
/// dial, upgrade, TLS, fallback, retry, or reuse. `write` writes all bytes;
/// `read(limit)` returns 1..limit bytes or None for EOF, without over-reading.
/// The cooperative deadline covers all I/O. At most 128 incoming frames,
/// including SETTINGS, are read. DATA is capped at the default receive
/// window, including padding, and no receive credit is replenished.
/// This driver handles SETTINGS, PING, GOAWAY, and one response field/body sequence.
/// A graceful GOAWAY that includes stream 1 lets it finish. Other control
/// frames, trailers, and multiplexing are unsupported.
pub async fn http2_get_once(
  origin : Url,
  write~ : async (Bytes) -> Unit,
  read~ : async (Int32) -> Bytes?,
  max_body_bytes~ : Int32,
  timeout_ms~ : Int32,
) -> @http2.ClientBufferedResponse raise Http2GetOnceError {
  http2_read_once(
    Get,
    origin,
    write~,
    read~,
    max_body_bytes~,
    timeout_ms~,
    receive_window=h2_once_default_window,
    decode=h2_once_decode_buffered,
  )
}

///|
/// Send one bodyless GET with an opt-in 1 MiB receive window for both the
/// connection and its single stream. The caller still chooses a body limit
/// at most 1 MiB. DATA padding counts toward the wire window, not body size.
/// Credit is established once, before sending the GET; it is never replenished.
/// Ownership, frame/deadline limits, and cleartext-only behavior match
/// http2_get_once.
pub async fn http2_get_once_with_credit(
  origin : Url,
  write~ : async (Bytes) -> Unit,
  read~ : async (Int32) -> Bytes?,
  max_body_bytes~ : Int32,
  timeout_ms~ : Int32,
) -> @http2.ClientBufferedResponse raise Http2GetOnceError {
  http2_read_once(
    Get,
    origin,
    write~,
    read~,
    max_body_bytes~,
    timeout_ms~,
    receive_window=h2_once_large_window,
    decode=h2_once_decode_buffered,
  )
}

///|
/// Send one HEAD on a fresh caller-owned cleartext HTTP/2 byte stream.
/// Uses the same I/O, deadline, and ownership contract as http2_get_once.
/// The response has no body; representation Content-Length is preserved.
pub async fn http2_head_once(
  origin : Url,
  write~ : async (Bytes) -> Unit,
  read~ : async (Int32) -> Bytes?,
  timeout_ms~ : Int32,
) -> @http2.ClientBufferedResponse raise Http2GetOnceError {
  http2_read_once(
    Head,
    origin,
    write~,
    read~,
    max_body_bytes=0,
    timeout_ms~,
    receive_window=h2_once_default_window,
    decode=h2_once_decode_buffered,
  )
}

///|
/// Send one GET with the same ownership, deadline, and default-window bounds
/// as http2_get_once, while allowing terminal HTTP/2 trailers. The returned
/// trailer fields remain separate from the response head.
pub async fn http2_get_once_with_trailers(
  origin : Url,
  write~ : async (Bytes) -> Unit,
  read~ : async (Int32) -> Bytes?,
  max_body_bytes~ : Int32,
  timeout_ms~ : Int32,
) -> @http2.ClientBufferedResponseWithTrailers raise Http2GetOnceError {
  http2_get_once_detailed(origin, write~, read~, max_body_bytes~, timeout_ms~)
}

///|
/// Receive-window policy for a one-shot HTTP/2 exchange.
pub(all) enum Http2ReceiveWindow {
  DefaultWindow
  LargerWindow
}

///|
/// Send one GET returning its head, body and separate terminal trailers.
/// Use the default receive window or opt into 1 MiB with LargerWindow.
/// Connection ownership, callback, cleartext and timeout rules are those
/// of http2_get_once. The caller's body cap must fit the chosen window.
pub async fn http2_get_once_detailed(
  origin : Url,
  write~ : async (Bytes) -> Unit,
  read~ : async (Int32) -> Bytes?,
  max_body_bytes~ : Int32,
  timeout_ms~ : Int32,
  receive_window~ : Http2ReceiveWindow = DefaultWindow,
) -> @http2.ClientBufferedResponseWithTrailers raise Http2GetOnceError {
  let receive_window = match receive_window {
    DefaultWindow => h2_once_default_window
    LargerWindow => h2_once_large_window
  }
  http2_read_once(
    Get,
    origin,
    write~,
    read~,
    max_body_bytes~,
    timeout_ms~,
    receive_window~,
    decode=h2_once_decode_detailed,
  )
}

///|
/// Send a single buffered POST over fresh caller-owned cleartext HTTP/2
/// callbacks and return a detailed response. The body fits one DATA frame
/// (16 KiB) and must also fit the peer's initial stream window. No retry,
/// redirect, upload streaming, or automatic transport selection occurs.
pub async fn http2_post_once(
  origin : Url,
  body : Bytes,
  content_type~ : String,
  write~ : async (Bytes) -> Unit,
  read~ : async (Int32) -> Bytes?,
  max_body_bytes~ : Int32,
  timeout_ms~ : Int32,
) -> @http2.ClientBufferedResponseWithTrailers raise Http2GetOnceError {
  guard body.length() <= @http2.default_max_frame_size else {
    raise BudgetExceeded
  }
  guard !content_type.is_empty() &&
    content_type.length() <= 256 &&
    @http.valid_field_value(content_type) &&
    @http.trim_field_ows(content_type).length() == content_type.length() else {
    raise InvalidOptions
  }
  http2_read_once(
    Post,
    origin,
    write~,
    read~,
    max_body_bytes~,
    timeout_ms~,
    receive_window=h2_once_default_window,
    upload=Some((body, content_type)),
    decode=h2_once_decode_detailed,
  )
}

///|
fn h2_once_decode_detailed(
  frames : Array[@http2.Frame],
  verb : @http.Method,
  max_body_bytes : Int32,
) -> @http2.ClientBufferedResponseWithTrailers raise @http2.Http2Error {
  @http2.Decoder::new().decode_client_buffered_response_with_trailers(
    frames,
    stream_id=1,
    verb~,
    max_frames=127,
    max_body_bytes~,
  )
}

///|
fn h2_once_decode_buffered(
  frames : Array[@http2.Frame],
  verb : @http.Method,
  max_body_bytes : Int32,
) -> @http2.ClientBufferedResponse raise @http2.Http2Error {
  @http2.Decoder::new().decode_client_buffered_response(
    frames,
    stream_id=1,
    verb~,
    max_frames=127,
    max_body_bytes~,
  )
}

///|
async fn[T] http2_read_once(
  verb : @http.Method,
  origin : Url,
  write~ : async (Bytes) -> Unit,
  read~ : async (Int32) -> Bytes?,
  max_body_bytes~ : Int32,
  timeout_ms~ : Int32,
  receive_window~ : Int32,
  upload~ : (Bytes, String)? = None,
  accept~ : String? = None,
  verified_https~ : Bool = false,
  replenish_response_credit~ : Bool = false,
  identity_encoding~ : Bool = false,
  stored_cookie? : String,
  get_fields~ : Array[(String, String)] = [],
  decoded_limit_hit? : Ref[Bool],
  session? : H2Sequential,
  decode~ : (Array[@http2.Frame], @http.Method, Int32) -> T raise @http2.Http2Error,
) -> T raise Http2GetOnceError {
  guard max_body_bytes >= 0 &&
    (replenish_response_credit || max_body_bytes <= receive_window) &&
    timeout_ms > 0 else {
    raise InvalidOptions
  }
  let scheme = if verified_https { "https" } else { "http" }
  guard origin.scheme == scheme else { raise InvalidOrigin }
  let target = if origin.query.is_empty() {
    origin.path
  } else {
    origin.path + "?" + origin.query
  }
  // Bound the encoded input and
  // report its uncompressed field-section size to the peer's settings check.
  guard target.length() <= 8192 && origin.authority.length() <= 1024 else {
    raise BudgetExceeded
  }
  let fields = [
    (":method", verb.text()),
    (":scheme", scheme),
    (":authority", origin.authority),
    (":path", target),
  ]
  let (body, extra_fields) = match upload {
    Some((body, content_type)) =>
      (
        body,
        [
          ("content-type", content_type),
          ("content-length", body.length().to_string()),
        ],
      )
    None => (b"", [])
  }
  if accept is Some(value) {
    extra_fields.push(("accept", value))
  }
  if identity_encoding {
    extra_fields.push(("accept-encoding", "identity"))
  }
  if stored_cookie is Some(value) {
    extra_fields.push(("cookie", value))
  }
  for field in get_fields {
    extra_fields.push(field)
  }
  for field in extra_fields {
    fields.push(field)
  }
  let head_size = fields.fold(
    (n, field) => {
      n + 32 + @utf8.encode(field.0).length() + @utf8.encode(field.1).length()
    },
    init=0,
  )
  let req = @http.Request::new(
    verb~,
    target~,
    version=Http11,
    headers=@http.Headers::from_array(extra_fields),
    body~,
  )
  let stream_id = match session {
    Some(owner) => owner.next_stream
    None => 1
  }
  let request = @http2.encode_client_request_head(
    stream_id,
    req,
    scheme~,
    authority=origin.authority,
  ) catch {
    err => raise Frame(err)
  }
  @async.with_timeout(
    timeout_ms,
    async fn() {
      let previous = session.bind(owner => owner.connection)
      let connection = match previous {
        Some(connection) => {
          validate_h2_once_peer(connection.peer, head_size, body.length())
          connection
        }
        None =>
          begin_h2_once_connection(
            read,
            write,
            receive_window,
            head_size,
            body.length(),
          )
      }
      write_h2_once_request(write, stream_id~, request, body)
      let frames = read_h2_once_response_frames(
        read,
        write,
        connection,
        stream_id~,
        sequential=session is Some(_),
        max_body_bytes,
        replenish_response_credit,
        decoded_limit_hit,
        if verb is (Post | Put | Patch) {
          Some(body.length())
        } else {
          None
        },
      )
      let result = decode(frames, verb, max_body_bytes) catch {
        err => raise Protocol(err)
      }
      if session is Some(owner) {
        if connection.received_data > 0 && !connection.draining {
          write(@http2.window_update_frame(0, connection.received_data))
          connection.received_data = 0
        }
        owner.connection = Some(connection)
        owner.next_stream = if stream_id < 2147483647 {
          stream_id + 2
        } else {
          0
        }
      }
      result
    },
    error=Http2GetOnceError::Timeout,
  ) catch {
    Http2GetOnceError::_ as error => raise error
    _ => raise IoFailed
  }
}

///|
// Connection-level SETTINGS and receive credit belong to the wire owner,
// not the active stream. The one-shot owner still discards them on return.
priv struct H2OnceConnection {
  mut peer : @http2.ClientPeerSettings
  mut saw_ack : Bool
  receive_window : Int32
  mut received_data : Int32
  mut send_credit : Int64
  mut draining : Bool
}

///|
async fn begin_h2_once_connection(
  read : async (Int32) -> Bytes?,
  write : async (Bytes) -> Unit,
  receive_window : Int32,
  head_size : Int32,
  body_size : Int32,
) -> H2OnceConnection {
  write(h2_once_start(receive_window))
  let hello = read_h2_once_frame(read)
  let peer = apply_h2_once_settings(@http2.ClientPeerSettings::new(), hello)
  validate_h2_once_peer(peer, head_size, body_size)
  write(@http2.settings_ack_frame())
  if receive_window > h2_once_default_window {
    write(
      @http2.window_update_frame(0, receive_window - h2_once_default_window),
    )
  }
  {
    peer,
    saw_ack: false,
    receive_window,
    received_data: 0,
    send_credit: (h2_once_default_window - body_size).to_int64(),
    draining: false,
  }
}

///|
fn validate_h2_once_peer(
  peer : @http2.ClientPeerSettings,
  head_size : Int32,
  body_size : Int32,
) -> Unit raise Http2GetOnceError {
  guard !(peer.max_concurrent_streams is Some(0U)) else {
    raise Http2GetOnceError::UnsupportedPeer
  }
  if peer.max_header_list_size is Some(cap) &&
    head_size.reinterpret_as_uint() > cap {
    raise Http2GetOnceError::UnsupportedPeer
  }
  // Public callers cap uploads below the initial connection window.
  guard body_size <= peer.initial_window_size else {
    raise Http2GetOnceError::UnsupportedPeer
  }
}

///|
priv struct H2Sequential {
  decoder : @http2.Decoder
  mut connection : H2OnceConnection?
  mut next_stream : Int32
}

///|
fn H2Sequential::new() -> H2Sequential {
  { decoder: @http2.Decoder::new(), connection: None, next_stream: 1, }
}

///|
fn H2Sequential::can_reuse(self : H2Sequential) -> Bool {
  self.next_stream > 0 && self.connection is Some(state) && !state.draining
}

///|
async fn H2Sequential::probe(
  self : H2Sequential,
  lease : HttpsClientLease,
) -> Bool {
  guard self.connection is Some(connection) && self.can_reuse() else {
    return false
  }
  let token = b"shanhai!"
  let frame = @buffer.Buffer()
  @http2.encode_frame(frame, Ping, 0, 0, token[:])
  lease.write(frame.to_bytes())
  for _ in 0..<16 {
    let frame = read_h2_once_frame(limit => lease.read(limit))
    let id = frame.header.stream_id
    if frame.header.kind is WindowUpdate &&
      (id == 0 || (id > 0 && id % 2 == 1 && id < self.next_stream)) {
      let increment = h2_window_increment(frame)
      if id == 0 {
        connection.add_send_credit(increment)
      }
      continue
    }
    guard id == 0 else { return false }
    match frame.header.kind {
      Ping if frame.payload.length() == 8 =>
        if (frame.header.flags & @http2.flag_ack()) != 0 {
          return frame.payload == token &&
            !(connection.peer.max_concurrent_streams is Some(0U))
        } else {
          lease.write(@http2.ping_ack_frame(frame.payload))
        }
      Settings =>
        if (frame.header.flags & @http2.flag_ack()) != 0 {
          guard !connection.saw_ack && frame.payload.is_empty() else {
            return false
          }
          connection.saw_ack = true
        } else {
          connection.peer = apply_h2_once_settings(connection.peer, frame)
          lease.write(@http2.settings_ack_frame())
        }
      Goaway => {
        connection.draining = true
        return false
      }
      _ => return false
    }
  }
  false
}

///|
async fn write_h2_once_request(
  write : async (Bytes) -> Unit,
  stream_id~ : Int32,
  request : Bytes,
  body : Bytes,
) -> Unit {
  write(request)
  let mut offset = 0
  while offset < body.length() {
    let end = offset +
      (body.length() - offset).min(@http2.default_max_frame_size)
    write(
      @http2.encode_data(
        stream_id,
        body[offset:end],
        end_stream=end == body.length(),
      ),
    )
    offset = end
  }
}

///|
fn apply_h2_once_settings(
  peer : @http2.ClientPeerSettings,
  frame : @http2.Frame,
) -> @http2.ClientPeerSettings raise Http2GetOnceError {
  guard frame.header.kind is Settings &&
    frame.header.stream_id == 0 &&
    (frame.header.flags & @http2.flag_ack()) == 0 else {
    raise UnsupportedPeer
  }
  let entries = @http2.decode_settings(frame.payload[:]) catch {
    err => raise Frame(err)
  }
  peer.apply(entries) catch {
    err => raise Protocol(err)
  }
}

///|
async fn read_h2_once_exact(
  read : async (Int32) -> Bytes?,
  count : Int32,
) -> Bytes {
  let out = @buffer.Buffer()
  while out.length() < count {
    let limit = count - out.length()
    // A callback may immediately return a buffered chunk. Yield so the
    // cooperative deadline can run even when no I/O suspend is needed.
    @async.pause()
    guard read(limit) is Some(chunk) else {
      raise Http2GetOnceError::UnexpectedEof
    }
    guard !chunk.is_empty() && chunk.length() <= limit else {
      raise Http2GetOnceError::InvalidReadSize
    }
    out.write_bytesview(chunk)
  }
  out.to_bytes()
}

///|
async fn read_h2_once_frame(read : async (Int32) -> Bytes?) -> @http2.Frame {
  let bytes = read_h2_once_exact(read, 9)
  let header = @http2.decode_frame_header(bytes[:]) catch {
    err => raise Http2GetOnceError::Frame(err)
  }
  guard header.length <= @http2.default_max_frame_size else {
    raise Http2GetOnceError::BudgetExceeded
  }
  { header, payload: read_h2_once_exact(read, header.length), }
}

///|
async fn read_h2_once_response_frames(
  read : async (Int32) -> Bytes?,
  write : async (Bytes) -> Unit,
  connection : H2OnceConnection,
  stream_id~ : Int32,
  sequential~ : Bool,
  max_body_bytes : Int32,
  replenish_response_credit : Bool,
  decoded_limit_hit : Ref[Bool]?,
  uploaded_bytes : Int32?,
) -> Array[@http2.Frame] {
  let frames = []
  let mut pending_head = false
  let mut head_ends_stream = false
  let sent = uploaded_bytes.unwrap_or(0).to_int64()
  let mut stream_send_credit = connection.peer.initial_window_size.to_int64() -
    sent
  let mut stream_received_data = 0
  let mut body_bytes = 0
  let frame_budget = if replenish_response_credit {
    h2_buffered_frame_budget(max_body_bytes)
  } else {
    127
  }
  for _ in 0..<frame_budget {
    let frame = read_h2_once_frame(read)
    let header = frame.header
    let end = (header.flags & @http2.flag_end_stream()) != 0
    let complete_head = (header.flags & @http2.flag_end_headers()) != 0
    let done = match header.kind {
      Continuation if pending_head && header.stream_id == stream_id => {
        pending_head = !complete_head
        frames.push(frame)
        complete_head && head_ends_stream
      }
      Headers if !pending_head && header.stream_id == stream_id => {
        pending_head = !complete_head
        head_ends_stream = end
        frames.push(frame)
        complete_head && end
      }
      Data if !pending_head && header.stream_id == stream_id => {
        let data = @http2.decode_client_response_data(frame) catch {
          err => raise Http2GetOnceError::Frame(err)
        }
        if data.body.length() > max_body_bytes - body_bytes {
          if decoded_limit_hit is Some(hit) {
            hit.val = true
          }
          raise Http2GetOnceError::BudgetExceeded
        }
        guard data.flow_control_bytes <=
          connection.receive_window - stream_received_data &&
          data.flow_control_bytes <=
          connection.receive_window - connection.received_data else {
          raise Http2GetOnceError::BudgetExceeded
        }
        stream_received_data += data.flow_control_bytes
        connection.received_data += data.flow_control_bytes
        body_bytes += data.body.length()
        frames.push(frame)
        if replenish_response_credit &&
          !end &&
          body_bytes < max_body_bytes &&
          stream_received_data >= connection.receive_window / 2 {
          write(@http2.window_update_frame(0, connection.received_data))
          write(@http2.window_update_frame(stream_id, stream_received_data))
          connection.received_data = 0
          stream_received_data = 0
        }
        end
      }
      Settings if !pending_head && header.stream_id == 0 => {
        if (header.flags & @http2.flag_ack()) != 0 {
          guard !connection.saw_ack && frame.payload.is_empty() else {
            raise Http2GetOnceError::UnsupportedPeer
          }
          connection.saw_ack = true
        } else {
          let previous_window = connection.peer.initial_window_size
          connection.peer = apply_h2_once_settings(connection.peer, frame)
          if uploaded_bytes is Some(_) {
            stream_send_credit += connection.peer.initial_window_size.to_int64() -
              previous_window.to_int64()
            guard stream_send_credit <= 2147483647L else {
              raise Http2GetOnceError::Protocol(
                @http2.Http2Error::Connection(
                  @http2.error_flow_control(),
                  "POST send window overflow",
                ),
              )
            }
          }
          write(@http2.settings_ack_frame())
        }
        false
      }
      Ping if !pending_head && header.stream_id == 0 => {
        guard frame.payload.length() == 8 else {
          raise Http2GetOnceError::UnsupportedPeer
        }
        if (header.flags & @http2.flag_ack()) == 0 {
          write(@http2.ping_ack_frame(frame.payload))
        }
        false
      }
      WindowUpdate if !pending_head &&
        (
          (
            uploaded_bytes is Some(_) &&
            (header.stream_id == 0 || header.stream_id == stream_id)
          ) ||
          (
            sequential &&
            (
              header.stream_id == 0 ||
              (
                header.stream_id > 0 &&
                header.stream_id % 2 == 1 &&
                header.stream_id <= stream_id
              )
            )
          )
        ) => {
        let increment = h2_window_increment(frame)
        if header.stream_id == 0 {
          connection.add_send_credit(increment)
        } else if header.stream_id == stream_id {
          stream_send_credit += increment.to_int64()
          guard stream_send_credit <= 2147483647L else {
            raise Http2GetOnceError::Protocol(
              @http2.Http2Error::Stream(
                stream_id,
                @http2.error_flow_control(),
                "POST send stream window overflow",
              ),
            )
          }
        }
        // The entire request was already sent; no more DATA is written.
        false
      }
      Goaway if !pending_head && header.stream_id == 0 => {
        connection.draining = true
        let shutdown = @http2.decode_goaway(frame.payload[:]) catch {
          err => raise Http2GetOnceError::Frame(err)
        }
        guard shutdown.error_code == @http2.error_no_error() &&
          shutdown.last_stream_id >= stream_id else {
          raise Http2GetOnceError::PeerGoaway(
            last_stream_id=shutdown.last_stream_id,
            error_code=shutdown.error_code,
          )
        }
        false
      }
      _ => raise Http2GetOnceError::UnsupportedPeer
    }
    if done {
      return frames
    }
  }
  raise Http2GetOnceError::BudgetExceeded
}

///|
fn h2_window_increment(frame : @http2.Frame) -> Int32 raise Http2GetOnceError {
  let raw = @http2.decode_u32(frame.payload[:]) catch {
    err => raise Http2GetOnceError::Frame(err)
  }
  let increment = raw & 2147483647
  guard increment > 0 else { raise Http2GetOnceError::UnsupportedPeer }
  increment
}

///|
fn H2OnceConnection::add_send_credit(
  self : H2OnceConnection,
  increment : Int32,
) -> Unit raise Http2GetOnceError {
  self.send_credit += increment.to_int64()
  guard self.send_credit <= 2147483647L else {
    raise Http2GetOnceError::Protocol(
      @http2.Http2Error::Connection(
        @http2.error_flow_control(),
        "send connection window overflow",
      ),
    )
  }
}

///|
fn h2_once_start(receive_window : Int32) -> Bytes {
  if receive_window == h2_once_default_window {
    return @http2.client_start_bytes()
  }
  let out = @buffer.Buffer()
  out.write_bytesview(@http2.client_preface())
  let settings = @http2.encode_settings([
    @http2.Setting::{ id: @http2.setting_enable_push(), value: 0, },
    { id: @http2.setting_initial_window_size(), value: receive_window, },
  ])
  @http2.encode_frame(out, Settings, 0, 0, settings)
  out.to_bytes()
}

///|
/// Budget ordinary fragmented replies without leaving peer control or
/// empty DATA frames unbounded. Separate from decoded content accounting.
fn h2_buffered_frame_budget(max_body_bytes : Int32) -> Int32 {
  127 + max_body_bytes / 1024
}
