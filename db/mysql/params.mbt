///|
/// Encode one portable value as a MySQL literal for the text protocol.
/// Text is escaped by the connector, blobs use a hex literal, and NULL stays
/// distinct from the empty string and empty blob. Non-finite reals are refused.
fn Conn::encode_param(
  self : Conn,
  value : @db.Value,
) -> String raise MysqlError {
  match value {
    @db.Null => "NULL"
    @db.Integer(n) => n.to_string()
    @db.Real(n) => {
      guard n.is_finite() else {
        raise MysqlError::Encode("non-finite MySQL real parameter")
      }
      n.to_string()
    }
    @db.Text(s) => self.quote(s[:])
    @db.Blob(bytes) => hex_literal(bytes)
  }
}

///|
fn hex_literal(bytes : Bytes) -> String {
  let digits = "0123456789abcdef"
  let out = StringBuilder()
  out.write_string("X'")
  for i in 0..<bytes.length() {
    let byte = bytes[i].to_int()
    out.write_char(digits[byte >> 4].to_char().unwrap())
    out.write_char(digits[byte & 0xf].to_char().unwrap())
  }
  out.write_char('\'')
  out.to_string()
}

///|
/// Replace each `?` in `sql` with the next safely encoded typed parameter.
/// This is the parameter-safe binding path for typed tables: values never
/// become SQL syntax, identifiers are validated separately by the builder,
/// and the placeholder count must match exactly. As with `interpolate`, a
/// literal `?` in the template must be bound as a value instead of embedded.
pub fn Conn::interpolate_values(
  self : Conn,
  sql : StringView,
  params : Array[@db.Value],
) -> String raise MysqlError {
  guard !self.closed else { raise MysqlError::Query("connection is closed") }
  let parts = sql.split("?").collect()
  if parts.length() != params.length() + 1 {
    raise MysqlError::Query(
      "template has \{parts.length() - 1} placeholders but \{params.length()} parameters",
    )
  }
  let out = @buffer.Buffer()
  for i in 0..<parts.length() {
    if i > 0 {
      out.write_string_utf8(self.encode_param(params[i - 1]))
    }
    out.write_string_utf8(parts[i])
  }
  @utf8.decode_lossy(out.to_bytes())
}

///|
/// Execute a typed-parameter statement and return its affected-row count.
pub fn Conn::execute_values(
  self : Conn,
  sql : String,
  params : Array[@db.Value],
) -> Int64 raise MysqlError {
  self.execute_values_with_insert_id(sql, params).0
}

///|
/// Execute a typed-parameter statement and return its affected count and
/// connector insert ID, matching `execute_with_insert_id`.
pub fn Conn::execute_values_with_insert_id(
  self : Conn,
  sql : String,
  params : Array[@db.Value],
) -> (Int64, UInt64?) raise MysqlError {
  self.execute_text_with_insert_id(self.interpolate_values(sql, params))
}

///|
/// Return owned positional raw bytes from a typed-parameter query.
/// SQL NULL is None; empty bytes are Some(b""); bytes are never UTF-8 decoded.
pub fn Conn::query_bytes_values(
  self : Conn,
  sql : String,
  params : Array[@db.Value],
) -> Array[Array[Bytes?]] raise MysqlError {
  self.query_cells_text(self.interpolate_values(sql, params), (_, raw) => {
    raw.to_owned()
  })
}
