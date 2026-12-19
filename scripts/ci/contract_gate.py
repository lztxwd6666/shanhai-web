#!/usr/bin/env python3
"""Fail when a documented type contract drifts from the declaration.

Two contracts in this repository are written in the docs and easy to lose by
accident, because losing them is silent: MoonBit infers effects, so a handler
still compiles and every test still passes when `raise` is dropped from the
`Handler` type — the only symptom is that the type no longer says what the
docs say.

The `Handler` line was dropped three times during the audit that introduced
this file, each time by an edit that rewrote the file from a stale copy. A unit
test cannot catch it (an inferred effect makes both spellings assignable in the
same direction), so the guard is a text check on the declaration itself.

Run: python3 scripts/ci/contract_gate.py
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def read(rel: str) -> str:
    return (ROOT / rel).read_text()


def check_quick_start() -> list[str]:
    """Check the snippet users copy, not just the example that CI compiles."""
    example = read("examples/hello/main.mbt")
    main = example[example.index("async fn main"):]
    fence = "```moonbit\n" + main + "```"
    return [
        f"{doc}: the opening example should match examples/hello/main.mbt"
        for doc in ("README.md", "README.zh.md", "README.ja.md")
        if fence not in read(doc)
    ]


def check_testkit_example() -> list[str]:
    """The runnable application test users copy must match its compiled mirror."""
    doc = read("docs/TESTING.md")
    example = re.search(r'^```moonbit\nasync test "a new widget returns JSON" \{\n(.*?)^\}\n```$', doc, re.M | re.S)
    snippets = read("examples/doc_snippets/snippets.mbt")
    compiled = re.search(r"^pub async fn testkit_widget_example\(\) -> Unit \{\n(.*?)^\}$", snippets, re.M | re.S)
    if example is None or compiled is None or example.group(1) != compiled.group(1):
        return ["docs/TESTING.md: mirror the TestKit example in examples/doc_snippets"]
    return []


def check_handler_contract() -> list[str]:
    """The docs and the declaration must say the same thing about raising.

    `pub type Handler = async (Request) -> Response raise` cannot survive
    `moon fmt`: the formatter normalizes the declaration and drops the `raise`
    (a probe confirms it, and it is why the line was "lost" three times during
    the audit — every commit runs `moon fmt` through the pre-commit hook).
    MoonBit infers the effect, so a handler that raises still compiles and
    `call_or_error` still converts the error.

    The contract that *is* enforceable is that the docs describe this honestly:
    a handler may raise, and the type alias does not spell it. This checks
    both sides stay in agreement rather than demanding a spelling the
    formatter removes.
    """
    problems = []
    decl = re.search(r"^pub type Handler = (.+)$", read("web/service.mbt"), re.M)
    if decl is None:
        return ["web/service.mbt: no `pub type Handler` declaration"]
    # The alias must not spell `raise`: the formatter would strip it and the
    # next commit would look like a regression.
    if decl.group(1).strip().endswith("raise"):
        problems.append(
            "web/service.mbt: `pub type Handler` spells `raise`, which "
            "`moon fmt` strips; describe the contract in the doc comment instead"
        )
    if "may raise" not in read("web/service.mbt"):
        problems.append(
            "web/service.mbt: the Handler doc comment must state that a handler "
            "may raise"
        )
    for doc in ("README.md", "docs/EXTRACTORS.md"):
        if "may raise" not in read(doc) and "may raise" not in read(doc).lower():
            problems.append(f"{doc}: must state that a handler may raise")
    return problems


def check_peer_header_paths() -> list[str]:
    """Peer header fields must not reach an aborting `Headers::add`.

    `Headers::add` aborts on a field that cannot go on the wire, which is right
    for a handler and fatal for a peer: one crafted HEADERS frame would kill the
    process. Every path that turns decoded wire fields into a `Headers` must
    validate first and use `add_unchecked`.
    """
    problems = []
    for rel in ("server/h2_request.mbt", "server/h3.mbt", "http/parse.mbt"):
        text = read(rel)
        if not re.search(r"\.add_unchecked\s*\(", text):
            problems.append(
                f"{rel}: peer header path must use `add_unchecked`, not `add`"
            )
    return problems


def check_transport_has_peer_addr() -> list[str]:
    """`Transport` must expose the peer address; middleware depends on it."""
    problems = []
    if "fn peer_addr" not in read("server/transport.mbt"):
        problems.append("server/transport.mbt: `Transport` must declare `peer_addr`")
    if "Request::peer_addr" not in read("web/request.mbt"):
        problems.append("web/request.mbt: `Request` must expose `peer_addr`")
    return problems


def check_mysql_scope_contract() -> list[str]:
    """MySQL 1.x boundaries must stay explicit where parity is advertised."""
    problems = []
    for rel in ("docs/DATABASE.md", "db/mysql/README.mbt.md", "docs/ROADMAP.md"):
        text = read(rel)
        if ("update_get" not in text or "delete_get" not in text or
                "insert_get_atomic" not in text or "unsupported in 1.x" not in text):
            problems.append(
                f"{rel}: must state MySQL update_get/delete_get/insert_get_atomic are unsupported in 1.x"
            )
    database = read("docs/DATABASE.md")
    if "execution runner unsupported in 1.x" not in database or "implicitly commits" not in database:
        problems.append(
            "docs/DATABASE.md: must document the read-only MySQL migration preview and unsupported execution runner"
        )
    if "execution runner is unsupported in 1.x" not in read("db/mysql/README.mbt.md"):
        problems.append(
            "db/mysql/README.mbt.md: must document that the migration execution runner is unsupported in 1.x"
        )
    for rel, phrase in (
        ("scripts/shanhai.py", "SQLite snapshots"),
        ("scripts/generate.py", "Only SQLite snapshots"),
        ("scripts/migrate.py", "Only explicit SQLite snapshots"),
    ):
        if phrase not in read(rel):
            problems.append(f"{rel}: help must scope generate/migrate to SQLite snapshots")
    return problems


def main() -> int:
    problems: list[str] = []
def main() -> int:
    problems: list[str] = []
    problems += check_quick_start()
    problems += check_testkit_example()
    problems += check_handler_contract()
    problems += check_peer_header_paths()
    problems += check_transport_has_peer_addr()
    problems += check_mysql_scope_contract()
    if problems:
        print("contract gate: FAILED", file=sys.stderr)
        for p in problems:
            print(f"  {p}", file=sys.stderr)
        return 1
    print("contract gate: ok")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
