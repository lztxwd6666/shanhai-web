///|
/// Run a parameterized query with binary results for bool, bytea, and
/// signed SQL integers, float4/float8, UUIDs and oid. Floats map to Real,
/// UUIDs to canonical lowercase text, and oid to unsigned decimal text;
/// NULL remains Null, and bool maps to 0 or 1.
/// Unsupported column types raise Decode after the reply has drained.
/// This does not undo a statement that has already executed.
pub async fn Conn::query_rows_binary(
  self : Conn,
  sql : String,
  params : Array[Param],
) -> Array[@db.Row] raise PgError {
  self.binary_rows_request(extended_request(sql, params, binary=true))
}

///|
async fn Conn::binary_rows_request(
  self : Conn,
  request : Bytes,
) -> Array[@db.Row] raise PgError {
  let rows = []
  let mut fields : Array[Field] = []
  let mut unsupported : Int32? = None
  self.cycle(request, message => {
    match message.kind {
      b'T' => {
        fields = parse_row_description(message.payload)
        for field in fields {
          guard field.format == 1 else {
            raise Protocol("expected binary result format")
          }
          if unsupported is None && !binary_oid_supported(field.type_oid) {
            unsupported = Some(field.type_oid)
          }
        }
      }
      b'D' if unsupported is None =>
        rows.push(binary_row(fields, message.payload))
      _ => ()
    }
  })
  if unsupported is Some(oid) {
    raise Decode("unsupported_binary_type_oid=" + oid.to_string())
  }
  rows
}

///|
fn binary_oid_supported(oid : Int32) -> Bool {
  oid is (16 | 17 | 20 | 21 | 23 | 26 | 700 | 701 | 2950)
}

///|
fn binary_row(
  fields : Array[Field],
  payload : BytesView,
) -> @db.Row raise PgError {
  guard payload.length() >= 2 else { raise Protocol("DataRow too short") }
  let count = (payload[0].to_int() << 8) | payload[1].to_int()
  guard count == fields.length() else {
    raise Protocol("row does not match field count")
  }
  let names = []
  let values = []
  let mut offset = 2
  for field in fields {
    guard payload.length() - offset >= 4 else {
      raise Protocol("DataRow truncated")
    }
    let width = read_i32(payload, offset)
    offset += 4
    names.push(field.name)
    if width == -1 {
      values.push(@db.Null)
    } else {
      guard width >= 0 && width <= payload.length() - offset else {
        raise Protocol("invalid binary cell length")
      }
      values.push(binary_value(field.type_oid, payload[offset:offset + width]))
      offset += width
    }
  }
  guard offset == payload.length() else {
    raise Protocol("unexpected bytes after DataRow")
  }
  @db.Row::new(names, values)
}

///|
fn binary_value(oid : Int32, cell : BytesView) -> @db.Value raise PgError {
  match oid {
    16 =>
      match cell {
        [b'\x00'] => @db.Integer(0L)
        [b'\x01'] => @db.Integer(1L)
        _ => raise Protocol("invalid binary bool")
      }
    17 => @db.Blob(cell.to_owned())
    20 => @db.Integer(binary_integer(cell, 8))
    21 => @db.Integer(binary_integer(cell, 2))
    23 => @db.Integer(binary_integer(cell, 4))
    26 => {
      guard cell.length() == 4 else {
        raise Protocol("invalid binary oid width")
      }
      @db.Text(binary_bits(cell).to_string())
    }
    700 => {
      guard cell.length() == 4 else {
        raise Protocol("invalid binary float4 width")
      }
      @db.Real(Float::reinterpret_from_int(read_i32(cell, 0)).to_double())
    }
    701 => {
      guard cell.length() == 8 else {
        raise Protocol("invalid binary float8 width")
      }
      @db.Real(binary_bits(cell).reinterpret_as_double())
    }
    2950 => @db.Text(binary_uuid(cell))
    _ => raise Decode("unsupported_binary_type_oid=" + oid.to_string())
  }
}

///|
fn binary_integer(cell : BytesView, width : Int32) -> Int64 raise PgError {
  guard cell.length() == width else {
    raise Protocol("invalid binary integer width")
  }
  let shift = (8 - width) * 8
  (binary_bits(cell) << shift).reinterpret_as_int64() >> shift
}

///|
fn binary_bits(cell : BytesView) -> UInt64 {
  let mut bits = 0UL
  for byte in cell {
    bits = (bits << 8) | byte.to_int().to_uint64()
  }
  bits
}

///|
/// PostgreSQL uuid_send emits exactly 16 bytes in UUID display order.
fn binary_uuid(cell : BytesView) -> String raise PgError {
  guard cell.length() == 16 else { raise Protocol("invalid binary UUID width") }
  let hex = @util.hex(cell)
  "\{hex[:8]}-\{hex[8:12]}-\{hex[12:16]}-\{hex[16:20]}-\{hex[20:]}"
}
