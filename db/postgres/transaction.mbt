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
/// rejects ordinary commands until rollback. A callback that catches that
/// error without recovering cannot turn a rollback into apparent success.
pub async fn[T] Conn::transaction(self : Conn, body : async (Conn) -> T) -> T {
  guard self.status != b'E' else {
    raise PgError::Invalid(
      "transaction needs rollback before another transaction",
    )
  }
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
  // Cancellation can bypass the ordinary error path. A synchronous close
  // leaves rollback to the server instead of exposing an unfinished block.
  let mut body_finished = false
  defer (if !body_finished { self.close() })
  let outcome : Result[T, Error] = Ok(body(self)) catch { e => Err(e) }
  body_finished = true
  match outcome {
    Ok(value) => {
      // A COMMIT in a failed PostgreSQL transaction can return a successful
      // ROLLBACK command tag. Check ReadyForQuery *before* asking to commit.
      if self.status == b'E' {
        self.rollback_after_failure(nested, savepoint)
        raise PgError::Invalid(
          "transaction rolled back after a caught SQL error",
        )
      }
      guard self.status == b'T' else {
        raise PgError::Invalid("transaction ended inside its callback")
      }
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
