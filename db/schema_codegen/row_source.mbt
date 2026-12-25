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
/// A checked ASCII type identifier for generated source.
struct RowTypeName {
  text : String
}

///|
/// Parse an uppercase ASCII initial followed by ASCII letters or digits.
/// Reject MoonBit's reserved type names. This does not check collisions in
/// the destination module.
pub fn RowTypeName::parse(text : String) -> RowTypeName? {
  guard !text.is_empty() else { return None }
  let first = text.code_unit_at(0)
  guard first >= 65 && first <= 90 else { return None }
  guard text[:].all(fn(ch) {
    (ch >= 'a' && ch <= 'z') ||
    (ch >= 'A' && ch <= 'Z') ||
    (ch >= '0' && ch <= '9')
  }) else {
    return None
  }
  // MoonBit rejects declarations of these built-in types, even in an
  // otherwise empty package. Do not emit source that cannot compile.
  if text
    is ("Unit"
    | "Bool"
    | "Byte"
    | "Int"
    | "Int16"
    | "UInt16"
    | "Int32"
    | "UInt32"
    | "Int64"
    | "UInt"
    | "UInt64"
    | "Double"
    | "Float"
    | "Char"
    | "String"
    | "Bytes"
    | "FixedArray"
    | "ReadOnlyArray"
    | "BytesView"
    | "StringView"
    | "Option"
    | "Error"
    | "Self"
    | "FuncRef") {
    return None
  }
  Some({ text, })
}

///|
/// Render a standalone GeneratedRow record from the supplied declarations.
/// Empty input and duplicate names are rejected. No catalog access or file
/// writes occur, and no database adapter or row decoder is emitted.
pub fn render_row_source(
  columns : ArrayView[ColumnSpec],
) -> String raise RowSourceError {
  render_named_row_source(RowTypeName::{ text: "GeneratedRow", }, columns)
}

///|
/// Render the same record as render_row_source under an explicit checked name.
pub fn render_named_row_source(
  name : RowTypeName,
  columns : ArrayView[ColumnSpec],
) -> String raise RowSourceError {
  guard columns.length() > 0 else { raise EmptyColumns }
  let seen : Set[String] = Set([])
  let out = StringBuilder()
  out.write_string("pub(all) struct ")
  out.write_string(name.text)
  out.write_string(" {\n")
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
