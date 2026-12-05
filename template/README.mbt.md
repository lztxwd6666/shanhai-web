# shanhai/template

HTML rendering that escapes by default.

```moonbit nocheck
let page = Template::new([
  Piece::Text("<h1>"),
  Piece::Value(user_name),
  Piece::Text("</h1>"),
])
page.render()
```

`Value` is escaped; `Trusted` is rendered as-is and must be named explicitly, so
the unsafe path is visible in the source.

This is not a template language. MoonBit has no macros, so a template language
would be interpreted at run time; that is a separate project. `Template` covers
the common case: a page assembled from literal markup and values.
