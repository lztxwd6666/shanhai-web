///|
/// Why a candidate cannot be appended to a reviewed release plan.
pub suberror MigrationAppendError {
  InvalidBaselineOrder(Int64)
  MissingBaselineVersion(Int64)
  InsertedBeforeBaseline(version~ : Int64, before~ : Int64)
  ChangedBaselineSql(Int64)
}

///|
/// Compare a candidate migration plan to a previously saved manifest.
/// Return only the steps appended after the baseline, in version order.
///
/// The baseline must be sorted with distinct versions, as produced by
/// migration_manifest. Missing, inserted, or SQL-edited earlier steps are
/// rejected. Labels may change because the ledger verifies only SQL.
/// This is an opt-in release policy, not evidence of applied migrations;
/// no connection is opened and no SQL is run.
pub fn migration_append_preflight(
  baseline : ArrayView[MigrationManifestEntry],
  proposed : Array[Migration],
) -> Array[MigrationManifestEntry] raise {
  for i in 1..<baseline.length() {
    guard baseline[i - 1].version < baseline[i].version else {
      raise InvalidBaselineOrder(baseline[i].version)
    }
  }
  let next = migration_manifest(proposed)
  for i, previous in baseline {
    guard next.get(i) is Some(step) else {
      raise MissingBaselineVersion(previous.version)
    }
    if step.version < previous.version {
      raise InsertedBeforeBaseline(
        version=step.version,
        before=previous.version,
      )
    }
    if step.version > previous.version {
      raise MissingBaselineVersion(previous.version)
    }
    guard step.checksum == previous.checksum else {
      raise ChangedBaselineSql(previous.version)
    }
  }
  next[baseline.length():].to_owned()
}
