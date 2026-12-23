///|
/// A route-bounded receive buffer. Only the frame reader writes to it.
/// A streaming route can empty it between DATA frames; a buffered route
/// receives one snapshot after END_STREAM.
priv struct H2Incoming {
  trailer_names : Array[String]?
  mut completion_fields : Array[(String, String)]?
  app : @web.App
  probe : @web.Request
  matched : @web.Resolved
  limit : Int64
  mut received : Int64
  buffer : @buffer.Buffer
  ready : @async.Cond
  mut ended : Bool
  mut failure : @http.BodyError?
  started : Int64
}

///|
fn H2Incoming::stop(self : H2Incoming, error : @http.BodyError) -> Unit {
  self.failure = Some(error)
  self.ready.broadcast()
}

///|
/// One snapshot per available batch rather than a copy of the unread
/// suffix on every small read. The frame reader never waits on a handler.
fn H2Incoming::payload(self : H2Incoming) -> @web.Payload {
  let mut batch = b""
  let mut pos = 0
  @web.Payload::new(
    read=async fn(max_len) {
      guard max_len > 0 else {
        raise @http.BodyError::BadLength("read size must be positive")
      }
      while pos == batch.length() {
        if self.buffer.length() > 0 {
          batch = self.buffer.to_bytes()
          self.buffer.reset()
          pos = 0
          break
        }
        if self.failure is Some(err) {
          raise err
        }
        if self.ended {
          return None
        }
        self.ready.wait()
      }
      let n = min_i32(max_len, batch.length() - pos)
      let result = batch[pos:pos + n].to_owned()
      pos = pos + n
      Some(result)
    },
    limit=Some(self.limit),
  )
}
