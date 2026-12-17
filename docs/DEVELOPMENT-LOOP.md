# Inspect local development inputs

On Linux, use Python to inspect the files a development reloader would track.
Run this from the framework checkout with the path to your application's
module directory (the directory containing `moon.mod`):

```sh
python3 scripts/dev_inputs.py ../my-service
```

The command prints one sorted JSON snapshot, then exits. It reports relative
paths and filesystem metadata, not file contents. Compare two snapshots to
see changes in the set of inputs or their metadata. File replacement is visible
even if the replacement has the same size and modification time.

- Inputs are MoonBit source, C source and headers, and `moon.mod`, `moon.pkg`,
  and `moon.work`. Tests and Markdown are not rebuild inputs.
- Hidden paths, build/cache directories, symlinks, special files, and nested
  modules are skipped. `moon.work` itself is tracked, but referenced workspace
  members (such as a sibling Shanhai checkout) are not scanned.
- The scan stops with an error, without printing a partial list, after 20,000
  directory entries or if a source directory is more than 32 levels deep.
  Files may change during a scan, so the result is not an atomic filesystem
  snapshot. Retry a scan that fails while files are being edited.

## Plan a rebuild without running one

Save a baseline for the same application, for example after a successful
manual build, then compare it after editing:

```sh
SNAPSHOT=$(mktemp)
python3 scripts/dev_inputs.py ../my-service > "$SNAPSHOT"
# Edit the application before planning.
python3 scripts/dev_inputs.py ../my-service --plan-against "$SNAPSHOT"
rm -- "$SNAPSHOT"
```

The result is JSON with a `rebuild` boolean and sorted `added`, `changed`, and
`removed` paths. A successful comparison exits zero regardless of whether
inputs changed. A malformed or unreadable baseline is an error; save a new
snapshot instead. Save and compare snapshots for the same module on the same
machine. The baseline must be a regular file (not a symlink or pipe), at most
16 MiB, with no more than 20,000 input records.

The plan tracks metadata changes only. It does not inspect an executable,
determine whether a deployment is current, run Moon, or update the baseline.
