///|
/// Failure to read a complete extension-free server text frame.
#derive(Debug, Eq)
pub(all) suberror ClientTextDecodeError {
  Frame(FrameError)
  NotCompleteText
  InvalidUtf8
}

///|
/// Decode the first unmasked, final, uncompressed server text frame.
/// Return its UTF-8 text and number of bytes consumed, or None if more bytes
/// are needed. Keep any suffix for a subsequent read. Control, binary, and
/// fragmented frames are not handled by this helper; it does no I/O.
pub fn decode_client_text(
  bytes : BytesView,
  limits~ : Limits = default_limits,
) -> (String, Int32)? raise ClientTextDecodeError {
  let decoded = decode(bytes, is_client=false, limits~) catch {
    err => raise ClientTextDecodeError::Frame(err)
  }
  guard decoded is Decoded::Frame(frame, consumed) else { return None }
  guard frame.fin && frame.opcode is Text && !frame.rsv1 else {
    raise ClientTextDecodeError::NotCompleteText
  }
  let text = @utf8.decode(frame.payload) catch {
    _ => raise ClientTextDecodeError::InvalidUtf8
  }
  Some((text, consumed))
}
