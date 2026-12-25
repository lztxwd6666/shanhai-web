# Exact scalar types — design note (T05)

Status: **proposal only; not implemented.** `@db.Value` still has five
variants, and Decimal, exact date/time and JSON scalar types are not provided.
This note records the compatibility decision and acceptance bar before such work
starts; [DATABASE.md](DATABASE.md) and the package READMEs describe current
behavior.

## Problem

`@db.Value` is a public enum with five variants: `Null`, `Integer(Int64)`,
`Real(Double)`, `Text(String)`, `Blob(Bytes)`. PostgreSQL `numeric`,
`timestamp`, and `uuid` values, and MySQL `DECIMAL`/`DATETIME` values, arrive
as exact text in `Text`; only application code decides how to interpret and
format them. `Real` is IEEE-754 binary floating point, so passing a monetary
amount through it can change the value. There is no framework type that makes
"never pass through `Double`" checkable, and schema codegen cannot name an
exact decimal or timestamp type.

## Compatibility decision

**Keep `@db.Value` unchanged.** It is a `pub(all)` enum; adding variants is a
source-breaking change for exhaustive matches and would force every driver,
validator, and test to change at once. The recommended path is an additive,
explicit exact-value API:

- New wrapper types in `db` (working names): `Decimal`, `SqlDate`, `SqlTime`,
  `SqlTimestamp`, plus `JsonText` if a distinct JSON wrapper is approved.
  Each stores validated text (or a normalized fixed-point representation for
  `Decimal`) and never exposes a `Double` accessor.
- Explicit binding and decoding entry points (e.g. `bind_decimal`,
  `row_decimal`, or equivalent `Param`/`Column` handles) that convert between
  the wrapper and each backend's exact wire text. Existing `Value` APIs keep
  their current behavior.
- Typed table and schema-codegen support is opt-in: a generated model uses the
  exact wrapper for a column only after the driver reports the exact SQL type.
  Existing `Text` decoding for numeric/timestamp columns stays the default
  until an application opts in.

No arithmetic library is included. The types provide lossless parse,
validate, format, equality, and ordering where safe; money/rounding logic
remains application code or a separate library.

## Required semantics

| Type | Accepts | Rejects | Preservation |
|---|---|---|---|
| `Decimal` | optional sign, integer/fraction digits with at least one digit, optional exponent if approved; bounded length | empty, whitespace, `NaN`, `Inf`, leading garbage, locale commas | sign, scale, and all digits; never rounds or converts through `Double` |
| `SqlDate` | ISO-8601 `YYYY-MM-DD`, calendar-valid (2024-02-29 yes, 2025-02-29 no) | invalid month/day shapes | exact date |
| `SqlTime` | `HH:MM:SS[.fraction]` with bounded fractional digits | out-of-range hour/min/sec, malformed fractions | fractional digits |
| `SqlTimestamp` | ISO-8601 date + time with optional offset/`Z` | missing parts, invalid offsets, invalid calendar dates | exact text including microseconds and offset; no implicit timezone conversion |
| `Bool` | explicit boolean binding/decoding | ambiguous text | backend-specific canonical mapping documented per driver |
| `JsonText` (if approved) | validated JSON value text carried exactly | malformed JSON when validation is requested | exact text, no re-serialization |

Bounds: every input is length-bounded before parsing (for example 128 bytes for
`Decimal`, 64 for date/time/timestamp) and malformed input raises the driver's
typed value error rather than a panic.

## Backend mapping (acceptance target)

| Logical type | SQLite | PostgreSQL | MySQL/MariaDB |
|---|---|---|---|
| Decimal | `DECIMAL`/`NUMERIC` text storage; bind/decode exact text | `numeric` text OID; exact text, never `float8` | `DECIMAL` text protocol; exact text |
| Date/Time/Timestamp | text conventions; exact text | `date`, `time`, `timestamp`, `timestamptz` exact text; no client-side timezone shift | `DATE`, `TIME`, `DATETIME`, `TIMESTAMP` exact text |
| Bool | documented integer/text convention; no silent truthiness | `bool` text (`t`/`f` mapped by the driver) | documented `TINYINT(1)` convention |
| JSON | text | `json`/`jsonb` exact text (no canonical reserialize) | `JSON` exact text |

Every backend must reject invalid input before sending SQL, preserve `NULL` as
distinct from empty text, and round-trip values through a disposable live
server (PostgreSQL 16, MariaDB 10.11, SQLite 3.45) in both text and binary
paths where supported. Codegen must emit the exact wrapper, compile with
`moon check --target native --deny-warn`, remain `moon fmt` stable, and refuse
unsupported composite or generated columns as it does today.

## Rollout and open questions

1. Approve or revise the wrapper names, maximum lengths, and whether JSON gets
   a wrapper or stays documented `Text`.
2. Decide whether exact ordering/comparison is in scope for `Decimal` (string
   ordering is wrong; comparison needs scale-aware logic without arithmetic).
3. Implement driver binding/decoding and negative vectors first; then
   `schema_codegen` mappings; then typed-table/codegen integration and live
   three-backend round trips.
4. This work is additive to 1.x and does not change `@db.Value`, existing
   `Text` decoding, or the capability matrix until the opt-in path ships.
