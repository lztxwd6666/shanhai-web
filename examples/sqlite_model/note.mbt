///|
pub(all) struct Note {
  field_id : Int64
  field_body : String
  field_payload : Bytes?
}

///|
pub impl @db.RowDecoder for Note with fn decode(row) {
  guard row.get_all("id") is [@db.Integer(field_id)] else { return None }
  guard row.get_all("body") is [@db.Text(field_body)] else { return None }
  let field_payload = match row.get_all("payload") {
    [@db.Blob(value)] => Some(value)
    [@db.Null] => None
    _ => return None
  }
  Some({ field_id, field_body, field_payload, })
}

///|
pub fn Note::table_schema() -> @db.TableSchema[Note] raise @db.DbError {
  @db.TableSchema::new(
    name="main.notes",
    id_column="id",
    columns=["id", "body", "payload"],
    decode=row => @db.RowDecoder::decode(row),
  )
}
