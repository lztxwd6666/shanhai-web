///|
/// Preview a record and a native @db.RowDecoder implementation. The output
/// package must import lztxwd6666/shanhai-web/db as @db. Each declared label must
/// occur exactly once and its Value tag must match the declared scalar kind.
/// Nullable declarations accept SQL NULL, not a missing column. Additional
/// labels are ignored. No database access or file writes occur.
pub fn render_row_model_source(
  name : RowTypeName,
  columns : ArrayView[ColumnSpec],
) -> String raise RowSourceError {
  let record = render_named_row_source(name, columns)
  let out = StringBuilder()
  out.write_string(record)
  out.write_string(
    "\npub impl @db.RowDecoder for \{name.text} with fn decode(row) {\n",
  )
  for column in columns {
    write_field_decoder(out, column)
  }
  out.write_string("  Some({\n")
  for column in columns {
    out.write_string("    field_\{column.name},\n")
  }
  out.write_string("  })\n}\n")
  out.to_string()
}

///|
fn write_field_decoder(out : StringBuilder, column : ColumnSpec) -> Unit {
  let tag = match column.kind {
    Integer => "Integer"
    Real => "Real"
    Text => "Text"
    Blob => "Blob"
  }
  let name = column.name
  let access = "row.get_all(\"\{name}\")"
  if column.nullable {
    out.write_string("  let field_\{name} = match \{access} {\n")
    out.write_string("    [@db.\{tag}(value)] => Some(value)\n")
    out.write_string("    [@db.Null] => None\n")
    out.write_string("    _ => return None\n  }\n")
  } else {
    out.write_string(
      "  guard \{access} is [@db.\{tag}(field_\{name})] else { return None }\n",
    )
  }
}
