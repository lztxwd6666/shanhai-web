///|
/// Property-style robustness tests for the byte-level parsers.
///
/// There is no built-in fuzzer in the toolchain, so these drive the parsers with
/// deterministic pseudo-random and mutated inputs. The contract is narrow and
/// important: a parser may return a value, report "incomplete", or raise its own
/// typed error — it must never panic, loop forever, or read out of bounds. A
/// panic here is a remote crash when the same bytes arrive over a socket.

///|
/// A tiny deterministic PRNG (xorshift32). Tests must be reproducible, so no
/// time- or OS-seeded randomness.
struct FuzzRng {
  mut state : Int32
}

///|
fn FuzzRng::new(seed : Int32) -> FuzzRng {
  { state: if seed == 0 { 0x9E3779B9 } else { seed }, }
}

///|
fn FuzzRng::next(self : FuzzRng) -> Int32 {
  let mut x = self.state
  x = x ^ (x << 13)
  x = x ^ (x >> 17)
  x = x ^ (x << 5)
  self.state = x
  x
}

///|
fn FuzzRng::byte(self : FuzzRng) -> Byte {
  (self.next() & 0xFF).to_byte()
}

///|
/// Bytes that matter to an HTTP parser, so random strings hit the interesting
/// branches rather than only the "unknown token" path.
let fuzz_alphabet : Array[Byte] = [
  b'G', b'E', b'T', b' ', b'/', b'H', b'T', b'P', b'1', b'.', b'0', b'\r', b'\n',
  b':', b';', b',', b'=', b'"', b'?', b'%', b'+', b'\t', b'{', b'}', b'-', b'_',
  b'x', b'9', b'\x00', b'\x7f', b'\xc3', b'\xa9', b'a', b'f', b'F', b'Z',
]

///|
fn random_bytes(rng : FuzzRng, max_len : Int32) -> Bytes {
  let n = (rng.next() & 0x7FFF) % (max_len + 1)
  let out = @buffer.Buffer(capacity=n)
  for _ in 0..<n {
    out.write_byte(
      fuzz_alphabet[(rng.next() & 0x7FFF) % fuzz_alphabet.length()],
    )
  }
  out.to_bytes()
}

///|
/// Mutate a seed input: flip bytes, truncate, splice in CRLF runs.
fn mutate(rng : FuzzRng, seed : Bytes) -> Bytes {
  let n = seed.length()
  if n == 0 {
    return seed
  }
  let out : FixedArray[Byte] = FixedArray::make(n, b'\x00')
  out.blit_from_bytes(0, seed, 0, n)
  let edits = 1 + (rng.next() & 0x7) % 6
  for _ in 0..<edits {
    let at = (rng.next() & 0x7FFF) % n
    match (rng.next() & 0x7) % 4 {
      0 => out[at] = rng.byte()
      1 => out[at] = b'\r'
      2 => out[at] = b'\n'
      _ => out[at] = b'\x00'
    }
  }
  let bytes = Bytes::from_array(out)
  // Occasionally truncate, which is how a dying peer looks.
  if (rng.next() & 0xF) % 5 == 0 {
    bytes[:(rng.next() & 0x7FFF) % (n + 1)].to_owned()
  } else {
    bytes
  }
}

///|
/// `parse_head` must not panic on arbitrary bytes.
test "fuzz: parse_head never panics on random input" {
  let rng = FuzzRng::new(0x1234)
  for _ in 0..<3000 {
    let data = random_bytes(rng, 512)
    ignore(parse_head(data, limits=default_limits)) catch {
      _ => ()
    }
  }
}

///|
/// `parse_head` must not panic when a valid-looking request is mutated.
test "fuzz: parse_head survives mutations of a valid head" {
  let seed = b"GET /a/b?q=1 HTTP/1.1\r\nHost: example.com\r\nContent-Length: 5\r\n\r\n"
  let rng = FuzzRng::new(0xBEEF)
  for _ in 0..<3000 {
    let data = mutate(rng, seed)
    ignore(parse_head(data, limits=default_limits)) catch {
      _ => ()
    }
  }
}

///|
/// `decode_chunked` must not panic, and must never report more consumed bytes
/// than it was given (the driver slices by that count).
test "fuzz: decode_chunked is total and never over-consumes" {
  let rng = FuzzRng::new(0x5678)
  let seeds : Array[Bytes] = [
    b"5\r\nhello\r\n0\r\n\r\n", b"0\r\n\r\n", b"1\r\nx\r\n1;ext=1\r\ny\r\n0\r\nX-T: 1\r\n\r\n",
    b"ffffffff\r\n",
  ]
  for _ in 0..<2000 {
    let data = if (rng.next() & 1) == 0 {
      random_bytes(rng, 256)
    } else {
      mutate(rng, seeds[(rng.next() & 0x7FFF) % seeds.length()])
    }
    let outcome : Chunked? = Some(decode_chunked(data, max_body=1_000_000L)) catch {
      _ => None
    }
    match outcome {
      None => ()
      Some(Done(_, consumed)) => assert_true(consumed <= data.length())
      Some(Incomplete(_, consumed)) => assert_true(consumed <= data.length())
    }
  }
}

///|
/// `framing_of` must not panic on arbitrary header sets.
test "fuzz: framing_of is total over random headers" {
  let rng = FuzzRng::new(0x9ABC)
  for _ in 0..<1500 {
    let headers = Headers::new()
    let n = (rng.next() & 0x7) % 4
    for _ in 0..<n {
      let name = match (rng.next() & 0x3) % 4 {
        0 => "Content-Length"
        1 => "Transfer-Encoding"
        2 => "Connection"
        _ => "Content-Type"
      }
      // Deliberately unchecked: this fuzz feeds arbitrary bytes to the
      // framing reader, which must stay total even on a hostile field.
      headers.add_unchecked(name, @utf8.decode_lossy(random_bytes(rng, 24)))
    }
    ignore(framing_of(headers, is_request=true)) catch {
      _ => ()
    }
  }
}

///|
/// Cookie parsing must not panic on random or mutated cookie headers.
test "fuzz: cookie parsing is total" {
  let rng = FuzzRng::new(0xDEF0)
  let seed = b"a=1; b=2; c=\"quoted\"; d="
  for _ in 0..<2000 {
    let data = if (rng.next() & 1) == 0 {
      random_bytes(rng, 128)
    } else {
      mutate(rng, seed)
    }
    let text = @utf8.decode_lossy(data)
    ignore(parse_request(text))
    ignore(parse_request_strict(text)) catch {
      _ => ()
    }
  }
}

///|
/// URI percent/form decoders and query parsing must be total over arbitrary
/// and mutated text.
test "fuzz: URI decoders and query parsing are total" {
  let rng = FuzzRng::new(0x1357)
  let seed = b"a=1&b=hello+world&c=%E4%B8%96%E7%95%8C&d=%2F%00"
  for _ in 0..<2000 {
    let data = if (rng.next() & 1) == 0 {
      random_bytes(rng, 128)
    } else {
      mutate(rng, seed)
    }
    let text = @utf8.decode_lossy(data)
    ignore(percent_decode(text)) catch {
      _ => ()
    }
    ignore(form_decode(text)) catch {
      _ => ()
    }
    ignore(Query::parse(text)) catch {
      _ => ()
    }
  }
}

///|
/// Multipart boundary and body parsing must be total over arbitrary bytes
/// even with hostile headers, body sizes and limits.
test "fuzz: multipart parsing and boundary extraction are total" {
  let rng = FuzzRng::new(0x2468)
  let headers : Array[Bytes] = [
    b"multipart/form-data; boundary=abc", b"multipart/form-data; boundary=\"b\"",
    b"text/plain", b"multipart/form-data",
  ]
  let body_seed = b"--abc\r\nContent-Disposition: form-data; name=\"x\"\r\n\r\nvalue\r\n--abc--\r\n"
  let limits = MultipartLimits::new(parts=4, part_bytes=64, total_bytes=256L)
  for _ in 0..<1500 {
    let content_type = @utf8.decode_lossy(
      headers[(rng.next() & 0x7FFF) % headers.length()],
    )
    ignore(boundary_of(content_type))
    let body = if (rng.next() & 1) == 0 {
      random_bytes(rng, 128)
    } else {
      mutate(rng, body_seed)
    }
    ignore(parse(body[:], content_type, limits~)) catch {
      _ => ()
    }
  }
}
