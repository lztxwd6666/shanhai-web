///|
/// A client text frame requires exactly four mask bytes.
#derive(Debug, Eq)
pub(all) suberror ClientTextError {
  InvalidMaskLength(Int32)
}

///|
/// Encode one complete, uncompressed WebSocket client text message.
/// For every frame the caller must supply a fresh, unpredictable four-byte
/// mask from a cryptographic random source (RFC 6455 §5.3). This pure helper
/// checks mask length; it does not generate randomness, negotiate extensions,
/// or write to a transport.
pub fn encode_client_text(
  text : StringView,
  mask~ : Bytes,
) -> Bytes raise ClientTextError {
  guard mask.length() == 4 else { raise InvalidMaskLength(mask.length()) }
  encode(
    {
      fin: true,
      rsv1: false,
      rsv2: false,
      rsv3: false,
      opcode: Text,
      payload: @utf8.encode(text),
    },
    mask~,
  )
}
