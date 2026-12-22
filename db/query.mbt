///|
/// A small, safe SQL builder.
///
/// Values are always parameters; the only caller-supplied text that reaches
/// the statement is an identifier, and an identifier must match
/// `[A-Za-z_][A-Za-z0-9_]*` per segment. Caller-supplied expressions and
/// subqueries are not accepted; use structured aggregates for grouped queries.
///
/// The builder is dialect-neutral for the constructs it supports: plain
/// identifiers, `?` or `$n` placeholders, and `LIMIT ... OFFSET ...`, which
/// SQLite, MySQL, and PostgreSQL all accept.

///|
/// Placeholder syntax: `?` for SQLite and MySQL, `$n` for PostgreSQL.
pub(all) enum Placeholder {
  Question
  Dollar
}

///|
/// A rendered statement and its parameters, in placeholder order.
pub(all) struct Sql {
  text : String
  params : Array[Value]
}

///|
/// The order of a sort key.
pub(all) enum Direction {
  Asc
  Desc
}

///|
/// Whether `name` is a plain SQL identifier. A dotted name is permitted
/// (`users.id`), because every supported dialect accepts it; each segment is
/// validated separately.
fn is_identifier(name : String) -> Bool {
  if name.length() == 0 {
    return false
  }
  let segments = name.split(".").collect()
  for segment in segments {
    if segment.length() == 0 {
      return false
    }
    for i in 0..<segment.length() {
      let c = segment[i]
      let valid = if i == 0 {
        (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_'
      } else {
        (c >= 'a' && c <= 'z') ||
        (c >= 'A' && c <= 'Z') ||
        (c >= '0' && c <= '9') ||
        c == '_'
      }
      if !valid {
        return false
      }
    }
  }
  true
}

///|
/// Whether `name` can be placed in a statement as an identifier. Exposed so a
/// driver-side repository validates its table description with the same rule.
pub fn is_valid_identifier(name : String) -> Bool {
  is_identifier(name)
}

///|
fn check_identifier(name : String) -> Unit raise DbError {
  if !is_identifier(name) {
    raise DbError::Invalid("not a plain SQL identifier: " + name)
  }
}

///|
/// Rendering state: the statement text, the parameters, and the next
/// placeholder number.
priv struct Render {
  out : @buffer.Buffer
  params : Array[Value]
  style : Placeholder
  mut index : Int32
  mut filter_terms_left : Int32
}

///|
fn Render::new(style : Placeholder) -> Render {
  {
    out: @buffer.Buffer(),
    params: [],
    style,
    index: 0,
    filter_terms_left: max_filter_terms,
  }
}

///|
fn Render::write(self : Render, text : String) -> Unit {
  self.out.write_string_utf8(text)
}

///|
/// Append one placeholder and remember its value.
fn Render::param(self : Render, value : Value) -> Unit {
  match self.style {
    Question => self.out.write_string_utf8("?")
    Dollar => {
      self.out.write_string_utf8("$")
      self.out.write_string_utf8((self.index + 1).to_string())
    }
  }
  self.index = self.index + 1
  self.params.push(value)
}

///|
fn Render::finish(self : Render) -> Sql {
  { text: @utf8.decode_lossy(self.out.to_bytes()), params: self.params, }
}

///|
/// Return a copy of `items` with `item` appended. `Array::push` mutates and
/// returns Unit, so it cannot be used inline in an immutable builder.
fn[T] append(items : Array[T], item : T) -> Array[T] {
  let out = items.copy()
  out.push(item)
  out
}

///|
/// One predicate. `values` is empty for `IS NULL` / `IS NOT NULL`, one value
/// for the comparison operators, and many for `IN`. Groups have an empty
/// `column`, the operator AND, OR or NOT, and private children.
pub struct Condition {
  column : String
  op : String
  values : Array[Value]
  priv children : Array[Filter]?
}

///|
fn Render::condition(
  self : Render,
  condition : Condition,
  depth~ : Int32 = 0,
) -> Unit raise DbError {
  if condition.children is Some(items) {
    self.filter_group(condition.op, items, depth)
    return
  }
  check_identifier(condition.column)
  self.write(condition.column)
  self.write(" ")
  self.write(condition.op)
  match condition.op {
    "IS NULL" | "IS NOT NULL" => ()
    "IN" => {
      if condition.values.length() == 0 {
        raise DbError::Invalid("IN requires at least one value")
      }
      self.write(" (")
      for i in 0..<condition.values.length() {
        if i > 0 {
          self.write(", ")
        }
        self.param(condition.values[i])
      }
      self.write(")")
    }
    _ => {
      if condition.values.length() != 1 {
        raise DbError::Invalid("comparison expects one value")
      }
      self.write(" ")
      self.param(condition.values[0])
    }
  }
}

///|
fn Render::conditions(
  self : Render,
  conditions : Array[Condition],
) -> Unit raise DbError {
  if conditions.length() == 0 {
    return
  }
  self.write(" WHERE ")
  for i in 0..<conditions.length() {
    if i > 0 {
      self.write(" AND ")
    }
    self.condition(conditions[i])
  }
}

///|
/// A SELECT builder.
pub struct Select {
  table : String
  priv source_alias : String?
  columns : Array[String]
  conditions : Array[Condition]
  order : Array[(String, Direction)]
  priv output_order : Array[(String, Direction, Bool?)]
  priv null_order : Array[(Int32, Bool)]
  limit_n : Int32?
  offset_n : Int32?
  priv distinct_rows : Bool
  priv aliased_columns : Array[(String, String)]?
  priv grouping : Grouping?
  priv joins : Array[Join]
  priv having_terms : Array[(String, HavingTest)]
}

///|
pub fn Select::new(table : String) -> Select {
  {
    table,
    source_alias: None,
    columns: [],
    conditions: [],
    order: [],
    output_order: [],
    null_order: [],
    limit_n: None,
    offset_n: None,
    distinct_rows: false,
    aliased_columns: None,
    grouping: None,
    joins: [],
    having_terms: [],
  }
}

///|
/// Select these columns. The default is all grouping keys or, without a group, `*`.
/// Copies the supplied list and clears an earlier columns_as projection.
pub fn Select::columns(self : Select, columns : Array[String]) -> Select {
  { ..self, columns: columns.copy(), aliased_columns: None, }
}

///|
/// Return each distinct projected row once, before ordering and pagination.
pub fn Select::distinct(self : Select) -> Select {
  { ..self, distinct_rows: true, }
}

///|
/// Add a shared read/write predicate to the existing filters.
pub fn Select::where_pred(self : Select, predicate : Predicate) -> Select {
  {
    ..self,
    conditions: append(self.conditions, predicate_to_condition(predicate)),
  }
}

///|
/// Require all of these predicates in addition to the existing filters.
/// An empty list leaves the query unchanged.
pub fn Select::where_all(
  self : Select,
  predicates : Array[Predicate],
) -> Select {
  if predicates.is_empty() {
    return self
  }
  let conditions = self.conditions.copy()
  for predicate in predicates {
    conditions.push(predicate_to_condition(predicate))
  }
  { ..self, conditions, }
}

///|
pub fn Select::where_eq(
  self : Select,
  column : String,
  value : Value,
) -> Select {
  self.where_pred(Eq(column, value))
}

///|
pub fn Select::where_ne(
  self : Select,
  column : String,
  value : Value,
) -> Select {
  self.where_pred(Ne(column, value))
}

///|
pub fn Select::where_gt(
  self : Select,
  column : String,
  value : Value,
) -> Select {
  self.where_pred(Gt(column, value))
}

///|
pub fn Select::where_ge(
  self : Select,
  column : String,
  value : Value,
) -> Select {
  self.where_pred(Ge(column, value))
}

///|
pub fn Select::where_lt(
  self : Select,
  column : String,
  value : Value,
) -> Select {
  self.where_pred(Lt(column, value))
}

///|
pub fn Select::where_le(
  self : Select,
  column : String,
  value : Value,
) -> Select {
  self.where_pred(Le(column, value))
}

///|
pub fn Select::where_like(
  self : Select,
  column : String,
  value : Value,
) -> Select {
  self.where_pred(Like(column, value))
}

///|
pub fn Select::where_in(
  self : Select,
  column : String,
  values : Array[Value],
) -> Select {
  self.where_pred(In(column, values))
}

///|
pub fn Select::where_null(self : Select, column : String) -> Select {
  self.where_pred(IsNull(column))
}

///|
pub fn Select::where_not_null(self : Select, column : String) -> Select {
  self.where_pred(IsNotNull(column))
}

///|
pub fn Select::order_by(
  self : Select,
  column : String,
  direction : Direction,
) -> Select {
  { ..self, order: append(self.order, (column, direction)), }
}

///|
/// Append a source sort with explicit NULL placement (SQLite 3.30+ and
/// PostgreSQL, not MySQL). Other sorts keep the database's default.
pub fn Select::order_by_nulls(
  self : Select,
  column : String,
  direction : Direction,
  nulls_first~ : Bool,
) -> Select {
  let ordered = self.order_by(column, direction)
  {
    ..ordered,
    null_order: append(self.null_order, (self.order.length(), nulls_first)),
  }
}

///|
pub fn Select::limit(self : Select, n : Int32) -> Select {
  { ..self, limit_n: Some(n), }
}

///|
pub fn Select::offset(self : Select, n : Int32) -> Select {
  { ..self, offset_n: Some(n), }
}

///|
fn Select::render_rows(self : Select, r : Render) -> Unit raise DbError {
  r.write(if self.distinct_rows { "SELECT DISTINCT " } else { "SELECT " })
  if self.aliased_columns is Some(fields) {
    if self.grouping is Some(group) {
      let mode = if group.scalar { "aggregate" } else { "group_by" }
      raise DbError::Invalid("columns_as cannot be combined with " + mode)
    }
    check_projection_aliases(fields, r.style)
    r.project_aliases(fields)
  } else if self.grouping is Some(group) {
    guard !self.distinct_rows else {
      let mode = if group.scalar { "aggregate" } else { "group_by" }
      raise DbError::Invalid(mode + " cannot be combined with distinct")
    }
    group.projection(r, self.columns)
  } else if self.columns.length() == 0 {
    r.write("*")
  } else {
    for i in 0..<self.columns.length() {
      if i > 0 {
        r.write(", ")
      }
      check_identifier(self.columns[i])
      r.write(self.columns[i])
    }
  }
  r.write(" FROM ")
  self.render_source(r)
  if self.grouping is Some(group) && !group.scalar {
    r.write(" GROUP BY ")
    r.write(group.keys.join(", "))
  }
  self.render_having(r)
}

///|
fn Select::render_order(
  self : Select,
  r : Render,
  output_order : Array[(OutputSortKey, Direction, Bool?)],
) -> Unit raise DbError {
  if !output_order.is_empty() {
    r.render_output_order(output_order)
    return
  }
  if self.order.is_empty() {
    return
  }
  r.write(" ORDER BY ")
  let mut null_index = 0
  for i, (column, direction) in self.order {
    if i > 0 {
      r.write(", ")
    }
    check_identifier(column)
    if self.grouping is Some(group) {
      guard group.keys.contains(column) ||
        group.aggregates.any(pair => pair.0 == column) else {
        raise DbError::Invalid(
          "expected grouping key or aggregate label: " + column,
        )
      }
    }
    r.write(column)
    r.order_direction(direction)
    if null_index < self.null_order.length() &&
      self.null_order[null_index].0 == i {
      let (_, first) = self.null_order[null_index]
      r.order_nulls(first)
      null_index = null_index + 1
    }
  }
}

///|
/// Build a SELECT with bound filters, ordering and pagination.
pub fn Select::to_sql(
  self : Select,
  style~ : Placeholder = Question,
) -> Sql raise DbError {
  let r = Render::new(style)
  self.render_select(r)
  r.finish()
}

///|
fn Select::render_select(self : Select, r : Render) -> Unit raise DbError {
  match (self.limit_n, self.offset_n) {
    (Some(n), _) if n < 0 => raise DbError::Invalid("LIMIT must be nonnegative")
    (_, Some(n)) if n < 0 =>
      raise DbError::Invalid("OFFSET must be nonnegative")
    (None, Some(_)) =>
      // SQLite and MySQL reject OFFSET without LIMIT; require the caller to
      // state a bound rather than emit a statement that fails at the server.
      raise DbError::Invalid("OFFSET requires LIMIT")
    _ => ()
  }
  let output_order = self.resolve_output_order()
  self.render_rows(r)
  self.render_order(r, output_order)
  match self.limit_n {
    Some(n) => {
      r.write(" LIMIT ")
      r.write(n.to_string())
    }
    None => ()
  }
  match self.offset_n {
    Some(n) => {
      r.write(" OFFSET ")
      r.write(n.to_string())
    }
    None => ()
  }
}

///|
/// Count matching joined rows without ordering or pagination. A grouped select
/// counts groups after HAVING, a distinct select counts unique projected rows
/// including NULL, and ordinary counts ignore the projection.
pub fn Select::to_count_sql(
  self : Select,
  style~ : Placeholder = Question,
) -> Sql raise DbError {
  ignore(self.resolve_output_order())
  let r = Render::new(style)
  r.write("SELECT COUNT(*) AS n FROM ")
  // Keep HAVING on the validated path even if group_by was omitted.
  if self.distinct_rows ||
    self.grouping is Some(_) ||
    !self.having_terms.is_empty() {
    // Count the unpaged result, not the source records. COUNT(DISTINCT col)
    // would omit NULL and cannot count arbitrary tuples.
    r.write("(")
    self.render_rows(r)
    r.write(
      if self.distinct_rows {
        ") AS distinct_rows"
      } else {
        ") AS grouped_rows"
      },
    )
  } else {
    // Ordinary counts omit the projection but still reject malformed aliases.
    if self.aliased_columns is Some(fields) {
      check_projection_aliases(fields, style)
    }
    self.render_source(r)
  }
  r.finish()
}

///|
/// INSERT columns and UPDATE targets are bare names, not expressions.
/// Unquoted SQL names that differ only in ASCII case address the same column.
fn check_write_target(
  name : String,
  seen : Map[String, Unit],
) -> Unit raise DbError {
  check_column_name(name)
  let key = name.to_lower()
  guard !seen.contains(key) else {
    raise DbError::Invalid("duplicate write column: " + name)
  }
  seen.set(key, ())
}

///|
/// An INSERT builder. All rows share the same columns.
pub struct Insert {
  table : String
  columns : Array[String]
  rows : Array[Array[Value]]
  returning : Array[String]
  use_default_values : Bool
}

///|
pub fn Insert::new(table : String) -> Insert {
  { table, columns: [], rows: [], returning: [], use_default_values: false, }
}

///|
/// Set the column list and one row, copying both input arrays.
pub fn Insert::set(
  self : Insert,
  columns : Array[String],
  values : Array[Value],
) -> Insert {
  { ..self, columns: columns.copy(), rows: [values.copy()], }
}

///|
/// Copy and append a row; its length must match the column list.
pub fn Insert::row(self : Insert, values : Array[Value]) -> Insert {
  { ..self, rows: append(self.rows, values.copy()), }
}

///|
/// Return `column` from the inserted row (SQLite 3.35+ and PostgreSQL).
///
/// A shorthand for `returning_columns([column])`.
pub fn Insert::returning(self : Insert, column : String) -> Insert {
  self.returning_columns([column])
}

///|
/// Return these columns from the inserted row, replacing any earlier list.
///
/// The list is copied; an empty list renders no `RETURNING` clause.
pub fn Insert::returning_columns(
  self : Insert,
  columns : Array[String],
) -> Insert {
  { ..self, returning: columns.copy(), }
}

///|
/// Insert a row whose every column takes its server-side default.
///
/// `INSERT INTO t DEFAULT VALUES` names no column, so a table whose columns
/// are all generated by the server can be written from the builder at all.
/// It cannot be combined with `set` or `row`.
pub fn Insert::default_values(self : Insert) -> Insert {
  { ..self, use_default_values: true, }
}

///|
pub fn Insert::to_sql(
  self : Insert,
  style~ : Placeholder = Question,
) -> Sql raise DbError {
  self.render_insert(style)
}

///|
/// An UPDATE builder.
pub struct Update {
  table : String
  sets : Array[(String, Value)]
  conditions : Array[Condition]
  priv returned : Array[String]
}

///|
pub fn Update::new(table : String) -> Update {
  { table, sets: [], conditions: [], returned: [], }
}

///|
pub fn Update::set(self : Update, column : String, value : Value) -> Update {
  { ..self, sets: append(self.sets, (column, value)), }
}

///|
pub fn Update::where_eq(
  self : Update,
  column : String,
  value : Value,
) -> Update {
  self.where_pred(Eq(column, value))
}

///|
/// Add a write-side predicate. Conditions combine with `AND`.
pub fn Update::where_pred(self : Update, predicate : Predicate) -> Update {
  {
    ..self,
    conditions: append(self.conditions, predicate_to_condition(predicate)),
  }
}

///|
pub fn Update::to_sql(
  self : Update,
  style~ : Placeholder = Question,
) -> Sql raise DbError {
  self.render_update(style, sqlite_abort=false)
}

///|
fn Update::render_update(
  self : Update,
  style : Placeholder,
  sqlite_abort~ : Bool,
) -> Sql raise DbError {
  if self.sets.length() == 0 {
    raise DbError::Invalid("update has no assignments")
  }
  let r = Render::new(style)
  check_identifier(self.table)
  r.write(if sqlite_abort { "UPDATE OR ABORT " } else { "UPDATE " })
  r.write(self.table)
  r.write(" SET ")
  let seen = Map([])
  for i in 0..<self.sets.length() {
    if i > 0 {
      r.write(", ")
    }
    check_write_target(self.sets[i].0, seen)
    r.write(self.sets[i].0)
    r.write(" = ")
    r.param(self.sets[i].1)
  }
  r.conditions(self.conditions)
  r.returning(self.returned)
  r.finish()
}

///|
/// A DELETE builder.
pub struct Delete {
  table : String
  conditions : Array[Condition]
  priv returned : Array[String]
}

///|
pub fn Delete::new(table : String) -> Delete {
  { table, conditions: [], returned: [], }
}

///|
pub fn Delete::where_eq(
  self : Delete,
  column : String,
  value : Value,
) -> Delete {
  self.where_pred(Eq(column, value))
}

///|
/// Add a write-side predicate. Conditions combine with `AND`.
pub fn Delete::where_pred(self : Delete, predicate : Predicate) -> Delete {
  {
    ..self,
    conditions: append(self.conditions, predicate_to_condition(predicate)),
  }
}

///|
pub fn Delete::to_sql(
  self : Delete,
  style~ : Placeholder = Question,
) -> Sql raise DbError {
  let r = Render::new(style)
  check_identifier(self.table)
  r.write("DELETE FROM ")
  r.write(self.table)
  r.conditions(self.conditions)
  r.returning(self.returned)
  r.finish()
}

///|
test "select renders parameters, not values" {
  let sql = Select::new("users")
    .columns(["id", "name"])
    .where_eq("id", Integer(7L))
    .where_like("name", Text("a'b"))
    .order_by("id", Desc)
    .limit(10)
    .offset(20)
    .to_sql() catch {
      _ => fail("render")
    }
  assert_eq(
    sql.text,
    "SELECT id, name FROM users WHERE id = ? AND name LIKE ? ORDER BY id DESC LIMIT 10 OFFSET 20",
  )
  assert_eq(sql.params, [Integer(7L), Text("a'b")])
}

///|
test "the dollar style numbers placeholders" {
  let sql = Select::new("t")
    .where_eq("a", Integer(1L))
    .where_eq("b", Integer(2L))
    .to_sql(style=Dollar) catch {
      _ => fail("render")
    }
  assert_eq(sql.text, "SELECT * FROM t WHERE a = $1 AND b = $2")
}

///|
test "an identifier that is not plain SQL is refused" {
  let refused = try {
    let _ = Select::new("users; DROP TABLE users").to_sql()
    false
  } catch {
    DbError::Invalid(_) => true
    _ => false
  }
  assert_true(refused)
}

///|
test "insert renders multiple rows and returning" {
  let sql = Insert::new("users")
    .set(["name"], [Text("ada")])
    .row([Text("alan")])
    .returning("id")
    .to_sql() catch {
      _ => fail("render")
    }
  assert_eq(sql.text, "INSERT INTO users (name) VALUES (?), (?) RETURNING id")
  assert_eq(sql.params, [Text("ada"), Text("alan")])
}

///|
test "update and delete render their predicates" {
  let up = Update::new("users")
    .set("name", Text("x"))
    .where_eq("id", Integer(1L))
    .to_sql() catch {
      _ => fail("update")
    }
  assert_eq(up.text, "UPDATE users SET name = ? WHERE id = ?")
  let del = Delete::new("users").where_eq("id", Integer(1L)).to_sql() catch {
      _ => fail("delete")
    }
  assert_eq(del.text, "DELETE FROM users WHERE id = ?")
}
