///|
/// Why a migration history cannot be used as a verified release prefix.
pub suberror MigrationForwardPreviewError {
  UntrustedLedgerVersion(version~ : Int64, state~ : MigrationState)
  AppliedAfterPending(version~ : Int64, first_pending~ : Int64)
  InvalidReportOrder(Int64)
}

///|
/// List pending versions in ascending order only if the ledger is a verified
/// prefix of the supplied plan. Numeric version gaps are fine; an applied
/// step following a pending one is not. Ledger rows contain version, name,
/// and checksum in ascending version order. This opt-in snapshot check
/// runs no SQL, acquires no lock, and does not certify migration safety.
pub fn migration_forward_preview(
  migrations : Array[Migration],
  ledger : Array[Row],
) -> Array[MigrationStatus] raise {
  let report = MigrationStatus::from_rows(order(migrations), ledger)
  MigrationStatus::verified_pending_suffix(report)
}

///|
/// Filter an ascending migration-status report to a verified pending suffix.
/// This only checks the supplied snapshot, not its freshness or provenance.
pub fn MigrationStatus::verified_pending_suffix(
  report : Array[MigrationStatus],
) -> Array[MigrationStatus] raise MigrationForwardPreviewError {
  let mut previous : Int64? = None
  let pending : Array[MigrationStatus] = []
  for entry in report {
    if previous is Some(version) && version >= entry.version {
      raise InvalidReportOrder(entry.version)
    }
    previous = Some(entry.version)
    match entry.state {
      Pending => pending.push(entry)
      Verified =>
        if pending.get(0) is Some(first) {
          raise AppliedAfterPending(
            version=entry.version,
            first_pending=first.version,
          )
        }
      state => raise UntrustedLedgerVersion(version=entry.version, state~)
    }
  }
  pending
}

///|
/// Read the existing SQLite ledger and return its verified pending suffix.
/// Uses the same ordered SELECT as migration_status, without creating or
/// upgrading the ledger or running a migration. Read errors are raised as
/// MigrationError and inconsistent history as MigrationForwardPreviewError.
pub fn Conn::migration_forward_preview(
  self : Conn,
  migrations : Array[Migration],
) -> Array[MigrationStatus] raise {
  MigrationStatus::verified_pending_suffix(migration_status(self, migrations))
}
