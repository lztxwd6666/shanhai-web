///|
/// Property-style robustness tests for the incremental SSE event decoder.

///|
struct SseFuzzRng {
  mut state : Int32
}

///|
fn SseFuzzRng::new(seed : Int32) -> SseFuzzRng {
  { state: if seed == 0 { 0x9E3779B9 } else { seed }, }
}

///|
fn SseFuzzRng::next(self : SseFuzzRng) -> Int32 {
  let mut x = self.state
  x = x ^ (x << 13)
  x = x ^ (x >> 17)
  x = x ^ (x << 5)
  self.state = x
  x
}

///|
fn SseFuzzRng::bytes(self : SseFuzzRng, max_len : Int32) -> Bytes {
  let n = (self.next() & 0x7FFF) % (max_len + 1)
  let out = @buffer.Buffer(capacity=n)
  for _ in 0..<n {
    out.write_byte((self.next() & 0xFF).to_byte())
  }
  out.to_bytes()
}

///|
test "fuzz: SSE decoder is total under random bounded chunks" {
  let rng = SseFuzzRng::new(0x5533)
  for _ in 0..<1200 {
    let decoder = EventDecoder::new(max_buffer_bytes=64) catch {
      _ => fail("valid decoder limit")
    }
    let data = rng.bytes(64)
    let mut pos = 0
    while pos < data.length() {
      let take = ((rng.next() & 0x7FFF) % 8 + 1).to_int()
      let end = if pos + take < data.length() {
        pos + take
      } else {
        data.length()
      }
      let continued = try {
        ignore(decoder.feed(data[pos:end]))
        true
      } catch {
        _ => false
      }
      if !continued {
        break
      }
      pos = end
    }
  }
}
