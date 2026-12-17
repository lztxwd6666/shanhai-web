///|
/// Run `body` in a transaction, committing on return and rolling back on
/// error. The body may raise application errors as well as `PgError`; every
/// error rolls back and propagates unchanged.
///
/// A call made while the connection is already in a transaction uses a
/// savepoint. After successful cleanup an inner failure undoes only the
/// inner work, and the outer transaction decides whether to commit.
/// If rollback cleanup cannot finish, the connection closes and the
/// original error still propagates.
///
/// After a statement fails, PostgreSQL marks the transaction failed (`E`) and
/// rejects ordinary commands until rollback. A callback that catches that
/// error without recovering cannot turn a rollback into apparent success.
pub async fn[T] Conn::transaction(self : Conn, body : async (Conn) -> T) -> T {
  self.transaction_with_begin("BEGIN", body)
}

///|
/// Run a top-level read-only Repeatable Read transaction for consistent
/// multi-query reports. An existing transaction cannot change its snapshot
/// through this helper. Callback errors use the normal rollback policy.
pub async fn[T] Conn::read_snapshot(self : Conn, body : async (Conn) -> T) -> T {
  guard self.status == b'I' else {
    raise PgError::Invalid("read_snapshot_requires_idle_connection")
  }
  self.transaction_with_begin(
    "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY", body,
  )
}

///|
async fn[T] Conn::transaction_with_begin(
  self : Conn,
  begin : String,
  body : async (Conn) -> T,
) -> T {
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
    ignore(self.execute(begin))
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
/// Recover the current connection, or close it if rollback cannot complete.
async fn Conn::rollback_after_failure(
  self : Conn,
  nested : Bool,
  savepoint : String,
) -> Unit {
  run_rollback_commands(
    nested,
    savepoint,
    execute=async fn(sql) { ignore(self.execute(sql)) },
    retire=() => self.close(),
  )
}

///|
/// Do not release a savepoint unless its rollback succeeded. Preserve the
/// original error by not raising a secondary cleanup error. Cancellation
/// may bypass catch, so retirement belongs in a synchronous defer.
async fn run_rollback_commands(
  nested : Bool,
  savepoint : String,
  execute~ : async (String) -> Unit,
  retire~ : () -> Unit,
) -> Unit {
  let mut complete = false
  defer (if !complete { retire() })
  try {
    if nested {
      execute("ROLLBACK TO SAVEPOINT " + savepoint)
      execute("RELEASE SAVEPOINT " + savepoint)
    } else {
      execute("ROLLBACK")
    }
    complete = true
  } catch {
    _ => ()
  }
}
