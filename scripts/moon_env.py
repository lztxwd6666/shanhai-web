"""Prepare the installed MoonBit toolchain environment for a child process."""

import os


def moon_environment() -> dict[str, str]:
    """Keep relative toolchain paths anchored at the caller, not the build cwd."""
    env = os.environ.copy()
    if "PATH" in env:
        env["PATH"] = os.pathsep.join(
            os.path.abspath(entry or ".") for entry in env["PATH"].split(os.pathsep)
        )
    if env.get("MOON_HOME"):
        env["MOON_HOME"] = os.path.abspath(env["MOON_HOME"])
    return env
