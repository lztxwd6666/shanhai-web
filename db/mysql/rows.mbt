///|
/// Explicit MySQL result column decoding. Text requires strict UTF-8 and
/// returns Text; Int parses a decimal integer; Real parses a float; Bytes keeps
/// the raw bytes as Blob without decoding. SQL NULL always becomes Value::Null,
/// distinct from empty Text and empty Blob.
pub(all) enum ColumnType {
  Text
  Int
  Real
  Bytes
}

///|
/// Decode one positional MySQL cell using an optional declared column type.
/// Without a declaration, valid UTF-8 becomes Text and arbitrary bytes become
/// Blob. Invalid UTF-8 for Text or malformed Int/Real raises Decode(column~).
pub fn decode_cell(
  cell : Bytes?,
  kind : ColumnType?,
  column~ : Int32 = 0,
) -> @db.Value raise MysqlError {
  match cell {
    None => @db.Null
    Some(raw) =>
      match kind {
        Some(Text) =>
          @db.Text(@utf8.decode(raw) catch { _ => raise Decode(column~) })
        Some(Int) => {
          let text = @utf8.decode(raw) catch { _ => raise Decode(column~) }
          let number = @string.parse_int64(text) catch {
            _ => raise Decode(column~)
          }
          @db.Integer(number)
        }
        Some(Real) => {
          let text = @utf8.decode(raw) catch { _ => raise Decode(column~) }
          let number = @string.parse_double(text) catch {
            _ => raise Decode(column~)
          }
          @db.Real(number)
        }
        Some(Bytes) => @db.Blob(raw)
        None => {
          let text = @utf8.decode(raw) catch { _ => return @db.Blob(raw) }
          @db.Text(text)
        }
      }
  }
}

///|
/// Run a typed-parameter query and return named rows using explicit column
/// names and declared MySQL result types. Each returned row must have exactly
/// the declared columns. Names are the caller's projection labels; no server
/// field metadata is inferred.
pub fn Conn::query_rows_typed(
  self : Conn,
  sql : String,
  params : Array[@db.Value],
  columns : Array[String],
  types : Array[ColumnType],
) -> Array[@db.Row] raise MysqlError {
  guard columns.length() == types.length() else {
    raise MysqlError::Query("column names and types have different lengths")
  }
  let raw_rows = self.query_bytes_values(sql, params)
  let rows = []
  for raw_row in raw_rows {
    guard raw_row.length() == types.length() else {
      raise MysqlError::Query("result column count does not match declaration")
    }
    let values = []
    for i, kind in types {
      values.push(decode_cell(raw_row[i], Some(kind), column=i))
    }
    rows.push(@db.Row::new(columns.copy(), values))
  }
  rows
}
