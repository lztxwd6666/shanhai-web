///|
/// The next read decision after one HTTP/1 response head on a plain forward
/// route. This plan never reads bytes or follows a redirect.
#derive(Debug, Eq)
pub(all) enum HttpForwardResponsePlan {
  /// An informational head was consumed; a final response is still needed.
  AwaitFinal
  /// This final response has no bytes to read after the head.
  NoBody
  /// Read exactly this many response body bytes.
  FixedLength(Int64)
}

///|
/// A response is outside the current bodyless or fixed-length delivery scope.
#derive(Debug, Eq)
pub(all) suberror HttpForwardResponseError {
  /// The requested body limit must be nonnegative.
  InvalidBodyLimit(Int64)
  /// Switching protocols is not supported by this response plan.
  UnsupportedUpgrade
  /// The framing fields are invalid or a reset response declares content.
  InvalidFraming
  /// The planner does not support this framing mode.
  UnsupportedFraming(@http.Framing)
  /// The declared body length exceeds the configured read limit.
  BodyLimitExceeded(limit~ : Int64, declared~ : Int64)
}

///|
/// Plan delivery after decoding one HTTP/1 response head. HEAD and final
/// 204/304 responses have no body regardless of their length metadata.
/// Other final responses need an explicit length in this fixed-length slice.
/// An informational response does not complete the exchange.
pub fn plan_http_forward_response(
  read_verb : HttpForwardReadMethod,
  head : @http.ResponseHead,
  max_body_bytes~ : Int64,
) -> HttpForwardResponsePlan raise HttpForwardResponseError {
  guard max_body_bytes >= 0L else { raise InvalidBodyLimit(max_body_bytes) }
  match head.status {
    101 => raise UnsupportedUpgrade
    100..<200 => return AwaitFinal
    204 | 304 => return NoBody
    _ => ()
  }
  guard !(read_verb is Head) else { return NoBody }
  let framing = @http.framing_of(head.headers, is_request=false) catch {
    _ => raise InvalidFraming
  }
  match framing {
    // For responses, this is an explicit zero length, not absent framing.
    @http.None => NoBody
    @http.Length(length) => {
      // A reset response cannot carry content, but its framing is still
      // determined like an ordinary response.
      guard head.status != 205 else { raise InvalidFraming }
      guard length <= max_body_bytes else {
        raise BodyLimitExceeded(limit=max_body_bytes, declared=length)
      }
      FixedLength(length)
    }
    other => raise UnsupportedFraming(other)
  }
}
