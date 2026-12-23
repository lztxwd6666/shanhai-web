///|
/// Internal failure classification for one multiplexed HTTP/2 stream/session.
priv enum H2MuxIssue {
  MuxBodyTooLarge(Int64)
  MuxReset(Int32)
  MuxGoaway(Int32)
  MuxClosed
  MuxProtocol(String)
}

///|
priv suberror H2MuxError {
  MuxIssue(H2MuxIssue)
  MuxFrame(@http2.FrameError)
}

///|
fn H2MuxIssue::client_error(self : H2MuxIssue) -> ClientError {
  match self {
    MuxBodyTooLarge(limit) => ClientError::BodyTooLarge(limit)
    MuxReset(code) => ClientError::Io("HTTP/2 stream reset " + code.to_string())
    MuxGoaway(code) =>
      ClientError::Io("HTTP/2 connection goaway " + code.to_string())
    MuxClosed => ClientError::Io("HTTP/2 connection closed")
    MuxProtocol(message) => ClientError::Io("HTTP/2 protocol error: " + message)
  }
}

///|
/// One active client stream inside a multiplexed connection. Mutable fields
/// are read and updated by the owning request task and by frame dispatch.
priv struct H2MuxStream {
  id : Int32
  verb : @http.Method
  max_body_bytes : Int32
  mut head : @http2.ClientResponseHead?
  body : @buffer.Buffer
  mut body_len : Int32
  pull_response : Bool
  mut delivery : (Bytes, Int32)?
  mut complete : Bool
  mut failure : H2MuxIssue?
  mut send_window : Int64
  upload : Bytes
  mut upload_offset : Int32
  upload_present : Bool
  head_bytes : Bytes
  mut head_sent : Bool
  upload_stream : (async () -> Bytes?)?
  content_length : Int64?
  mut upload_done : Bool
  mut upload_total : Int64
  mut pending_chunk : Bytes
  mut pending_offset : Int32
}

///|
fn H2MuxStream::has_upload(self : H2MuxStream) -> Bool {
  self.upload_present && self.upload_offset < self.upload.length()
}

///|
priv struct H2MuxPoolEntry {
  opened_at : Int64
  session : H2MuxSession
}
