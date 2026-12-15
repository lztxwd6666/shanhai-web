///|
/// Blackbox tests for `LanguageTag`: only its public methods are used, so
/// the internal representation stays free to change.

///|
fn valid_tag(text : String) -> LanguageTag raise {
  match LanguageTag::parse(text) {
    Some(tag) => tag
    None => fail("expected a valid tag: " + text)
  }
}

///|
test "parse normalizes case and surrounding whitespace" {
  assert_eq(valid_tag(" ZH-Hant-TW ").text(), "zh-hant-tw")
  assert_eq(valid_tag("en-US").text(), "en-us")
  assert_eq(valid_tag("sr-Latn-RS").text(), "sr-latn-rs")
}

///|
test "parse accepts script and region forms" {
  assert_eq(valid_tag("zh-hant").text(), "zh-hant")
  assert_eq(valid_tag("es-419").text(), "es-419")
  assert_eq(valid_tag("x-private").text(), "x-private")
}

///|
test "parse rejects an empty tag" {
  assert_eq(LanguageTag::parse(""), None)
  assert_eq(LanguageTag::parse("   "), None)
}

///|
test "parse rejects a subtag longer than eight bytes" {
  assert_eq(LanguageTag::parse("abcdefghi"), None)
  assert_eq(LanguageTag::parse("en-abcdefghi"), None)
}

///|
test "parse rejects a first subtag that is not alphabetic" {
  assert_eq(LanguageTag::parse("1en"), None)
  assert_eq(LanguageTag::parse("e1"), None)
}

///|
test "parse rejects non-ASCII input" {
  assert_eq(LanguageTag::parse("é"), None)
  assert_eq(LanguageTag::parse("en-é"), None)
}

///|
test "parse rejects an empty subtag" {
  assert_eq(LanguageTag::parse("en--US"), None)
  assert_eq(LanguageTag::parse("en_US"), None)
}

///|
test "parse rejects a leading or trailing hyphen" {
  assert_eq(LanguageTag::parse("-en"), None)
  assert_eq(LanguageTag::parse("en-"), None)
}

///|
test "the wildcard is not a language tag" {
  assert_eq(LanguageTag::parse("*"), None)
  assert_eq(LanguageTag::parse("en-*"), None)
}

///|
test "parse rejects input over 256 bytes" {
  let at_limit = "aa" + "-aa".repeat(84) // 254 bytes
  assert_eq(valid_tag(at_limit).text(), at_limit)
  let too_long = "aa" + "-aa".repeat(85) // 257 bytes
  assert_eq(LanguageTag::parse(too_long), None)
}

///|
test "configured locale names convert explicitly without changing HTTP tag parsing" {
  for
    (configured, tag_text) in [
      ("fr_CA.UTF-8", "fr-ca"),
      ("pt_BR", "pt-br"),
      ("ja_JP.eucJP", "ja-jp"),
      ("de", "de"),
    ] {
    assert_eq(
      LanguageTag::from_posix_locale(configured).map(tag => tag.text()),
      Some(tag_text),
    )
  }
  assert_eq(LanguageTag::parse("fr_CA.UTF-8"), None)
}

///|
test "generic locales and system-specific modifiers do not choose a language" {
  for configured in ["C", "C.UTF-8", "POSIX", "sr_RS@latin"] {
    assert_eq(LanguageTag::from_posix_locale(configured), None)
  }
}
