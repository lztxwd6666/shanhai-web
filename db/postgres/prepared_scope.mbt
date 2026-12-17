///|
/// Reuse a prepared query within a standalone connection callback and
/// deallocate it before returning. A handle returned by the callback is
/// closed. Cancellation or failed cleanup retires the owning connection;
/// a callback error is preserved even if deallocation also fails.
pub async fn[T] Conn::with_prepared_query(
  self : Conn,
  sql : String,
  body : async (PreparedQuery) -> T,
) -> T {
  let query = self.prepare_query(sql)
  let mut released = false
  defer (if !released { self.close() })
  let outcome : Result[T, Error] = Ok(body(query)) catch { e => Err(e) }
  match outcome {
    Ok(value) => {
      query.close()
      released = true
      value
    }
    Err(error) => {
      try {
        query.close()
        released = true
      } catch {
        _ => ()
      }
      raise error
    }
  }
}
