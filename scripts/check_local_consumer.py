#!/usr/bin/env python3
"""Run the README's local sibling-workspace dependency recipe without a registry."""
from pathlib import Path
import re
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[1]


def main():
    readme = (ROOT / "README.md").read_text(encoding="utf-8")
    section = readme.split("### Use Shanhai in an existing project\n", 1)[1].split("\n## ", 1)[0]
    blocks = re.findall(r"```text\n(.*?)\n```", section, flags=re.S)
    import_block, workspace = blocks
    module = re.search(r'"([^"@]+)@[^"]+"', import_block).group(1)
    with tempfile.TemporaryDirectory(prefix="shanhai-local-consumer-") as directory:
        scratch = Path(directory)
        checkout = scratch / "shanhai-web"
        checkout.mkdir()
        with (scratch / "source.tar").open("w+b") as archive:
            subprocess.run(["git", "archive", "HEAD"], cwd=ROOT, stdout=archive, check=True)
            archive.seek(0)
            subprocess.run(["tar", "-xf", "-"], cwd=checkout, stdin=archive, check=True)
        app = scratch / "app"
        app.mkdir()
        (app / "moon.mod").write_text(f'name = "local/consumer"\nversion = "0.1.0"\n{import_block}\n')
        (app / "moon.work").write_text(workspace + "\n")
        (app / "moon.pkg").write_text(
            f'supported_targets = "-all+native"\npkgtype(kind: "executable")\n'
            f'import {{ "{module}/web", }}\n'
        )
        (app / "main.mbt").write_text(
            'fn main {\n'
            '  let app = @web.App::new().try_get("/", _ => @web.Response::text("hello"))\n'
            '  println(app.routes().length())\n'
            '}\n'
        )
        result = subprocess.run(
            ["moon", "run", ".", "--target", "native", "--frozen", "--deny-warn"],
            cwd=app, stdout=subprocess.PIPE, text=True, check=True, timeout=90,
        )
        if result.stdout.strip() != "1":
            raise RuntimeError(f"expected one registered route, got {result.stdout!r}")
    print("README local consumer built and registered one route")


if __name__ == "__main__":
    main()
