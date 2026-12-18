///|
/// Property-style robustness tests for HTTP/2 framing and HPACK decoding.
/// Parsers must return a value, report incomplete, or raise their typed error;
/// they must never panic, loop forever, or read out of bounds.

///|
struct Http2FuzzRng {
  mut state : Int32
}

///|
fn Http2FuzzRng::new(seed : Int32) -> Http2FuzzRng {
  { state: if seed == 0 { 0x9E3779B9 } else { seed }, }
}

///|
fn Http2FuzzRng::next(self : Http2FuzzRng) -> Int32 {
  let mut x = self.state
  x = x ^ (x << 13)
  x = x ^ (x >> 17)
  x = x ^ (x << 5)
  self.state = x
  x
}

///|
fn Http2FuzzRng::bytes(self : Http2FuzzRng, max_len : Int32) -> Bytes {
  let n = (self.next() & 0x7FFF) % (max_len + 1)
  let out = @buffer.Buffer(capacity=n)
  for _ in 0..<n {
    out.write_byte((self.next() & 0xFF).to_byte())
  }
  out.to_bytes()
}

///|
test "fuzz: HTTP/2 frame parsing is total over random bytes" {
  let rng = Http2FuzzRng::new(0x2F21)
  for _ in 0..<2500 {
    let data = rng.bytes(64)
    let parsed = Some(parse_frame(data[:], max_frame_size=16384)) catch {
      _ => None
    }
    match parsed {
      Some(Parsed::Frame(_, consumed)) => assert_true(consumed <= data.length())
      _ => ()
    }
  }
}

///|
test "fuzz: HTTP/2 payload decoders are total over random bytes" {
  let rng = Http2FuzzRng::new(0x10A2)
  for _ in 0..<2000 {
    let data = rng.bytes(40)
    ignore(parse_frame(data[:], max_frame_size=16384)) catch {
      _ => ()
    }
    ignore(decode_settings(data[:])) catch {
      _ => ()
    }
    ignore(decode_goaway(data[:])) catch {
      _ => ()
    }
    ignore(decode_frame_header(data[:])) catch {
      _ => ()
    }
  }
}

///|
test "fuzz: HPACK block decoding is total over random bytes" {
  let rng = Http2FuzzRng::new(0xABCD)
  for _ in 0..<2000 {
    let block = rng.bytes(48)
    ignore(Decoder::new(limit=4096).decode(block[:])) catch {
      _ => ()
    }
  }
}
