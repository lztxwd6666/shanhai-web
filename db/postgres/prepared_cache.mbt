///|
/// An opt-in bounded cache of exact SQL strings on one standalone session.
/// Entries are evicted in insertion order. Close the cache when done.
/// Operations on the owning connection and cache must be serialized.
pub struct PreparedCache {
  priv conn : Conn
  priv capacity : Int32
  priv entries : Array[(String, PreparedQuery)]
  priv mut busy : Bool
  priv mut closed : Bool
}

///|
/// Create an empty cache; a positive capacity bounds its server statements.
/// Pooled and closed connections are not eligible. No driver default changes.
pub fn Conn::prepared_cache(
  self : Conn,
  capacity : Int32,
) -> PreparedCache raise PgError {
  guard !self.closed else { raise Io("connection is closed") }
  guard !self.pooled else {
    raise Invalid("prepared_query_requires_standalone_connection")
  }
  guard capacity > 0 else { raise Invalid("prepared_cache_capacity") }
  { conn: self, capacity, entries: [], busy: false, closed: false, }
}

///|
/// Execute with bound values, preparing on a miss. If PostgreSQL reports
/// that a statement is missing, evict it and return that error without replay.
pub async fn PreparedCache::query_rows(
  self : PreparedCache,
  sql : String,
  params : Array[Param],
) -> Array[@db.Row] raise PgError {
  guard !self.closed else { raise Invalid("prepared_cache_closed") }
  guard !self.busy else { raise Invalid("prepared_cache_busy") }
  self.busy = true
  defer {
    self.busy = false
  }
  for i, entry in self.entries {
    if entry.0 == sql {
      return entry.1.query_rows(params) catch {
        PgError::Server(code="26000", ..) as error => {
          self.discard(i)
          raise error
        }
        error => raise error
      }
    }
  }
  if self.entries.length() == self.capacity {
    self.entries[0].1.close()
    ignore(self.entries.remove(0))
  }
  let query = self.conn.prepare_query(sql)
  self.entries.push((sql, query))
  query.query_rows(params)
}

///|
/// Execute a cached query with bound values and the same row decoder as
/// Conn::query_typed. A decoder rejection returns no partial list, does not
/// evict the statement or undo an executed write, and occurs after draining.
pub async fn[T : @db.RowDecoder] PreparedCache::query_typed(
  self : PreparedCache,
  sql : String,
  params : Array[Param],
) -> Array[T] raise PgError {
  decode_query_rows(self.query_rows(sql, params))
}

///|
/// Release cached server statements; safe to repeat after successful close.
/// If cleanup fails or is cancelled, retire the underlying session.
pub async fn PreparedCache::close(self : PreparedCache) -> Unit raise PgError {
  guard !self.busy else { raise Invalid("prepared_cache_busy") }
  guard !self.closed else { return }
  self.closed = true
  let mut complete = false
  defer (if !complete { self.conn.close() })
  while self.entries.pop() is Some(entry) {
    entry.1.close()
  }
  complete = true
}

///|
async fn PreparedCache::discard(
  self : PreparedCache,
  index : Int32,
) -> Unit noraise {
  self.close_entry(index) catch {
    _ => ()
  }
}

///|
async fn PreparedCache::close_entry(
  self : PreparedCache,
  index : Int32,
) -> Unit raise PgError {
  let (_, query) = self.entries.remove(index)
  let mut complete = false
  defer (if !complete { self.conn.close() })
  query.close()
  complete = true
}

///|
/// Deallocate the entry for exactly this SQL, returning false if not cached.
/// The next explicit query prepares it again; other entries keep their order.
/// If cleanup fails or is cancelled, retire the underlying session.
pub async fn PreparedCache::invalidate(
  self : PreparedCache,
  sql : String,
) -> Bool raise PgError {
  guard !self.closed else { raise Invalid("prepared_cache_closed") }
  guard !self.busy else { raise Invalid("prepared_cache_busy") }
  self.busy = true
  defer {
    self.busy = false
  }
  for index, entry in self.entries {
    if entry.0 == sql {
      self.close_entry(index)
      return true
    }
  }
  false
}
