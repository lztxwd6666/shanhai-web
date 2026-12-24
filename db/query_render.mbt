///|
/// Placeholder syntax is not a dialect: MySQL and SQLite share Question.
/// Only execution through the SQLite typed tables opts into strict names.
priv enum RenderMode {
  Shared(Placeholder)
  SqliteTable
}

///|
fn RenderMode::placeholder(self : RenderMode) -> Placeholder {
  match self {
    Shared(style) => style
    SqliteTable => Question
  }
}

///|
/// Rendering state: the statement text, the parameters, and the next
/// placeholder number.
priv struct Render {
  out : @buffer.Buffer
  params : Array[Value]
  style : Placeholder
  sqlite_names : Bool
  mut index : Int32
  mut filter_terms_left : Int32
}

///|
fn Render::new(mode : RenderMode) -> Render {
  {
    out: @buffer.Buffer(),
    params: [],
    style: mode.placeholder(),
    sqlite_names: mode is SqliteTable,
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
/// Emit a previously validated identifier, never SQL syntax, a literal or a
/// placeholder. Each ASCII segment excludes brackets. SQLite bracket quoting
/// refuses unknown columns even when double-quoted string literals are enabled.
fn Render::name(self : Render, name : String) -> Unit {
  if !self.sqlite_names {
    self.write(name)
    return
  }
  write_sqlite_name(self.out, name)
}

///|
fn write_sqlite_name(out : @buffer.Buffer, name : String) -> Unit {
  out.write_string_utf8("[")
  let mut first = true
  for segment in name.split(".") {
    if !first {
      out.write_string_utf8("].[")
    }
    out.write_string_utf8(segment)
    first = false
  }
  out.write_string_utf8("]")
}

///|
fn Render::names(self : Render, names : Array[String]) -> Unit {
  for i, name in names {
    if i > 0 {
      self.write(", ")
    }
    self.name(name)
  }
}
