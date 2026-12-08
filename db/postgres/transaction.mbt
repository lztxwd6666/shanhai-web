///|
/// Run `body` in a transaction, committing on return and rolling back on
/// error. The body may raise application errors as well as `PgError`; every
/// error rolls back and propagates unchanged.
///
/// A call made while the connection is already in a transaction uses a
/// savepoint, so nested transactions compose: an inner failure undoes only the
/// inner work, and the outer transaction decides whether to commit.
///
/// After a statement fails, PostgreSQL marks the transaction failed (`E`) and
/// rejects every command except `ROLLBACK` until it ends; the cleanup path
/// issues exactly that.
pub async fn[T] Conn::transaction(self : Conn, body : async (Conn) -> T) -> T {
  let nested = self.status == b'T'
  let savepoint = if nested {
    self.savepoint_seq = self.savepoint_seq + 1
    "shanhai_sp_\{self.savepoint_seq}"
  } else {
    ""
  }
  if nested {
    ignore(self.execute("SAVEPOINT " + savepoint))
  } else {
    ignore(self.execute("BEGIN"))
  }
  // Run the body and keep its outcome. Cleanup is explicit rather than an
  // errdefer because the rollback itself is an async database round trip.
  let outcome : Result[T, Error] = Ok(body(self)) catch { e => Err(e) }
  match outcome {
    Ok(value) => {
      if nested {
        ignore(self.execute("RELEASE SAVEPOINT " + savepoint))
      } else {
        ignore(self.execute("COMMIT"))
      }
      value
    }
    Err(e) => {
      self.rollback_after_failure(nested, savepoint)
      raise e
    }
  }
}

///|
/// Roll back to a savepoint or out of the transaction, swallowing a secondary
/// failure so the original error survives.
async fn Conn::rollback_after_failure(
  self : Conn,
  nested : Bool,
  savepoint : String,
) -> Unit {
  if nested {
    let _ = self.execute("ROLLBACK TO SAVEPOINT " + savepoint) catch { _ => 0 }
    let _ = self.execute("RELEASE SAVEPOINT " + savepoint) catch { _ => 0 }
  } else {
    let _ = self.execute("ROLLBACK") catch { _ => 0 }
  }
}
