# Releasing Shanhai

Shanhai follows the version policy in [COMPATIBILITY.md](COMPATIBILITY.md) and
records every user-visible change in `CHANGELOG.md` (Keep a Changelog, SemVer).
The module is **not published to mooncakes**; consumers use the repository's
tagged source or add the checkout to their `moon.work` workspace as described in
the README.

## Cadence

- Cut a **minor** release when a coherent set of user-visible milestones has
  landed on `main` and every gate below passes; do not hold completed work in
  `Unreleased` across more than one minor cycle without a recorded reason.
- A **patch** release contains only behavior fixes that do not break the
  documented 1.x contract. A breaking change requires a major release,
  `### Breaking` in the changelog, and a deprecation shim for at least one
  minor release.
- Security fixes may be released immediately as patches with a short
  advisory; rotate or revoke any exposed test credentials.

## Release checklist

1. Start from a clean checkout of `main` after CI is green on Linux. Run the
   native tests, release tests, native and selected-Wasm `moon check --deny-warn`,
   `moon fmt --check`, `scripts/ci/contract_gate.py`, the coverage regression
   and absolute gates, and the examples type-check gate.
2. Move the relevant `## Unreleased` entries in `CHANGELOG.md` into a new
   version section, grouped under Added/Changed/Fixed/Deprecated/Removed/
   Security/Breaking. Leave no empty Unreleased section behind.
3. Update `moon.mod` `version` and user-visible version references (for
   example the README version badge). Keep the repository URL and licence
   metadata accurate.
4. Commit as `release: vX.Y.Z`, create an annotated tag with the same version,
   and push the commit and tag to `origin`. Never rewrite published tags.
5. From a fresh clone of the tag, verify `moon check --target native
   --deny-warn` and the documented examples still work. Confirm the archive
   includes `README.md`, `LICENSE`, required docs/assets, and the changelog.
6. Write release notes from the changelog section, linking the tag and any
   known limitations from [COMPATIBILITY.md](COMPATIBILITY.md) and
   [PRODUCTION-READINESS.md](PRODUCTION-READINESS.md). State that the release
   is source-checkout based, since mooncakes is not used.

## Local dry-run checks

Run these before cutting a release; none creates a tag, pushes, or publishes:

```sh
python3 -m unittest discover -s scripts/ci -p release_check_test.py
python3 -B scripts/ci/release_check.py
python3 -m unittest discover -s scripts/ci -p roadmap_snapshot_test.py
python3 -B scripts/ci/roadmap_snapshot.py --check
```

`release_check.py` verifies that `moon.mod` and `scripts/shanhai.py version`
agree, the required files and `docs/RELEASING.md` sections exist,
`CHANGELOG.md` has a non-empty `Unreleased` or current-version section, the
source manifest has no sensitive or temporary artifacts (synthetic
`server/tls/test_fixtures/` certificates are the only allowed `.pem`/`.key`
location), and a source archive can be built in a private temporary directory
that is removed before exit. The CI `check` job runs both test suites and both
checks.

The roadmap status snapshot's file-derived fields (packages, non-test lines,
test files, `pub` symbols) are checked deterministically by
`roadmap_snapshot.py --check`. Its native test count comes from the measured
`moon test --target native` output maintained by this checklist and CI; refresh
all snapshot fields with `python3 -B scripts/ci/roadmap_snapshot.py --write
--test-count <measured>`, or check a measured count with `--check --test-count
<measured>`.

## Distribution under the no-mooncakes decision

- Publish the signed Git tag and source archive as the release artifact; users
  pin a tag in their workspace (`moon.work` members) or vendor the released
  tree.
- Document any required system libraries (SQLite, PostgreSQL, MariaDB,
  OpenSSL, zlib, libquiche) and the verified combinations from
  `COMPATIBILITY.md`; do not claim a version range that CI has not exercised.
- Starter kits and examples ship in the tagged tree; keep them runnable from a
  clean checkout and update `docs/DEPLOY-*.md` when deployment commands change.
