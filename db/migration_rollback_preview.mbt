///|
/// A rollback preview cannot trust the supplied migration history.
pub suberror MigrationRollbackPreviewError {
  UnconfirmedHistory(version~ : Int64, state~ : MigrationState)
}

///|
/// List verified applied versions above the inclusive retention cutoff,
/// newest version first, using an existing ascending ledger snapshot.
/// Rows contain version, name, and the checksum recorded by the runner.
///
/// Pending steps are ignored. Changed, unverified, or unknown applied history
/// blocks the preview, including versions at or below the cutoff. Version order
/// does not prove application order. This emits no SQL, cannot undo migrations,
/// and does not establish that a rollback is possible.
pub fn migration_rollback_preview(
  migrations : Array[Migration],
  ledger : Array[Row],
  keep_through~ : Int64,
) -> Array[MigrationStatus] raise {
  let report = MigrationStatus::from_rows(order(migrations), ledger)
  let candidates = []
  for i = report.length() - 1; i >= 0; i = i - 1 {
    let entry = report[i]
    match entry.state {
      Pending => ()
      Verified => if entry.version > keep_through { candidates.push(entry) }
      state => raise UnconfirmedHistory(version=entry.version, state~)
    }
  }
  candidates
}
