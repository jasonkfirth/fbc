#!/usr/bin/env python3
"""
    Project: Tiko Windows CE host compiler bridge
    ---------------------------------------------

    File: test_tiko_fbc_host_bridge.py

    Purpose:

        Check the host-side bridge request parsing, path mapping, log capture,
        and return-code relay without starting the CE emulator.

    Responsibilities:

        - exercise quoted CE paths containing spaces
        - run a controlled fake compiler through the bridge protocol
        - verify output, log, and nonzero compiler status handling

    This file intentionally does NOT contain:

        - FBC compiler or linker code
        - CERF startup or user-interface automation
        - a replacement for the installed Tiko F5 qualification
"""

from __future__ import annotations

import importlib.util
from pathlib import Path
import tempfile
import unittest


SCRIPT_PATH = Path(__file__).with_name("tiko-fbc-host-bridge.py")
SPEC = importlib.util.spec_from_file_location("tiko_fbc_host_bridge", SCRIPT_PATH)
if SPEC is None or SPEC.loader is None:
    raise RuntimeError("could not load tiko-fbc-host-bridge.py")
BRIDGE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(BRIDGE)


class TikoFbcHostBridgeTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory(prefix="tiko-ce-bridge-test-")
        self.root = Path(self.temporary.name)
        self.share = self.root / "share"
        self.package = self.share / "Tiko"
        self.work = self.package / "workspace with spaces"
        self.work.mkdir(parents=True)
        self.source = self.work / "bridge smoke.bas"
        self.source.write_text('print "bridge smoke"\n', encoding="utf-8")
        self.request = self.package / "fbc-bridge.request"
        self.response = self.package / "fbc-bridge.response"
        self.compiler = self.root / "fake-fbc"
        self.compiler.write_text(
            "#!/usr/bin/env python3\n"
            "import pathlib, sys\n"
            "args = sys.argv[1:]\n"
            "if '--fail' in args:\n"
            "    print('FAKE_COMPILER_FAILURE')\n"
            "    raise SystemExit(23)\n"
            "out = pathlib.Path(args[args.index('-x') + 1])\n"
            "out.write_bytes(b'fake CE executable')\n"
            "print('FAKE_COMPILER_PASS')\n",
            encoding="utf-8",
        )
        self.compiler.chmod(0o755)

    def tearDown(self) -> None:
        self.temporary.cleanup()

    def request_text(self, extra_arguments: str = "") -> str:
        guest_log = r"\Storage Card\Tiko\workspace with spaces\build.log"
        guest_cwd = r"\Storage Card\Tiko\workspace with spaces"
        guest_output = r"\Storage Card\Tiko\workspace with spaces\bridge smoke.exe"
        guest_source = r"\Storage Card\Tiko\workspace with spaces\bridge smoke.bas"
        return (
            'args=--tiko-log "' + guest_log + '" --tiko-cwd "' + guest_cwd +
            '" -- -x "' + guest_output + '" "' + guest_source + '" ' +
            extra_arguments + "\r\n"
        )

    def test_quoted_storage_card_paths_compile_and_capture_output(self) -> None:
        self.request.write_text(self.request_text(), encoding="utf-8")
        BRIDGE.compile_request(
            self.request, self.response, self.share, self.compiler, "arm-mingw32ce-"
        )

        self.assertEqual(self.response.read_text(encoding="ascii").strip(), "0")
        output_path = self.work / "bridge smoke.exe"
        self.assertEqual(output_path.read_bytes(), b"fake CE executable")
        self.assertIn("FAKE_COMPILER_PASS", (self.work / "build.log").read_text())

    def test_nonzero_compiler_status_reaches_the_guest_response(self) -> None:
        self.request.write_text(self.request_text("--fail"), encoding="utf-8")
        BRIDGE.compile_request(
            self.request, self.response, self.share, self.compiler, "arm-mingw32ce-"
        )

        self.assertEqual(self.response.read_text(encoding="ascii").strip(), "23")
        self.assertIn("FAKE_COMPILER_FAILURE", (self.work / "build.log").read_text())
        self.assertFalse((self.work / "bridge smoke.exe").exists())

    def test_storage_card_paths_cannot_escape_the_shared_root(self) -> None:
        with self.assertRaises(ValueError):
            BRIDGE.map_storage_path(r"\Storage Card\..\outside", self.share)


if __name__ == "__main__":
    unittest.main()


# end of test_tiko_fbc_host_bridge.py
