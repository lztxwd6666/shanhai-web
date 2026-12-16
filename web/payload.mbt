///|
/// The request body, read incrementally.
///
/// A handler that only needs the bytes writes `req.body()` and the framework
/// reads them into memory under a cap. A handler that must not buffer
/// (an upload, a long poll, a proxy) writes `req.body_stream()` and reads the
/// payload chunk by chunk.
///
/// The stream is a function rather than an interface into the transport,
/// because `web` must not depend on `server`: the driver supplies the function,
/// the handler consumes it.
pub struct Payload {
  read : async (Int32) -> Bytes?
  /// Bytes still to be read when the length is known, or `None` for an
  /// unknown/streamed length.
  mut remaining : Int64?
  /// Total bytes handed to the handler so far, for the running cap.
  mut delivered : Int64
  /// The cap a streaming read may not exceed, or `None` for no cap.
  limit : Int64?
}

///|
/// Build a payload over an async read function.
pub fn Payload::new(
  read~ : async (Int32) -> Bytes?,
  remaining~ : Int64? = None,
  limit~ : Int64? = None,
) -> Payload {
  { read, remaining, delivered: 0L, limit, }
}

///|
/// Read the next chunk, up to `max_len` bytes. `None` at a clean end of body.
/// EOF before a known remaining length is met raises `BodyError::BadLength`.
///
/// A capped payload raises `TooLarge` as soon as the body outgrows its cap: a
/// streamed body has no `Content-Length` to trust, so the bound is applied to
/// the bytes actually handed out. Raising, not returning `None`, keeps an
/// over-limit body from looking like a clean end of stream.
pub async fn Payload::read(self : Payload, max_len~ : Int32 = 65536) -> Bytes? {
  // A known length of zero is the end: answer it before touching the
  // transport, so neither the cap probe nor a read consumes the next message.
  if self.remaining is Some(0L) {
    return None
  }
  let want = match self.limit {
    None => max_len
    Some(limit) => {
      let left = limit - self.delivered
      if left <= 0L {
        // The cap is reached and the body may continue: one more byte tells
        // "ended exactly at the cap" from "outgrew it".
        match (self.read)(1) {
          None => {
            self.finish_read()
            return None
          }
          Some(_) =>
            raise @http.BodyError::TooLarge(limit~, got=self.delivered + 1L)
        }
      }
      if left < max_len.to_int64() {
        left.to_int()
      } else {
        max_len
      }
    }
  }
  let want = match self.remaining {
    Some(n) => if n < want.to_int64() { n.to_int() } else { want }
    None => want
  }
  match (self.read)(want) {
    None => {
      self.finish_read()
      None
    }
    Some(data) => {
      let got = data.length().to_int64()
      self.remaining = match self.remaining {
        Some(n) => Some(n - got)
        None => None
      }
      self.delivered = self.delivered + got
      Some(data)
    }
  }
}

///|
fn Payload::finish_read(self : Payload) -> Unit raise @http.BodyError {
  if self.remaining is Some(remaining) && remaining > 0L {
    raise @http.BodyError::BadLength("unexpected EOF in body")
  }
  self.remaining = Some(0L)
}

///|
/// Read the whole body into memory, refusing to exceed `limit`.
///
/// The cap is checked as the data arrives, not against a `Content-Length`
/// header, so a body that lies about its length is still bounded.
pub async fn Payload::read_all(self : Payload, limit~ : Int64) -> Bytes {
  let out = @buffer.Buffer()
  for ;; {
    let chunk = self.read(max_len=65536)
    match chunk {
      None => return out.to_bytes()
      Some(data) => {
        out.write_bytesview(data)
        if out.length().to_int64() > limit {
          raise @http.BodyError::TooLarge(limit~, got=out.length().to_int64())
        }
      }
    }
  }
}

///|
/// Whether the body has been fully consumed.
pub fn Payload::is_exhausted(self : Payload) -> Bool {
  self.remaining is Some(0L)
}

///|
async test "payload reads to a limit" {
  let chunks = @ref.Ref([b"abc", b"def"])
  let payload = Payload::new(read=async fn(_max) {
    @async.pause()
    let list = chunks.val
    if list.is_empty() {
      return None
    }
    chunks.val = list[1:].to_owned()
    Some(list[0])
  })
  let body = payload.read_all(limit=100) catch { _ => fail("read") }
  assert_eq(body, b"abcdef")
}

///|
async test "payload refuses to exceed the limit" {
  let chunks = @ref.Ref([b"aaaa", b"bbbb", b"cccc"])
  let payload = Payload::new(read=async fn(_max) {
    @async.pause()
    let list = chunks.val
    if list.is_empty() {
      return None
    }
    chunks.val = list[1:].to_owned()
    Some(list[0])
  })
  let r = try {
    ignore(payload.read_all(limit=5))
    false
  } catch {
    @http.BodyError::TooLarge(..) => true
    _ => fail("wrong error")
  }
  assert_true(r)
}

///|
async test "a known length short circuits" {
  let payload = Payload::new(
    read=async fn(_max) {
      @async.pause()
      Some(b"x")
    },
    remaining=Some(0L),
  )
  assert_eq(payload.read(), None)
  assert_true(payload.is_exhausted())
}
