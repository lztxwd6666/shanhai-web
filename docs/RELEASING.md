# Releasing Shanhai

Shanhai follows the version policy in [COMPATIBILITY.md](COMPATIBILITY.md) and
records every user-visible change in `CHANGELOG.md` (Keep a Changelog, SemVer).
The module is published on mooncakes.io as `lztxwd6666/shanhai-web`; tagged
source checkouts remain supported for applications that use `moon.work` or
vendor the framework. mooncakes currently rejects published versions with a
major number above 0, so the registry release uses `0.5.0` while the repository
also retains its historical `1.x` source tags.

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
   and push the commit and tag to `origin`. Never rewrite published tags or
   reuse a version already published to mooncakes.io.
5. From a fresh clone of the tag, verify `moon check --target native
   --deny-warn` and the documented examples still work. Confirm `moon package
   --list` includes `README.md`, `LICENSE`, required docs/assets, and the
   changelog, and excludes local caches and test certificates.
6. Sign in with `moon login`, then run `moon publish --dry-run` and
   `moon publish` from the clean tag checkout. Confirm
   `moon view lztxwd6666/shanhai-web --versions` lists the release and smoke-test
   a fresh project that depends on the registry module. Use `moon deprecate`
   rather than deleting a bad release.
7. Write release notes from the changelog section, linking the tag and any
   known limitations from [COMPATIBILITY.md](COMPATIBILITY.md) and
   [PRODUCTION-READINESS.md](PRODUCTION-READINESS.md).

## Local dry-run checks

Run these before cutting a release; none creates a tag, pushes, or publishes:

```sh
python3 -m unittest discover -s scripts/ci -p release_check_test.py
python3 -B scripts/ci/release_check.py
python3 -B scripts/check_registry_archive.py
moon package --list
moon publish --dry-run   # needs a saved mooncakes login; validates without publishing
```

`release_check.py` verifies that `moon.mod` and `scripts/shanhai.py version`
agree, the required files and `docs/RELEASING.md` sections exist,
`CHANGELOG.md` has a non-empty `Unreleased` or current-version section, the
source manifest has no sensitive or temporary artifacts (synthetic
`server/tls/test_fixtures/` certificates are the only allowed `.pem`/`.key`
location), and a source archive can be built in a private temporary directory
that is removed before exit. The CI `check` job runs its test suite and the
dry-run.

Unlike the source-archive dry run, `check_registry_archive.py` builds and
opens the actual ZIP from `moon package --frozen` in temporary storage.
It checks the namespace and artifact filename, required README assets and
native adapters, exact bytes for the required entries, and exclusion of the
configured fixture and checkout-only paths. This does not publish, install
from the registry, or verify provider runtime behavior.

For a separate execution check of the supported Wasm target, run the
[offline sibling-workspace consumer](COMPATIBILITY.md#platform-support).
It verifies a pure-package application, not registry installation or
server deployment.

## Distribution

- The primary registry artifact is the mooncakes.io module
  `lztxwd6666/shanhai-web`; packages are imported as
  `lztxwd6666/shanhai-web/<package>`.
- Signed Git tags and source archives remain available; users can pin a tag in
  their workspace (`moon.work` members) or vendor the released tree.
- Document any required system libraries (SQLite, PostgreSQL, MariaDB,
  OpenSSL, zlib, libquiche) and the verified combinations from
  `COMPATIBILITY.md`; do not claim a version range that CI has not exercised.
- Starter kits and examples ship in the tagged tree; keep them runnable from a
  clean checkout and update `docs/DEPLOY-*.md` when deployment commands change.
