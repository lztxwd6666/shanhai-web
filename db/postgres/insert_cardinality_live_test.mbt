///|
async fn setup_delivery_rule(conn : Conn) -> Unit raise PgError {
  ignore(
    conn.execute(
      "CREATE TEMP TABLE deliveries (id bigint, channel int, name text, " +
      "PRIMARY KEY (id, channel))",
    ),
  )
  ignore(
    conn.execute(
      "CREATE TEMP VIEW outgoing AS " +
      "SELECT id, name FROM deliveries WHERE channel = 1",
    ),
  )
  ignore(
    conn.execute(
      "CREATE RULE copy_delivery AS ON INSERT TO outgoing DO INSTEAD " +
      "INSERT INTO deliveries (id, channel, name) " +
      "SELECT NEW.id, channel, NEW.name FROM (VALUES (1), (2)) AS copies(channel) " +
      "RETURNING id, name",
    ),
  )
}

///|
async fn[T] insert_decode_message(work : async () -> T) -> String {
  try {
    ignore(work())
    "unexpected success"
  } catch {
    PgError::Decode(message) => message
    e => raise e
  }
}

///|
async test "typed PostgreSQL inserts reject ambiguous RETURNING rows before decoding" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  setup_delivery_rule(conn)
  let mut decodes = 0
  let outgoing = PgTable::new(
    name="outgoing",
    id_column="id",
    columns=["id", "name"],
    decode=row => {
      decodes = decodes + 1
      @db.row_text(row, "name")
    },
  )
  let direct = insert_decode_message(async fn() {
    outgoing.insert_get(conn, [
      ("id", @db.Integer(11L)),
      ("name", @db.Text("Ada")),
    ])
  })
  let validated = insert_decode_message(async fn() {
    outgoing.insert_validated(
      conn,
      [("id", @db.Integer(12L)), ("name", @db.Text("Ben"))],
      validate=_ => [],
    )
  })
  let count = conn.query_params(
    "SELECT count(*) FROM deliveries WHERE id IN ($1, $2)",
    [Int(11L), Int(12L)],
  )
  assert_eq(count, [[Some("4")]])
  assert_eq([direct, validated], [
    "insert returned multiple rows", "insert returned multiple rows",
  ])
  assert_eq(decodes, 0)
}

///|
async test "atomic PostgreSQL insert rolls back ambiguous RETURNING rows" {
  guard local_pg() is Some(conn) else { return }
  defer conn.close()
  setup_delivery_rule(conn)
  let mut decodes = 0
  let outgoing = PgTable::new(
    name="outgoing",
    id_column="id",
    columns=["id", "name"],
    decode=row => {
      decodes = decodes + 1
      @db.row_text(row, "name")
    },
  )
  let rejected = try {
    ignore(
      outgoing.insert_get_atomic(conn, [
        ("id", @db.Integer(13L)),
        ("name", @db.Text("Cam")),
      ]),
    )
    false
  } catch {
    PgError::Invalid("keyed write returned multiple rows") => true
    e => raise e
  }
  assert_true(rejected)
  assert_eq(decodes, 0)
  assert_eq(
    conn.query_params("SELECT count(*) FROM deliveries WHERE id = $1", [
      Int(13L),
    ]),
    [[Some("0")]],
  )
}
