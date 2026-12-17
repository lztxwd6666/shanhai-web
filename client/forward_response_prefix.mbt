///|
let default_forward_informational_heads : UInt32 = 8

///|
/// Progress reading one buffered, bodyless or fixed-length HTTP/1 response.
pub(all) enum HttpForwardResponsePrefix {
  /// Keep the whole input and supply a longer prefix; no bytes were consumed.
  Incomplete
  /// Final head, borrowed body, and total consumed bytes from the input prefix.
  Complete(@http.ResponseHead, BytesView, Int32)
}

///|
/// Why a plain HTTP forward response cannot be decoded from this prefix.
#derive(Debug, Eq)
pub(all) suberror HttpForwardResponseDecodeError {
  /// The HTTP/1 head could not be decoded within its parsing limits.
  DecodeHead(@http.ParseError)
  /// The response or body limit is outside the supported delivery contract.
  Delivery(HttpForwardResponseError)
  /// The number of informational heads exceeded the supplied limit.
  InformationalLimit(UInt32)
}

///|
/// Decode one already-buffered HTTP/1 forward response for GET or HEAD.
/// Each head uses the default HTTP head limits. Informational heads are counted
/// but not delivered. On completion any bytes after the body remain untouched.
/// This does not read from a transport or decide whether input has reached EOF.
pub fn decode_http_forward_response_prefix(
  read_verb : HttpForwardReadMethod,
  prefix : BytesView,
  max_body_bytes~ : Int32,
  max_informational_heads~ : UInt32 = default_forward_informational_heads,
) -> HttpForwardResponsePrefix raise HttpForwardResponseDecodeError {
  guard max_body_bytes >= 0 else {
    raise Delivery(InvalidBodyLimit(max_body_bytes.to_int64()))
  }
  let mut offset = 0
  let mut informational = 0U
  while offset < prefix.length() {
    let decoded = @http.parse_response_head(prefix[offset:]) catch {
      err => raise DecodeHead(err)
    }
    guard decoded is Complete(head, head_size) else { return Incomplete }
    offset += head_size
    // The borrowed body and all preceding heads must fit in one BytesView.
    let budget = max_body_bytes.min(0x7FFF_FFFF - offset)
    let plan = plan_http_forward_response(
      read_verb,
      head,
      max_body_bytes=budget.to_int64(),
    ) catch {
      err => raise Delivery(err)
    }
    match plan {
      AwaitFinal => {
        guard informational < max_informational_heads else {
          raise InformationalLimit(max_informational_heads)
        }
        informational += 1U
      }
      NoBody => return Complete(head, prefix[offset:offset], offset)
      FixedLength(length) => {
        guard length <= (prefix.length() - offset).to_int64() else {
          return Incomplete
        }
        let consumed = offset + length.to_int()
        return Complete(head, prefix[offset:consumed], consumed)
      }
    }
  }
  Incomplete
}
