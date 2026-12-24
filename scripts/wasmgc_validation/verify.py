"""Run an external MoonBit application against the local validation package."""
import json
from pathlib import Path
import subprocess


ROOT = Path(__file__).resolve().parent
CASES = [
    ('{"display":"A🌿"}', []),
    ('{"display":"🌿"}', [{"path": "/display", "code": "length", "args": {"min": 2, "max": 3}}]),
    ('{}', [{"path": "/display", "code": "missing", "args": {}}]),
    ('{"display":2}', [{"path": "/display", "code": "type", "args": {"expected": "string", "actual": "number"}}]),
]


def main():
    args = ["moon", "run", ".", "--target", "wasm-gc", "--frozen", "--deny-warn", "--"]
    payloads = [payload for payload, _ in CASES] + ["{"]
    result = subprocess.run(args + payloads, cwd=ROOT, stdout=subprocess.PIPE,
                            text=True, check=True, timeout=90)
    actual = [json.loads(line) for line in result.stdout.splitlines()]
    expected = [{"schema_version": 1, "errors": errors} for _, errors in CASES]
    expected.append({"parse_error": True})
    if actual != expected:
        raise SystemExit(f"Wasm-GC validation results differ: {actual!r}")
    print("Wasm-GC consumer: all five JSON inputs produced their expected results.")


if __name__ == "__main__":
    main()
