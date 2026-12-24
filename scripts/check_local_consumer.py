#!/usr/bin/env python3
"""Run the README's local sibling-workspace dependency recipe without a registry."""
import argparse
from pathlib import Path
import re
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[1]


WASM_MAIN = """fn main {
  let (path, query) = @http.split_target("/orders/42?view=brief")
  guard query == Some("view=brief") else { abort("query lost") }
  let route = @router.Pattern::compile("/orders/{id}") catch {
    _ => abort("fixture route did not compile")
  }
  guard route.match_path(path) is Some([("id", value)]) else {
    abort("order route did not match")
  }
  let order_id = @string.parse_int64(value) catch {
    _ => abort("fixture ID was not an integer")
  }
  guard @validation.int_range(["id"], order_id, min=1L, max=100L) is None else {
    abort("fixture ID failed validation")
  }
  println("orders/" + order_id.to_string())
}
"""


WASM_CACHE_MAIN = """async fn main {
  let cache = @cache.Lru::new(capacity=2)
  let mut renders = 0
  let load = async fn() {
    @async.pause()
    renders += 1
    @utf8.encode("page " + renders.to_string())
  }
  let first = @cache.get_or_load(cache, "catalog", ttl_s=3600L, load)
  let hit = @cache.get_or_load(cache, "catalog", ttl_s=3600L, load)
  @cache.Cache::set(cache, "catalog", hit, ttl_s=1L)
  @async.sleep(1100)
  let refreshed = @cache.get_or_load(cache, "catalog", ttl_s=3600L, load)
  println(@utf8.decode(first) + " | " + @utf8.decode(hit) + " | " + @utf8.decode(refreshed))
}
"""


def main():
    parser = argparse.ArgumentParser()
    variant = parser.add_mutually_exclusive_group()
    variant.add_argument("--wasm", action="store_true", help="run the pure-package consumer on Wasm")
    variant.add_argument("--wasm-cache", action="store_true", help="run a Wasm cache-aside consumer through a real TTL")
    args = parser.parse_args()
    target = "wasm" if args.wasm or args.wasm_cache else "native"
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
        if args.wasm_cache:
            imports = ["moonbitlang/core/async", "moonbitlang/core/encoding/utf8", f"{module}/cache"]
            main = WASM_CACHE_MAIN
            expected = "page 1 | page 1 | page 2"
        elif args.wasm:
            imports = ["moonbitlang/core/string"] + [
                f"{module}/{name}" for name in ("http", "router", "validation")
            ]
            main = WASM_MAIN
            expected = "orders/42"
        else:
            imports = [f"{module}/web"]
            main = (
                'fn main {\n'
                '  let app = @web.App::new().try_get("/", _ => @web.Response::text("hello"))\n'
                '  println(app.routes().length())\n'
                '}\n'
            )
            expected = "1"
        (app / "moon.pkg").write_text(
            f'supported_targets = "-all+{target}"\npkgtype(kind: "executable")\n'
            + "import {\n"
            + "".join(f'  "{path}",\n' for path in imports)
            + "}\n"
        )
        (app / "main.mbt").write_text(main)
        result = subprocess.run(
            ["moon", "run", ".", "--target", target, "--frozen", "--deny-warn"],
            cwd=app, stdout=subprocess.PIPE, text=True, check=True, timeout=90,
        )
        if result.stdout.strip() != expected:
            raise RuntimeError(f"expected {expected!r}, got {result.stdout!r}")
    if args.wasm_cache:
        print("Wasm LRU consumer rendered once, reused the page, then refreshed it after expiry")
    elif args.wasm:
        print("README local Wasm consumer split the HTTP target, matched the route, and validated orders/42")
    else:
        print("README local consumer built and registered one route")



if __name__ == "__main__":
    main()
