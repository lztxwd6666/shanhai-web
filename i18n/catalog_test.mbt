///|
/// Blackbox tests for catalog construction, negotiation, and message lookup.

///|
fn cat(
  default : String,
  locales : Array[(String, Array[(String, String)])],
) -> Catalog {
  Catalog::new(default~, locales~) catch {
    _ => abort("catalog construction failed")
  }
}

///|
fn tag(text : String) -> LanguageTag {
  match LanguageTag::parse(text) {
    Some(tag) => tag
    None => abort("invalid tag in test: " + text)
  }
}

///|
fn new_invalid(
  default : String,
  locales : Array[(String, Array[(String, String)])],
) -> String? {
  let _ = Catalog::new(default~, locales~) catch {
    I18nError::InvalidLanguageTag(text) => return Some(text)
    _ => return None
  }
  None
}

///|
fn new_missing(
  default : String,
  locales : Array[(String, Array[(String, String)])],
) -> String? {
  let _ = Catalog::new(default~, locales~) catch {
    I18nError::MissingDefault(text) => return Some(text)
    _ => return None
  }
  None
}

///|
fn new_duplicate(
  locales : Array[(String, Array[(String, String)])],
) -> (String, String)? {
  let _ = Catalog::new(default="en", locales~) catch {
    I18nError::DuplicateMessage(locale~, key~) => return Some((locale, key))
    _ => return None
  }
  None
}

///|
test "negotiation prefers the highest weight over catalog order" {
  let catalog = cat("en", [("en", []), ("zh", [])])
  assert_eq(catalog.negotiate("zh;q=0.4, en;q=0.8").text(), "en")
  assert_eq(catalog.negotiate("zh;q=0.9, en;q=0.8").text(), "zh")
}

///|
test "q=0 is skipped" {
  let catalog = cat("en", [("en", []), ("de", [])])
  assert_eq(catalog.negotiate("en;q=0, de;q=0.1").text(), "de")
  assert_eq(catalog.negotiate("en;q=0, de;q=0").text(), "en")
  assert_eq(catalog.negotiate("en;q=2, de").text(), "de")
}

///|
test "a malformed weight drops only its range" {
  let catalog = cat("en", [("en", []), ("de", [])])
  assert_eq(catalog.negotiate("en;q=bogus, de").text(), "de")
}

///|
test "a base range matches a regional locale" {
  let catalog = cat("en-gb", [("en-gb", [])])
  assert_eq(catalog.negotiate("en").text(), "en-gb")
}

///|
test "a regional range falls back through its base" {
  let catalog = cat("en", [("en", [])])
  assert_eq(catalog.negotiate("en-GB").text(), "en")
}

///|
test "an exact match beats a broader catalog entry" {
  let first = cat("en", [("en", []), ("en-gb", [])])
  assert_eq(first.negotiate("en-GB").text(), "en-gb")
  let second = cat("en", [("en-gb", []), ("en", [])])
  assert_eq(second.negotiate("en-GB").text(), "en-gb")
}

///|
test "a different language does not match" {
  let catalog = cat("en-US", [("en-us", [])])
  assert_eq(catalog.negotiate("en-GB").text(), "en-us")
}

///|
test "a regional range falls back to its base even when the default differs" {
  let catalog = cat("fr", [("fr", []), ("en", [])])
  assert_eq(catalog.negotiate("en-GB").text(), "en")
}

///|
test "a base range matches a regional locale even when the default differs" {
  let catalog = cat("fr", [("fr", []), ("en-gb", [])])
  assert_eq(catalog.negotiate("en").text(), "en-gb")
}

///|
test "a q=0 base range refuses a more specific locale" {
  let catalog = cat("fr", [("fr", []), ("en-gb", [])])
  assert_eq(catalog.negotiate("en;q=0, en-GB;q=0.5").text(), "fr")
}

///|
test "a q=0 regional range does not refuse its base" {
  let catalog = cat("fr", [("fr", []), ("en", [])])
  assert_eq(catalog.negotiate("en-GB;q=0, en;q=0.5").text(), "en")
}

///|
test "a wildcard prefers the default, then the first unclaimed locale" {
  let catalog = cat("ja", [("ja", []), ("en", []), ("de", [])])
  assert_eq(catalog.negotiate("*").text(), "ja")
  assert_eq(catalog.negotiate("ja;q=0, *;q=0.5").text(), "en")
}

///|
test "a wildcard with every locale claimed selects nothing" {
  let catalog = cat("en", [("en", []), ("de", [])])
  // `en` claims `en` and `de` claims `de`, so the wildcard has no candidates
  // and the next range (`de`, weight 200) picks the result.
  assert_eq(catalog.negotiate("en;q=0.1, de;q=0.2, *;q=0.9").text(), "de")
  assert_eq(catalog.negotiate("en;q=0.1, *;q=0.9").text(), "de")
}

///|
test "a zero-weight wildcard refuses nothing concrete" {
  let catalog = cat("ja", [("ja", []), ("en", [])])
  assert_eq(catalog.negotiate("*;q=0, en;q=0.5").text(), "en")
  assert_eq(catalog.negotiate("*;q=0").text(), "ja")
}

///|
test "a wildcard does not offer tags claimed by a more specific range" {
  let catalog = cat("fr", [("fr", []), ("en", []), ("en-gb", [])])
  assert_eq(catalog.negotiate("en-GB;q=0.9, *;q=0.5").text(), "en-gb")
  assert_eq(catalog.negotiate("en;q=0.9, *;q=0.5").text(), "en")
  // A `q=0` range refuses but does not claim, so `en` stays a candidate.
  let simple = cat("en", [("en", []), ("de", [])])
  assert_eq(simple.negotiate("en-GB;q=0, *;q=0.5").text(), "en")
}

///|
test "all refused falls back to the default" {
  let catalog = cat("en", [("en", [])])
  assert_eq(catalog.negotiate("en;q=0").text(), "en")
}

///|
test "empty or garbage header yields the default" {
  let catalog = cat("en", [("en", []), ("zh", [])])
  assert_eq(catalog.negotiate("").text(), "en")
  assert_eq(catalog.negotiate("  , ,").text(), "en")
  assert_eq(catalog.negotiate("en;q=2, ???").text(), "en")
}

///|
test "new rejects an invalid locale tag" {
  assert_eq(new_invalid("en", [("en US", [])]), Some("en US"))
}

///|
test "new rejects an invalid default tag" {
  assert_eq(new_invalid("en US", [("en", [])]), Some("en US"))
}

///|
test "new rejects a default that is not among the locales" {
  assert_eq(new_missing("fr", [("en", [])]), Some("fr"))
  assert_eq(new_missing("fr", []), Some("fr"))
}

///|
test "new rejects a duplicate message key" {
  assert_eq(
    new_duplicate([("en", [("a", "A"), ("a", "B")])]),
    Some(("en", "a")),
  )
  assert_eq(
    new_duplicate([("en", [("a", "A")]), ("en", [("a", "B")])]),
    Some(("en", "a")),
  )
}

///|
test "repeated blocks for one locale append without duplicating the locale" {
  let catalog = cat("en", [("en", [("a", "A")]), ("en", [("b", "B")])])
  assert_eq(catalog.locales().length(), 1)
  assert_eq(catalog.message(tag("en"), "a"), Some("A"))
  assert_eq(catalog.message(tag("en"), "b"), Some("B"))
}

///|
test "a missing key returns None, not the key" {
  let catalog = cat("en", [("en", [("ok", "OK")])])
  assert_eq(catalog.message(tag("en"), "missing"), None)
}

///|
test "message falls back down the tag chain then to default" {
  let catalog = cat("en", [
    ("en", [("ok", "OK")]),
    ("zh-hant", [("greet", "你好")]),
    ("zh-hant-tw", [("bye", "再見")]),
  ])
  assert_eq(catalog.message(tag("zh-hant-tw"), "bye"), Some("再見"))
  assert_eq(catalog.message(tag("zh-hant-tw"), "greet"), Some("你好"))
  assert_eq(catalog.message(tag("zh-hant-tw"), "ok"), Some("OK"))
  assert_eq(catalog.message(tag("zh-hant-tw"), "missing"), None)
  assert_eq(catalog.default_locale().text(), "en")
}

///|
test "the default tag is truncated for messages like any locale chain" {
  let regional = cat("en-US", [("en-US", []), ("en", [("k", "V")])])
  assert_eq(regional.message(tag("en-US"), "k"), Some("V"))
  let script = cat("zh-hant", [("zh-hant", []), ("zh", [("k", "v")])])
  assert_eq(script.message(tag("zh-hant"), "k"), Some("v"))
}

///|
test "locales is a copy in construction order" {
  let catalog = cat("en", [("en", []), ("fr", []), ("de", [])])
  let locales = catalog.locales()
  assert_eq(locales.length(), 3)
  assert_eq(locales[0].text(), "en")
  assert_eq(locales[1].text(), "fr")
  assert_eq(locales[2].text(), "de")
  locales.clear()
  assert_eq(catalog.locales().length(), 3)
}

///|
test "regional negotiation skips an orphaned extension prefix on fallback" {
  let catalog = cat("en", [
    ("en", []),
    ("de", []),
    ("de-DE", []),
    ("de-DE-u", []),
  ])
  assert_eq(catalog.negotiate("de-DE-u-co-phonebk, en;q=0.5").text(), "de-de")
  assert_eq(catalog.negotiate("de-DE-u").text(), "de-de-u")
}

///|
test "message fallback skips an orphaned private-use prefix" {
  let catalog = cat("en", [
    ("en", [("greeting", "Hello")]),
    ("en-GB", [("greeting", "Good morning"), ("close", "Close")]),
    ("en-GB-x", [("close", "Dismiss")]),
    ("en-GB-x-shop", [("greeting", "Welcome to the shop")]),
  ])
  let locale = tag("en-GB-x-shop-tablet")
  assert_eq(catalog.message(locale, "greeting"), Some("Welcome to the shop"))
  assert_eq(catalog.message(locale, "close"), Some("Close"))
  assert_eq(catalog.message(tag("en-GB-x"), "close"), Some("Dismiss"))
}

///|
test "a fallback translation can report the language of its message" {
  let catalog = cat("en-US", [
    ("en-US", []),
    ("en", [("hours", "Opening hours"), ("ok", "OK")]),
    ("fr", [("ok", "OK")]),
    ("fr-CA", [("greeting", "Allô"), ("empty", "")]),
  ])
  let requested = catalog.negotiate("fr-CA")
  assert_eq(
    catalog.message_with_locale(requested, "greeting"),
    Some(("Allô", tag("fr-CA"))),
  )
  assert_eq(
    catalog.message_with_locale(requested, "ok"),
    Some(("OK", tag("fr"))),
  )
  assert_eq(
    catalog.message_with_locale(tag("en-US"), "ok"),
    Some(("OK", tag("en"))),
  )
  assert_eq(
    catalog.message_with_locale(requested, "hours"),
    Some(("Opening hours", tag("en"))),
  )
  assert_eq(catalog.message_with_locale(requested, "missing"), None)
  assert_eq(catalog.default_locale().text(), "en-us")
  assert_eq(catalog.message(requested, "greeting"), Some("Allô"))
  assert_eq(catalog.message(requested, "ok"), Some("OK"))
  assert_eq(catalog.message(requested, "hours"), Some("Opening hours"))
  assert_eq(catalog.message(requested, "missing"), None)
  assert_eq(catalog.message(requested, "empty"), Some(""))
  assert_eq(
    catalog.message_with_locale(requested, "empty"),
    Some(("", tag("fr-CA"))),
  )
}

///|
test "a configured desktop locale can select its catalog translation" {
  let catalog = cat("en", [
    ("en", [("greeting", "Hello")]),
    ("fr-CA", [("greeting", "Bonjour")]),
  ])
  let locale = LanguageTag::from_posix_locale("fr_CA.UTF-8").unwrap()
  assert_eq(catalog.message(locale, "greeting"), Some("Bonjour"))
}
