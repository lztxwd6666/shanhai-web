#!/usr/bin/env python3
"""Create a native MoonBit backend next to a full Shanhai source checkout, without a registry."""
import argparse
import json
import os
import re
import secrets
import shlex
import shutil
import stat
import tempfile
from pathlib import Path
from urllib.parse import quote

ROOT = Path(__file__).resolve().parents[1]
EXAMPLE = ROOT / "examples" / "tasks"
TASKS_README = ROOT / "scripts" / "scaffold" / "tasks-README.md.template"
MINIMAL_FILES = {
    "moon.mod": "moon.mod.template",
    "moon.pkg": "moon.pkg.template",
    "main.mbt": "unified-minimal-main.mbt.template",
    "app_wbtest.mbt": "unified-minimal-app_wbtest.mbt.template",
    "README.md": "README.md.template",
}
MINIMAL_TEST_IMPORTS = """
import {
  "moonbitlang/core/async",
  "lztxwd6666/shanhai-web/http",
  "lztxwd6666/shanhai-web/testkit",
} for "wbtest"
"""
APP_FILES = ("moon.pkg", "main.mbt", "routes.mbt", "store.mbt", "tasks_wbtest.mbt")
CHECKOUT_MANIFEST_LIMIT = 64 * 1024
SHANHAI_MODULE = "lztxwd6666/shanhai-web"
_DECLARATION = re.compile(r"[ \t]*(name|version)[ \t]*=[ \t]*(.*)")
_LITERAL = re.compile(r'"([^"\\]+)"[ \t]*(?://.*)?')
_NUMBER = r"(?:0|[1-9][0-9]*)"
_LABELS = r"[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*"
_RELEASE = re.compile(rf"{_NUMBER}\.{_NUMBER}\.{_NUMBER}(?:-{_LABELS})?(?:\+{_LABELS})?")


class CheckoutMetadataError(ValueError):
    """A local module manifest is unreadable or has unsupported metadata."""


def manifest_lines(root: Path) -> list[str]:
    """Read the fixed, bounded moon.mod as UTF-8 without following links."""
    flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
    try:
        directory = os.open(root, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        try:
            with os.fdopen(os.open("moon.mod", flags, dir_fd=directory), "rb") as source:
                if not stat.S_ISREG(os.fstat(source.fileno()).st_mode):
                    raise CheckoutMetadataError("moon.mod must be a regular file")
                data = source.read(CHECKOUT_MANIFEST_LIMIT + 1)
        finally:
            os.close(directory)
    except OSError as error:
        raise CheckoutMetadataError(f"could not read moon.mod: {error}") from error
    if len(data) > CHECKOUT_MANIFEST_LIMIT:
        raise CheckoutMetadataError("moon.mod exceeds the 64 KiB checkout metadata limit")
    try:
        return data.decode("utf-8").splitlines()
    except UnicodeError as error:
        raise CheckoutMetadataError("moon.mod is not UTF-8") from error


def is_release_version(version: str) -> bool:
    return _RELEASE.fullmatch(version) is not None


def checkout_metadata(root: Path) -> dict[str, str]:
    """Read the literal name and version of this checkout, not a registry."""
    declarations = {}
    for line in manifest_lines(root):
        declaration = _DECLARATION.fullmatch(line)
        if declaration is None:
            continue
        name, rendered = declaration.groups()
        if name in declarations:
            raise CheckoutMetadataError(f"duplicate {name} declaration in moon.mod")
        literal = _LITERAL.fullmatch(rendered)
        if literal is None:
            raise CheckoutMetadataError(f"expected a literal {name} declaration in moon.mod")
        declarations[name] = literal[1]
    if declarations.get("name") != SHANHAI_MODULE:
        raise CheckoutMetadataError(f"expected module {SHANHAI_MODULE} in moon.mod")
    version = declarations.get("version", "")
    if not is_release_version(version):
        raise CheckoutMetadataError("expected a release version declaration in moon.mod")
    return {"module": SHANHAI_MODULE, "version": version}


def tasks_workspace_members(project: Path) -> list[str]:
    """The paired checkout layout written by the Tasks starter generator."""
    return [".", os.path.relpath(ROOT, project)]


def tasks_workspace_manifest(project: Path) -> str:
    members = json.dumps(tasks_workspace_members(project), ensure_ascii=False)
    return f"members = {members}\n"


def tasks_manifest(name: str, version: str) -> str:
    return (
        f'name = "local/{name}"\n\nversion = "0.1.0"\n\n'
        f'import {{\n  "{SHANHAI_MODULE}@{version}",\n}}\n\n'
        'preferred_target = "native"\n\nsupported_targets = "-all+native"\n'
    )


def tasks_readme(target: Path) -> str:
    """Render commands and links for the workspace this starter actually uses."""
    checkout = Path(tasks_workspace_members(target)[1])
    cli = ("python3", str(checkout / "scripts/shanhai.py"))
    template = TASKS_README.read_text(encoding="utf-8")
    return template.format(
        name=target.name,
        check=shlex.join([*cli, "tasks-check", "."]),
        dev=shlex.join([*cli, "dev", ".", "--port", "8080"]),
        development_guide=quote((checkout / "docs/DEVELOPMENT-LOOP.md").as_posix(), safe="/")
        + "#run-the-foreground-development-loop",
        tasks_example=quote((checkout / "examples/tasks/README.md").as_posix(), safe="/"),
    )


def prepare_starter(stage: Path, target: Path, version: str) -> None:
    """Populate a private staging directory using the destination's layout."""
    app = stage / "cmd" / "main"
    app.mkdir(parents=True)
    for name in APP_FILES:
        shutil.copyfile(EXAMPLE / name, app / name)
    (stage / "README.md").write_text(tasks_readme(target), encoding="utf-8")
    (stage / "moon.work").write_text(tasks_workspace_manifest(target), encoding="utf-8")
    (stage / "moon.mod").write_text(tasks_manifest(target.name, version), encoding="utf-8")
    for ignore in (".gitignore", ".moonignore", ".dockerignore"):
        (stage / ignore).write_text(
            "_build/\n.mooncakes/\n.local-token\n*.sqlite3\n*.sqlite3-*\n",
            encoding="utf-8",
        )
    fd = os.open(stage / ".local-token", os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as token:
        token.write(secrets.token_hex(32) + "\n")


def prepare_minimal(stage: Path, target: Path, version: str) -> None:
    """Render the existing minimal service, without invoking the compiler."""
    module = f"local/{target.name}"
    for name, filename in MINIMAL_FILES.items():
        template = (ROOT / "scripts" / "scaffold" / filename).read_text(encoding="utf-8")
        rendered = template.replace("{{NAME}}", module).replace("{{VERSION}}", version)
        if name == "moon.pkg":
            rendered += MINIMAL_TEST_IMPORTS
        if name == "README.md":
            checkout = Path(tasks_workspace_members(target)[1])
            dev = shlex.join([
                "python3", str(checkout / "scripts/shanhai.py"), "dev", ".",
                "--starter", "minimal", "--port", "8080",
            ])
            rendered = rendered.replace("scripts/new-project.sh", "scripts/shanhai.py new --starter minimal")
            # The base README is also used by the legacy shell generator.
            # Keep the unified starter's commands frozen and expose its check-only entry.
            rendered = rendered.replace(
                "moon check . --target native\n", "moon check . --target native --frozen\n",
            ).replace(
                "moon run . --target native\n",
                "moon run . --target native --frozen -- --check-config\n"
                "moon run . --target native --frozen\n",
            )
            rendered += (
                "\nFor a direct listener profile, save e.g. `{\"port\":8087}` as `listener.json`. "
                "Check the effective settings without binding, then serve:\n\n"
                "```bash\nmoon run . --target native --frozen -- --check-config --config ./listener.json\n"
                "moon run . --target native --frozen -- --config ./listener.json\n```\n\n"
                "The file must be regular UTF-8 JSON, at most 8192 bytes. "
                "SHANHAI_* listener variables override a valid file; no file is auto-discovered. "
                "For SHANHAI_HOST use numeric IPv4 (127.0.0.1) or bracketed IPv6 ([::1]), "
                "not localhost. With or without a profile, --check-config checks listener settings only; "
                "it does not prove the port is available or start the service.\n"
                "\nRun the generated in-process route test with `moon test . --target native --frozen`.\n"
                "It uses TestKit without starting a listener.\n"
                "\nFor foreground reload from this project root, use your paired checkout:\n\n"
                "```bash\n"
                f"{dev}\n"
                "```\n\n"
                "This path matches the checkout in the generated `moon.work`. "
                "After moving the project or checkout, update both paths if needed.\n"
            )
        (stage / name).write_text(rendered, encoding="utf-8")
    (stage / "moon.work").write_text(tasks_workspace_manifest(target), encoding="utf-8")
    (stage / ".gitignore").write_text("_build/\n.mooncakes/\n", encoding="utf-8")


def add_arguments(parser: argparse.ArgumentParser) -> None:
    parser.add_argument(
        "--starter", choices=("tasks", "minimal"), default="tasks",
        help="starter to generate (default: tasks)",
    )
    parser.add_argument("destination", type=Path, help="new directory, e.g. ../my-api")


def report(parser: argparse.ArgumentParser, args: argparse.Namespace) -> int:
    starter = args.starter
    starter_label = "Tasks" if starter == "tasks" else "minimal"
    target = args.destination.parent.resolve() / args.destination.name
    if not re.fullmatch(r"[a-z][a-z0-9_-]*", target.name):
        parser.error("use a lowercase project name, e.g. my-api")
    if ROOT == target or ROOT in target.parents:
        parser.error("choose a directory outside the checkout, e.g. ../my-api")
    if not target.parent.is_dir():
        parser.error(f"parent does not exist: {target.parent}")

    # moon.work resolves the import locally; the version tracks the checkout.
    try:
        version = checkout_metadata(ROOT)["version"]
    except CheckoutMetadataError as error:
        parser.exit(1, f"could not prepare {starter_label} starter: {error}\n")
    if target.exists() or target.is_symlink():
        parser.error(f"refusing to overwrite {target}")
    required = (
        [ROOT / "scripts" / "scaffold" / filename for filename in MINIMAL_FILES.values()]
        if starter == "minimal" else [
            *(EXAMPLE / name for name in APP_FILES),
            TASKS_README,
            EXAMPLE / "README.md",
            ROOT / "docs" / "DEVELOPMENT-LOOP.md",
        ]
    )
    for source in required:
        if not source.is_file():
            parser.error(
                f"missing {source.relative_to(ROOT)}; run from a full Shanhai source checkout"
            )
    prepare = prepare_minimal if starter == "minimal" else prepare_starter
    reserved = False
    try:
        with tempfile.TemporaryDirectory(prefix=f".shanhai-{starter}-", dir=target.parent) as staging:
            stage = Path(staging)
            prepare(stage, target, version)
            # Reserve the name only after all source and generated files are
            # ready. The second check is atomic with competing creators.
            try:
                target.mkdir(mode=0o700)
            except FileExistsError:
                parser.error(f"refusing to overwrite {target}")
            reserved = True
            for entry in sorted(stage.iterdir()):
                entry.rename(target / entry.name)
    except OSError as error:
        if reserved:
            parser.exit(1, f"could not finish publishing {target}; check it before retrying: {error}\n")
        parser.exit(1, f"could not prepare {starter_label} starter; no project files published: {error}\n")

    print(f"cd {shlex.quote(str(target))}")
    if starter == "minimal":
        print("moon test . --target native --frozen")
        print("moon run . --target native --frozen -- --check-config")
        print("moon run . --target native --frozen")
        print("# Or run the foreground development loop from any directory:")
        print(shlex.join([
            "python3", str(ROOT / "scripts/shanhai.py"), "dev", str(target),
            "--starter", "minimal", "--port", "8080",
        ]))
        return 0
    print("moon test cmd/main --target native --frozen")
    run = 'TASKS_TOKEN="$(cat .local-token)" moon run cmd/main --target native --frozen'
    print(run + " -- --check-config")
    print(run)
    print("# Or run the foreground development loop from any directory:")
    print(shlex.join([
        "python3", str(ROOT / "scripts/shanhai.py"), "dev", str(target), "--port", "8080",
    ]))
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    add_arguments(parser)
    return report(parser, parser.parse_args())


if __name__ == "__main__":
    raise SystemExit(main())
