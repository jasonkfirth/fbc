#!/usr/bin/env python3
"""
Project: Tiko Windows CE host build bridge
-------------------------------------------

File: tiko-fbc-host-bridge.py

Purpose:

Compile Tiko's Windows CE F5 requests with a packaged cross SDK.

Responsibilities:

    - watch the shared Storage Card for a CE compiler proxy request
    - translate guest storage-card paths into host shared-folder paths
    - run the selected FreeBASIC CE cross compiler
    - publish the compiler exit status back to the guest

This file intentionally does NOT contain:

    - Windows CE ROM or emulator startup logic
    - Tiko user-interface automation
    - FreeBASIC SDK or CeGCC build rules
"""

from __future__ import annotations

import argparse
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time


REQUEST_NAME = "fbc-bridge.request"
RESPONSE_NAME = "fbc-bridge.response"


def parse_windows_arguments(command_line: str) -> list[str]:
    """Parse the simple quoted arguments emitted by Tiko's Windows driver."""
    result: list[str] = []
    token: list[str] = []
    quoted = False
    token_started = False

    for character in command_line:
        if character == '"':
            quoted = not quoted
            token_started = True
        elif character in " \t" and not quoted:
            if token_started:
                result.append("".join(token))
                token.clear()
                token_started = False
        else:
            token.append(character)
            token_started = True

    if quoted:
        raise ValueError("unclosed quote in compiler request")
    if token_started:
        result.append("".join(token))
    return result


def map_storage_path(value: str, share_root: Path) -> str:
    prefix = "\\Storage Card\\"
    if value.lower().startswith(prefix.lower()):
        relative = value[len(prefix):].replace("\\", "/")
        resolved = (share_root / relative).resolve()
        root = share_root.resolve()
        if resolved != root and root not in resolved.parents:
            raise ValueError("compiler path escapes the CERF shared folder")
        return str(resolved)
    return value


def translate_arguments(arguments: list[str], share_root: Path) -> list[str]:
    return [map_storage_path(argument, share_root) for argument in arguments]


def parse_bridge_command(
    command_line: str, share_root: Path, bridge_root: Path
) -> tuple[Path, Path, list[str]]:
    """Extract Tiko's log and working directory before forwarding FBC args."""
    arguments = parse_windows_arguments(command_line)
    if arguments and arguments[0] == "--tiko-log":
        if len(arguments) < 6 or arguments[2] != "--tiko-cwd" or arguments[4] != "--":
            raise ValueError("Tiko bridge command is missing its log, directory, or FBC arguments")
        log_path = Path(map_storage_path(arguments[1], share_root)).resolve()
        working_directory = Path(map_storage_path(arguments[3], share_root)).resolve()
        compiler_arguments = arguments[5:]
    else:
        # Keep the standalone -version probe useful for bridge diagnostics.
        log_path = bridge_root / "fbc-bridge-host.log"
        working_directory = bridge_root
        compiler_arguments = arguments

    share_path = share_root.resolve()
    for path in (log_path, working_directory):
        if path != share_path and share_path not in path.parents:
            raise ValueError("bridge path is outside the shared Storage Card")
    if not compiler_arguments:
        raise ValueError("bridge command does not contain FreeBASIC arguments")
    return log_path, working_directory, compiler_arguments


def write_response(path: Path, exit_code: int) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(
        "w", encoding="ascii", dir=path.parent, delete=False
    ) as response_file:
        response_file.write(f"{exit_code}\r\n")
        temporary_path = Path(response_file.name)
    os.replace(temporary_path, path)


def compile_request(
    request_path: Path,
    response_path: Path,
    share_root: Path,
    compiler: Path,
    tool_prefix: str | None,
) -> None:
    request_text = request_path.read_text(encoding="utf-8", errors="replace")
    command_line = next(
        (line[5:] for line in request_text.splitlines() if line.startswith("args=")),
        None,
    )
    if command_line is None:
        raise ValueError("request is missing its args field")

    host_log_path, working_directory, guest_arguments = parse_bridge_command(
        command_line, share_root, request_path.parent
    )
    host_arguments = translate_arguments(guest_arguments, share_root)
    for index, argument in enumerate(host_arguments[:-1]):
        if argument in ("-x", "-o"):
            output_path = Path(host_arguments[index + 1])
            if not output_path.is_absolute():
                output_path = working_directory / output_path
            if share_root.resolve() not in output_path.resolve().parents:
                raise ValueError("compiler output path is outside the shared Storage Card")
            if output_path.exists():
                output_path.unlink()
    environment = os.environ.copy()
    if tool_prefix:
        environment["WINCE_ARM_TOOL_PREFIX"] = tool_prefix

    if not working_directory.is_dir():
        raise ValueError("compiler working directory is missing from the shared Storage Card")
    host_log_path.parent.mkdir(parents=True, exist_ok=True)
    with host_log_path.open("wb") as log_file:
        log_file.write((repr([str(compiler), *host_arguments]) + "\n").encode())
        log_file.flush()
        result = subprocess.run(
            [str(compiler), *host_arguments],
            cwd=working_directory,
            env=environment,
            stdout=log_file,
            stderr=subprocess.STDOUT,
            check=False,
            timeout=300,
        )
    write_response(response_path, result.returncode)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--share", required=True, type=Path)
    parser.add_argument("--compiler", required=True, type=Path)
    parser.add_argument("--tool-prefix")
    parser.add_argument("--relative-root", default="Tiko")
    parser.add_argument("--poll-interval", type=float, default=0.2)
    args = parser.parse_args()

    share_root = args.share.resolve(strict=True)
    relative_root = Path(args.relative_root)
    if relative_root.is_absolute() or ".." in relative_root.parts:
        parser.error("--relative-root must stay below the shared Storage Card")
    bridge_root = (share_root / relative_root).resolve()
    if share_root not in bridge_root.parents:
        parser.error("--relative-root must stay below the shared Storage Card")
    request_path = bridge_root / REQUEST_NAME
    response_path = bridge_root / RESPONSE_NAME
    if not args.compiler.is_file():
        parser.error(f"cross compiler not found: {args.compiler}")

    while True:
        if request_path.is_file() and not response_path.exists():
            try:
                compile_request(
                    request_path,
                    response_path,
                    share_root,
                    args.compiler.resolve(strict=True),
                    args.tool_prefix,
                )
            except (OSError, ValueError, subprocess.SubprocessError) as error:
                print(f"FBC bridge failed: {error}", file=sys.stderr, flush=True)
                write_response(response_path, 1)

            while request_path.exists():
                time.sleep(args.poll_interval)
        time.sleep(args.poll_interval)


if __name__ == "__main__":
    raise SystemExit(main())


# end of tiko-fbc-host-bridge.py
