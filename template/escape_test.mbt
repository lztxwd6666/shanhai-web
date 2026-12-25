///|
/// Blackbox tests for the context escapers and the additive `Template` API.
///
/// Every hostile input here is a string that became executable — or changed
/// structure — when the corresponding escaper was removed or weakened. Each
/// assertion is byte-exact, so a regression changes a test, not just a shape.

///|
test "escape_html keeps the 5-character rule" {
  assert_eq(
    @template.escape_html("<a href=\"x\">&'</a>"),
    "&lt;a href=&quot;x&quot;&gt;&amp;&#39;&lt;/a&gt;",
  )
}

///|
test "escape dispatches every context" {
  assert_eq(@template.escape(@template.Context::Html, "<"), "&lt;")
  assert_eq(
    @template.escape(@template.Context::UnquotedAttribute, "a b"),
    "a&#32;b",
  )
  assert_eq(@template.escape(@template.Context::Url, "a b"), "a%20b")
  assert_eq(@template.escape(@template.Context::JavaScript, "<"), "\\u003C")
  assert_eq(@template.escape(@template.Context::Css, "<"), "\\3c ")
}

///|
test "unquoted attribute: a space cannot start a new attribute" {
  // Without the space escape this renders href=x onmouseover=… as two
  // attributes, and the handler runs.
  assert_eq(
    @template.escape_unquoted_attribute("x onmouseover=alert(1)"),
    "x&#32;onmouseover&#61;alert(1)",
  )
}

///|
test "unquoted attribute: tab, LF, CR, FF, = and backtick are neutralized" {
  assert_eq(
    @template.escape_unquoted_attribute("a\tb\nc\rd\u{c}e=f`g"),
    "a&#9;b&#10;c&#13;d&#12;e&#61;f&#96;g",
  )
}

///|
test "unquoted attribute: markup and quotes are still escaped" {
  assert_eq(
    @template.escape_unquoted_attribute("\" onload=x=\""),
    "&quot;&#32;onload&#61;x&#61;&quot;",
  )
  assert_eq(@template.escape_unquoted_attribute("<script>"), "&lt;script&gt;")
}

///|
test "url: a value cannot add a query parameter" {
  assert_eq(@template.escape_url("a b&c=d"), "a%20b%26c%3Dd")
}

///|
test "url: path, fragment and colon are encoded, so a value cannot leave its slot" {
  assert_eq(@template.escape_url("../../admin#x:1"), "..%2F..%2Fadmin%23x%3A1")
  assert_eq(
    @template.escape_url("javascript:alert(1)"),
    "javascript%3Aalert%281%29",
  )
}

///|
test "url: plus is encoded, never a space" {
  assert_eq(@template.escape_url("a+b"), "a%2Bb")
}

///|
test "safe_url_href blocks script schemes" {
  for
    hostile in [
      "javascript:alert(1)", "JAVASCRIPT:alert(1)", "  javascript:alert(1)  ", "java\tscript:alert(1)",
      "java\nscript:alert(1)", "java\rscript:alert(1)", "data:text/html,<script>alert(1)</script>",
      "vbscript:msgbox(1)",
    ] {
    let blocked = try {
      ignore(@template.safe_url_href(hostile))
      false
    } catch {
      @template.InvalidUrl::InvalidScheme(_) => true
      _ => fail("wrong error for " + hostile)
    }
    assert_true(blocked)
  }
}

///|
test "safe_url_href allows an allowlisted absolute URL" {
  assert_eq(
    @template.safe_url_href("https://example.com/a b?x=1&y=<z>"),
    "https://example.com/a%20b?x=1&y=%3Cz%3E",
  )
  assert_eq(
    @template.safe_url_href("MAILTO:ada@example.com"),
    "MAILTO:ada@example.com",
  )
}

///|
test "safe_url_href encodes a relative URL and rejects an empty one" {
  assert_eq(@template.safe_url_href("/search?q=a b&n=2"), "/search?q=a%20b&n=2")
  assert_eq(
    @template.safe_url_href("//cdn.example.com/x.js"),
    "//cdn.example.com/x.js",
  )
  let empty = try {
    ignore(@template.safe_url_href("   "))
    false
  } catch {
    @template.InvalidUrl::Empty => true
    _ => fail("wrong error")
  }
  assert_true(empty)
}

///|
test "is_safe_url_scheme is case-insensitive and closed" {
  assert_true(@template.is_safe_url_scheme("HTTP"))
  assert_true(@template.is_safe_url_scheme("https"))
  assert_false(@template.is_safe_url_scheme("javascript"))
  assert_false(@template.is_safe_url_scheme("data"))
  assert_false(@template.is_safe_url_scheme("file"))
  assert_false(@template.is_safe_url_scheme(""))
}

///|
test "js: a script close tag cannot end the element" {
  // Without escaping </script, the browser closes the element and parses the
  // rest as HTML: a plain XSS in a JSON-in-script payload.
  assert_eq(
    @template.escape_js_string("</script><script>alert(1)</script>"),
    "\\u003C\\u002Fscript\\u003E\\u003Cscript\\u003Ealert(1)\\u003C\\u002Fscript\\u003E",
  )
}

///|
test "js: quotes, backslash, ampersand and CR are escaped" {
  assert_eq(@template.escape_js_string("\""), "\\u0022")
  assert_eq(@template.escape_js_string("'"), "\\u0027")
  assert_eq(@template.escape_js_string("\\"), "\\\\")
  assert_eq(@template.escape_js_string("&"), "\\u0026")
  assert_eq(@template.escape_js_string("a\r\nb\tc"), "a\\r\\nb\\tc")
}

///|
test "js: U+2028 and U+2029 cannot break a line" {
  assert_eq(
    @template.escape_js_string("x\u{2028}y\u{2029}z"),
    "x\\u2028y\\u2029z",
  )
}

///|
test "js: non-ASCII is escaped and an astral scalar becomes a surrogate pair" {
  assert_eq(@template.escape_js_string("é"), "\\u00E9")
  assert_eq(@template.escape_js_string("😀"), "\\uD83D\\uDE00")
}

///|
test "js: NUL and DEL become \\uXXXX" {
  assert_eq(@template.escape_js_string("\u{0}\u{7f}"), "\\u0000\\u007F")
}

///|
test "css: quotes and url delimiters cannot break out" {
  assert_eq(
    @template.escape_css("\"x');background:url(//evil"),
    "\\22 x\\27 \\29 \\3b background\\3a url\\28 //evil",
  )
}

///|
test "css: backslash, angle bracket and newline are escaped" {
  assert_eq(@template.escape_css("a\\b<c\r\nd"), "a\\5c b\\3c c\\d \\a d")
}

///|
test "css: a control and a non-ASCII scalar become hex escapes" {
  assert_eq(@template.escape_css("\u{1}é"), "\\1 \\e9 ")
}

///|
test "ValueIn renders per context while Value stays Html" {
  let t = @template.Template::new([
    @template.Piece::Text("<script>let s = \""),
    @template.Piece::ValueIn(@template.Context::JavaScript, "</script>"),
    @template.Piece::Text("\";</script>"),
  ])
  assert_eq(
    t.render(),
    "<script>let s = \"\\u003C\\u002Fscript\\u003E\";</script>",
  )
}

///|
test "a template with only 1.x pieces renders byte-identically" {
  let t = @template.Template::new([
    @template.Piece::Text("<p>"),
    @template.Piece::Value("\" onload=alert(1) x=\""),
    @template.Piece::Text("</p>"),
  ])
  assert_eq(t.render(), "<p>&quot; onload=alert(1) x=&quot;</p>")
}

///|
test "Trusted is the only raw path and emits bytes as written" {
  let t = @template.Template::new([@template.Piece::Trusted("<b>x</b>")])
  assert_eq(t.render(), "<b>x</b>")
}

///|
test "safe_url_href refuses character references in the scheme region" {
  // A browser decodes `&#58;` / `&colon;` / `&Tab;` inside an attribute value
  // before parsing the URL, so a raw-text scheme check must refuse any raw `&`
  // before the first colon.
  for
    hostile in [
      "javascript&#58;alert(1)", "javascript&#x3A;alert(1)", "javascript&colon;alert(1)",
      "java&Tab;script:alert(1)", "&#106;avascript:alert(1)", "java\u{0}script:alert(1)",
      "javascript\u{1}:alert(1)",
    ] {
    let blocked = try {
      ignore(@template.safe_url_href(hostile))
      false
    } catch {
      @template.InvalidUrl::InvalidScheme(_) => true
      _ => fail("wrong error for " + hostile)
    }
    assert_true(blocked)
  }
}

///|
test "safe_url_href keeps a query-string ampersand" {
  assert_eq(@template.safe_url_href("/search?q=a&n=2"), "/search?q=a&n=2")
}

///|
test "safe_url_href preserves serialized URL escapes without changing component escaping" {
  let href = "/catalog/shelves/new%20books/%c3%a9t%C3%A9/Volume%201?label=100%25&copy"
  assert_eq(@template.safe_url_href(href), href)
  assert_eq(
    @template.safe_url_href("https://example.com/items?title=Caf%C3%A9"),
    "https://example.com/items?title=Caf%C3%A9",
  )
  assert_eq(
    @template.safe_url_href("catalog%20notes?edition=summer%20guide"),
    "catalog%20notes?edition=summer%20guide",
  )
  assert_eq(
    @template.safe_url_href("/search?q=100%&a=%2&b=%xz"),
    "/search?q=100%25&a=%252&b=%25xz",
  )
  assert_eq(
    @template.safe_url_href("/search?q=tea%26coffee%3F%23&edition=summer"),
    "/search?q=tea%26coffee%3F%23&edition=summer",
  )
  assert_eq(@template.escape_url("100%25"), "100%2525")
}
