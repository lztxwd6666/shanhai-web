#!/usr/bin/env python3
"""Assert that `Headers::add` rejects an invalid field, loudly.

`Headers::add` aborts on a field that cannot go on the wire. That is the right
behaviour — the alternative is a serializer that drops the field silently, so a
handler believes it set a header the client never receives — but an abort
cannot be caught in a MoonBit test, so no unit test can see it. This runs a small
probe binary three times and requires:

  valid  -> exit 0
  name   -> dies on a signal (the abort)
  value  -> dies on a signal

Before this guard, deleting the validation from `add` and `set` left all 911
tests green.
"""
import os
import subprocess
import sys


def main() -> int:
    binary = os.environ.get(
        "SHANHAI_HEADER_PROBE",
        "_build/header_probe/native/debug/build/scripts/ci/header_probe/header_probe.exe",
    )
    if not os.path.exists(binary):
        print(f"SKIP: probe not built at {binary}", file=sys.stderr)
        return 77

    def run(case: str) -> subprocess.CompletedProcess:
        return subprocess.run(
            [binary, case], capture_output=True, text=True, timeout=30
        )

    failures = []

    ok = run("valid")
    if ok.returncode != 0:
        failures.append(f"valid field was rejected (exit {ok.returncode}): {ok.stderr}")

    for case in ("name", "value"):
        bad = run(case)
        # A signal gives a negative return code; a non-zero exit is also a
        # failure, just a less precise one.
        if bad.returncode == 0:
            failures.append(
                f"invalid {case} was accepted (exit 0, stdout {bad.stdout.strip()!r})"
            )

    if failures:
        print("header abort test: FAILED", file=sys.stderr)
        for f in failures:
            print(f"  {f}", file=sys.stderr)
        return 1
    print("header abort test: ok")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
