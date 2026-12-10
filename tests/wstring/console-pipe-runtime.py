#!/usr/bin/env python3
"""
Project: FreeBASIC compiler regression tests
File: console-pipe-runtime.py
Purpose: Check prompted INPUT and LINE INPUT through redirected stdin.
Responsibilities: Compile FB and QB cases and verify prompts arrive before input.
This file intentionally does NOT contain console drivers or terminal control.
"""

import os
from pathlib import Path
import queue
import subprocess
import sys
import tempfile
import threading
import time


FB_INPUT = """
dim token as ustring, line_text as ustring
dim wide_token as wstring * 16, wide_line as wstring * 16
dim long_line as ustring
input "INPUT_READY: ", token
if token <> uchr(&h3A9) then end 1
line input "LINE_READY: ", line_text
if line_text <> uchr(&h4E2D) + uchr(&h1F642) then end 2
input "WIDE_INPUT_READY: ", wide_token
if wide_token <> wchr(&h3A9) then end 3
line input "WIDE_LINE_READY: ", wide_line
if wide_line <> wchr(&h4E2D) then end 4
line input "LONG_LINE_READY: ", long_line
if long_line <> ustring(510, "a") + uchr(&h1F642) then end 5
print "PASS"
"""

QB_INPUT = """
dim token$, line_text$
input "INPUT_READY: ", token$
if token$ <> chr$(&hCE) + chr$(&hA9) then end 1
line input "LINE_READY: ", line_text$
if line_text$ <> chr$(&hE4) + chr$(&hB8) + chr$(&hAD) then end 2
print "PASS"
"""


def compile_program(compiler, folder, name, source, dialect=None):
    source_path = folder / (name + ".bas")
    executable_name = name + (".exe" if os.name == "nt" else "")
    executable = folder / executable_name
    source_path.write_text(source, encoding="ascii")
    command = list(compiler)
    if dialect is not None:
        command.extend(["-lang", dialect])
    command.extend([source_path.name, "-x", executable_name])
    result = subprocess.run(
        command, cwd=folder, capture_output=True, text=True,
        timeout=30, check=False,
    )
    if result.returncode:
        raise RuntimeError(
            f"{name} failed to compile:\n{result.stdout}{result.stderr}"
        )
    return executable


def check_prompt_pipe(executable, folder, exchanges):
    process = subprocess.Popen(
        [executable], cwd=folder, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
    )
    chunks = queue.Queue()

    def read_output():
        while True:
            chunk = os.read(process.stdout.fileno(), 4096)
            if not chunk:
                break
            chunks.put(chunk)
        chunks.put(None)

    reader = threading.Thread(target=read_output, daemon=True)
    reader.start()
    output = bytearray()
    stream_closed = False

    try:
        for prompt, input_line in exchanges:
            deadline = time.monotonic() + 5
            output_start = len(output)
            while prompt not in output and time.monotonic() < deadline:
                try:
                    chunk = chunks.get(timeout=max(0, deadline - time.monotonic()))
                except queue.Empty:
                    break
                if chunk is None:
                    stream_closed = True
                    break
                output.extend(chunk)
            if prompt not in output:
                raise RuntimeError(
                    f"{executable.name} did not flush {prompt!r}: {bytes(output)!r}"
                )
            if output[output_start:] != prompt:
                raise RuntimeError(
                    f"{executable.name} wrote unexpected text before input: "
                    f"{bytes(output[output_start:])!r}"
                )
            process.stdin.write(input_line)
            process.stdin.flush()

        process.stdin.close()
        exit_code = process.wait(timeout=5)
        reader.join(timeout=5)
        while not stream_closed:
            try:
                chunk = chunks.get_nowait()
            except queue.Empty:
                break
            if chunk is None:
                stream_closed = True
            else:
                output.extend(chunk)

        if exit_code or b"PASS" not in output:
            raise RuntimeError(
                f"{executable.name} exited {exit_code}: {bytes(output)!r}"
            )
    finally:
        if process.poll() is None:
            process.kill()
            process.wait()
        if not process.stdin.closed:
            process.stdin.close()


def main():
    compiler = sys.argv[1:]
    if compiler and compiler[0] == "--":
        compiler.pop(0)
    if not compiler:
        raise SystemExit("pass the FreeBASIC compiler command after --")

    with tempfile.TemporaryDirectory(prefix="fbc-console-pipe-") as temporary:
        folder = Path(temporary)
        fb_input = compile_program(compiler, folder, "fb-input", FB_INPUT)
        qb_input = compile_program(compiler, folder, "qb-input", QB_INPUT, "qb")

        check_prompt_pipe(fb_input, folder, [
            (b"INPUT_READY: ", "Ω\n".encode()),
            (b"LINE_READY: ", "中🙂\n".encode()),
            (b"WIDE_INPUT_READY: ", "Ω\n".encode()),
            (b"WIDE_LINE_READY: ", "中\n".encode()),
            (b"LONG_LINE_READY: ", ("a" * 510 + "🙂\n").encode()),
        ])
        check_prompt_pipe(qb_input, folder, [
            (b"INPUT_READY: ", "Ω\n".encode()),
            (b"LINE_READY: ", "中\n".encode()),
        ])

    print("Redirected INPUT prompts and UTF-8 lines passed")


if __name__ == "__main__":
    main()

# end of console-pipe-runtime.py
