///|
/// A named server query owned by one standalone connection.
/// Close the handle when finished. Closing its connection invalidates it.
pub struct PreparedQuery {
  priv owner : Conn
  priv name : String
  priv arity : Int32
  priv mut closed : Bool
}

///|
/// Prepare a query on a standalone connection for explicit reuse.
/// The prefix shanhai_query_ is reserved for these server statements.
/// No automatic replay occurs if PostgreSQL invalidates a statement.
pub async fn Conn::prepare_query(
  self : Conn,
  sql : String,
) -> PreparedQuery raise PgError {
  guard !self.closed else { raise Io("connection is closed") }
  guard !self.pooled else {
    raise Invalid("prepared_query_requires_standalone_connection")
  }
  guard self.prepared_seq != 18446744073709551615UL else {
    raise Invalid("prepared_query_name_limit")
  }
  self.prepared_seq += 1UL
  let name = "shanhai_query_" + self.prepared_seq.to_string()
  let request = @buffer.Buffer()
  encode_parse(request, name, sql, [])
  encode_describe(request, b'S', name)
  encode_sync(request)
  let mut arity : Int32? = None
  self.cycle(request.to_bytes(), message => {
    if message.kind == b't' {
      arity = Some(prepared_arity(message.payload))
    }
  })
  guard arity is Some(count) else {
    raise Protocol("missing ParameterDescription")
  }
  { owner: self, name, arity: count, closed: false, }
}

///|
fn prepared_arity(payload : BytesView) -> Int32 raise PgError {
  guard payload.length() >= 2 else {
    raise Protocol("ParameterDescription too short")
  }
  let count = (payload[0].to_int() << 8) | payload[1].to_int()
  guard payload.length() == 2 + count * 4 else {
    raise Protocol("invalid ParameterDescription width")
  }
  count
}

///|
/// Bind new values and read typed text rows without parsing the SQL again.
pub async fn PreparedQuery::query_rows(
  self : PreparedQuery,
  params : Array[Param],
) -> Array[@db.Row] raise PgError {
  self.owner.rows_request(self.request(params, binary=false))
}

///|
/// Reuse this statement with binary results for bool, bytea and signed
/// SQL integers, float4/float8, UUIDs and oid. UUIDs and oid use canonical
/// text; floats map to Real, NULL stays Null and bool maps to 0 or 1. Unsupported
/// types raise Decode after draining; a completed write is not undone.
pub async fn PreparedQuery::query_rows_binary(
  self : PreparedQuery,
  params : Array[Param],
) -> Array[@db.Row] raise PgError {
  self.owner.binary_rows_request(self.request(params, binary=true))
}

///|
fn PreparedQuery::request(
  self : PreparedQuery,
  params : Array[Param],
  binary~ : Bool,
) -> Bytes raise PgError {
  guard !self.closed else { raise Invalid("prepared_query_closed") }
  guard !self.owner.closed else { raise Io("connection is closed") }
  guard params.length() == self.arity else {
    raise Invalid("expected_params=" + self.arity.to_string())
  }
  let request = @buffer.Buffer()
  encode_bind_results(request, "", self.name, params, binary~)
  encode_describe(request, b'P', "")
  encode_execute(request, "", 0)
  encode_sync(request)
  request.to_bytes()
}

///|
/// Deallocate this server statement. Closing an already closed handle or
/// one whose connection has closed is a no-op.
pub async fn PreparedQuery::close(self : PreparedQuery) -> Unit raise PgError {
  if self.closed || self.owner.closed {
    self.closed = true
    return
  }
  let request = @buffer.Buffer()
  encode_close(request, b'S', self.name)
  encode_sync(request)
  self.owner.cycle(request.to_bytes(), _ => ())
  self.closed = true
}
