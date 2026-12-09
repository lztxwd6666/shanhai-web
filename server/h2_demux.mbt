///|
/// Per-connection state for multiplexed request bodies in the HTTP/2 driver.
///
/// HTTP/2 interleaves streams on one connection. The driver assembles one
/// request body at a time, but DATA and HEADERS for *other* streams still
/// arrive in between. Two things must happen to those frames:
///
/// - DATA for another stream is held, keyed by its stream id, until that
///   stream's request is assembled. Dropping it would lose the body forever,
///   and appending it to the current body would merge two requests.
/// - A HEADERS for another stream is a new request, not the end of the current
///   body. It is queued and served next.
///
/// The state lives on the connection so the body reader can hand data back and
/// resume without losing a byte.

///|
/// DATA accumulated for a stream that is not currently being read.
priv struct BufferedBody {
  mut buf : @buffer.Buffer
  /// Whether the peer already sent END_STREAM for this stream.
  mut ended : Bool
  /// Set when the buffered data passed the cap; the stream is answered 413 when
  /// its head is served, and further bytes are dropped.
  mut overflow : Bool
}

///|
/// DATA and request heads the reader holds for streams it is not assembling.
priv struct Demux {
  bodies : Map[Int32, BufferedBody]
  heads : Array[@http2.StreamRequest]
}

///|
fn Demux::new() -> Demux {
  { bodies: Map([]), heads: [], }
}

///|
/// Take the buffered body for `stream_id`, if any.
fn Demux::take(self : Demux, stream_id : Int32) -> BufferedBody? {
  self.bodies.remove_and_get(stream_id)
}

///|
/// Hold DATA for a stream that is not currently being read.
///
/// The cap bounds memory a peer can make the server spend on an unfinished
/// multiplexed body. Past it the buffer is released and the stream is answered
/// 413 when its head is served; the remaining bytes are dropped, which is the
/// same treatment a buffered body over its cap gets.
fn Demux::hold(
  self : Demux,
  stream_id : Int32,
  data : BytesView,
  end : Bool,
  cap : Int64,
) -> Unit {
  let b = match self.bodies.get(stream_id) {
    Some(existing) => existing
    None => { buf: @buffer.Buffer(), ended: false, overflow: false, }
  }
  if !b.overflow {
    if b.buf.length().to_int64() + data.length().to_int64() > cap {
      b.overflow = true
      // Release what was held; the request is over its cap either way.
      b.buf = @buffer.Buffer()
    } else {
      b.buf.write_bytesview(data)
    }
  }
  if end {
    b.ended = true
  }
  self.bodies[stream_id] = b
}

///|
/// A request body that is read incrementally from HTTP/2 DATA frames.
///
/// Chunks wait in `queue` until the handler reads them; seeding it from a body
/// that arrived before its head was served, and the `ended` flag, are set by
/// the driver.
priv struct H2Body {
  mut queue : @buffer.Buffer
  mut ended : Bool
  mut overflow : Bool
}

///|
fn H2Body::new() -> H2Body {
  { queue: @buffer.Buffer(), ended: false, overflow: false, }
}
