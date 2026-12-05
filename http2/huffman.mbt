///|
/// HPACK Huffman coding (RFC 7541 Appendix B).
///
/// Strings whose Huffman form is shorter are sent Huffman-coded; the decoder
/// must always accept them. Decoding walks a bit tree built from the length and
/// code tables; encoding is a table lookup per byte.
///
/// Encoding is deliberately limited to `Byte` symbols (0..255). EOS (256) is
/// never emitted by an encoder and is an error in a stream, which is how the
/// RFC defines padding overflow.
pub(all) suberror HuffmanError {
  /// The stream ended inside a code, or the padding was not all ones.
  Truncated
  /// A code longer than 30 bits was seen without resolving; the input is not
  /// valid Huffman.
  Invalid
  /// The EOS symbol (256) appeared in the input, which is a decoding error.
  UnexpectedEos
}

///|
/// One node in the Huffman decoding tree. `value` is `-1` for an internal node.
priv struct HuffNode {
  mut left : Int32
  mut right : Int32
  mut value : Int32
}

///|
/// A Huffman decoder built once from the code table.
///
/// The tree is represented as a flat array so lookups are index arithmetic, not
/// pointer chasing, and the whole thing is immutable after construction.
priv struct HuffmanTable {
  nodes : Array[HuffNode]
}

///|
fn HuffmanTable::build() -> HuffmanTable {
  let nodes : Array[HuffNode] = [{ left: -1, right: -1, value: -1, }]
  // Canonical codes as stored are already in the wire bit order when read from
  // the most significant bit of `length`; walk them from the top bit down.
  for sym in 0..<257 {
    let len = huffman_lengths[sym]
    let code = huffman_codes[sym]
    let mut node = 0
    let mut bit = len - 1
    while bit >= 0 {
      let is_one = ((code >> bit) & 1U) == 1U
      let next = if is_one { nodes[node].right } else { nodes[node].left }
      if next >= 0 {
        node = next
      } else {
        nodes.push({ left: -1, right: -1, value: -1, })
        let fresh = nodes.length() - 1
        if is_one {
          nodes[node].right = fresh
        } else {
          nodes[node].left = fresh
        }
        node = fresh
      }
      bit = bit - 1
    }
    if nodes[node].value >= 0 {
      // A prefix collision means the table is not a prefix code.
      abort("HPACK Huffman table is not a prefix code")
    }
    nodes[node].value = sym
  }
  { nodes, }
}

///|
let huffman_table : HuffmanTable = HuffmanTable::build()

///|
/// Decode a Huffman-coded HPACK string.
///
/// Padding is at most 7 bits and must be all ones (the prefix of EOS); a stream
/// that ends on a non-final byte boundary is `Truncated`.
pub fn huffman_decode(input : BytesView) -> Bytes raise HuffmanError {
  let out = @buffer.Buffer()
  let mut node = 0
  let mut bits_since_symbol = 0
  let mut trailing_ones = 0
  for byte in input {
    let mut bit = 7
    while bit >= 0 {
      let is_one = ((byte.to_int() >> bit) & 1) == 1
      let next = if is_one {
        huffman_table.nodes[node].right
      } else {
        huffman_table.nodes[node].left
      }
      if next < 0 {
        raise Invalid
      }
      node = next
      bits_since_symbol = bits_since_symbol + 1
      if is_one {
        trailing_ones = trailing_ones + 1
      } else {
        trailing_ones = 0
      }
      let value = huffman_table.nodes[node].value
      if value >= 0 {
        if value == 256 {
          raise UnexpectedEos
        }
        out.write_byte(value.to_byte())
        node = 0
        bits_since_symbol = 0
        trailing_ones = 0
      }
      bit = bit - 1
    }
  }
  // At the end, at most 7 bits of padding may remain and they must all be ones.
  if bits_since_symbol > 7 {
    raise Truncated
  }
  if bits_since_symbol > 0 && trailing_ones != bits_since_symbol {
    raise Truncated
  }
  out.to_bytes()
}

///|
/// Decode, treating any error as "not a valid string" so a header block can be
/// rejected as a whole.
pub fn huffman_decode_lossy(input : BytesView) -> Bytes? {
  let decoded = huffman_decode(input) catch { _ => return None }
  Some(decoded)
}

///|
/// The Huffman-encoded length of `input` in whole bytes (the RFC pads to a
/// byte boundary with ones).
pub fn huffman_encoded_len(input : BytesView) -> Int32 {
  let bits = huffman_bits(input)
  (bits + 7) / 8
}

///|
fn huffman_bits(input : BytesView) -> Int32 {
  let mut bits = 0
  for byte in input {
    bits = bits + huffman_lengths[byte.to_int()]
  }
  bits
}

///|
/// Huffman-encode `input`.
pub fn huffman_encode(input : BytesView) -> Bytes {
  let out = @buffer.Buffer(capacity=huffman_encoded_len(input) + 1)
  let mut acc : UInt32 = 0
  let mut acc_bits = 0
  for byte in input {
    let sym = byte.to_int()
    let len = huffman_lengths[sym]
    acc = (acc << len) | huffman_codes[sym]
    acc_bits = acc_bits + len
    while acc_bits >= 8 {
      let shift = acc_bits - 8
      out.write_byte(((acc >> shift) & 0xFFU).to_byte())
      acc_bits = acc_bits - 8
      // Keep only the remaining low bits so `acc` does not overflow.
      if acc_bits > 0 {
        acc = acc & ((1U << acc_bits) - 1U)
      } else {
        acc = 0
      }
    }
  }
  if acc_bits > 0 {
    // Pad the final byte with ones (the EOS prefix).
    let shift = 8 - acc_bits
    acc = (acc << shift) | ((1U << shift) - 1U)
    out.write_byte((acc & 0xFFU).to_byte())
  }
  out.to_bytes()
}
