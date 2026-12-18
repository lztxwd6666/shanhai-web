///|
/// Property-style robustness tests for S3 XML response parsing.

///|
struct S3FuzzRng {
  mut state : Int32
}

///|
fn S3FuzzRng::new(seed : Int32) -> S3FuzzRng {
  { state: if seed == 0 { 0x9E3779B9 } else { seed }, }
}

///|
fn S3FuzzRng::next(self : S3FuzzRng) -> Int32 {
  let mut x = self.state
  x = x ^ (x << 13)
  x = x ^ (x >> 17)
  x = x ^ (x << 5)
  self.state = x
  x
}

///|
fn S3FuzzRng::text(self : S3FuzzRng, max_len : Int32) -> String {
  let n = (self.next() & 0x7FFF) % (max_len + 1)
  let bytes = @buffer.Buffer(capacity=n)
  for _ in 0..<n {
    bytes.write_byte((self.next() & 0xFF).to_byte())
  }
  @utf8.decode_lossy(bytes.to_bytes())
}

///|
fn S3FuzzRng::mutate(self : S3FuzzRng, seed : String) -> String {
  let bytes = @utf8.encode(seed)
  if bytes.length() == 0 {
    return seed
  }
  let out : FixedArray[Byte] = FixedArray::make(bytes.length(), b'\x00')
  out.blit_from_bytes(0, bytes, 0, bytes.length())
  let edits = 1 + (self.next() & 0x7) % 5
  let alphabet = b"<>&;#xabc012/ \r\n"
  for _ in 0..<edits {
    let at = (self.next() & 0x7FFF) % bytes.length()
    out[at] = alphabet[(self.next() & 0x7FFF) % alphabet.length()]
  }
  @utf8.decode_lossy(Bytes::from_array(out))
}

///|
test "fuzz: S3 XML key parsing is total over random and mutated responses" {
  let rng = S3FuzzRng::new(0x8642)
  let seeds : Array[String] = [
    "<ListBucketResult><Contents><Key>a&amp;b.txt</Key></Contents></ListBucketResult>",
    "<ListBucketResult><Contents><Key>&#x1F4C4;</Key></Contents></ListBucketResult>",
    "<Contents><Key>plain</Key></Contents>",
  ]
  for _ in 0..<1500 {
    let text = if (rng.next() & 1) == 0 {
      rng.text(96)
    } else {
      rng.mutate(seeds[(rng.next() & 0x7FFF) % seeds.length()])
    }
    ignore(xml_tag(text, "Key"))
    ignore(xml_keys(text)) catch {
      _ => ()
    }
  }
}
