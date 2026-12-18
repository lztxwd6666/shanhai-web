#!/usr/bin/env python3
"""Reference result for the small positive fixture in sse/chunk_boundaries_test.mbt."""

import io


def reference_events(wire):
    """Evaluate comments, id/event/data fields and complete blocks in this fixture."""
    cursor = ""
    kind = ""
    data = []
    for line in io.TextIOWrapper(io.BytesIO(wire), encoding="utf-8"):
        line = line.removesuffix("\n")
        if not line:
            if data:
                yield kind or "message", "\n".join(data), cursor
            kind, data = "", []
            continue
        if line.startswith(":"):
            continue
        field, _, value = line.partition(":")
        value = value.removeprefix(" ")
        if field == "id":
            cursor = value
        elif field == "event":
            kind = value
        elif field == "data":
            data.append(value)


if __name__ == "__main__":
    wire = (
        ": catalog\r\nid: edition-1\r\nevent: update\r\ndata: café\r\n"
        "data: tea\r\n\r\ndata: maps\n\n"
    ).encode("utf-8")
    expected = [("update", "café\ntea", "edition-1"), ("message", "maps", "edition-1")]
    actual = list(reference_events(wire))
    if actual != expected:
        raise SystemExit(f"expected {expected!r}, got {actual!r}")
    print(f"{len(wire)} UTF-8 bytes, {len(actual)} complete events")
