///|
/// One decoded SSE message. An empty id means the stream has not established
/// an id or has explicitly reset it.
pub struct ReceivedEvent {
  kind : String
  data : String
  id : String
}

///|
/// A caller-selected SSE decoder buffer limit was exceeded.
#derive(Debug)
pub(all) suberror EventDecodeError {
  InvalidLimit
  LineLimit
  DataLimit
}

///|
/// Incremental UTF-8 event decoding for one caller-owned SSE byte stream.
/// It does not open a connection, verify a media type, or handle `retry`.
pub struct EventDecoder {
  priv max_buffer_bytes : Int32
  priv mut line : @buffer.Buffer
  priv mut data : @buffer.Buffer
  priv mut kind : String
  priv mut id : String
  priv mut pending_id : Bool
  priv mut committed_id : String?
  priv mut first_line : Bool
  priv mut skip_lf : Bool
}

///|
/// Limit pending raw line bytes and joined decoded data bytes separately,
/// with the same positive limit. The data count includes line separators.
pub fn EventDecoder::new(
  max_buffer_bytes~ : Int32 = 65536,
) -> EventDecoder raise EventDecodeError {
  guard max_buffer_bytes > 0 else { raise InvalidLimit }
  {
    max_buffer_bytes,
    line: @buffer.Buffer(),
    data: @buffer.Buffer(),
    kind: "",
    id: "",
    pending_id: false,
    committed_id: None,
    first_line: true,
    skip_lf: false,
  }
}

///|
/// Decode the complete events from the next chunk, in wire order. Pass chunks
/// sequentially. On EOF discard this decoder: a final unfinished event is not
/// emitted. After a limit error the decoder must not be reused.
pub fn EventDecoder::feed(
  self : EventDecoder,
  chunk : BytesView,
) -> Array[ReceivedEvent] raise EventDecodeError {
  let received = []
  for byte in chunk {
    if self.skip_lf {
      self.skip_lf = false
      if byte == b'\n' {
        continue
      }
    }
    if byte == b'\r' || byte == b'\n' {
      self.skip_lf = byte == b'\r'
      if self.finish_line() is Some(event) {
        received.push(event)
      }
    } else {
      guard self.line.length() < self.max_buffer_bytes else { raise LineLimit }
      self.line.write_byte(byte)
    }
  }
  received
}

///|
fn EventDecoder::finish_line(
  self : EventDecoder,
) -> ReceivedEvent? raise EventDecodeError {
  let bytes = self.line.to_bytes()
  self.line = @buffer.Buffer()
  let first = self.first_line
  self.first_line = false
  let line = if first &&
    bytes.length() >= 3 &&
    bytes[0] == b'\xEF' &&
    bytes[1] == b'\xBB' &&
    bytes[2] == b'\xBF' {
    @utf8.decode_lossy(bytes[3:])
  } else {
    @utf8.decode_lossy(bytes)
  }
  if line.is_empty() {
    if self.pending_id {
      self.committed_id = Some(self.id)
      self.pending_id = false
    }
    let kind = if self.kind.is_empty() { "message" } else { self.kind }
    self.kind = ""
    guard self.data.length() > 0 else { return None }
    let data = self.data.to_bytes()
    self.data = @buffer.Buffer()
    return Some({
      kind,
      data: @utf8.decode_lossy(data[:data.length() - 1]),
      id: self.id,
    })
  }
  let (name, value) = match line.find(":") {
    Some(i) => {
      let after = line[i + 1:]
      (line[:i], if after.has_prefix(" ") { after[1:] } else { after })
    }
    None => (line[:], line[:0])
  }
  match name {
    "event" => self.kind = value.to_owned()
    "id" if !value.contains("\u0000") => {
      self.id = value.to_owned()
      self.pending_id = true
    }
    "data" => {
      let encoded = @utf8.encode(value)
      guard encoded.length() < self.max_buffer_bytes - self.data.length() else {
        raise DataLimit
      }
      self.data.write_bytesview(encoded)
      self.data.write_byte(b'\n')
    }
    _ => ()
  }
  None
}
