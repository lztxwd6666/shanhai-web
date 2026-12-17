///|
/// Scalar storage kinds supported by the row-source renderer.
pub(all) enum ColumnKind {
  Integer
  Real
  Text
  Blob
}

///|
/// One column in declaration order. The name uses lowercase ASCII letters,
/// digits or underscores and is prefixed with field_ in the generated source.
pub(all) struct ColumnSpec {
  name : String
  kind : ColumnKind
  nullable : Bool
}

///|
/// A column declaration that cannot be rendered as a row field.
pub suberror RowSourceError {
  EmptyColumns
  InvalidColumn(String)
  DuplicateColumn(String)
}

///|
/// Render a standalone GeneratedRow record from the supplied declarations.
/// Empty input and duplicate names are rejected. No catalog access or file
/// writes occur, and no database adapter or row decoder is emitted.
pub fn render_row_source(
  columns : ArrayView[ColumnSpec],
) -> String raise RowSourceError {
  guard columns.length() > 0 else { raise EmptyColumns }
  let seen : Set[String] = Set([])
  let out = StringBuilder()
  out.write_string("pub(all) struct GeneratedRow {\n")
  for column in columns {
    let name = column.name
    guard !name.is_empty() &&
      name[:].all(fn(ch) {
        (ch >= 'a' && ch <= 'z') || (ch >= '0' && ch <= '9') || ch == '_'
      }) else {
      raise InvalidColumn(name)
    }
    guard !seen.contains(name) else { raise DuplicateColumn(name) }
    seen.insert(name)
    let ty = match column.kind {
      Integer => "Int64"
      Real => "Double"
      Text => "String"
      Blob => "Bytes"
    }
    out.write_string("  field_")
    out.write_string(name)
    out.write_string(" : ")
    out.write_string(ty)
    if column.nullable {
      out.write_char('?')
    }
    out.write_char('\n')
  }
  out.write_string("}\n")
  out.to_string()
}
