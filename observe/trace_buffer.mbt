///|
/// A bounded, in-process buffer of finished spans.
///
/// It is created per application (never a global), so tests are isolated and a
/// process-per-port deployment keeps one buffer per process. `push` is
/// synchronous and contains no `await`, so on the single-threaded cooperative
/// runtime it cannot interleave with another request.
pub struct SpanBuffer {
  /// Finished spans waiting for the exporter.
  mut spans : Array[Span]
  /// The maximum number of spans held; negative values are treated as zero.
  capacity : Int32
  /// Spans dropped because the buffer was full.
  mut dropped : UInt64
}

///|
/// Create a buffer that holds at most `capacity` spans.
pub fn SpanBuffer::new(capacity~ : Int32 = 2048) -> SpanBuffer {
  {
    spans: [],
    capacity: if capacity < 0 {
      0
    } else {
      capacity
    },
    dropped: 0UL,
  }
}

///|
/// Add one span, copying its attributes so the caller can reuse the array.
///
/// Unsampled spans are ignored: the trace exists (they still propagate `-00`)
/// but nothing is recorded. When the buffer is full the new span is dropped and
/// counted, so a slow collector cannot grow memory without bound.
pub fn SpanBuffer::push(self : SpanBuffer, span : Span) -> Unit {
  if !span.sampled {
    return
  }
  if self.spans.length() >= self.capacity {
    self.dropped = self.dropped + 1UL
    return
  }
  self.spans.push({ ..span, attributes: span.attributes.copy(), })
}

///|
/// Take every buffered span and empty the buffer.
///
/// The array is swapped, not walked and cleared, so the export batch is
/// detached from the buffer in constant time.
pub fn SpanBuffer::drain(self : SpanBuffer) -> Array[Span] {
  let out = self.spans
  self.spans = []
  out
}

///|
/// Take at most max_items of the oldest spans in order, leaving the rest
/// queued. Nonpositive limits leave the buffer unchanged. The returned
/// batch owns its array, as with drain; partially draining copies the two
/// slices of the existing array.
pub fn SpanBuffer::drain_batch(
  self : SpanBuffer,
  max_items : Int32,
) -> Array[Span] {
  if max_items <= 0 {
    return []
  }
  if max_items >= self.spans.length() {
    return self.drain()
  }
  let batch = self.spans[:max_items].to_owned()
  self.spans = self.spans[max_items:].to_owned()
  batch
}

///|
/// How many spans were dropped because the buffer was full.
pub fn SpanBuffer::dropped(self : SpanBuffer) -> UInt64 {
  self.dropped
}
