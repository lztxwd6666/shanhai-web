///|
/// The h2c sniffer must see the whole preface before deciding, and must hand
/// back every byte it read so the HTTP/2 driver can parse from byte zero.

///|
/// A transport that hands out bytes in fixed-size chunks, the way a socket may.
struct Chunked {
  data : Bytes
  mut pos : Int32
  chunk : Int32
}

///|
pub impl Transport for Chunked with fn peer_addr(_self) {
  None
}

///|
pub impl Transport for Chunked with fn read_some(self, max_len~) {
  let remaining = self.data.length() - self.pos
  if remaining <= 0 {
    return None
  }
  let take = if remaining < self.chunk { remaining } else { self.chunk }
  let n = if take < max_len { take } else { max_len }
  let out = self.data[self.pos:self.pos + n].to_owned()
  self.pos = self.pos + n
  Some(out)
}

///|
pub impl Transport for Chunked with fn write_all(_self, _data) {

}

///|
pub impl Transport for Chunked with fn close(_self) {

}

///|
async test "sniff sees a preface split across reads and returns it" {
  let got = sniff_h2(
    (
      Chunked::{ data: b"PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n", pos: 0, chunk: 3, } :
      &Transport),
  )
  let (is_h2, bytes) = got
  assert_true(is_h2)
  // All 24 preface bytes, so the HTTP/2 state machine can start.
  assert_eq(bytes, b"PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n")
}

///|
async test "a mismatch after the request-line prefix is HTTP/1.x" {
  // The first 14 bytes look like h2, the 15th does not. The sniffer must
  // decide HTTP/1.x and hand every byte back, not start the h2 driver on a
  // half preface.
  let got = sniff_h2(
    (Chunked::{ data: b"PRI * HTTP/2.0Xrest", pos: 0, chunk: 64, } : &Transport),
  )
  let (is_h2, bytes) = got
  assert_false(is_h2)
  // Every byte read is handed back, so HTTP/1.x parsing loses nothing.
  assert_eq(bytes, b"PRI * HTTP/2.0Xrest")
}

///|
async test "a peer that closes mid-preface is not h2" {
  let got = sniff_h2(
    (Chunked::{ data: b"PRI * HTTP/2.0", pos: 0, chunk: 64, } : &Transport),
  )
  let (is_h2, bytes) = got
  assert_false(is_h2)
  assert_eq(bytes, b"PRI * HTTP/2.0")
}

///|
async test "sniff rejects http/1.x without swallowing its request" {
  let got = sniff_h2(
    (Chunked::{ data: b"GET / HTTP/1.1\r\n", pos: 0, chunk: 64, } : &Transport),
  )
  let (is_h2, bytes) = got
  assert_false(is_h2)
  assert_true(bytes.length() > 0)
  assert_eq(bytes[:3], b"GET")
}
