#!/usr/bin/env python3
"""Run the README's local sibling-workspace dependency recipe without a registry."""
import argparse
from http.client import HTTPConnection
from pathlib import Path
import re
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[1]


WASM_MAIN = """fn main {
  let args = @env.args()
  guard args.length() == 2 else { abort("expected one HTTP head") }
  let wire = @utf8.encode(args[1])
  let parsed = @http.parse_head(wire, limits=@http.default_limits) catch {
    _ => abort("fixture head rejected")
  }
  guard parsed is @http.Parsed::Complete(req, consumed) else {
    abort("fixture head incomplete")
  }
  guard consumed == wire.length() &&
    req.verb() is Get &&
    req.host() == Some("orders.example") &&
    req.query_string() == Some("view=brief") else {
    abort("unexpected HTTP head")
  }
  let route = @router.Pattern::compile("/orders/{id}") catch {
    _ => abort("fixture route did not compile")
  }
  guard route.match_path(req.path()) is Some([("id", value)]) else {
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


WASM_CACHE_MAIN = """///|
async fn retained_after_cancel(optional : Bool) -> String {
  let cache = @cache.Lru::new(capacity=2)
  @cache.Cache::set(cache, "older", b"older", ttl_s=0L)
  @cache.Cache::set(cache, "newer", b"newer", ttl_s=0L)
  let started : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let parked : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
  let mut entered = false
  let mut returned = false
  @async.with_task_group(group => {
    let caller = group.spawn(allow_failure=true, () => {
      started.put(())
      if @async.handle_cancellation(() => parked.get()) is None {
        entered = true
        if optional {
          ignore(@cache.get_or_load_optional(cache, "older", ttl_s=0L, () => None))
        } else {
          ignore(@cache.get_or_load(cache, "older", ttl_s=0L, () => b"unused"))
        }
        returned = true
      }
    })
    started.get()
    caller.cancel()
  })
  guard entered && !returned else { abort("caller did not reach the cancelled read") }
  @cache.Cache::set(cache, "incoming", b"next", ttl_s=0L)
  match (@cache.Cache::get(cache, "older"), @cache.Cache::get(cache, "newer")) {
    (None, Some(b"newer")) => "newer"
    (Some(b"older"), None) => "older"
    _ => "unexpected"
  }
}

///|
async fn main {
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
  println("retained: " + retained_after_cancel(false) + " / " + retained_after_cancel(true))
}
"""


def order_request_head():
    """Use Python's HTTP/1.1 serializer without opening a network connection."""
    wire = bytearray()

    class Capture(HTTPConnection):
        def send(self, data):
            wire.extend(data)

    Capture("orders.example").request("GET", "/orders/42?view=brief")
    return wire.decode("ascii")


def main():
    parser = argparse.ArgumentParser()
    variant = parser.add_mutually_exclusive_group()
    variant.add_argument("--wasm", dest="wire_target", action="store_const", const="wasm",
                         help="run the HTTP/router/validation consumer on Wasm")
    variant.add_argument("--wasm-gc", dest="wire_target", action="store_const", const="wasm-gc",
                         help="run the same consumer on Wasm-GC")
    variant.add_argument("--wasm-cache", action="store_true", help="run a Wasm cache-aside consumer through real TTL expiry and cancelled reads")
    args = parser.parse_args()
    target = args.wire_target or ("wasm" if args.wasm_cache else "native")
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
        run_args = []
        if args.wasm_cache:
            imports = ["moonbitlang/core/async", "moonbitlang/core/encoding/utf8", f"{module}/cache"]
            main = WASM_CACHE_MAIN
            expected = "page 1 | page 1 | page 2\nretained: newer / newer"
        elif args.wire_target:
            imports = ["moonbitlang/core/env", "moonbitlang/core/encoding/utf8", "moonbitlang/core/string"] + [
                f"{module}/{name}" for name in ("http", "router", "validation")
            ]
            main = WASM_MAIN
            expected = "orders/42"
            run_args = ["--", order_request_head()]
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
            ["moon", "run", ".", "--target", target, "--frozen", "--deny-warn", *run_args],
            cwd=app, stdout=subprocess.PIPE, text=True, check=True, timeout=90,
        )
        if result.stdout.strip() != expected:
            raise RuntimeError(f"expected {expected!r}, got {result.stdout!r}")
    if args.wasm_cache:
        print("Wasm LRU consumer rendered once, reused the page, refreshed it after expiry, and preserved eviction order on cancelled reads")
    elif args.wire_target:
        print(f"{target} consumer parsed an HTTP/1.1 request head, matched the route, and validated orders/42")
    else:
        print("README local consumer built and registered one route")



if __name__ == "__main__":
    main()
