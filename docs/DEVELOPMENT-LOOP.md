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

### Use the plan in a shell

With `--plan-against`, opt in to `--exit-code-on-change` for a distinct status:

| Exit status | Meaning |
|---|---|
| `0` | The comparison succeeded and tracked inputs are unchanged. |
| `3` | The comparison succeeded and tracked inputs changed. |
| `1` | The scan or baseline failed; there is no valid plan. |
| `2` | The command-line arguments were invalid. |

The tool still prints the same JSON on `0` or `3`. Without the new option,
both successful comparisons still exit `0`.

```sh
status=0
python3 scripts/dev_inputs.py ../my-service --plan-against "$SNAPSHOT" \
  --exit-code-on-change || status=$?
case "$status" in
  0) echo "No tracked module inputs changed" ;;
  3) echo "Tracked module inputs changed; a local check may be useful" ;;
  *) echo "Could not compare inputs" >&2; exit "$status" ;;
esac
```

This is a decision for the tracked module only. A change in a sibling
workspace member still needs its own check. The script does not start or
approve a build or a process.

## Check a generated Tasks workspace

Before building a project made with `scripts/new.py`, check its entry package
and workspace link from the Shanhai checkout:

```sh
python3 scripts/check_tasks.py ../my-service
```

For a generated two-member `moon.work`, this checks that the second member
still names this checkout. If the app moved, the error shows the expected
relative member. It reports the number of tracked inputs and can include the
existing rebuild plan:

```sh
python3 scripts/check_tasks.py ../my-service --plan-against "$SNAPSHOT"
```

The check is read-only. It does not run Moon, read the development token,
open SQLite, or look inside paths named in `moon.work`. This is not a general
workspace parser, dependency/version check, or build verification. You can
still use `dev_inputs.py` directly for a custom layout.

## One entry point for read-only checks

From the framework checkout, `python3 scripts/shanhai.py --help` lists both
commands. Each subcommand accepts the options and returns the JSON and status
of its standalone counterpart:

| Subcommand | Standalone command |
|---|---|
| `inputs` | `scripts/dev_inputs.py` |
| `tasks-check` | `scripts/check_tasks.py` |

```sh
python3 scripts/shanhai.py inputs ../my-service --plan-against "$SNAPSHOT"
python3 scripts/shanhai.py tasks-check ../my-service
```

This front end is read-only. It does not generate files, run builds, or start
services. The separate starter generator remains `scripts/new.py`.
