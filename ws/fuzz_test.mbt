///|
/// Property-style robustness tests for WebSocket frame decoding.

///|
struct WsFuzzRng {
  mut state : Int32
}

///|
fn WsFuzzRng::new(seed : Int32) -> WsFuzzRng {
  { state: if seed == 0 { 0x9E3779B9 } else { seed }, }
}

///|
fn WsFuzzRng::next(self : WsFuzzRng) -> Int32 {
  let mut x = self.state
  x = x ^ (x << 13)
  x = x ^ (x >> 17)
  x = x ^ (x << 5)
  self.state = x
  x
}

///|
fn WsFuzzRng::bytes(self : WsFuzzRng, max_len : Int32) -> Bytes {
  let n = (self.next() & 0x7FFF) % (max_len + 1)
  let out = @buffer.Buffer(capacity=n)
  for _ in 0..<n {
    out.write_byte((self.next() & 0xFF).to_byte())
  }
  out.to_bytes()
}

///|
test "fuzz: WebSocket frame decoding is total over random and truncated bytes" {
  let rng = WsFuzzRng::new(0x71F2)
  let seeds : Array[Bytes] = [
    b"\x81\x05hello", b"\x88\x02\x03\xe8", b"\x81\xfe\x01\x00", b"\x8a\x80\x00\x00\x00\x00",
    b"\x01\x03abc",
  ]
  for _ in 0..<2500 {
    let data = if (rng.next() & 1) == 0 {
      rng.bytes(48)
    } else {
      let seed = seeds[(rng.next() & 0x7FFF) % seeds.length()]
      let n = (rng.next() & 0x7FFF) % (seed.length() + 1)
      seed[:n].to_owned()
    }
    for is_client in [true, false] {
      let decoded = Some(decode(data[:], is_client~, limits=default_limits)) catch {
        _ => None
      }
      match decoded {
        Some(Decoded::Frame(_, consumed)) =>
          assert_true(consumed <= data.length())
        _ => ()
      }
    }
  }
}
