"""Read optional non-secret listener settings for one generated development project."""

import json
import os
from pathlib import Path
import stat

from dev_inputs import DIRECTORY_FLAGS
from dev_process import DevError


NAME = "shanhai.dev.json"
MAX_BYTES = 4096
LIMITS = {"max_connections", "head_timeout_ms", "body_timeout_ms", "idle_timeout_ms"}


def _unique(pairs: list[tuple[str, object]]) -> dict[str, object]:
    result = {}
    for key, value in pairs:
        if key in result:
            raise DevError(f"{NAME} cannot repeat a setting")
        result[key] = value
    return result


def _read(project: Path) -> bytes | None:
    directory = os.open(project, DIRECTORY_FLAGS)
    try:
        try:
            fd = os.open(NAME, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=directory)
        except FileNotFoundError:
            return None
        with os.fdopen(fd, "rb") as source:
            if not stat.S_ISREG(os.fstat(fd).st_mode):
                raise DevError(f"{NAME} must be a regular file")
            data = source.read(MAX_BYTES + 1)
            if len(data) > MAX_BYTES:
                raise DevError(f"{NAME} exceeds 4 KiB")
            return data
    except OSError as error:
        raise DevError(f"could not read {NAME}: {error.strerror}") from error
    finally:
        os.close(directory)


def settings(project: Path) -> dict[str, int]:
    data = _read(project)
    if data is None:
        return {}
    try:
        values = json.loads(data.decode("utf-8"), object_pairs_hook=_unique)
    except DevError:
        raise
    except (ValueError, RecursionError) as error:
        raise DevError(f"{NAME} must contain a UTF-8 JSON object") from error
    if not isinstance(values, dict) or not values.keys() <= LIMITS | {"port"}:
        raise DevError(f"{NAME} accepts only: " + ", ".join(sorted(LIMITS | {"port"})))
    for key, value in values.items():
        low, high = (1024, 65535) if key == "port" else (1, 2147483647)
        if type(value) is not int or not low <= value <= high:
            raise DevError(f"{NAME}: {key} must be an integer in {low}..{high}")
    return values
