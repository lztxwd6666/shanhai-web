///|
fn H2MuxSession::append_plain(self : H2MuxSession, data : BytesView) -> Unit {
  let rest = self.plain.to_bytes()
  let out = @buffer.Buffer()
  out.write_bytesview(rest)
  out.write_bytesview(data)
  self.plain = out
}

///|
async fn H2MuxSession::flush_wbio_locked(
  self : H2MuxSession,
) -> Unit raise H2MuxError {
  while verified_h2_pending(self.lease.handle) > 0 {
    @async.pause()
    let n = verified_h2_pending(self.lease.handle).min(16384)
    let buf = Bytes::make(n, b'\x00')
    let used = verified_h2_drain(self.lease.handle, buf, n)
    guard used > 0 && used <= n else {
      raise H2MuxError::MuxIssue(MuxProtocol("TLS drain failed"))
    }
    self.lease.raw.write_all(buf[:used]) catch {
      _ => raise H2MuxError::MuxIssue(MuxProtocol("wire write failed"))
    }
  }
}

///|
async fn H2MuxSession::write_chunks_locked(
  self : H2MuxSession,
  bytes : Bytes,
) -> Unit raise H2MuxError {
  let mut offset = 0
  while offset < bytes.length() {
    @async.pause()
    let n = verified_h2_write(
      self.lease.handle,
      bytes,
      offset,
      bytes.length() - offset,
    )
    self.flush_wbio_locked()
    match n {
      -1 =>
        // TLS 1.3 post-handshake messages do not normally require reads here.
        raise H2MuxError::MuxIssue(MuxProtocol("TLS write wants read"))
      -2 => ()
      n if n > 0 => offset += n
      _ => raise H2MuxError::MuxIssue(MuxProtocol("TLS write failed"))
    }
  }
  self.flush_wbio_locked()
}

///|
async fn H2MuxSession::write_bytes(
  self : H2MuxSession,
  bytes : Bytes,
) -> Unit raise H2MuxError {
  guard !self.closed else { raise H2MuxError::MuxIssue(MuxClosed) }
  self.io_lock.acquire()
  defer self.io_lock.release()
  self.write_chunks_locked(bytes)
}

///|
async fn H2MuxSession::decrypt_step(
  self : H2MuxSession,
) -> Bool raise H2MuxError {
  self.io_lock.acquire()
  defer self.io_lock.release()
  for ;; {
    @async.pause()
    let buf = Bytes::make(16384, b'\x00')
    let n = verified_h2_read(self.lease.handle, buf, 16384)
    match n {
      n if n > 0 => {
        self.append_plain(buf[:n])
        return true
      }
      -1 => return false
      -2 => {
        protect_mux_frame(() => self.flush_wbio_locked())
        @async.pause()
      }
      -3 => raise H2MuxError::MuxIssue(MuxClosed)
      _ => raise H2MuxError::MuxIssue(MuxProtocol("TLS read failed"))
    }
  }
}

///|
// Called by the frame reader. Store consumed wire bytes before waiting for
// the TLS lock, so a later reader can feed bytes this task already received.
async fn H2MuxSession::fill_plain(self : H2MuxSession) -> Unit raise H2MuxError {
  for ;; {
    if self.closed {
      raise H2MuxError::MuxIssue(self.close_issue())
    }
    if self.pending_wire is Some(data) {
      self.feed_pending_wire(data)
    } else if self.decrypt_step() {
      return
    } else {
      @async.pause()
      match self.read_wire_chunk() {
        None => {
          let issue = self.close_issue()
          self.abort_session(issue)
          raise H2MuxError::MuxIssue(issue)
        }
        Some(data) if !data.is_empty() => self.pending_wire = Some(data)
        Some(_) => ()
      }
    }
  }
}

///|
async fn H2MuxSession::read_wire_chunk(
  self : H2MuxSession,
) -> Bytes? raise H2MuxError {
  // Keep any bytes already acquired by the CONNECT/handshake owner.
  (self.lease.read_wire)(16384) catch {
    _ => {
      if @async.is_being_cancelled() {
        @async.pause()
      }
      let issue = self.close_issue()
      self.abort_session(issue)
      raise H2MuxError::MuxIssue(issue)
    }
  }
}

///|
async fn H2MuxSession::feed_pending_wire(
  self : H2MuxSession,
  data : Bytes,
) -> Unit raise H2MuxError {
  guard data.length() <= 16384 else {
    raise self.protocol_fail("wire chunk exceeds TLS record bound")
  }
  self.io_lock.acquire()
  defer self.io_lock.release()
  guard !self.closed else { raise H2MuxError::MuxIssue(self.close_issue()) }
  let fed = verified_h2_feed(self.lease.handle, data, 0, data.length())
  guard fed == data.length() else {
    raise self.protocol_fail("TLS feed failed")
  }
  self.pending_wire = None
}

///|
async fn H2MuxSession::read_frame(
  self : H2MuxSession,
) -> @http2.Frame raise H2MuxError {
  for ;; {
    let data = self.plain.to_bytes()
    if data.length() < 9 {
      self.fill_plain()
      continue
    }
    let parsed = @http2.parse_frame(data[:], max_frame_size=16384) catch {
      Incomplete => {
        self.fill_plain()
        continue
      }
      err => raise H2MuxError::MuxFrame(err)
    }
    match parsed {
      @http2.Parsed::Frame(frame, used) => {
        let out = @buffer.Buffer()
        out.write_bytesview(data[used:])
        self.plain = out
        return frame
      }
      @http2.Parsed::Incomplete => self.fill_plain()
    }
  }
}

///|
fn encode_client_head_frames(
  stream_id : Int32,
  fields : Array[@http2.Field],
  end_stream~ : Bool,
) -> Bytes {
  let out = @buffer.Buffer()
  let encoded = @http2.encode_fields(fields)
  let first_end = encoded.length().min(16384)
  let first_flags = (if end_stream { @http2.flag_end_stream() } else { 0 }) |
    (if first_end == encoded.length() { @http2.flag_end_headers() } else { 0 })
  @http2.encode_frame(out, Headers, first_flags, stream_id, encoded[:first_end])
  let mut offset = first_end
  while offset < encoded.length() {
    let next = offset + (encoded.length() - offset).min(16384)
    let flags = if next == encoded.length() {
      @http2.flag_end_headers()
    } else {
      0
    }
    @http2.encode_frame(
      out,
      Continuation,
      flags,
      stream_id,
      encoded[offset:next],
    )
    offset = next
  }
  out.to_bytes()
}

///|
fn encode_mux_request_head(
  origin : Url,
  stream_id : Int32,
  verb : @http.Method,
  upload : (Bytes, String)?,
  accept : String?,
  get_fields~ : Array[(String, String)] = [],
) -> Bytes raise H2MuxError {
  let (fields, has_body) = mux_request_fields(
    origin, verb, upload, accept, get_fields,
  )
  encode_client_head_frames(stream_id, fields, end_stream=!has_body)
}

///|
fn mux_request_fields(
  origin : Url,
  verb : @http.Method,
  upload : (Bytes, String)?,
  accept : String?,
  get_fields : Array[(String, String)],
) -> (Array[@http2.Field], Bool) raise H2MuxError {
  let target = if origin.query.is_empty() {
    origin.path
  } else {
    origin.path + "?" + origin.query
  }
  guard target.length() <= 8192 && origin.authority.length() <= 1024 else {
    raise H2MuxError::MuxIssue(MuxProtocol("request head exceeds budget"))
  }
  guard target.has_prefix("/") && target.iter().all(c => c >= '!' && c <= '~') else {
    raise H2MuxError::MuxIssue(MuxProtocol("invalid request target"))
  }
  let fields : Array[@http2.Field] = [
    @http2.Field::{ name: ":method", value: verb.text(), },
    @http2.Field::{ name: ":scheme", value: "https", },
    @http2.Field::{ name: ":authority", value: origin.authority, },
    @http2.Field::{ name: ":path", value: target, },
    @http2.Field::{ name: "accept-encoding", value: "identity", },
  ]
  if accept is Some(value) {
    fields.push(@http2.Field::{ name: "accept", value, })
  }
  for (name, value) in get_fields {
    fields.push(@http2.Field::{ name, value, })
  }
  let has_body = match upload {
    Some((body, content_type)) => {
      guard @http.valid_field_value(content_type) &&
        @http.trim_field_ows(content_type).length() == content_type.length() else {
        raise H2MuxError::MuxIssue(MuxProtocol("invalid content-type"))
      }
      fields.push(@http2.Field::{ name: "content-type", value: content_type, })
      fields.push(@http2.Field::{
        name: "content-length",
        value: body.length().to_string(),
      })
      body.length() > 0
    }
    None => false
  }
  (fields, has_body)
}

///|
fn response_length_error(
  stream : H2MuxStream,
  head : @http2.ClientResponseHead,
) -> Bool {
  if stream.verb is @http.Head ||
    head.status == 204 ||
    head.status == 205 ||
    head.status == 304 {
    return false
  }
  let saw_length = head.fields.any(field => field.name == "content-length")
  if !saw_length {
    return false
  }
  let headers = @http.Headers::new()
  for field in head.fields {
    headers.add(field.name, field.value)
  }
  let framing = @http.framing_of(headers, is_request=false) catch {
    _ => return true
  }
  match framing {
    @http.Framing::Length(expected) => stream.body_len.to_int64() != expected
    // With a validated Content-Length field, None denotes an explicit zero.
    @http.Framing::None => stream.body_len != 0
    _ => true
  }
}

///|
fn encode_mux_upload_head(
  origin : Url,
  stream_id : Int32,
  content_type : String,
  content_length : Int64?,
  accept : String?,
  cookie? : String,
  verb~ : @http.Method = @http.Post,
  authorization? : String,
) -> Bytes raise H2MuxError {
  let target = if origin.query.is_empty() {
    origin.path
  } else {
    origin.path + "?" + origin.query
  }
  guard target.length() <= 8192 && origin.authority.length() <= 1024 else {
    raise H2MuxError::MuxIssue(MuxProtocol("request head exceeds budget"))
  }
  guard target.has_prefix("/") && target.iter().all(c => c >= '!' && c <= '~') else {
    raise H2MuxError::MuxIssue(MuxProtocol("invalid request target"))
  }
  guard !content_type.is_empty() &&
    content_type.length() <= 256 &&
    @http.valid_field_value(content_type) &&
    @http.trim_field_ows(content_type).length() == content_type.length() else {
    raise H2MuxError::MuxIssue(MuxProtocol("invalid content-type"))
  }
  let fields : Array[@http2.Field] = [
    @http2.Field::{ name: ":method", value: verb.text(), },
    @http2.Field::{ name: ":scheme", value: "https", },
    @http2.Field::{ name: ":authority", value: origin.authority, },
    @http2.Field::{ name: ":path", value: target, },
    @http2.Field::{ name: "accept-encoding", value: "identity", },
    @http2.Field::{ name: "content-type", value: content_type, },
  ]
  if accept is Some(value) {
    fields.push(@http2.Field::{ name: "accept", value, })
  }
  if cookie is Some(value) {
    guard mux_cookie_eligible(cookie) else {
      raise H2MuxError::MuxIssue(MuxProtocol("invalid upload cookie"))
    }
    fields.push(@http2.Field::{ name: "cookie", value, })
  }
  if authorization is Some(value) {
    guard valid_client_bearer_authorization(value) else {
      raise H2MuxError::MuxIssue(MuxProtocol("invalid upload authorization"))
    }
    fields.push(@http2.Field::{ name: "authorization", value, })
  }
  match content_length {
    Some(length) => {
      guard length >= 0L else {
        raise H2MuxError::MuxIssue(MuxProtocol("negative content-length"))
      }
      fields.push(@http2.Field::{
        name: "content-length",
        value: length.to_string(),
      })
    }
    None => ()
  }
  encode_client_head_frames(stream_id, fields, end_stream=false)
}

///|
async fn protect_mux_frame(
  operation : async () -> Unit,
) -> Unit raise H2MuxError {
  @async.protect_from_cancel(operation) catch {
    H2MuxError::_ as err => raise err
    _ => raise H2MuxError::MuxIssue(MuxProtocol("HTTP/2 frame dispatch failed"))
  }
}
