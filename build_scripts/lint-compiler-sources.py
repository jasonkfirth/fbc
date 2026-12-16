#!/usr/bin/env python3
"""Project: FreeBASIC compiler qualification
File: lint-compiler-sources.py
Purpose: Complete resumable semantic lint of Make-selected compiler modules.
Responsibilities: Preserve build context, source freshness, and RAM/disk headroom.
This file intentionally does NOT build/install tools or treat source-only lint as proof.
"""
from __future__ import annotations

import argparse
from collections import Counter
from concurrent.futures import FIRST_COMPLETED, ThreadPoolExecutor, wait
from contextlib import contextmanager
import ctypes
import hashlib
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import tempfile
import time
from threading import Event

START_RAM_BYTES = 7 * 1024**3
MIN_RAM_BYTES = 9 * 1024**3 // 2
# Match FblintRequestedSourceFacts for --no-config --profile strict.
# External bundles bypass the linter's normal compiler request. Missing
# inputs otherwise surface only after an expensive whole-model analysis.
STRICT_SOURCE_FACTS = 'hints,initializers,literal-groups,numeric-conversions'


class MemoryStatusEx(ctypes.Structure):
    _fields_ = [
        ("dwLength", ctypes.c_ulong),
        ("dwMemoryLoad", ctypes.c_ulong),
        ("ullTotalPhys", ctypes.c_ulonglong),
        ("ullAvailPhys", ctypes.c_ulonglong),
        ("ullTotalPageFile", ctypes.c_ulonglong),
        ("ullAvailPageFile", ctypes.c_ulonglong),
        ("ullTotalVirtual", ctypes.c_ulonglong),
        ("ullAvailVirtual", ctypes.c_ulonglong),
        ("ullAvailExtendedVirtual", ctypes.c_ulonglong),
    ]


def memory_status() -> dict[str, int]:
    status = MemoryStatusEx()
    status.dwLength = ctypes.sizeof(status)
    if not ctypes.windll.kernel32.GlobalMemoryStatusEx(ctypes.byref(status)):
        raise OSError('GlobalMemoryStatusEx failed')
    return {
        'total_ram_bytes': status.ullTotalPhys,
        'available_ram_bytes': status.ullAvailPhys,
        'memory_load_percent': status.dwMemoryLoad,
        'commit_limit_bytes': status.ullTotalPageFile,
        'commit_available_bytes': status.ullAvailPageFile,
    }


class ResourcePressure(OSError):
    """Pause without classifying an interrupted unit as a failed analysis."""


class MemoryPressure(ResourcePressure):
    """Stop the pass before another compiler or query can start."""


class AdmissionPressure(MemoryPressure):
    """A new process must wait, but existing workers can still finish."""


class DiskPressure(ResourcePressure):
    """Keep the tool and scratch volumes above the free-space floor."""


def check_disk(path, minimum: int, label: str) -> None:
    if shutil.disk_usage(path).free < minimum:
        raise DiskPressure(f'{label} volume must retain {minimum / 1024**3:g} GiB of disk headroom')


def check_memory(minimum: int) -> None:
    # On Windows free physical pages and available commit are independent.
    # A process can run out of commit even while its working set fits in RAM.
    status = memory_status()
    for key, label in (('available_ram_bytes', 'RAM'), ('commit_available_bytes', 'commit')):
        if status[key] < minimum:
            raise MemoryPressure(f'Available {label} fell below {minimum / 1024**3:g} GiB')


def check_launch_memory() -> None:
    # The higher threshold reserves room for starting a process. A worker
    # already below its job limit may finish while this reserve recovers.
    try:
        check_memory(START_RAM_BYTES)
    except MemoryPressure as error:
        check_memory(MIN_RAM_BYTES)
        raise AdmissionPressure(str(error)) from error


def can_admit_worker(*, active: bool) -> bool:
    try:
        check_launch_memory()
    except AdmissionPressure:
        if not active:
            raise
        return False
    return True


sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'tests/semantic-sidecar'))
from semantic_binary import read_rows
from sidecar import unescape


def digest(path: Path) -> str:
    with path.open('rb') as source:
        return hashlib.file_digest(source, 'sha256').hexdigest()


def native_path(value: str) -> Path:
    # Make was queried in MSYS. FBC and fblint are native Windows programs.
    if len(value) > 3 and value[0] == '/' and value[2] == '/' and value[1].isalpha():
        value = value[1].upper() + ':' + value[2:]
    return Path(value).resolve()


def compiler_unit(value: str, source_root: Path) -> Path:
    # GNUmakefile emits compiler modules relative to src/compiler.
    if Path(value).is_absolute() or (
            len(value) > 3 and value[0] == '/' and value[2] == '/' and value[1].isalpha()):
        return native_path(value)
    return (source_root / value).resolve()


def save(path: Path, value: dict) -> None:
    temporary = path.with_suffix('.tmp')
    temporary.write_text(json.dumps(value, separators=(",", ":")) + '\n', encoding='utf-8')
    temporary.replace(path)


def analysis_complete(summary: dict, exit_code: int) -> bool:
    # --fail-on-warning returns 1 for findings. That result is reusable
    # only when the whole semantic analysis finished without tool errors.
    if any(type(summary.get(key)) is not int or summary[key] < 0 for key in ('warnings', 'errors')):
        return False
    expected = 1 if summary['warnings'] or summary['errors'] else 0
    return (exit_code == expected and summary['operational_errors'] == 0 and
            summary['semantic_accepted'] == 1 and summary['semantic_unavailable'] == 0 and
            summary['semantic_skipped'] == 0)


def update_coverage(receipt: dict, records: dict, names: dict, selected: list[str]) -> None:
    # Most compiler units share the same includes. Hash each physical path
    # once per snapshot, then discard the map before the next unit runs.
    hashes = {}
    current = {name: item for name, item in records.items()
               if name in names and isinstance(item, dict) and fresh(item.get('sources', {}), hashes)}
    accepted = [name for name, item in current.items() if item.get('analysis_complete')]
    failed = [name for name, item in current.items() if not item.get('analysis_complete')]
    clean = [name for name in accepted if current[name]['passed']]
    receipt['complete'] = set(records) == set(names) and len(accepted) == len(names)
    receipt['strict_passed'] = receipt['complete'] and len(clean) == len(names)
    receipt['coverage'] = {
        'accepted': accepted,
        'clean': clean,
        'with_diagnostics': [name for name in accepted if not current[name]['passed']],
        'failed': failed,
        'unrecorded': [name for name in names if name not in current],
        'selected': selected,
    }


def model_sources(model: Path, *, monitor_pressure: bool = False) -> dict[str, str]:
    sources = {}
    complete = False
    # The compiler has already exited. This process now holds the mapping
    # and builds a string dictionary of its own. Sample between batches to
    # keep system calls out of the per-field decoder.
    if monitor_pressure:
        check_memory(MIN_RAM_BYTES)
    for number, line in enumerate(read_rows(model), 1):
        if monitor_pressure and number % 8192 == 0:
            check_memory(MIN_RAM_BYTES)
        if complete:
            raise ValueError('Compiler model has records after its footer')
        if line.startswith(b'FILE\t'):
            fields = line.decode('ascii').split('\t')
            if len(fields) != 7 or fields[6] != 'regular':
                raise ValueError('Compiler model contains an unsupported source revision')
            # Compiler paths use byte-safe percent escapes in both transports.
            path = native_path(unescape(fields[2]))
            sources[str(path)] = fields[4]
        elif line.startswith(b'END\t'):
            complete = True
    if not complete:
        raise ValueError('Compiler model has no completion footer')
    if not sources:
        raise ValueError('Compiler model has no physical source revisions')
    return sources


def fresh(sources: dict[str, str], hashes: dict[str, str] | None = None) -> bool:
    if hashes is None:
        hashes = {}
    for path, expected in sources.items():
        if path not in hashes:
            source = Path(path)
            if not source.is_file():
                return False
            hashes[path] = digest(source)
        if hashes[path] != expected:
            return False
    return bool(sources)


# ---------------------------------------------------------------------------
# Worker lifetime and resource accounting
# ---------------------------------------------------------------------------

# Native Win64 layouts for QueryInformationJobObject. The API requires
# the exact structure size even when only the first two counters are read.
class JobLimits(ctypes.Structure):
    _fields_ = [
        ('process_time', ctypes.c_int64), ('job_time', ctypes.c_int64),
        ('flags', ctypes.c_uint32), ('min_working_set', ctypes.c_size_t),
        ('max_working_set', ctypes.c_size_t), ('processes', ctypes.c_uint32),
        ('affinity', ctypes.c_size_t), ('priority', ctypes.c_uint32),
        ('scheduling', ctypes.c_uint32), ('io_counters', ctypes.c_uint64 * 6),
        ('process_memory', ctypes.c_size_t), ('job_memory', ctypes.c_size_t),
        ('peak_process_memory', ctypes.c_size_t), ('peak_job_memory', ctypes.c_size_t),
    ]


class JobAccounting(ctypes.Structure):
    _fields_ = [
        ('user_time', ctypes.c_int64), ('kernel_time', ctypes.c_int64),
        ('period_user', ctypes.c_int64), ('period_kernel', ctypes.c_int64),
        ('faults', ctypes.c_uint32), ('total', ctypes.c_uint32),
        ('active', ctypes.c_uint32), ('terminated', ctypes.c_uint32),
    ]


class WorkerJob:
    """One Windows job owns a tool and any compiler queries it launches.

    The process handle from Popen remains valid until assignment. Closing
    the last job handle also stops descendants if the controller is killed.
    A worker never terminates processes belonging to another unit.
    """

    def __init__(self, limit: int):
        # Win64 JOBOBJECT_EXTENDED_LIMIT_INFORMATION uses SIZE_T for the
        # limits and peaks. Include the intervening IO_COUNTERS in the layout.
        if ctypes.sizeof(ctypes.c_void_p) != 8:
            raise OSError('Compiler lint jobs require 64-bit Python')
        self.api = ctypes.WinDLL('kernel32', use_last_error=True)
        self.api.CreateJobObjectW.restype = ctypes.c_void_p
        self.handle = ctypes.c_void_p(self.api.CreateJobObjectW(None, None))
        if not self.handle:
            raise ctypes.WinError(ctypes.get_last_error())
        self.limits = JobLimits()
        self.limits.flags = 0x2000 | 0x200  # KILL_ON_JOB_CLOSE and JOB_MEMORY
        self.limits.job_memory = limit
        self.peak = 0
        self.cpu = 0.0
        if not self.api.SetInformationJobObject(self.handle, 9, ctypes.byref(self.limits),
                                                ctypes.sizeof(self.limits)):
            error = ctypes.get_last_error()
            self.close()
            raise ctypes.WinError(error)

    def attach(self, process):
        if not self.api.AssignProcessToJobObject(self.handle, ctypes.c_void_p(int(process._handle))):
            error = ctypes.get_last_error()
            if process.poll() is None:
                process.kill()
                process.wait()
                raise ctypes.WinError(error)

    def sample(self):
        # JobObjectBasicAccountingInformation begins with user and kernel
        # time in 100 ns ticks. Both include exited children of this job.
        accounting = JobAccounting()
        for info, buffer in ((9, self.limits), (1, accounting)):
            if not self.api.QueryInformationJobObject(self.handle, info, ctypes.byref(buffer),
                                                      ctypes.sizeof(buffer), None):
                raise ctypes.WinError(ctypes.get_last_error())
        self.peak = self.limits.peak_job_memory
        self.cpu = (accounting.user_time + accounting.kernel_time) / 10_000_000

    def close(self):
        if self.handle:
            self.api.CloseHandle(self.handle)
            self.handle = None


@contextmanager
def worker_scratch(scratch: Path, slot: int):
    folder = Path(tempfile.mkdtemp(dir=scratch, prefix=f'worker-{slot}-'))
    try:
        yield folder
    finally:
        # Closing the Windows job stops all descendants, but waiting for
        # the linter alone can leave its compiler closing a model file.
        # Give those handles up to a second to drain on sharing violations.
        deadline = time.monotonic() + 1.0
        while True:
            try:
                shutil.rmtree(folder)
                break
            except PermissionError as exc:
                if getattr(exc, 'winerror', None) != 32 or time.monotonic() >= deadline:
                    raise
                time.sleep(0.05)


def run(command: list[str], *, root: Path, timeout: int, temp_dir: Path,
        required_headroom: int, job: WorkerJob, cancelled: Event, output=None):
    if cancelled.is_set():
        raise ResourcePressure('Pass interrupted')
    check_launch_memory()
    temp_dir.mkdir(parents=True, exist_ok=True)
    environment = os.environ.copy()
    environment.update(TEMP=str(temp_dir), TMP=str(temp_dir), TMPDIR=str(temp_dir))
    with subprocess.Popen(command, cwd=root, stdout=output or subprocess.PIPE,
                          stderr=subprocess.STDOUT, text=True, env=environment,
                          creationflags=subprocess.BELOW_NORMAL_PRIORITY_CLASS) as process:
        job.attach(process)
        try:
            deadline = time.monotonic() + timeout
            while True:
                remaining = deadline - time.monotonic()
                try:
                    stdout, _ = process.communicate(timeout=min(1, max(0.1, remaining)))
                    break
                except subprocess.TimeoutExpired:
                    if time.monotonic() >= deadline:
                        raise
                    if cancelled.is_set():
                        raise ResourcePressure("Pass interrupted")
                    check_memory(MIN_RAM_BYTES)
                    check_disk(command[0], required_headroom, 'Compiler or linter')
                    check_disk(temp_dir, required_headroom, 'Compiler lint scratch')
        except BaseException:
            # Closing the last job handle terminates the tree. Capture its
            # counters first so a timeout includes the expensive stage.
            try:
                job.sample()
            finally:
                job.close()
                process.communicate()
            raise
        job.sample()
        return subprocess.CompletedProcess(command, process.returncode, stdout or '', '')


def arguments(flags: str, includes: str) -> list[str]:
    tokens = shlex.split(flags)
    result = []
    index = 0
    while index < len(tokens):
        flag = tokens[index]
        if flag == '-e':
            result.append('--compiler-error-check')
            index += 1
        elif flag in ('-m', '-d'):
            result.extend(['--compiler-main' if flag == '-m' else '--compiler-define', tokens[index + 1]])
            index += 2
        elif flag in ('-w', '-maxerr', '-Wc'):
            # These are diagnostic/backend-C options. The external primary
            # export still uses them exactly; they do not select FB syntax.
            index += 2
        else:
            raise ValueError('Unrepresented frontend build option: ' + flag)
    extra = shlex.split(includes)
    if len(extra) % 2 or any(extra[i] != '-i' for i in range(0, len(extra), 2)):
        raise ValueError('Unrepresented compiler include flags')
    for index in range(1, len(extra), 2):
        result.extend(['--compiler-include', str(native_path(extra[index]))])
    return result


def datatype_arguments(compiler_help: bytes) -> list[str]:
    # Match Fblint's own compiler launcher. The native enum grew two slots
    # for 128-bit integers. In particular, a forward reference to a struct
    # must have the same IDs in the primary bundle and secondary queries.
    if b'-semantic-type-abi ' in compiler_help:
        return ['-semantic-type-abi', 'stable-v1']
    return []


# ---------------------------------------------------------------------------
# Per-unit evidence
# ---------------------------------------------------------------------------

def reported_sources(rows: list[dict], count: int, source: Path) -> dict[str, str]:
    # Only use the primary bundle's complete FILE inventory. Reject truncated
    # output and duplicate paths even when a summary happened to survive.
    if not 1 <= count <= 4096 or len(rows) != count:
        raise ValueError('Missing or incomplete semantic source inventory')
    sources = {}
    for row in rows:
        raw, expected = row.get('path_hex'), row.get('sha256')
        if not isinstance(raw, str) or not raw or not isinstance(expected, str) or len(expected) != 64:
            raise ValueError('Malformed semantic source record')
        name = bytes.fromhex(raw)
        if name.hex() != raw.lower() or b"\0" in name or bytes.fromhex(expected).hex() != expected:
            raise ValueError('Invalid source path bytes or SHA-256')
        path = native_path(name.decode('utf-8', errors='surrogateescape'))
        if path in sources:
            raise ValueError('Duplicate semantic source path')
        sources[path] = expected
    if source not in sources:
        raise ValueError('Compilation root missing from source inventory')
    return {str(path): value for path, value in sources.items()}


def unit_log(output: Path, name: str) -> Path:
    return output / (name.replace('/', '__').removesuffix('.bas') + '.jsonl')


def verify_logs(output: Path, records: dict, names: dict) -> None:
    # An interrupted retry or a partial copy can leave a valid results.json
    # beside a truncated findings log. Only recheck these at pass boundaries.
    for name in names:
        record = records.get(name)
        if record and record.get('analysis_complete'):
            log = unit_log(output, name)
            if not log.is_file() or digest(log) != record.get('log_sha256'):
                del records[name]


def worker_limits(names, default_mib, overrides):
    """Reserve extra commit only for named outliers in the Make graph."""
    limits = {name: default_mib * 1024**2 for name in names}
    seen = set()
    for option in overrides:
        name, _, amount = option.rpartition('=')
        if name not in limits or name in seen or not amount.isdecimal() or not 1 <= int(amount) <= 2**32:
            raise ValueError(f'Expected a unique Make unit and positive MiB limit, got {option!r}')
        seen.add(name)
        limits[name] = int(amount) * 1024**2
    return limits


def collect_findings(output, accepted):
    # Keep each diagnostic once with every translation unit that saw it.
    # A failed or interrupted analysis can leave a valid-looking prefix.
    findings = {}
    paths = {}
    for name in accepted:
        with unit_log(output, name).open(encoding='utf-8') as stream:
            for line in stream:
                if not line.startswith('{'):
                    continue
                row = json.loads(line)
                if row['type'] != 'finding':
                    continue
                path = row['path']
                if path not in paths:
                    paths[path] = str(native_path(path)).lower()
                key = (paths[path], row['line'], row['column'],
                       row['severity'], row['rule'], row['message'])
                finding = findings.setdefault(key, dict(row, units=[]))
                if not finding['units'] or finding['units'][-1] != name:
                    finding['units'].append(name)
    rows = list(findings.values())
    return {'findings': rows, 'rules': dict(Counter(row['rule'] for row in rows)),
            'severity': dict(Counter(row['severity'] for row in rows)),
            'warnings_by_rule': dict(Counter(row['rule'] for row in rows if row['severity'] == 'warning'))}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--resource-status', action='store_true',
                        help='Report physical RAM and commit headroom and exit')
    parser.add_argument('--compiler', type=Path)
    parser.add_argument('--linter', type=Path)
    parser.add_argument('--configuration', type=Path,
                        help='Output from the canonical compiler-lint-configuration Make query')
    parser.add_argument('--output', type=Path, default=Path('build/compiler-lint/pass'))
    parser.add_argument('--semantic-cache', type=Path,
                        help='Optional persistent cache for secondary queries')
    parser.add_argument('--allow-external-output', action='store_true',
                        help='Explicitly permit a dedicated result/scratch directory on another volume')
    parser.add_argument('--unit', action='append', help='Compiler-relative module; repeatable')
    parser.add_argument('--semantic-extra-facts', choices=('strict', 'all', 'none'), default='strict',
                        help='Request inputs for strict rules (default), all facts, or no extras')
    parser.add_argument('--jobs', type=int, default=1,
                        help='Independent compiler units at once, subject to available memory (default 1)')
    parser.add_argument('--worker-memory-mib', type=int, default=3072,
                        help='Commit ceiling for each tool and its child compilers (default 3072 MiB)')
    parser.add_argument('--unit-memory-mib', action='append', default=[], metavar='UNIT=MIB',
                        help='Override the job ceiling for a specific Make unit (repeatable)')
    parser.add_argument('--timeout', type=int, default=600)
    parser.add_argument('--retry-failed', action='store_true')
    parser.add_argument('--stop-on-failure', action='store_true',
                        help='Preserve a completed failing root and stop before repeating its failure elsewhere')
    options = parser.parse_args()
    if options.resource_status:
        print(json.dumps(memory_status()))
        return 0
    if not (options.compiler and options.linter and options.configuration):
        parser.error('--compiler, --linter, and --configuration are required for a lint run')
    root = Path(__file__).resolve().parents[1]
    compiler = options.compiler.resolve(strict=True)
    linter = options.linter.resolve(strict=True)
    configuration = options.configuration.resolve(strict=True)
    output = options.output.resolve()
    if not 1 <= options.jobs <= (os.cpu_count() or 1) or not 1 <= options.worker_memory_mib <= 2**32:
        parser.error('Use a positive job count within the logical CPU count and a valid memory limit')
    if options.timeout <= 0 or output == Path(output.anchor):
        parser.error('Use a positive timeout and a dedicated output directory')
    if not output.is_relative_to(root / 'build') and not options.allow_external_output:
        parser.error('External result directories require --allow-external-output')
    required_headroom = 10 * 1024 ** 3
    for label, tool in (('compiler', compiler), ('linter', linter)):
        check_disk(tool, required_headroom, label)
    check_memory(START_RAM_BYTES)
    output.mkdir(parents=True, exist_ok=True)
    check_disk(output, required_headroom, 'Compiler lint scratch')
    scratch = output / 'scratch'
    scratch.mkdir(exist_ok=True)
    # The controller already retains each complete result. Avoid storing
    # hundreds of expanded query bundles unless a cache was requested.
    semantic_cache = options.semantic_cache.resolve() if options.semantic_cache else None
    if semantic_cache:
        semantic_cache.mkdir(parents=True, exist_ok=True)
    settings = dict(line[5:].split('=', 1) for line in configuration.read_text(
        encoding='utf-8-sig').splitlines() if line.startswith('LINT_'))
    if settings['TARGET'] != 'win64' or settings['HOST'] != 'win32':
        raise ValueError('This qualification currently requires the native Windows x64 graph')
    units = [compiler_unit(name, root / 'src/compiler')
             for name in shlex.split(settings['UNITS'])]
    if not units or len(units) != len(set(units)):
        raise ValueError('Make selected an empty or ambiguous source graph')
    names = {str(path.relative_to(root / 'src/compiler')).replace('\\', '/'): path for path in units}
    selected = list(dict.fromkeys(options.unit or names))
    if set(selected) - set(names):
        raise ValueError('Requested modules are outside the Make-selected graph')
    frontend = arguments(settings['FLAGS'], settings['INCLUDES'])
    # Make can print MSYS include paths. Native FBC needs drive letters
    # even for the primary bundle, or include search order can differ.
    includes = shlex.split(settings['INCLUDES'])
    for index in range(1, len(includes), 2):
        includes[index] = str(native_path(includes[index]))
    facts = {'strict': STRICT_SOURCE_FACTS, 'all': 'all', 'none': ''}[options.semantic_extra_facts]
    # FBC returns 1 even when help was printed successfully.
    compiler_help = subprocess.run([str(compiler), '-help'], capture_output=True, timeout=30, check=False)
    if compiler_help.returncode not in (0, 1) or b'-semantic-bundle ' not in compiler_help.stdout:
        raise ValueError('Compiler did not advertise semantic bundle support')
    datatype = datatype_arguments(compiler_help.stdout)
    settings['SEMANTIC_TYPE_ABI'] = datatype[-1] if datatype else 'compiler-default'
    pins = {'compiler': digest(compiler), 'linter': digest(linter),
            'configuration': digest(configuration), 'controller': digest(Path(__file__)),
            'semantic_extra_facts': facts}
    settings['SEMANTIC_EXTRA_FACTS'] = facts
    settings['SEMANTIC_CACHE'] = str(semantic_cache) if semantic_cache else ''
    receipt_path = output / 'results.json'
    receipt = json.loads(receipt_path.read_text()) if receipt_path.exists() else {}
    if receipt and receipt['pins'] != pins:
        raise ValueError('Qualification tools/configuration changed; use a separate result directory')
    receipt.update(pins=pins, graph=list(names), configuration=settings)
    records = receipt.setdefault('records', {})
    verify_logs(output, records, names)
    update_coverage(receipt, records, names, selected)
    save(receipt_path, receipt)
    common = [str(linter), '--no-config', '--profile', 'strict', '--fail-on-warning', '--honor-suppressions',
              '--timings', '--progress',
              '--require-semantic', '--show-semantic', '--format', 'jsonl', '--jobs', '1',
              *(['--semantic-cache', str(semantic_cache)] if semantic_cache else ['--no-semantic-cache']),
              '--compiler', str(compiler), '--compiler-prefix', str(root),
              '--compiler-target', 'win64', '--compiler-backend', 'gcc',
              '--compiler-include', str(root / 'src/compiler'),
              '--compiler-include', str(root / 'inc'), *frontend]
    # Older linters leave the independent wire decoder as the authority.
    # Newer ones can return the hashes they checked during both source audits.
    cancelled = Event()
    limits = worker_limits(names, options.worker_memory_mib, options.unit_memory_mib)

    def check_unit(name, slot, source_receipts):
        # A stopped compiler can leave large .fb-semantic-* files behind.
        # Keep them in the same private directory as the bundle. Close the
        # job before removing that directory, including on a timeout.
        with worker_scratch(scratch, slot) as folder:
            return inspect_unit(name, folder, source_receipts)

    def inspect_unit(name, scratch_dir, source_receipts):
        for label, tool in (('compiler', compiler), ('linter', linter)):
            check_disk(tool, required_headroom, label)
        check_disk(output, required_headroom, 'Compiler lint scratch')
        source = names[name]
        prefix = scratch_dir / 'context'
        log = unit_log(output, name)
        started = time.monotonic()
        record = {'analysis_complete': False, 'passed': False, 'sources': {}, 'summary': None}
        job = WorkerJob(limits[name])
        record['commit_limit_bytes'] = limits[name]
        try:
            flags = shlex.split(settings['FLAGS']) + includes
            command = [str(compiler), '-prefix', str(root), '-target', 'win64', '-gen', 'gcc',
                       *flags, '-i', str(root / 'src/compiler'), '-i', str(root / 'inc'), *datatype,
                       *(('-semantic-extra-facts', facts) if facts else ()),
                       '-r', '-semantic-bundle',
                       str(prefix), '-o', str(prefix.with_suffix('.c')), str(source)]
            result = run(command, root=root, timeout=options.timeout, temp_dir=scratch_dir, job=job, cancelled=cancelled,
                         required_headroom=required_headroom)
            record['compiler_exit'] = result.returncode
            record['compiler_diagnostics'] = result.stdout + result.stderr
            if result.returncode:
                raise ValueError('Native compiler export failed')
            record['export_seconds'] = round(time.monotonic() - started, 3)
            record['model_bytes'] = prefix.with_suffix('.fbcsem').stat().st_size
            if not source_receipts:
                record['sources'] = model_sources(prefix.with_suffix('.fbcsem'), monitor_pressure=True)
                if not fresh(record['sources']):
                    raise ValueError('Source changed during compiler export')
            command = common + ['--semantic-root', str(source), '--semantic-bundle',
                                str(prefix), str(source)]
            with log.open('w', encoding='utf-8') as stream:
                result = run(command, root=root, output=stream, timeout=options.timeout,
                             temp_dir=scratch_dir, job=job, cancelled=cancelled, required_headroom=required_headroom)
            record['linter_exit'] = result.returncode
            record['log_sha256'] = digest(log)
            summaries, timings, files, counts = [], [], [], []
            with log.open(encoding='utf-8') as stream:
                for line in stream:
                    if line.startswith('FB-LINTER ERROR '):
                        record.setdefault('failure', line.removeprefix('FB-LINTER ERROR ').strip())
                    if not line.startswith('{'):
                        continue
                    row = json.loads(line)
                    if row['type'] == 'summary':
                        summaries.append(row)
                    elif row['type'] == 'timings':
                        timings.append(row)
                    elif row['type'] == 'semantic-source':
                        files.append(row)
                    elif row['type'] == 'semantic-source-count':
                        counts.append(row.get('count'))
            if len(summaries) != 1:
                raise ValueError('Linter did not publish exactly one completion summary')
            summary = record['summary'] = summaries[0]
            record['timings'] = timings
            # A rule can fail after the bundle has been accepted. Retain its
            # revisions for --retry-failed without accepting partial findings.
            if source_receipts and (result.returncode == 0 or counts):
                if len(counts) != 1 or type(counts[0]) is not int:
                    raise ValueError('Linter did not publish exactly one source count')
                record['sources'] = reported_sources(files, counts[0], source)
            record['analysis_complete'] = (analysis_complete(summary, result.returncode) and
                                           fresh(record['sources']))
            record['passed'] = record['analysis_complete'] and result.returncode == 0
        except ResourcePressure:
            raise
        except (ValueError, OSError, subprocess.TimeoutExpired) as error:
            record['failure'] = str(error)
        finally:
            job.close()
        record['seconds'] = round(time.monotonic() - started, 3)
        record['cpu_seconds'] = round(job.cpu, 3)
        record['peak_commit_bytes'] = job.peak
        return record

    todo = []
    for name in selected:
        previous = records.get(name, {})
        if name in receipt['coverage']['accepted'] or (
                name in receipt['coverage']['failed'] and not options.retry_failed):
            print(f'{name}: retained analysis_complete={previous["analysis_complete"]} '
                  f'strict_passed={previous["passed"]}', flush=True)
        else:
            todo.append(name)
    if todo:
        help_result = subprocess.run([str(linter), '--help'], capture_output=True,
                                     timeout=30, check=False)
        source_receipts = b'--show-semantic-sources' in help_result.stdout
        if source_receipts:
            common.append('--show-semantic-sources')
        # Charge the maximum possible commit for every active job at admission.
        # Recheck free RAM and commit while running. An interrupted unit has no
        # published result and will be retried on the next invocation.
        status = memory_status()
        available = min(status['available_ram_bytes'], status['commit_available_bytes'])
        capacity = available - MIN_RAM_BYTES
        workers = min(options.jobs, len(todo))
        print(f'Pending {len(todo)} units, max_workers={workers}, pool={capacity // 1024**2} MiB, '
              f'source_receipts={source_receipts}', flush=True)
        free = list(range(workers))
        active = {}
        pending = todo.copy()
        stop = False
        deferred = None
        with ThreadPoolExecutor(max_workers=workers) as pool:
            try:
                while True:
                    # Fill space around a large backend with smaller units.
                    # Reserve its entire ceiling until the job handle closes.
                    while free and pending and not stop:
                        reserved = sum(limits[name] for name, slot in active.values())
                        name = next((unit for unit in pending if limits[unit] <= capacity - reserved), None)
                        if name is None:
                            if not active:
                                raise MemoryPressure(f'Insufficient headroom to start {pending[0]}')
                            break
                        if not can_admit_worker(active=bool(active)):
                            break
                        pending.remove(name)
                        slot = free.pop()
                        print(f'{name}: start (worker {slot})', flush=True)
                        active[pool.submit(check_unit, name, slot, source_receipts)] = (name, slot)
                    if not active:
                        break
                    finished, _ = wait(active, return_when=FIRST_COMPLETED, timeout=1)
                    for future in finished:
                        name, slot = active.pop(future)
                        free.append(slot)
                        try:
                            record = future.result()
                        except AdmissionPressure as error:
                            # Headroom can also fall between export and lint.
                            # Keep that unit unpublished for the next run and
                            # save the other workers' results before pausing.
                            deferred = error
                            stop = True
                            continue
                        if digest(compiler) != pins['compiler'] or digest(linter) != pins['linter']:
                            raise ValueError('A qualification tool changed during the pass')
                        records[name] = record
                        update_coverage(receipt, records, names, selected)
                        save(receipt_path, receipt)
                        summary = record.get('summary') or {}
                        print(f'{name}: analysis_complete={record["analysis_complete"]} '
                              f'strict_passed={record["passed"]} warnings={summary.get("warnings")} '
                              f'operational_errors={summary.get("operational_errors")} '
                              f'seconds={record["seconds"]} peak_mib={record["peak_commit_bytes"] // 2**20}',
                              flush=True)
                        if options.stop_on_failure and not record['passed']:
                            stop = True
                if deferred is not None:
                    raise deferred
            finally:
                cancelled.set()
    # Deduplicate shared-header findings while preserving the per-context logs.
    verify_logs(output, records, names)
    update_coverage(receipt, records, names, selected)
    findings = collect_findings(output, (name for name in names if name in receipt['coverage']['accepted']))
    save(output / 'findings.json', findings)
    update_coverage(receipt, records, names, selected)
    save(receipt_path, receipt)
    accepted = len(receipt['coverage']['accepted'])
    print(f'ANALYSIS_COMPLETE={receipt["complete"]} STRICT_PASSED={receipt["strict_passed"]} '
          f'analyzed={accepted}/{len(names)} clean={len(receipt["coverage"]["clean"])}/{len(names)} '
          f'unique_findings={len(findings["findings"])} warnings={findings["severity"].get("warning", 0)}', flush=True)
    return 0 if receipt['strict_passed'] else 1


if __name__ == '__main__':
    try:
        raise SystemExit(main())
    except ResourcePressure as error:
        raise SystemExit(f'Compiler lint paused. {error}') from None

# end of lint-compiler-sources.py
