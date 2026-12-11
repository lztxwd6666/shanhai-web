///|
/// Catalog construction errors.
///
/// These are startup failures, not request failures: they mean the application
/// passed a tag or a message table that could never work, and failing at
/// construction is the only chance to report it.
#derive(Debug, Eq)
pub(all) suberror I18nError {
  /// A language tag failed `LanguageTag::parse`; carries the trimmed input.
  InvalidLanguageTag(String)
  /// The default locale does not appear among the message blocks.
  MissingDefault(String)
  /// Two blocks for one locale define the same key.
  DuplicateMessage(locale~ : String, key~ : String)
}
