///|
/// An invalid declaration or completed value set for response trailers.
pub suberror TrailerError {
  InvalidTrailerMetadata
}

///|
/// A checked declaration and a synchronous completion callback. Drivers
/// invoke the callback only after successful body production.
pub struct ResponseTrailers {
  priv names : Array[String]
  priv complete : () -> Array[(String, String)]
}

///|
/// Produce an unknown-length stream with required completion metadata.
/// Declare one to eight distinct custom x- field names, each at most 64
/// ASCII characters. The callback must return exactly one value per name
/// (case-insensitive), each at most 256 printable ASCII characters without
/// surrounding whitespace. Do not use trailers for framing, auth, routing,
/// cache, or representation policy.
///
/// Wire drivers suppress both callbacks for HEAD/bodyless responses and
/// reject transports that cannot carry the required trailers before starting
/// the stream. Calling the sink's end seals DATA; the driver sends trailers
/// only after the producer subsequently returns successfully.
pub fn Response::stream_with_trailers(
  producer : async (&BodySink) -> Unit,
  names~ : Array[String],
  complete~ : () -> Array[(String, String)],
) -> Response raise TrailerError {
  guard names.length() > 0 && names.length() <= 8 else {
    raise InvalidTrailerMetadata
  }
  let checked : Array[String] = []
  for name in names {
    guard name.length() <= 64 else { raise InvalidTrailerMetadata }
    let n = @util.to_lower(name)
    guard n.length() > 2 &&
      n.length() <= 64 &&
      n.has_prefix("x-") &&
      @http.valid_field_name(n) &&
      !checked.contains(n) else {
      raise InvalidTrailerMetadata
    }
    checked.push(n)
  }
  {
    ..Response::stream(producer),
    trailers: Some({ names: checked, complete, }),
  }
}

///|
/// Access completion metadata for a wire driver.
pub fn Response::trailers(self : Response) -> ResponseTrailers? {
  self.trailers
}

///|
/// Prepare initial fields for a wire driver. Suppress completion-only fields
/// on the head, and declare them only when a trailer section will follow.
pub fn ResponseTrailers::initial_response(
  self : ResponseTrailers,
  response : Response,
  announce~ : Bool,
) -> Response {
  let mut response = response.remove_header("trailer")
  for name in self.names {
    response = response.remove_header(name)
  }
  if announce {
    response
    .remove_header("content-length")
    .header("Trailer", self.names.join(", "))
  } else {
    response
  }
}

///|
/// Collect required metadata in declaration order. Drivers call this once,
/// only after checking that all DATA writes completed.
pub fn ResponseTrailers::finish(
  self : ResponseTrailers,
) -> Array[(String, String)] raise TrailerError {
  let result = (self.complete)()
  guard result.length() == self.names.length() else {
    raise InvalidTrailerMetadata
  }
  let values : Map[String, String] = Map([])
  for entry in result {
    let (name, value) = entry
    guard name.length() <= 64 && value.length() <= 256 else {
      raise InvalidTrailerMetadata
    }
    let key = @util.to_lower(name)
    guard self.names.contains(key) &&
      !values.contains(key) &&
      !value.has_prefix(" ") &&
      !value.has_suffix(" ") else {
      raise InvalidTrailerMetadata
    }
    for c in value {
      guard c >= ' ' && c <= '~' else { raise InvalidTrailerMetadata }
    }
    values[key] = value
  }
  self.names.map(name => (name, values[name]))
}
