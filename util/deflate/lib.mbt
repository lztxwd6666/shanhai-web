///|
/// Raw DEFLATE for WebSocket `permessage-deflate` (RFC 7692).
///
/// The format is a bare DEFLATE stream (`windowBits = -15`) with no zlib or gzip
/// wrapper. A message is compressed and decompressed whole, which is the unit
/// RFC 7692 defines.
///
/// zlib is resolved with `dlopen` at first use, so the build needs no headers
/// and the link needs no `-lz`. The output buffer is owned by MoonBit; the C
/// side only reports how many bytes it wrote.
pub fn available() -> Bool {
  shanhai_deflate_available() == 1
}

///|
/// The last error from the binding.
pub fn last_error() -> String {
  let buf = Bytes::from_array(FixedArray::make(256, b'\x00'))
  let n = shanhai_deflate_last_error(buf, 256)
  if n <= 0 {
    ""
  } else {
    @utf8.decode_lossy(buf[:n])
  }
}

///|
/// DEFLATE errors.
#derive(Debug)
pub(all) suberror DeflateError {
  /// zlib could not be loaded.
  Unavailable
  /// Compression failed, or the output did not fit.
  Compress(String)
  /// Decompression failed, or the output exceeded the caller's cap.
  Decompress(String)
}

///|
/// The most `compress` can produce for `n` input bytes.
pub fn compress_bound(n : Int32) -> Int32 {
  // zlib's `deflateBound` is a safety margin, not a compression guarantee; the
  // worst case for stored blocks is `n + 5 * ceil(n / 16383) + 6`, and a 1/16
  // margin covers the rest. Computing it here keeps the C surface to compress
  // and inflate only, with no cross-call state to duplicate.
  n + n / 16 + 64
}

///|
/// Compress `data` as a raw DEFLATE stream.
pub fn compress(data : BytesView) -> Bytes raise DeflateError {
  if !available() {
    raise DeflateError::Unavailable
  }
  let cap = compress_bound(data.length())
  let out = Bytes::from_array(FixedArray::make(cap, b'\x00'))
  let owned = data.to_owned()
  let written = shanhai_deflate(
    owned,
    0,
    owned.length(),
    out,
    cap,
    6,
    -15,
    8,
    0,
  )
  if written < 0 {
    raise DeflateError::Compress(last_error())
  }
  out[:written].to_owned()
}

///|
/// Decompress a raw DEFLATE stream produced by `compress`, refusing to produce
/// more than `max_out` bytes.
///
/// The cap is the decompression-bomb defence: a 20-byte message can expand to
/// gigabytes.
pub fn decompress(
  data : BytesView,
  max_out~ : Int32,
) -> Bytes raise DeflateError {
  if !available() {
    raise DeflateError::Unavailable
  }
  let out = Bytes::from_array(FixedArray::make(max_out, b'\x00'))
  let owned = data.to_owned()
  let written = shanhai_inflate(owned, 0, owned.length(), out, max_out, -15)
  if written < 0 {
    raise DeflateError::Decompress(last_error())
  }
  out[:written].to_owned()
}

///|
/// Decompress a WebSocket `permessage-deflate` message, which omits the final
/// block marker and ends with `00 00 ff ff` instead.
///
/// A receiver appends the four-byte tail before inflating; that is exactly what
/// the RFC specifies and what the C side does.
pub fn decompress_ws(
  data : BytesView,
  max_out~ : Int32,
) -> Bytes raise DeflateError {
  if !available() {
    raise DeflateError::Unavailable
  }
  let out = Bytes::from_array(FixedArray::make(max_out, b'\x00'))
  let owned = data.to_owned()
  let written = shanhai_inflate_ws(owned, 0, owned.length(), out, max_out)
  if written < 0 {
    raise DeflateError::Decompress(last_error())
  }
  out[:written].to_owned()
}

///|
extern "C" fn shanhai_deflate_available() -> Int32 = "shanhai_deflate_available"

///|
#borrow(buf)
extern "C" fn shanhai_deflate_last_error(buf : Bytes, len : Int32) -> Int32 = "shanhai_deflate_last_error"

///|
#borrow(src, out)
extern "C" fn shanhai_deflate(
  src : Bytes,
  in_off : Int32,
  in_len : Int32,
  out : Bytes,
  out_cap : Int32,
  level : Int32,
  window_bits : Int32,
  mem_level : Int32,
  strategy : Int32,
) -> Int32 = "shanhai_deflate"

///|
#borrow(src, out)
extern "C" fn shanhai_inflate(
  src : Bytes,
  in_off : Int32,
  in_len : Int32,
  out : Bytes,
  out_cap : Int32,
  window_bits : Int32,
) -> Int32 = "shanhai_inflate"

///|
#borrow(src, out)
extern "C" fn shanhai_inflate_ws(
  src : Bytes,
  in_off : Int32,
  in_len : Int32,
  out : Bytes,
  out_cap : Int32,
) -> Int32 = "shanhai_inflate_ws"

///|
test "zlib loadable" {
  assert_true(available(), msg="libz not loadable")
}

///|
test "raw deflate round trip" {
  let text = "the quick brown fox jumps over the lazy dog, repeated. " +
    "the quick brown fox jumps over the lazy dog, repeated."
  let data = @utf8.encode(text)
  let compressed = compress(data) catch {
    _ => fail("compress: " + last_error())
  }
  assert_true(compressed.length() < data.length())
  let restored = decompress(compressed, max_out=4096) catch {
    _ => fail("decompress")
  }
  assert_eq(restored, data)
}

///|
test "empty input round trips" {
  let compressed = compress(b"") catch { _ => fail("compress") }
  let restored = decompress(compressed, max_out=16) catch {
    _ => fail("decompress")
  }
  assert_eq(restored, b"")
}

///|
test "a decompression bomb is capped" {
  // 4 KiB of zeros compresses to a handful of bytes; asking for 16 bytes of
  // output must fail rather than allocate 4 KiB.
  let zeros = Bytes::from_array(FixedArray::make(4096, b'\x00'))
  let compressed = compress(zeros) catch { _ => fail("compress") }
  let r = try {
    ignore(decompress(compressed, max_out=16))
    false
  } catch {
    DeflateError::Decompress(_) => true
    _ => false
  }
  assert_true(r)
}

///|
test "websocket permessage-deflate framing round trips" {
  // RFC 7692 §7.2.1: a message is a raw DEFLATE stream that omits the final
  // block and is closed by 00 00 ff ff. Emitting that tail in the compressed
  // form and letting the receiver append it is what the RFC describes; here the
  // compressed bytes already end in a sync-flush marker, so the round trip is
  // the test.
  let data = @utf8.encode("Hello, WebSocket compression!")
  let compressed = compress(data) catch { _ => fail("compress") }
  let restored = decompress_ws(compressed, max_out=1024) catch {
    _ => fail("decompress")
  }
  assert_eq(restored, data)
}

///|
test "inflating garbage fails cleanly" {
  let r = try {
    ignore(decompress(b"not a deflate stream", max_out=1024))
    false
  } catch {
    DeflateError::Decompress(_) => true
    _ => false
  }
  assert_true(r)
}
