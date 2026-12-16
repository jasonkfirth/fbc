"""Project: FreeBASIC semantic transport qualification
File: test_binary_transport.py
Purpose: Verify producer/consumer agreement and content-based incremental reuse.
Responsibilities: Compare exact facts, reject damaged models, exercise cache invalidation.
This file intentionally does NOT replace the semantic graph regression suite.
"""

from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import struct
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

from semantic_binary import MAGIC, decode, read_rows
from sidecar import Model


class BinaryTransportTests(unittest.TestCase):
    root: Path
    compiler: Path
    linter: Path
    linter_root: Path
    link_compiler: Path
    receipts: list[dict] = []

    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix="fbc-binary-")
        self.addCleanup(self.directory.cleanup)
        self.work = Path(self.directory.name)
        self.source = self.work / "sample.bas"
        self.source.write_text(
            "' Project: Semantic transport regression\n"
            "' File: sample.bas\n"
            "' Purpose: Keep compiler facts observable across both transports.\n"
            "' Responsibilities: Exercise macros, calls, arithmetic and includes.\n"
            "' This file intentionally does NOT require external devices.\n"
            '#include once "crt/string.bi"\n'
            '#define DivideValue(a, b) ((a) \\ (b))\n'
            "function Quotient(byval numerator as long, byval divisor as long) as long\n"
            "    return DivideValue(numerator, divisor)\n"
            "end function\n"
            "print Quotient(7, 2)\n"
            "' end of sample.bas\n", encoding="ascii")

    def invoke(self, arguments: list[str], *, expected: int = 0, environment=None) -> subprocess.CompletedProcess:
        result = subprocess.run(arguments, cwd=self.work, env=environment, capture_output=True, text=True, timeout=180)
        self.assertEqual(result.returncode, expected, result.stdout + result.stderr)
        return result

    def compile(self, mode="full", text=False, bundle=False, stable_types=False) -> Path:
        path = self.work / (mode + ("-text" if text else "-binary"))
        option = {"full": "-semantic-model", "bindings": "-semantic-model-bindings",
                  "expressions": "-semantic-model-expressions"}[mode]
        if bundle:
            option = "-semantic-bundle"
        command = [str(self.compiler), "-prefix", str(self.root), "-i", str(self.root / "inc"),
                   "-r", "-gen", "gcc", "-o", str(self.work / "module.c"), option, str(path)]
        if text:
            command += ["-semantic-model-text"]
        if stable_types:
            # Match the linter's compiler query. Native dtype IDs differ for
            # this compiler fork, notably in aggregate pointer analysis.
            command += ["-semantic-type-abi", "stable-v1"]
        self.invoke(command + [str(self.source)])
        return path.with_suffix(".fbcsem") if bundle else path

    def lint(self, sources: list[Path], *, extra=(), expected=0, default_profile=False,
             environment=None) -> tuple[dict[str, int], str]:
        start = time.perf_counter()
        selection = ["--profile", "strict"] if default_profile else ["--select", "FBL-NUM-027"]
        configuration = [] if "--config" in extra else ["--no-config"]
        result = self.invoke([str(self.linter), *configuration, "--compiler", str(self.compiler),
                              "--compiler-prefix", str(self.root), *selection,
                              "--require-semantic", "--timings", "--jobs", "1", *extra,
                              *(str(source) for source in sources)], expected=expected, environment=environment)
        output = result.stdout + result.stderr
        values = {key: int(value) for key, value in re.findall(r"([a-z_]+)=\s*(\d+)", output)}
        values["wall_ms"] = round((time.perf_counter() - start) * 1000)
        if expected == 0:
            self.assertEqual(values.get("operational_errors"), 0, output)
            self.assertEqual(values.get("semantic_accepted"), len(sources), output)
        return values, output

    def test_shared_contract_copies(self):
        self.invoke([sys.executable, str(self.root / "build_scripts/update-semantic-binary-contract.py"),
                     "--root", str(self.root), "--linter-root", str(self.linter_root)])
        for filename in ("fbc-semantic-elements.bi", "fbc-semantic-binary.bi"):
            self.assertEqual((self.root / "inc" / filename).read_bytes(),
                             (self.linter_root / "src" / filename).read_bytes(), filename)

    def test_unavailable_compiler_status_stays_structured(self):
        for rule in ("FBL-ENUM-001", "FBL-ENUM-002", "FBL-ENUM-003", "FBL-ENUM-004",
                     "FBL-ENUM-005", "FBL-ENUM-006"):
            for required in (False, True):
                status_option = "--require-semantic" if required else "--show-semantic"
                result = self.invoke([str(self.linter), "--no-config", "--format", "jsonl", "--quiet",
                                      "--select", rule, status_option, "--compiler", str(self.work / "missing.exe"),
                                      str(self.source)], expected=2 if required else 0)
                rows = [json.loads(line) for line in result.stdout.splitlines() if line.strip()]
                statuses = [row for row in rows if row["type"] == "semantic"]
                self.assertEqual(len(statuses), 1, result.stdout)
                self.assertEqual(statuses[0]["reason"], "compiler-not-found", result.stdout)
                self.assertFalse(statuses[0]["accepted"], result.stdout)
                self.assertEqual(rows[-1]["operational_errors"], int(required), result.stdout)

    def test_native_codec_values_and_rollback(self):
        executable = self.work / "codec.exe"
        self.invoke([str(self.link_compiler), "-w", "all", "-exx", "-i", str(self.root / "inc"),
                     "-o", str(self.work / "codec.o"),
                     str(self.root / "tests/semantic-sidecar/test_binary_codec.bas"), "-x", str(executable)])
        result = self.invoke([str(executable), str(self.work / "codec.model")])
        self.assertIn("SEMANTIC_BINARY_CODEC_PASS", result.stdout)

    def test_constructor_observations_survive_binary_transport(self):
        self.source.write_text(
            'type Item\n'
            '    value as long\n'
            '    declare constructor()\n'
            '    declare constructor(byval initial as long)\n'
            'end type\n'
            'constructor Item()\n'
            '    value = 0\n'
            'end constructor\n'
            'constructor Item(byval initial as long)\n'
            '    value = initial\n'
            'end constructor\n'
            'dim named as Item\n'
            'dim converted as Item = 1\n'
            'var temporary = Item(2)\n'
            '#define MAKE_ITEM Item(3)\n'
            'dim expanded as Item = MAKE_ITEM\n'
            'dim elements() as Item\n'
            'redim elements(0 to 1)\n', encoding="ascii")
        for mode in ("full", "bindings", "expressions"):
            with self.subTest(mode=mode):
                binary = self.compile(mode)
                binary_emission = (self.work / "module.c").read_bytes()
                text = self.compile(mode, text=True)
                self.assertEqual((self.work / "module.c").read_bytes(), binary_emission)
                self.assertEqual(decode(binary.read_bytes()), text.read_bytes().replace(b"\r\n", b"\n"))
                model = Model.read(binary, bindings_only=mode == "bindings", expressions_only=mode == "expressions")
                for prefix, feature, width in (("construction-observation", "implicit-construction-inputs", 6),
                                               ("temporary-construction", "temporary-construction-inputs", 4)):
                    rows = [row for row in model.records["K"] if row[3].startswith(prefix + ":")]
                    self.assertEqual(model.capabilities[1][feature], "available" if mode == "full" else "unavailable")
                    if mode == "full":
                        self.assertTrue(rows)
                        self.assertTrue(all(len(row[4].split("\t")) == width for row in rows))
                        closure = [row[4] for row in model.records["K"] if row[3] == prefix + "-count:1"]
                        self.assertEqual(closure, [str(len(rows))])
                    else:
                        self.assertFalse(rows)
                if mode == "full":
                    self.assertTrue(any(row[3].startswith("construction-observation:") and
                                        row[4].split("\t")[2] == "redim-constructor" for row in model.records["K"]))
                    reader = self.build_native_reader()
                    self.invoke([str(reader), str(binary), "valid"])

    def test_virtual_call_assignment_storage_matches_expression(self):
        self.source.write_text(
            "' Project: Semantic transport regression\n' File: sample.bas\n"
            "' Purpose: Retain the source virtual callee in assignment storage.\n"
            "' Responsibilities: Match the original expression and storage facts.\n"
            "' This file intentionally does NOT lower a second executable call.\n"
            'type Phase extends Object\n'
            '    declare virtual function Value() as long\n'
            'end type\n'
            'function Phase.Value() as long\n    return 1\nend function\n'
            'dim instance as Phase\ndim receiver as Phase ptr = @instance\n'
            'dim result as long\nresult = receiver->Value()\nprint result\n'
            "' end of sample.bas\n", encoding="ascii")
        binary = self.compile()
        text = self.compile(text=True)
        self.assertEqual(decode(binary.read_bytes()), text.read_bytes().replace(b"\r\n", b"\n"))
        Model.read(binary)
        Model.read(text)
        reader = self.build_native_reader()
        self.invoke([str(reader), str(binary), "valid"])
        self.invoke([str(reader), str(text), "valid"])

    def test_portable_cache_io_and_lease(self):
        stable = self.work / "stable.bin"
        stable.write_bytes(b"A" * 4096)
        executable = self.work / "cache-io.exe"
        self.invoke([str(self.link_compiler), "-w", "all", "-mt", "-exx", "-o", str(self.work / "cache-io.o"),
                     str(self.linter_root / "test_semantic_io.bas"), "-x", str(executable)])
        arguments = [str(executable), str(stable), hashlib.sha256(stable.read_bytes()).hexdigest(), str(self.work)]
        result = self.invoke(arguments)
        self.assertIn("SEMANTIC_CACHE_PORTABLE_IO_PASS", result.stdout)
        # A second process must miss the busy lease. Killing its owner must
        # release the OS lock without a stale directory or manual recovery.
        holder = subprocess.Popen(arguments + ["hold"], stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                  text=True, encoding="utf-8")
        try:
            self.assertEqual(holder.stdout.readline().strip(), "SEMANTIC_CACHE_LEASE_HELD")
            blocked = self.invoke(arguments + ["probe"], expected=3)
        finally:
            holder.kill()
            holder.communicate(timeout=10)
        probe = self.invoke(arguments + ["probe"])
        self.assertIn("SEMANTIC_CACHE_LEASE_PASS", probe.stdout)

    def test_concurrent_processes_and_prefetch_reuse(self):
        sources = [self.source]
        for index in range(2):
            source = self.work / f"worker{index}.bas"
            source.write_bytes(self.source.read_bytes().replace(b"Quotient", f"Quotient{index}".encode("ascii")))
            sources.append(source)
        options = ("--semantic-cache", str(self.work / "cache"), "--jobs", "4")
        with ThreadPoolExecutor(max_workers=3) as workers:
            results = list(workers.map(lambda _: self.lint(sources, extra=options), range(3)))
        findings = lambda output: [line for line in output.splitlines() if "): " in line]
        for _, output in results[1:]:
            self.assertEqual(findings(results[0][1]), findings(output))
        warm, output = self.lint(sources, extra=options)
        self.assertEqual(warm.get("semantic_compiler_runs"), 0, output)
        self.assertEqual(warm.get("semantic_scan_cache_hits"), len(sources), output)

    def test_exact_facts_in_all_modes(self):
        receipt = {"test": "transport-parity", "modes": {}}
        for mode in ("full", "bindings", "expressions"):
            binary = self.compile(mode)
            text = self.compile(mode, text=True)
            self.assertTrue(binary.read_bytes().startswith(MAGIC))
            self.assertEqual(decode(binary.read_bytes()), text.read_bytes().replace(b"\r\n", b"\n"))
            Model.read(binary, bindings_only=mode == "bindings", expressions_only=mode == "expressions")
            # Host INTEGER width must not change the unsigned datatype wire
            # fields, especially the statement/label invalid-type sentinel.
            for row in read_rows(binary):
                fields = row.split(b"\t")
                dtype_field = {b"S": 4, b"T": 6, b"N": 8, b"E": 12}.get(fields[0])
                if dtype_field is not None:
                    self.assertGreaterEqual(int(fields[dtype_field]), 0)
                    self.assertLessEqual(int(fields[dtype_field]), 0xffffffff)
            receipt["modes"][mode] = {"binary_bytes": binary.stat().st_size, "text_bytes": text.stat().st_size}
        self.receipts.append(receipt)

    def test_dependency_receipts_and_frozen_reader(self):
        def load_script(filename):
            spec = importlib.util.spec_from_file_location(filename, self.root / "build_scripts" / filename)
            module = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(module)
            return module

        self.source = self.source.rename(self.work / "sample%literal.bas")
        binary = self.compile()
        text = self.compile(text=True)
        self.assertEqual(list(read_rows(binary)), list(read_rows(text)))
        receipts = load_script("lint-compiler-sources.py")
        sources = receipts.model_sources(binary)
        self.assertEqual(sources, receipts.model_sources(text))
        self.assertIn(str(self.source.resolve()), sources)
        frozen = self.work / "frozen-reader"
        frozen.mkdir()
        load_script("compiler_semantic_audit.py").freeze_semantic_reader(self.root, frozen)
        self.invoke([sys.executable, "-I", "-c",
                     "import sys; from pathlib import Path; sys.path.insert(0, sys.argv[1]); "
                     "from sidecar import Model; Model.read(Path(sys.argv[2]))",
                     str(frozen), str(binary)])
        damaged = self.work / "incomplete.model"
        damaged.write_bytes(binary.read_bytes()[:-1])
        with self.assertRaises(ValueError):
            receipts.model_sources(damaged)

    def test_bundle_source_inventory(self):
        # The native reader supplies the same path bytes as the independent
        # decoder. A literal percent must not trigger a second unescape.
        self.source = self.source.rename(self.work / "space %25.bas")
        binary = self.compile(bundle=True)
        script = self.root / "build_scripts/lint-compiler-sources.py"
        spec = importlib.util.spec_from_file_location("compiler_lint", script)
        controller = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(controller)
        result = self.invoke([str(self.linter), "--no-config", "--require-semantic",
                              "--compiler", str(self.compiler), "--compiler-prefix", str(self.root),
                              "--semantic-root", str(self.source), "--semantic-bundle", str(binary.with_suffix("")),
                              "--select", "FBL-NUM-027", "--format", "jsonl", "--show-semantic-sources",
                              "--no-semantic-cache", "--jobs", "1", str(self.source)])
        output = [json.loads(line) for line in result.stdout.splitlines() if line.startswith("{")]
        files = [row for row in output if row["type"] == "semantic-source"]
        count, = [row["count"] for row in output if row["type"] == "semantic-source-count"]
        sources = controller.reported_sources(files, count, self.source)
        self.assertEqual(sources, controller.model_sources(binary))
        self.assertTrue(controller.fresh(sources))
        self.source.write_text("print 42\n", encoding="ascii")
        self.assertFalse(controller.fresh(sources))
        for damaged in (files[:-1], files + [files[0]], [dict(files[0], sha256="bad")] + files[1:]):
            with self.assertRaises(ValueError):
                controller.reported_sources(damaged, count, self.source)
        with self.assertRaises(ValueError):
            controller.reported_sources(files + [files[0]], count + 1, self.source)
        with self.assertRaises(ValueError):
            controller.reported_sources(files, count, self.work / "missing.bas")

    def bundle_findings(self, rules):
        binary = self.compile(bundle=True, stable_types=True)
        result = self.invoke([str(self.linter), "--no-config", "--require-semantic",
                              "--compiler", str(self.compiler), "--compiler-prefix", str(self.root),
                              "--semantic-root", str(self.source), "--semantic-bundle", str(binary.with_suffix("")),
                              "--select", rules, "--format", "jsonl", str(self.source)])
        rows = [json.loads(line) for line in result.stdout.splitlines() if line.startswith("{")]
        summary, = [row for row in rows if row["type"] == "summary"]
        self.assertEqual(summary["semantic_accepted"], 1)
        self.assertEqual(summary["operational_errors"], 0)
        return [(r["rule"], r["line"]) for r in rows if r["type"] == "finding"]

    def test_bundle_temporary_string_evaluations(self):
        from driver_inputs import text_rows

        self.source.write_text('''\
' FreeBASIC semantic tests. File: sample.bas
' Expand the first token before a statement owns the call.
#macro show_text( value )
    print value
#endmacro
show_text( __FB_EVAL__( wstr("a""b") ) )
show_text( __FB_EVAL__( wstr("next") ) )
' end of sample.bas
''', encoding="ascii")
        prefix = self.work / "evaluation"
        self.invoke([str(self.compiler), "-prefix", str(self.root), "-i", str(self.root / "inc"),
                     "-r", "-gen", "gcc", "-o", str(self.work / "module.c"),
                     "-semantic-bundle", str(prefix), "-semantic-extra-facts",
                     "hints,initializers,literal-groups,numeric-conversions",
                     str(self.source)])
        options = ("--semantic-bundle", str(prefix), "--semantic-root", str(self.source), "--no-semantic-cache")
        path = prefix.with_suffix(".fbcsem")
        model = Model.read(path)
        self.lint([self.source], extra=options, default_profile=True)
        path.write_bytes(text_rows(model.rows).encode("utf-8"))
        self.lint([self.source], extra=options, default_profile=True)

        for damaged in ("operand", "buffer", "count"):
            with self.subTest(damaged=damaged):
                rows = [row.copy() for row in model.rows]
                if damaged == "operand":
                    first, second = [row for row in rows if row[0] == "K" and row[3] == "string-intrinsic-argument-1"]
                    second[4] = first[4]
                else:
                    key = "native-evaluation:2" if damaged == "buffer" else "native-evaluation-counts"
                    event, = [row for row in rows if row[0] == "K" and row[3] == key]
                    fields = event[4].split("\t")
                    if damaged == "buffer":
                        fields[1] = "2"
                    else:
                        fields[2] = "1"
                    event[4] = "\t".join(fields)
                path.write_bytes(text_rows(rows).encode("utf-8"))
                with self.assertRaises(ValueError):
                    Model.read(path)
                values, output = self.lint([self.source], extra=options, expected=2)
                self.assertEqual(values.get("semantic_accepted"), 0, output)

    def test_bundle_directive_array_bounds(self):
        from driver_inputs import text_rows

        self.source.write_text("""\
' FreeBASIC semantic tests. File: sample.bas
' Compare directive bounds with a query owned by PRINT.
dim values(3 to 7, -2 to 5) as long
#assert ubound(values) = 7
#if lbound(values, 2) = -2
    print ubound(values, 2)
#endif
' end of sample.bas
""", encoding="ascii")
        path = self.compile(bundle=True, stable_types=True)
        options = ("--semantic-bundle", str(path.with_suffix("")), "--semantic-root", str(self.source),
                   "--no-semantic-cache")
        self.lint([self.source], extra=options)
        model = Model.read(path)
        queries = {identity: facts for (domain, identity), facts in model.properties.items()
                   if domain == "expression" and "array-bound-kind" in facts}
        self.assertEqual(len(queries), 3)
        directives = [(identity, facts) for identity, facts in queries.items()
                      if ("expression", identity) not in model.statement_owners]
        self.assertCountEqual([(facts["array-bound-kind"], facts["array-bound-dimension-explicit"])
                               for _, facts in directives], [("upper", "0"), ("lower", "1")])

        # Recount the unmodified rows first. Each damaged model must fail
        # on its missing context, independently of the transport checks.
        path.write_bytes(text_rows(model.rows).encode("utf-8"))
        self.lint([self.source], extra=options)
        for identity, facts in directives:
            for subject in {identity, int(facts["array-bound-selected-dimension"]),
                            int(facts["array-bound-dimension"])} - {0}:
                with self.subTest(query=identity, subject=subject):
                    marker = ["K", "expression", str(subject), "preprocessor-expression", "1"]
                    self.assertIn(marker, model.rows)
                    path.write_bytes(text_rows([row for row in model.rows if row != marker]).encode("utf-8"))
                    with self.assertRaises(ValueError):
                        Model.read(path)
                    values, output = self.lint([self.source], extra=options, expected=2)
                    self.assertEqual(values.get("semantic_accepted"), 0, output)

    def test_bundle_pointer_field_guard(self):
        # The receiver itself remains unguarded. Only the separate
        # allocation is known to be non-null after the early return.
        self.source.write_text("""\
' FreeBASIC semantic tests. File: sample.bas
' Guard an allocated buffer with two field reads.
type plan
    flags as integer ptr
end type
sub check(byval owner as plan ptr)
    dim as plan proof
    var known = cptr(ubyte ptr,callocate(32))
    proof.flags = callocate(32)
    if owner->flags = 0 or known = 0 or proof.flags = 0 then
        deallocate known
        deallocate proof.flags
        return
    end if
    known[2] = 1
    deallocate known
    deallocate proof.flags
end sub
' end of sample.bas
""", encoding="ascii")
        sites = self.bundle_findings("FBL-PTR-001,FBL-PTR-002,FBL-PTR-003")
        self.assertEqual(sites, [("FBL-PTR-001", 10)])

    def test_bundle_deep_call_arguments(self):
        # Each string concatenation lowers to a CALL and an ARG. Together
        # they cross the depth limit even though the expression itself fits.
        values = " + ".join(["convert(*x)"] * 66)
        self.source.write_text(
            "' FreeBASIC semantic tests. File: sample.bas\n"
            "' Inspect the deep call tree without executing it.\n"
            "declare function convert(byval i as integer) as string\n"
            "sub process(byval x as integer ptr)\n"
            f"    dim as string result = {values}\n"
            "end sub\n"
            "' end of sample.bas\n", encoding="ascii")
        sites = self.bundle_findings("FBL-PTR-001,FBL-PTR-035")
        self.assertEqual(sites, [("FBL-PTR-001", 5)])

    def test_bundle_handle_state(self):
        # Over 262144 logical flags, still well below the byte budget when
        # packed. Clearing one field must preserve its neighbors at the join.
        locals_ = "".join(f"    dim as holder saved{k}\n" for k in range(200))
        copies = "".join(f"    saved{k % 200} = a\n" for k in range(1400))
        source = f"""\
' FreeBASIC semantic tests. File: sample.bas
' Exercise aggregate pointer lifetimes without linking or executing the code.
type holder
    p as long ptr
end type
dim shared escaped as holder
sub copy_handles(byval choose as integer)
    dim as long x
    dim as holder a, b, c, d, e, f, g, h, i, j
{locals_}    a.p = @x
    b = a
    c = b
    d = c
    e = d
    f = e
    g = f
    h = g
    i = h
    j = i
{copies}    if choose then
        h.p = 0
    else
        h.p = 0
        i.p = 0
    end if
    escaped = h
    escaped = i
    escaped = j
end sub
' end of sample.bas
"""
        self.source.write_text(source, encoding="ascii")
        sites = self.bundle_findings("FBL-PTR-011,FBL-PTR-012")
        expected = [("FBL-PTR-011", source.splitlines().index("    escaped = " + name) + 1)
                    for name in ("i", "j")]
        self.assertEqual(sites, expected)

    def test_bundle_runtime_for_step(self):
        self.source.write_text("""\
' FreeBASIC tests. File: sample.bas
' Exercise explicit and implicit FOR steps in branch comparisons.
sub scan(byval n as integer, byval count as integer)
    dim as integer i,j
    if count < 0 then
        for i = 0 to n step -count
            for j = i to n
                print j
            next
        next
    else
        for i = 0 to n step count
            for j = i to n
                print i
            next
        next
    end if
end sub
' end of sample.bas
""", encoding="ascii")
        self.assertEqual(self.bundle_findings("FBL-BOOL-009"), [])

    def test_bundle_with_body_local(self):
        # The scope is opened for the receiver. Its local snapshot precedes
        # the string declaration even though both variables share the scope.
        self.source.write_text("""\
' FreeBASIC semantic tests. File: sample.bas
' Check a WITH receiver whose array subscript needs a temporary.
type item
    value as integer
end type
type collection
    members(0 to 7) as item
end type
dim shared ctx as collection
sub choose(byval first as integer)
    for i as integer = 0 to 1
        with ctx.members(first+i)
            dim as string kind = "first"
            if .value = 2 then kind = "second"
            if .value = 3 then kind = "third"
        end with
    next
end sub
' end of sample.bas
""", encoding="ascii")
        self.assertEqual(self.bundle_findings("FBL-BOOL-009"), [])

    def test_bundle_expression_owners(self):
        # A directive has no statement owner. In contrast the optional
        # string retains its declaration owner inside the caller's copy.
        # Both are legitimate, and the two calls still differ by value.
        for formal in ('const string = ""', 'string = "0"'):
            with self.subTest(formal=formal):
                self.check_default_string_owner(formal)

    def check_default_string_owner(self, formal):
        self.source.write_text(
            "' FreeBASIC semantic tests. File: sample.bas\n"
            "' Exercise two expression owners without linking or running the calls.\n"
            "#assert sizeof(long) = sizeof(ulong)\n"
            f'declare sub record_event(byref tag_ as const string, byref role as {formal})\n'
            "sub choose_event(byval test as integer)\n"
            "    if test then\n"
            '        record_event("first")\n'
            "    else\n"
            '        record_event("second")\n'
            "    end if\n"
            "end sub\n"
            "' end of sample.bas\n", encoding="ascii")
        sites = self.bundle_findings("FBL-BOOL-009,FBL428,FBL-NUM-021")
        self.assertEqual(sites, [])

    def test_lint_worker_scratch_when_compiler_handle_closes_late(self):
        script = self.root / "build_scripts/lint-compiler-sources.py"
        spec = importlib.util.spec_from_file_location("compiler_lint", script)
        controller = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(controller)
        remove = controller.shutil.rmtree
        busy = PermissionError("sharing violation")
        busy.winerror = 32

        def release_on_retry(folder):
            if (folder / "context.c").exists():
                (folder / "context.c").unlink()
                raise busy
            remove(folder)

        with patch.object(controller.shutil, "rmtree", side_effect=release_on_retry) as cleanup:
            with self.assertRaisesRegex(controller.MemoryPressure, "paused"):
                with controller.worker_scratch(self.work, 0) as folder:
                    (folder / "context.c").touch()
                    (folder / "link.tmp").touch()
                    raise controller.MemoryPressure("paused")
            self.assertEqual(cleanup.call_count, 2)
            self.assertFalse(folder.exists())
        # Permission failures unrelated to sharing are reported immediately.
        with patch.object(controller.shutil, "rmtree", side_effect=PermissionError) as cleanup:
            with self.assertRaises(PermissionError):
                with controller.worker_scratch(self.work, 0):
                    pass
            cleanup.assert_called_once()
        with patch.object(controller.shutil, "rmtree", side_effect=busy), \
                patch.object(controller.time, "monotonic", side_effect=(0.0, 2.0)):
            with self.assertRaises(PermissionError):
                with controller.worker_scratch(self.work, 0):
                    pass

    def test_compiler_lint_disk_pressure_is_resumable(self):
        script = self.root / "build_scripts/lint-compiler-sources.py"
        spec = importlib.util.spec_from_file_location("compiler_lint", script)
        controller = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(controller)

        minimum = 10 * 1024**3
        with patch.object(controller.shutil, "disk_usage") as usage:
            usage.return_value.free = minimum
            controller.check_disk(self.work, minimum, "scratch")
            usage.return_value.free -= 1
            with self.assertRaisesRegex(controller.ResourcePressure, "scratch.*10 GiB") as stopped:
                controller.check_disk(self.work, minimum, "scratch")
            self.assertIsInstance(stopped.exception, controller.DiskPressure)
            # A filesystem error cannot be fixed by waiting for more space.
            usage.side_effect = FileNotFoundError(self.work)
            with self.assertRaises(FileNotFoundError):
                controller.check_disk(self.work, minimum, "scratch")

    def test_compiler_lint_worker_admission(self):
        script = self.root / "build_scripts/lint-compiler-sources.py"
        spec = importlib.util.spec_from_file_location("compiler_lint", script)
        controller = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(controller)
        reserve = controller.START_RAM_BYTES
        status = {"available_ram_bytes": reserve, "commit_available_bytes": reserve}
        with patch.object(controller, "memory_status", return_value=status):
            for key in status:
                self.assertTrue(controller.can_admit_worker(active=True))
                status[key] = reserve - 1
                self.assertFalse(controller.can_admit_worker(active=True))
                with self.assertRaises(controller.AdmissionPressure):
                    controller.can_admit_worker(active=False)
                # Recheck at launch even after winning a worker slot.
                with patch.object(controller.subprocess, "Popen") as launch:
                    with self.assertRaises(controller.AdmissionPressure):
                        controller.run(["unused"], root=self.work, timeout=1,
                                       temp_dir=self.work, required_headroom=0, job=None,
                                       cancelled=controller.Event())
                    launch.assert_not_called()
                status[key] = controller.MIN_RAM_BYTES
                self.assertFalse(controller.can_admit_worker(active=True))
                status[key] -= 1
                with self.assertRaises(controller.MemoryPressure) as stopped:
                    controller.can_admit_worker(active=True)
                self.assertNotIsInstance(stopped.exception, controller.AdmissionPressure)
                status[key] = reserve

    def test_compiler_lint_shared_headers_and_memory_pressure(self):
        script = self.root / "build_scripts/lint-compiler-sources.py"
        spec = importlib.util.spec_from_file_location("compiler_lint", script)
        controller = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(controller)
        self.assertEqual(controller.datatype_arguments(b"-semantic-bundle <prefix>"), [])
        self.assertEqual(controller.datatype_arguments(b"  -semantic-type-abi <name>"),
                         ["-semantic-type-abi", "stable-v1"])
        log = controller.unit_log(self.work, "ast/test.bas")
        log.write_bytes(b'{"type":"summary"}\n')
        logged = {"ast/test.bas": {"analysis_complete": True, "passed": False,
                                   "log_sha256": controller.digest(log)}}
        controller.verify_logs(self.work, logged, {"ast/test.bas": self.source})
        self.assertIn("ast/test.bas", logged)
        log.write_bytes(b'{"type"')
        controller.verify_logs(self.work, logged, {"ast/test.bas": self.source})
        self.assertEqual(logged, {})
        roots = ["ast/test.bas", "ast/second.bas"]
        limits = controller.worker_limits(roots, 1536, ["ast/second.bas=4096"])
        self.assertEqual(list(limits.values()), [1536 * 1024**2, 4096 * 1024**2])
        for invalid in (["outside.bas=4096"], ["ast/test.bas=0"], ["ast/test.bas=1"] * 2):
            with self.assertRaises(ValueError):
                controller.worker_limits(roots, 1536, invalid)
        warning = dict(type="finding", path=str(self.source), line=1, column=2,
                       severity="warning", rule="FBL-NUM-003", message="conversion")
        for name in roots:
            controller.unit_log(self.work, name).write_text(
                (json.dumps(warning) + "\n") * 2, encoding="utf-8")
        findings = controller.collect_findings(self.work, roots)
        self.assertEqual(findings["warnings_by_rule"], {"FBL-NUM-003": 1})
        self.assertEqual(findings["findings"], [dict(warning, units=roots)])
        self.assertEqual(controller.collect_findings(self.work, roots[:1])["findings"][0]["units"], roots[:1])
        shared = {str(self.source): controller.digest(self.source)}
        names = {"first": self.source, "second": self.source}
        summary = dict(errors=0, warnings=1, operational_errors=0, semantic_accepted=1,
                       semantic_unavailable=0, semantic_skipped=0)
        self.assertTrue(controller.analysis_complete(summary, 1))
        self.assertFalse(controller.analysis_complete(summary, 0))
        self.assertFalse(controller.analysis_complete(dict(summary, operational_errors=1), 1))
        self.assertFalse(controller.analysis_complete(dict(summary, semantic_skipped=1), 1))
        self.assertTrue(controller.analysis_complete(dict(summary, warnings=0), 0))
        records = {name: {"analysis_complete": True, "passed": True, "sources": shared} for name in names}
        receipt = {}
        records["first"]["passed"] = False
        controller.update_coverage(receipt, records, names, list(names))
        self.assertTrue(receipt["complete"])
        self.assertFalse(receipt["strict_passed"])
        self.assertEqual(receipt["coverage"]["with_diagnostics"], ["first"])
        records["first"]["passed"] = True
        with patch.object(controller, "digest", wraps=controller.digest) as digest:
            controller.update_coverage(receipt, records, names, list(names))
            self.assertTrue(receipt["complete"])
            self.assertTrue(receipt["strict_passed"])
            self.assertEqual(digest.call_count, 1)
            self.source.write_text("print 42\n", encoding="ascii")
            controller.update_coverage(receipt, records, names, list(names))
            self.assertFalse(receipt["complete"])
            self.assertEqual(receipt["coverage"]["accepted"], [])
            self.assertEqual(digest.call_count, 2)

        floor = controller.MIN_RAM_BYTES
        status = {"available_ram_bytes": floor, "commit_available_bytes": floor}
        with patch.object(controller, "memory_status", return_value=status):
            controller.check_memory(floor)
            for key in status:
                status[key] -= 1
                with self.assertRaises(controller.MemoryPressure):
                    controller.check_memory(floor)
                status[key] += 1

        # Drop commit headroom after mapping starts, before the footer.
        low = dict(status, commit_available_bytes=floor - 1)
        with patch.object(controller, "memory_status", side_effect=[status, low]), \
                patch.object(controller, "read_rows", return_value=[b"M"] * 8192):
            with self.assertRaises(controller.MemoryPressure):
                controller.model_sources(self.source, monitor_pressure=True)

    @unittest.skipUnless(sys.platform == "win32" and struct.calcsize("P") == 8, "Win64 worker")
    def test_compiler_lint_worker_timeout(self):
        script = self.root / "build_scripts/lint-compiler-sources.py"
        spec = importlib.util.spec_from_file_location("compiler_lint", script)
        controller = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(controller)
        # An inherited pipe stays open until the child also exits. If the
        # controller only kills the parent, communicate waits for the sleep.
        child = "import time; time.sleep(20)"
        parent = ("import subprocess, sys; "
                  f"subprocess.run([sys.executable, '-c', {child!r}])")
        job = controller.WorkerJob(256 * 1024**2)
        started = time.monotonic()
        try:
            with patch.object(controller, "check_memory"), self.assertRaises(subprocess.TimeoutExpired):
                controller.run([sys.executable, "-c", parent], root=self.work, timeout=1,
                               temp_dir=self.work, required_headroom=0, job=job,
                               cancelled=controller.Event())
            self.assertLess(time.monotonic() - started, 10)
        finally:
            job.close()

    def build_native_reader(self) -> Path:
        production = (self.linter_root / "src/fb_linter_semantic.bi").read_text(encoding="utf-8")
        pairs = [
            ("FBLINT_MAX_SEMANTIC_SYMBOL_TYPES", "FBLINT_TEST_SYMBOL_LIMIT"),
            ("FBLINT_MAX_SEMANTIC_MODEL_IDENTITIES", "FBLINT_TEST_MODEL_IDENTITY_LIMIT"),
            ("FBLINT_MAX_SEMANTIC_PROCEDURE_PARAMETERS", "FBLINT_TEST_PARAMETER_LIMIT"),
            ("FBLINT_SEMANTIC_MAX_INTEGER", "FBLINT_TEST_INTEGER_LIMIT"),
            *[("FBLINT_SEMANTIC_SYMBOL_CLASS_" + kind, "FBLINT_TEST_" + label + "_CLASS")
              for kind, label in [("VAR", "VARIABLE"), ("CONST", "CONSTANT"), ("PROC", "PROC"),
                                  ("PARAM", "PARAM"), ("FIELD", "FIELD"), ("ENUM", "ENUM"), ("STRUCT", "STRUCT")]],
            ("FBLINT_SEMANTIC_FBC_DATATYPE_ENUM", "FBLINT_TEST_DATATYPE_ENUM"),
        ]
        definitions = []
        for constant, parameter in pairs:
            # Production limits may share one named bound. Resolve only plain
            # decimal literals and constant aliases, without evaluating code.
            current = constant
            visited = set()
            while True:
                self.assertNotIn(current, visited, "Cyclic native reader constant: " + constant)
                visited.add(current)
                match = re.search(r"^Const " + current + r" As LongInt = ([A-Za-z_][A-Za-z_0-9]*|[0-9]+)\s*$",
                                  production, re.M)
                self.assertIsNotNone(match, current)
                value = match.group(1)
                if value.isdecimal():
                    break
                current = value
            definitions += ["-d", parameter + "=" + value]
        executable = self.work / "native-reader.exe"
        self.invoke([str(self.link_compiler), "-w", "all", "-exx", "-i", str(self.linter_root),
                     *definitions, "-o", str(self.work / "native-reader.o"),
                     str(self.linter_root / "test_semantic_schema27.bas"), "-x", str(executable)])
        return executable

    def test_native_field_index_matches_wire(self):
        executable = self.build_native_reader()
        self.invoke([str(executable), str(self.compile()), "valid"])
        self.invoke([str(executable), str(self.compile(text=True)), "valid"])

    def test_native_rejects_malformed_transport(self):
        model = self.compile(bundle=True)
        original = model.read_bytes()
        header_end = original.index(b"DATA\n") + len(b"DATA\n")
        header, body = original[:header_end], original[header_end:]
        first_size, = struct.unpack_from("<I", body)
        first_tag, first_count = body[4:6]
        self.assertEqual(first_count, 1)
        def first_frame(value: bytes) -> bytes:
            record = bytes([first_tag, first_count]) + value
            return header + struct.pack("<I", len(record)) + record + body[first_size + 4:]
        cases = {
            "truncated-header": header[:-3],
            "truncated-frame": original[:-1],
            "zero-length-frame": header + b"\0\0\0\0" + body,
            "oversized-frame": header + b"\xff\xff\xff\x7f" + body[4:],
            "trailing-data": original + b"\0",
            "forward-string-reference": first_frame(b"\x0b"),
            "noncanonical-integer": first_frame(b"\x81\0"),
            "empty-tuple": first_frame(b"\x07"),
            "nested-tuple": first_frame(b"\x17\x17\0\0\0"),
            "oversized-tuple": first_frame(b"\x8f\x10"),
            "tuple-without-capability": original.replace(b"cap\tstructured-values\t1\t1\n", b""),
            "duplicate-metadata": header.replace(b"DATA\n", b"producer\tduplicate\nDATA\n") + body,
            "missing-mode": original.replace(b"mode\tfull\n", b""),
            "unknown-mode": original.replace(b"mode\tfull\n", b"mode\tfuture\n"),
            "missing-layout": original.replace(next(line + b"\n" for line in header.splitlines()
                                                     if line.startswith(b"layout\t")), b""),
            "empty-capability": header.replace(b"DATA\n", b"cap\t\t1\t0\nDATA\n") + body,
            "invalid-capability-version": header.replace(b"DATA\n", b"cap\tfuture\t\t0\nDATA\n") + body,
            "header-control-byte": original.replace(b"dictionary\t", b"dictionary\t\x01", 1),
            "required-capability": header.replace(b"DATA\n", b"cap\tfuture-domain\t1\t1\nDATA\n") + body,
            "missing-capability": original.replace(b"cap\tsource-revisions\t1\t1\n", b""),
            "record-contract": original.replace(b"\tM\t2\t", b"\tM\t3\t", 1),
        }
        bundle = str(model.with_suffix(""))
        bundle_options = ("--semantic-bundle", bundle, "--semantic-root", str(self.source), "--no-semantic-cache")
        for name, damaged in cases.items():
            with self.subTest(name=name):
                model.write_bytes(damaged)
                with self.assertRaises(ValueError):
                    Model.read(model)
                values, output = self.lint([self.source], extra=bundle_options, expected=2)
                self.assertEqual(values.get("semantic_accepted"), 0, output)
                if name == "required-capability":
                    self.assertIn("unsupported-capability:future-domain", output)
        model.write_bytes(original.replace(b"DATA\n", b"cap\tfuture-domain\t1\t0\nDATA\n", 1))
        Model.read(model)
        self.lint([self.source], extra=bundle_options)

    def test_incremental_content_and_include_resolution(self):
        self.exercise_incremental(result_cache=False)

    def test_incremental_analysis_results(self):
        self.exercise_incremental(result_cache=True)

    def exercise_incremental(self, *, result_cache: bool):
        second = self.work / "second.bas"
        second.write_bytes(self.source.read_bytes().replace(b"Quotient", b"OtherQuotient"))
        sdk = self.work / "sdk"
        sdk.mkdir()
        header = sdk / "shared.bi"
        header.write_text("#define SHARED_NUMBER 7\n", encoding="ascii")
        for source in (self.source, second):
            source.write_bytes(b'#include once "shared.bi"\n' + source.read_bytes())
        options = ("--semantic-cache", str(self.work / "cache"), "--compiler-include", str(sdk))
        if not result_cache:
            options += ("--no-semantic-result-cache",)
        sources = [self.source, second]
        results = {}
        for phase in ("cold", "warm", "one-file", "include", "shadow", "project-index", "corrupt"):
            if phase == "one-file":
                metadata = self.source.stat()
                self.source.write_bytes(self.source.read_bytes().replace(b"Quotient(7, 2)", b"Quotient(9, 2)"))
                os.utime(self.source, ns=(metadata.st_atime_ns, metadata.st_mtime_ns))
            elif phase == "include":
                metadata = header.stat()
                header.write_text("#define SHARED_NUMBER 9\n", encoding="ascii")
                os.utime(header, ns=(metadata.st_atime_ns, metadata.st_mtime_ns))
            elif phase == "shadow":
                (self.work / "shared.bi").write_text("#define SHARED_NUMBER 5\n", encoding="ascii")
            elif phase == "project-index":
                second.write_bytes(second.read_bytes().replace(b"OtherQuotient", b"SecondQuotient"))
            elif phase == "corrupt":
                pattern = "scan-*.findings" if result_cache else "*.model"
                entries = sorted((self.work / "cache" / "fblint-v2").glob(pattern),
                                 key=lambda item: item.stat().st_mtime_ns, reverse=True)
                self.assertGreaterEqual(len(entries), 2)
                damaged = bytearray(entries[0].read_bytes())
                damaged[-1] ^= 1
                entries[0].write_bytes(damaged)
            values, output = self.lint(sources, extra=options)
            expected_runs = {"cold": 2, "warm": 0, "one-file": 1, "include": 2, "shadow": 2,
                             "project-index": 1, "corrupt": 1}[phase]
            if result_cache and phase == "corrupt":
                expected_runs = 0
            self.assertEqual(values.get("semantic_compiler_runs"), expected_runs, output)
            hits = values.get("semantic_disk_cache_hits", 0) + values.get("semantic_scan_cache_hits", 0)
            self.assertEqual(hits, 2 - expected_runs, output)
            if result_cache and phase in ("warm", "one-file"):
                self.assertEqual(values.get("semantic_scan_cache_hits"), 2 - expected_runs, output)
            self.assertEqual(values.get("warnings"), 2, output)
            results[phase] = values
        self.receipts.append({"test": "incremental-results" if result_cache else "incremental-models", "phases": results})

    def test_larger_module_analysis_reuse(self):
        # The include must arrive after identity 5000 to exercise sparse
        # file lookups. Each simple procedure consumes eight identities.
        functions = [
            f"function Quotient{index}(byval number as long) as long\n"
            "    return number \\ 2\nend function\n"
            for index in range(640)
        ]
        self.source.write_text("\n".join(functions) + '#include once "crt/string.bi"\nprint Quotient0(9)\n', encoding="ascii")
        binary = self.compile()
        text = self.compile(text=True)
        parsed = Model.read(binary)
        self.assertGreater(max(parsed.files), 5000)
        options = ("--semantic-cache", str(self.work / "cache"))
        cold, cold_output = self.lint([self.source], extra=options)
        warm, warm_output = self.lint([self.source], extra=options)
        self.assertEqual(cold.get("semantic_compiler_runs"), 1, cold_output)
        self.assertEqual(warm.get("semantic_compiler_runs"), 0, warm_output)
        self.assertEqual(warm.get("semantic_scan_cache_hits"), 1, warm_output)
        self.assertEqual([line for line in cold_output.splitlines() if ": warning " in line],
                         [line for line in warm_output.splitlines() if ": warning " in line])
        self.receipts.append({"test": "larger-module", "binary_bytes": binary.stat().st_size,
                              "text_bytes": text.stat().st_size, "cold": cold, "warm": warm})

    def test_macro_field_store_uses_original_inputs(self):
        # The member hook sees a store target outside cExpression. Its
        # optional receiver must not invalidate the macro's real operands.
        self.source.write_text(
            "' Project: FreeBASIC semantic tests\n"
            "' File: sample.bas\n"
            "' Purpose: Check member assignment completeness.\n"
            "' Responsibilities: Exercise a macro, a chain and a field read.\n"
            "' This file intentionally does NOT execute the stores.\n"
            "type State\n"
            "    flags as long\n"
            "    link as State ptr\n"
            "end type\n"
            "#define Mark(p) p->flags or= 1\n"
            "sub SetFlags(byval p as State ptr)\n"
            "    Mark(p)\n"
            "    p->link->flags = p->flags\n"
            "end sub\n"
            "' end of sample.bas\n", encoding="ascii")
        lines = self.source.read_text().splitlines()
        stores = {"Mark(p)", "p->link->flags = p->flags"}
        targets, coverage = {}, {}
        for row in read_rows(self.compile()):
            if row.startswith(b"ST\t"):
                # A macro can have a zero-width range. ST still identifies
                # its invocation line in the first coordinate after the path.
                fields = row.split(b"\t")
                line = int(fields[13])
                if 1 <= line <= len(lines) and lines[line - 1].strip() in stores:
                    targets[fields[1]] = lines[line - 1].strip()
            elif row.startswith(b"K\tsymbol\t"):
                _, _, _, key, status = row.split(b"\t")
                if key.startswith(b"parsed-expression-inputs:"):
                    coverage[key.split(b":")[1]] = status
        self.assertEqual(set(targets.values()), stores)
        for statement, source in targets.items():
            self.assertEqual(coverage[statement], b"available", source)
        cold, output = self.lint([self.source], extra=("--no-semantic-cache",), default_profile=True)
        self.assertEqual(cold.get("semantic_compiler_runs"), 1, output)
        self.assertEqual(cold.get("semantic_token_models"), 1, output)

    def test_default_profile_cached_findings_match(self):
        options = ("--semantic-cache", str(self.work / "cache"))
        cold, cold_output = self.lint([self.source], extra=options, default_profile=True)
        warm, warm_output = self.lint([self.source], extra=options, default_profile=True)
        self.assertEqual(cold.get("semantic_compiler_runs"), 1, cold_output)
        self.assertEqual(warm.get("semantic_compiler_runs"), 0, warm_output)
        self.assertEqual(warm.get("semantic_scan_cache_hits"), 1, warm_output)
        findings = lambda text: [line for line in text.splitlines() if "): " in line]
        self.assertEqual(findings(cold_output), findings(warm_output))
        self.receipts.append({"test": "default-profile", "cold": cold, "warm": warm})

    def test_shorter_cached_findings_replace_previous_bytes(self):
        self.source.write_text(
            "function Quotient(byval number as long) as long\n"
            "    return number \\ 2\nend function\nprint Quotient(7)\n", encoding="ascii")
        options = ("--semantic-cache", str(self.work / "cache"))
        first, output = self.lint([self.source], extra=options)
        self.assertEqual(first.get("warnings"), 1, output)
        self.source.write_bytes(self.source.read_bytes().replace(b"number \\ 2", b"number"))
        changed, output = self.lint([self.source], extra=options)
        self.assertEqual(changed.get("warnings"), 0, output)
        self.assertEqual(changed.get("semantic_scan_cache_stores"), 1, output)
        warm, output = self.lint([self.source], extra=options)
        self.assertEqual(warm.get("warnings"), 0, output)
        self.assertEqual(warm.get("semantic_scan_cache_hits"), 1, output)
        self.assertEqual(warm.get("semantic_compiler_runs"), 0, output)

    def test_cache_configuration_request_and_environment_identity(self):
        config = self.work / "lint.cfg"
        config.write_text("", encoding="ascii")
        options = ("--semantic-cache", str(self.work / "cache"), "--config", str(config))
        self.lint([self.source], extra=options)
        warm, output = self.lint([self.source], extra=options)
        self.assertEqual(warm.get("semantic_scan_cache_hits"), 1, output)
        # A valid configuration with different bytes invalidates findings,
        # while the unchanged compiler request can reuse its artifact.
        config.write_text("\n", encoding="ascii")
        changed, output = self.lint([self.source], extra=options)
        self.assertEqual(changed.get("semantic_scan_cache_hits"), 0, output)
        self.assertEqual(changed.get("semantic_disk_cache_hits"), 1, output)
        self.assertEqual(changed.get("semantic_compiler_runs"), 0, output)
        options += ("--compiler-define", "CACHE_REVISION=2")
        changed, output = self.lint([self.source], extra=options)
        self.assertEqual(changed.get("semantic_compiler_runs"), 1, output)
        environment = {**os.environ, "FBLINT_CACHE_TEST_STAMP": "different-environment"}
        changed, output = self.lint([self.source], extra=options, environment=environment)
        self.assertEqual(changed.get("semantic_compiler_runs"), 1, output)
        warm, output = self.lint([self.source], extra=options, environment=environment)
        self.assertEqual(warm.get("semantic_scan_cache_hits"), 1, output)
        uncached, output = self.lint([self.source], extra=(*options, "--no-semantic-cache"))
        self.assertEqual(uncached.get("semantic_compiler_runs"), 1, output)
        self.assertEqual(uncached.get("semantic_scan_cache_hits"), 0, output)
        self.assertEqual(uncached.get("semantic_disk_cache_stores"), 0, output)

    def test_shared_include_audit_is_deduplicated(self):
        sources = [self.source]
        for index in range(3):
            source = self.work / f"other{index}.bas"
            source.write_bytes(self.source.read_bytes().replace(b"Quotient", f"Quotient{index}".encode("ascii")))
            sources.append(source)
        options = ("--semantic-cache", str(self.work / "cache"))
        self.lint(sources, extra=options)
        warm, output = self.lint(sources, extra=options)
        unique_sources = set()
        for manifest in (self.work / "cache/fblint-v2").glob("scan-*.sources"):
            for line in manifest.read_text(encoding="ascii").splitlines():
                fields = line.split("\t")
                if fields[0] == "F":
                    unique_sources.add(fields[1])
        self.assertGreater(len(unique_sources), len(sources))
        self.assertEqual(warm.get("semantic_scan_cache_hits"), len(sources), output)
        self.assertEqual(warm.get("semantic_cache_source_hashes"), 2 * len(unique_sources), output)

    def test_volatile_predefined_inputs_are_not_cached(self):
        self.source.write_text('#define ReadClock __TIME__\nprint ReadClock\n', encoding="ascii")
        options = ("--semantic-cache", str(self.work / "cache"))
        for _ in range(2):
            values, output = self.lint([self.source], extra=options)
            self.assertEqual(values.get("semantic_compiler_runs"), 1, output)
            self.assertEqual(values.get("semantic_disk_cache_stores"), 0, output)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[2])
    parser.add_argument("--fbc", type=Path, required=True)
    parser.add_argument("--linter", type=Path, required=True)
    parser.add_argument("--linter-root", type=Path, default=Path("C:/fblint"))
    parser.add_argument("--link-fbc", type=Path, default=Path("C:/FreeBASIC/fbc64.exe"))
    parser.add_argument("--receipt", type=Path)
    parser.add_argument("--test", action="append")
    arguments = parser.parse_args()
    BinaryTransportTests.root = arguments.root.resolve()
    BinaryTransportTests.compiler = arguments.fbc.resolve()
    BinaryTransportTests.linter = arguments.linter.resolve()
    BinaryTransportTests.linter_root = arguments.linter_root.resolve()
    BinaryTransportTests.link_compiler = arguments.link_fbc.resolve()
    suite = (unittest.TestSuite(BinaryTransportTests(name) for name in arguments.test)
             if arguments.test else unittest.defaultTestLoader.loadTestsFromTestCase(BinaryTransportTests))
    result = unittest.TextTestRunner(verbosity=2, stream=sys.stdout).run(suite)
    if arguments.receipt:
        arguments.receipt.write_text(json.dumps(BinaryTransportTests.receipts, indent=2) + "\n")
    return 0 if result.wasSuccessful() else 1


if __name__ == "__main__":
    raise SystemExit(main())

# end of test_binary_transport.py
