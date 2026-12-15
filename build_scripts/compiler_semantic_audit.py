"""Project: FreeBASIC semantic audits
File: compiler_semantic_audit.py
Purpose: Check semantic exports against frozen source files and generated code.
Responsibilities: Freeze reader dependencies, bound execution, validate provenance, and compare modes.
This file intentionally does NOT contain: source selection or BASIC name resolution.
"""

from __future__ import annotations

from collections import Counter
import ast
import codecs
import hashlib
import os
from pathlib import Path
import shlex
import shutil
import signal
import subprocess


EMISSION_SUFFIX = {"gcc": ".c", "clang": ".c", "llvm": ".ll", "gas64": ".asm", "gas": ".asm"}
SEMANTIC_READER_FILES = (
    "sidecar.py",
    "semantic_binary.py",
    "semantic_member_selections.py",
    "semantic_nonfield_members.py",
    "semantic_macro_calls.py",
    "semantic_source_memory.py",
    "semantic_flow.py",
    "semantic_driver.py",
    "semantic_parser_observations.py",
    "semantic_receiver_context.py",
    "semantic_data.py",
    "semantic_emission_names.py",
    "semantic_namespace_visibility.py",
    "semantic_flags.py",
    "semantic_normalized_types.py",
    "semantic_layout.py",
    "semantic_frontend_abi.py",
    "semantic_backend_abi.py",
    "semantic_call_abi.py",
    "semantic_datatypes.py",
    "semantic_object_model.py",
    "semantic_object_operations.py",
    "semantic_startup.py",
    "semantic_accepted_declarations.py",
    "semantic_blocks.py",
    "semantic_lifetimes.py",
    "semantic_temporaries.py",
    "semantic_loads.py",
    "semantic_ir_flow.py",
    "semantic_effects.py",
    "diagnostic_context.py", "semantic_recovery.py", "semantic_skips.py", "semantic_declaration_recovery.py", "semantic_validity.py", "semantic_intrinsics.py", "semantic_resolution.py", "semantic_resolution_contexts.py", "semantic_lookup.py", "semantic_filters.py", "semantic_prototypes.py", "semantic_qualified_filters.py", "semantic_contexts.py", "semantic_procedure_state.py", "semantic_tokens.py",
    "semantic_load_payloads.py",
    "semantic_literals.py",
    "semantic_queries.py",
    "semantic_selects.py",
    "semantic_select_lowering.py",
    "semantic_declarations.py",
    "semantic_procedures.py",
    "semantic_aggregate_access.py",
    "semantic_string_declarations.py",
    "semantic_repetitions.py",
    "aggregate_fields.py",
    "semantic_callbacks.py",
    "semantic_array_storage.py",
    "semantic_enums.py",
    "semantic_iif.py",
    "semantic_if.py",
    "semantic_if_arms.py",
    "semantic_assignment_inputs.py",
    "semantic_assignment_storage.py",
    "semantic_abi_policy.py",
    "semantic_header_policy.py",
    "semantic_namespace_inputs.py",
    "semantic_result_inputs.py",
    "semantic_exit_inputs.py",
    "semantic_option_routes.py",
    "semantic_literal_inputs.py",
    "semantic_construction_inputs.py",
    "semantic_temporary_construction.py",
    "semantic_type_spellings.py",
    "semantic_logical_storage.py",
    "semantic_comments.py",
    "semantic_variable_names.py",
    "semantic_primitive_types.py",
    "semantic_for_entry.py",
)


def freeze_semantic_reader(root: Path, destination: Path) -> tuple[str, ...]:
    """Copy the reader roots and their complete local Python import closure."""
    source = root / "tests" / "semantic-sidecar"
    pending = list(SEMANTIC_READER_FILES)
    copied = set()
    # Reader modules are siblings. Inspect imports without executing the
    # source, including imports inside validation functions. A visited set
    # handles intentional cycles through sidecar's shared wire helpers.
    while pending:
        name = pending.pop()
        if name in copied:
            continue
        path = source / name
        if not path.is_file():
            raise FileNotFoundError("Semantic reader dependency is missing: " + str(path))
        data = path.read_bytes()
        imports = ast.parse(data, filename=str(path))
        for node in ast.walk(imports):
            if isinstance(node, ast.Import):
                modules = [alias.name for alias in node.names]
            elif isinstance(node, ast.ImportFrom) and node.level == 0 and node.module:
                modules = [node.module]
            else:
                continue
            for module in modules:
                local = module.split(".", 1)[0] + ".py"
                if (source / local).is_file() and local not in copied:
                    pending.append(local)
        # Copy the exact bytes inspected above, so a concurrent source edit
        # cannot change an import after its dependency list was captured.
        (destination / name).write_bytes(data)
        copied.add(name)
    return tuple(sorted(copied))


def digest(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def invoke(command: list[str], cwd: Path, log: Path, timeout: int) -> int:
    with log.open("w", encoding="utf-8") as stream:
        stream.write("$ " + shlex.join(command) + "\n")
        stream.flush()
        process = subprocess.Popen(command, cwd=cwd, stdin=subprocess.DEVNULL,
                                   stdout=stream, stderr=subprocess.STDOUT, start_new_session=True)
        try:
            return process.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            # Terminate the compiler's process group, including any tool it
            # launched, rather than leaving a child behind after a failed job.
            if os.name == "nt":
                taskkill = shutil.which("taskkill")
                if taskkill is None:
                    system_root = os.environ.get("SystemRoot", r"C:\Windows")
                    taskkill = str(Path(system_root) / "System32" / "taskkill.exe")
                try:
                    subprocess.run([taskkill, "/PID", str(process.pid), "/T", "/F"],
                                   stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                   stderr=subprocess.DEVNULL, timeout=5, check=False)
                except (OSError, subprocess.TimeoutExpired):
                    pass
                if process.poll() is None:
                    process.kill()
                process.wait()
            else:
                os.killpg(process.pid, signal.SIGTERM)
                try:
                    process.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    os.killpg(process.pid, signal.SIGKILL)
                    process.wait()
            return 124


def emission_hashes(modules: list[Path], backend: str, destination: Path,
                    emitted_paths: list[Path] | None = None) -> dict[str, str]:
    destination.mkdir()
    result = {}
    for index, module in enumerate(modules):
        path = emitted_paths[index] if emitted_paths is not None else module.with_suffix(EMISSION_SUFFIX[backend])
        if not path.is_file():
            raise ValueError("Compiler did not produce emission for " + str(module))
        name = path.name if emitted_paths is not None else module.name
        shutil.copy2(path, destination / path.name)
        result[name] = digest(path)
    return result


def module_path_identity(path: str | Path) -> str:
    """Normalize host path spelling before comparing compiler module records."""
    return os.path.normcase(os.path.normpath(os.fspath(path)))


def physical_lines(path: Path) -> list[str]:
    data = path.read_bytes()
    for bom, encoding in ((codecs.BOM_UTF32_LE, "utf-32"), (codecs.BOM_UTF32_BE, "utf-32"),
                          (codecs.BOM_UTF16_LE, "utf-16"), (codecs.BOM_UTF16_BE, "utf-16"),
                          (codecs.BOM_UTF8, "utf-8-sig")):
        if data.startswith(bom):
            return data.decode(encoding).splitlines()
    # Unmarked legacy sources can contain single-byte comments. Preserve
    # those bytes while still counting UTF-8 text in editor UTF-16 columns.
    return data.decode("utf-8", errors="surrogateescape").splitlines()


def audit_source_ranges(model) -> dict[str, int]:
    from sidecar import source_range

    dependencies = {row[1] for row in model.records["D"]}
    if model.footer[11] != "1":
        raise ValueError("Corpus dependency list is incomplete")
    if not {row[1] for row in model.records["M"]} <= dependencies:
        raise ValueError("Committed module is missing from its dependencies")
    lines = {}
    counts = Counter()
    for tag, flag_column, range_column in (("B", 3, 4), ("E", 2, 3), ("I", 5, 6), ("O", 4, 5)):
        for row in model.records[tag]:
            if row[flag_column] != "1":
                continue
            filename, start_line, start_column, end_line, end_column = source_range(row, range_column)
            if filename not in dependencies:
                raise ValueError("Physical source fact is missing its dependency: " + filename)
            if filename not in lines:
                lines[filename] = physical_lines(Path(filename))
            source = lines[filename]
            if start_line > len(source) or end_line > len(source):
                raise ValueError("Physical range extends beyond its source: " + repr(row))
            for line, column in ((start_line, start_column), (end_line, end_column)):
                width = len(source[line - 1].encode("utf-16-le", errors="surrogatepass")) // 2
                if column > width:
                    raise ValueError("Physical range extends beyond its source line: " + repr(row))
            counts[tag] += 1
    return dict(counts)


def expression_facts(model) -> Counter:
    # Full and compact modes use separate identity domains. Compare exact
    # parser-selected source/type/operator facts with identity fields removed.
    return Counter(tuple(row[2:13] + row[15:]) for row in model.records["E"])


def audit_exports(common: list[str], modules: list[Path], work: Path,
                  backend: str, timeout: int, private_emissions: bool = False,
                  cwd: Path | None = None, keep_going: bool = False,
                  modes: tuple[str, ...] = ("off", "full", "expressions")) -> dict:
    from sidecar import Model

    if (not modes or modes[0] != "off" or len(set(modes)) != len(modes)
            or any(mode not in ("off", "full", "expressions") for mode in modes)):
        raise ValueError("Semantic audit modes must start with off and contain unique known modes")

    full = None
    baseline = None
    record = {"backend": backend, "modules": len(modules), "modes": {}}
    module_arguments = list(map(str, modules))
    emitted_paths = None
    if private_emissions:
        # Project builds can compile the same helper under different options.
        # Route emissions per invocation while keeping frozen source locations
        # and include resolution unchanged across the three export modes.
        emitted = work / "emitted"
        emitted.mkdir()
        module_arguments = []
        emitted_paths = []
        for index, module in enumerate(modules):
            object_path = emitted / (str(index) + "-" + module.stem + ".o")
            module_arguments += ["-o", str(object_path), str(module)]
            emitted_paths.append(object_path.with_suffix(EMISSION_SUFFIX[backend]))
    errors = []
    for mode in modes:
        model_path = work / (mode + ".tsv")
        option = [] if mode == "off" else [
            "-semantic-model" if mode == "full" else "-semantic-model-expressions", str(model_path)]
        command = [*common, *option, *module_arguments]
        record["modes"][mode] = {}
        try:
            status = invoke(command, cwd or modules[0].parent, work / (mode + ".log"), timeout)
            record["modes"][mode]["status"] = status
            if status != 0:
                raise ValueError(f"{mode} compiler exited with {status}; see {work / (mode + '.log')}")
            emitted = emission_hashes(modules, backend, work / mode, emitted_paths)
            record["modes"][mode]["emission_sha256"] = emitted
            if mode == "off":
                baseline = emitted
                record["modes"][mode]["passed"] = True
                continue
            if baseline is not None and emitted != baseline:
                raise ValueError("Semantic export changed emitted program code in " + mode + " mode")
            model = Model.read(model_path, expressions_only=mode == "expressions")
            actual_modules = [module_path_identity(row[1]) for row in model.records["M"]]
            expected_modules = [module_path_identity(module) for module in modules]
            if actual_modules != expected_modules:
                raise ValueError("Semantic export changed or omitted a translation unit")
            if mode == "full" and any(context[5] != backend for context in model.contexts):
                raise ValueError("Semantic export reported the wrong emission backend")
            record["modes"][mode]["records"] = {tag: len(rows) for tag, rows in model.records.items()}
            record["modes"][mode]["physical_ranges"] = audit_source_ranges(model)
            if mode == "full":
                full = model
                record["modes"][mode]["symbol_classes"] = dict(Counter(row[3] for row in model.types.values()))
                record["modes"][mode]["node_kinds"] = dict(Counter(
                    model.properties["node", identity]["kind"] for identity in model.nodes))
            elif full is not None:
                # Full exports also contain pre-conversion inputs and selected
                # operand snapshots. Compare the native parser phase directly
                # when its independent sequence/closure contract is available.
                # Older producers retain the original exact E comparison.
                full_parser = all(full.capabilities[module].get("parser-expression-observations") == "available"
                                  for module in range(1, len(full.contexts) + 1))
                compact_parser = all(model.capabilities[module].get("parser-expression-observations") == "available"
                                     for module in range(1, len(model.contexts) + 1))
                if full_parser != compact_parser:
                    raise ValueError("Full and compact parser observation coverage differs")
                if full_parser:
                    if model.parser_observations != full.parser_observations:
                        raise ValueError("Full and compact native parser observations differ")
                    record["parser_observation_counts"] = {str(module): len(events)
                                                           for module, events in model.parser_observations.items()}
                elif expression_facts(model) != expression_facts(full):
                    raise ValueError("Full and compact expression facts differ")
                if model.records["D"] != full.records["D"]:
                    raise ValueError("Full and compact dependency closures differ")
            record["modes"][mode]["passed"] = True
        except (ValueError, OSError) as error:
            if not keep_going:
                raise
            # A full model may exceed its documented staging budget while
            # compact export still works. Preserve both outcomes and the
            # disabled control, without accepting this whole case as passing.
            record["modes"][mode]["passed"] = False
            record["modes"][mode]["error"] = str(error)
            errors.append(str(error))
    record["passed"] = not errors
    if errors:
        record["error"] = "; ".join(errors)
    return record


# end of compiler_semantic_audit.py
