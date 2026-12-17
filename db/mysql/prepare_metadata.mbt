///|
/// Ask a MariaDB Connector/C session how many parameter markers trusted SQL
/// contains. The statement is prepared and closed, but never executed or
/// bound. A metadata or cleanup failure retires the connection if its
/// protocol state might not be reusable. Oracle's connector is not supported.
pub fn Conn::prepare_parameter_count(
  self : Conn,
  sql : String,
) -> Int32 raise MysqlError {
  guard !self.closed else { raise Query("connection is closed") }
  guard !sql.is_empty() else { raise Query("prepared_metadata_empty_sql") }
  let bytes = @utf8.encode(sql)
  let result = sh_mysql_prepare_parameter_count(
    self.handle,
    bytes,
    bytes.length(),
  )
  match result {
    -2 => raise Query("prepared_metadata_unavailable")
    -3 => raise Query("prepared_metadata_init")
    -5 => raise Query("prepared_metadata_count_range")
    -4 | -6 => {
      self.close()
      raise Query(
        if result == -4 {
          "prepared_metadata_prepare"
        } else {
          "prepared_metadata_close"
        },
      )
    }
    n if n >= 0 => n
    _ => raise Query("prepared_metadata_state")
  }
}

///|
#borrow(sql)
extern "C" fn sh_mysql_prepare_parameter_count(
  conn : Int64,
  sql : Bytes,
  len : Int32,
) -> Int32 = "sh_mysql_prepare_parameter_count"
