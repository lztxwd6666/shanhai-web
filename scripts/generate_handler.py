"""Generate one GET registrar for the unified minimal HTTP starter."""

import argparse
from pathlib import Path
import re
import sys

from generate import GenerateError, local_path, publish


def resource_name(value: str) -> str:
    if re.fullmatch(r"[a-z][a-z0-9]{0,31}", value) is None:
        raise argparse.ArgumentTypeError("use 1–32 lowercase ASCII letters or digits, starting with a letter")
    return value


def source(name: str) -> bytes:
    return f'''///|
/// Register the {name} read route.
fn register_{name}(app : @web.App) -> @web.App {{
  app.try_get("/{name}/{{id}}", req => {{
    @web.Response::json({{
      "id": req.param("id").unwrap_or(""),
      "resource": "{name}",
    }})
  }})
}}
'''.encode("ascii")


def add_arguments(parser: argparse.ArgumentParser) -> None:
    parser.add_argument("--name", type=resource_name, required=True, help="short lowercase resource name")
    parser.add_argument("--output", type=Path, help="create an explicit new .mbt file; default is stdout")


def report(parser: argparse.ArgumentParser, args: argparse.Namespace) -> int:
    data = source(args.name)
    if args.output is None:
        sys.stdout.buffer.write(data)
    else:
        if args.output.suffix != ".mbt":
            parser.error("--output must name a new .mbt file")
        try:
            publish(local_path(args.output), data)
        except (OSError, GenerateError) as error:
            parser.exit(1, f"generate-handler: {error}\n")
    print(
        f"Register GET /{args.name}/{{id}} inside minimal_app() in main.mbt:\n"
        "  Bind the existing App and its routes to let app = ...\n"
        f"  Return register_{args.name}(app) as the final expression, so HTTP and TestKit share it.",
        file=sys.stderr,
    )
    return 0
