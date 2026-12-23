#!/usr/bin/env python3
"""Local Shanhai project generation and read-only development checks.

`generate` and `migrate` accept only explicit local SQLite snapshots; they
have no PostgreSQL or MySQL backend flags. Those backends are available
through the library introspection and migration-preview APIs.
"""
import argparse
import json
import sys

# Importing the fixed local handlers must not write a bytecode cache.
sys.dont_write_bytecode = True

import check_tasks
import dev
import dev_inputs
import generate
import generate_handler
import migrate
import new
import schema_diff
import workspace_plan


def report_version(parser: argparse.ArgumentParser, _args: argparse.Namespace) -> int:
    try:
        metadata = new.checkout_metadata(new.ROOT)
    except new.CheckoutMetadataError as error:
        parser.exit(1, f"checkout version: {error}\n")
    print(json.dumps(metadata, indent=2))
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(required=True)

    starter = commands.add_parser(
        "new", help="create a Tasks API or minimal HTTP service in a new directory", description=new.__doc__,
    )
    new.add_arguments(starter)
    starter.set_defaults(handler=new.report, command_parser=starter)

    generation = commands.add_parser(
        "generate", help="preview or check a typed model for a local SQLite table",
        description=generate.__doc__,
    )
    generate.add_arguments(generation)
    generation.set_defaults(handler=generate.report, command_parser=generation)

    handler_generation = commands.add_parser(
        "generate-handler", help="preview or create a minimal GET route registrar",
        description=generate_handler.__doc__, allow_abbrev=False,
    )
    generate_handler.add_arguments(handler_generation)
    handler_generation.set_defaults(handler=generate_handler.report, command_parser=handler_generation)

    schema = commands.add_parser(
        "schema-diff", help="preview one supported additive SQLite column",
        description=schema_diff.__doc__, allow_abbrev=False,
    )
    schema_diff.add_arguments(schema)
    schema.set_defaults(handler=schema_diff.report, command_parser=schema)

    migration = commands.add_parser(
        "migrate", help="preview SQLite migrations or apply to a reviewed new copy",
        description=migrate.__doc__, allow_abbrev=False,
    )
    migrate.add_arguments(migration)
    migration.set_defaults(handler=migrate.report, command_parser=migration)

    development = commands.add_parser(
        "dev", help="watch a trusted generated starter on IPv4 loopback", description=dev.__doc__,
    )
    dev.add_arguments(development)
    development.set_defaults(handler=dev.report, command_parser=development)

    inputs = commands.add_parser(
        "inputs", help="inspect module inputs or plan a rebuild", description=dev_inputs.__doc__,
    )
    dev_inputs.add_arguments(inputs)
    inputs.set_defaults(handler=dev_inputs.report, command_parser=inputs)

    tasks = commands.add_parser(
        "tasks-check", help="check a generated Tasks workspace", description=check_tasks.__doc__,
    )
    check_tasks.add_arguments(tasks)
    tasks.set_defaults(handler=check_tasks.report, command_parser=tasks)

    workspace = commands.add_parser(
        "workspace-plan", help="compare explicit local module snapshots",
        description=workspace_plan.__doc__,
    )
    workspace_plan.add_arguments(workspace)
    workspace.set_defaults(handler=workspace_plan.report, command_parser=workspace)

    version = commands.add_parser(
        "version", help="show this checkout's declared module and version",
    )
    version.set_defaults(handler=report_version, command_parser=version)

    args = parser.parse_args()
    return args.handler(args.command_parser, args)


if __name__ == "__main__":
    raise SystemExit(main())
