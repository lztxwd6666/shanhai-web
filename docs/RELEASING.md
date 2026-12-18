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

## Distribution under the no-mooncakes decision

- Publish the signed Git tag and source archive as the release artifact; users
  pin a tag in their workspace (`moon.work` members) or vendor the released
  tree.
- Document any required system libraries (SQLite, PostgreSQL, MariaDB,
  OpenSSL, zlib, libquiche) and the verified combinations from
  `COMPATIBILITY.md`; do not claim a version range that CI has not exercised.
- Starter kits and examples ship in the tagged tree; keep them runnable from a
  clean checkout and update `docs/DEPLOY-*.md` when deployment commands change.
