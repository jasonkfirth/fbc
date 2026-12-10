#!/usr/bin/env python3
"""
Project: Tiko Android self-host package
---------------------------------------

File: stage-android-selfhost-product.py

Purpose:

    Stage the FreeBASIC, Clang, LLD, and Android sysroot files required by
    Tiko's on-device compiler for each supported Android ABI.

Responsibilities:

    - copy shared Tiko assets and ABI-specific Android toolchain files
    - build the small Clang and LLD launchers for each Android ABI
    - relocate Termux ELF dependencies so they load beside the APK libraries

This file intentionally does NOT contain:

    - FreeBASIC compiler or runtime builds
    - Tiko APK compilation, signing, or installation
    - Android SDK or NDK installation
"""

import argparse
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile
from zipfile import ZipFile


ANDROID_ABIS = {
    "armeabi-v7a": {
        "target": "android-arm",
        "triplet": "armv7a-linux-androideabi",
        "sysroot_library_directory": "arm-linux-androideabi",
        "termux_arch": "arm",
        "elf_class": 1,
        "machine": 40,
    },
    "arm64-v8a": {
        "target": "android-aarch64",
        "triplet": "aarch64-linux-android",
        "sysroot_library_directory": "aarch64-linux-android",
        "termux_arch": "aarch64",
        "elf_class": 2,
        "machine": 183,
    },
    "x86_64": {
        "target": "android-x86_64",
        "triplet": "x86_64-linux-android",
        "sysroot_library_directory": "x86_64-linux-android",
        "termux_arch": "x86_64",
        "elf_class": 2,
        "machine": 62,
    },
}

TERMUX_NATIVE_LIBRARIES = (
    "libLLVM.so",
    "libc++_shared.so",
    "libclang-cpp.so",
    "libffi.so",
    "libiconv.so",
    "libxml2.so",
    "libz.so",
    "libzstd.so",
)

WRAPPER_FILES = {
    "android-clang-wrapper.c": "libtiko-clang-driver.so",
    "android-ld-wrapper.c": "liblldexec.so",
}

ELF_STRING_REPLACEMENTS = {
    b"libxml2.so.16": b"libxml2.so",
    b"libzstd.so.1": b"libzstd.so",
    b"libz.so.1": b"libz.so",
}
TERMUX_LIBRARY_PATH = b"/data/data/com.termux/files/usr/lib"
ANDROID_SYSTEM_LIBRARIES = {
    "libandroid.so",
    "libc.so",
    "libdl.so",
    "libEGL.so",
    "libGLESv2.so",
    "libGLESv3.so",
    "liblog.so",
    "libm.so",
    "libOpenSLES.so",
}


def parse_mapping_arguments(arguments, option_name):
    mappings = {}
    for argument in arguments:
        if "=" not in argument:
            raise ValueError(f"{option_name} expects ABI=PATH")
        key, value = argument.split("=", 1)
        if key not in ANDROID_ABIS:
            raise ValueError(f"unsupported Android ABI for {option_name}: {key}")
        if key in mappings:
            raise ValueError(f"{option_name} was supplied twice for {key}")
        mappings[key] = Path(value)

    missing = set(ANDROID_ABIS) - set(mappings)
    if missing:
        raise ValueError(
            f"{option_name} is missing: " + ", ".join(sorted(missing))
        )
    return mappings


def parse_arguments():
    parser = argparse.ArgumentParser(
        description="Stage the complete Tiko Android self-host toolchain."
    )
    parser.add_argument("--base-assets", required=True, type=Path)
    parser.add_argument("--freebasic-deb", required=True, type=Path)
    parser.add_argument("--freebasic-android-deb", required=True, type=Path)
    parser.add_argument("--apksig-license", required=True, type=Path)
    parser.add_argument("--ndk-sysroot", required=True, type=Path)
    parser.add_argument("--termux-root", required=True, action="append", metavar="ABI=PATH")
    parser.add_argument("--compiler", required=True, action="append", metavar="ABI=PATH")
    parser.add_argument("--ndk-root", required=True, type=Path)
    parser.add_argument("--apk-template", required=True, type=Path)
    parser.add_argument(
        "--android-template-dir",
        type=Path,
        default=Path(__file__).resolve().parents[2] / "src/tools/android",
    )
    parser.add_argument(
        "--apk-build-script",
        type=Path,
        default=Path(__file__).resolve().with_name("build-android-program.sh"),
    )
    parser.add_argument(
        "--wrapper-source-dir",
        type=Path,
        default=Path(__file__).resolve().parent,
    )
    parser.add_argument("--assets-output", required=True, type=Path)
    parser.add_argument("--native-output", required=True, type=Path)
    parser.add_argument("--api", type=int, default=26)
    return parser.parse_args()


def run_checked(arguments):
    subprocess.run(arguments, check=True)


def require_file(path, description):
    if not path.is_file():
        raise FileNotFoundError(f"{description} was not found: {path}")
    return path


def require_directory(path, description):
    if not path.is_dir():
        raise NotADirectoryError(f"{description} was not found: {path}")
    return path


def copy_tree(source, destination):
    require_directory(source, "source directory")
    if destination.exists():
        shutil.rmtree(destination)
    shutil.copytree(source, destination, symlinks=False)


def elf_identity(path):
    with path.open("rb") as source:
        header = source.read(20)
    if len(header) < 20 or header[:4] != b"\x7fELF":
        raise ValueError(f"not an ELF file: {path}")
    elf_class = header[4]
    data_encoding = header[5]
    if elf_class not in (1, 2) or data_encoding not in (1, 2):
        raise ValueError(f"unsupported ELF header in {path}")
    byte_order = "<" if data_encoding == 1 else ">"
    machine = struct.unpack_from(byte_order + "H", header, 18)[0]
    return elf_class, machine


def require_abi_elf(path, abi, description):
    actual_class, actual_machine = elf_identity(path)
    expected = ANDROID_ABIS[abi]
    if actual_class != expected["elf_class"] or actual_machine != expected["machine"]:
        raise ValueError(
            f"{description} for {abi} has ELF class/machine "
            f"{actual_class}/{actual_machine}, expected "
            f"{expected['elf_class']}/{expected['machine']}: {path}"
        )


def elf_section_string_table(data):
    if data[:4] != b"\x7fELF" or len(data) < 64:
        raise ValueError("ELF file is missing its section header table")

    elf_class = data[4]
    data_encoding = data[5]
    if elf_class not in (1, 2) or data_encoding not in (1, 2):
        raise ValueError("ELF file has an unsupported class or byte order")
    byte_order = "<" if data_encoding == 1 else ">"

    if elf_class == 1:
        section_offset = struct.unpack_from(byte_order + "I", data, 32)[0]
        section_entry_size = struct.unpack_from(byte_order + "H", data, 46)[0]
        section_count = struct.unpack_from(byte_order + "H", data, 48)[0]
        section_names_index = struct.unpack_from(byte_order + "H", data, 50)[0]
        section_format = byte_order + "IIIIIIIIII"
    else:
        section_offset = struct.unpack_from(byte_order + "Q", data, 40)[0]
        section_entry_size = struct.unpack_from(byte_order + "H", data, 58)[0]
        section_count = struct.unpack_from(byte_order + "H", data, 60)[0]
        section_names_index = struct.unpack_from(byte_order + "H", data, 62)[0]
        section_format = byte_order + "IIQQQQIIQQ"

    expected_section_size = struct.calcsize(section_format)
    if section_entry_size < expected_section_size or section_count == 0:
        raise ValueError("ELF file has an invalid section header table")
    if section_names_index >= section_count:
        raise ValueError("ELF file has an invalid section-name table index")
    if section_offset + section_entry_size * section_count > len(data):
        raise ValueError("ELF section headers extend beyond the file")

    sections = []
    for index in range(section_count):
        start = section_offset + index * section_entry_size
        fields = struct.unpack_from(section_format, data, start)
        if elf_class == 1:
            name_offset, section_type, _, _, offset, size, *_ = fields
        else:
            name_offset, section_type, _, _, offset, size, *_ = fields
        sections.append((name_offset, section_type, offset, size))

    _, _, names_offset, names_size = sections[section_names_index]
    names_table = data[names_offset : names_offset + names_size]
    if len(names_table) != names_size:
        raise ValueError("ELF section-name table extends beyond the file")

    for name_offset, section_type, offset, size in sections:
        if name_offset >= len(names_table):
            raise ValueError("ELF section has an invalid name offset")
        name_end = names_table.find(b"\0", name_offset)
        if name_end < 0:
            raise ValueError("ELF section name is not terminated")
        section_name = names_table[name_offset:name_end]
        if section_name == b".dynstr" and section_type == 3:
            if offset + size > len(data):
                raise ValueError("ELF dynamic string table extends beyond the file")
            return offset, size

    raise ValueError("ELF file has no dynamic string table")


def relocate_termux_elf(path):
    data = bytearray(path.read_bytes())
    table_offset, table_size = elf_section_string_table(data)
    table_end = table_offset + table_size
    entry_offset = table_offset

    while entry_offset < table_end:
        entry_end = data.find(b"\0", entry_offset, table_end)
        if entry_end < 0:
            raise ValueError(f"unterminated ELF string in {path}")
        value = bytes(data[entry_offset:entry_end])
        replacement = None
        if TERMUX_LIBRARY_PATH in value:
            path_entries = value.split(b":")
            if not all(
                path_entry in (TERMUX_LIBRARY_PATH, b"$ORIGIN")
                for path_entry in path_entries
            ):
                raise ValueError(f"unsupported Termux ELF search path in {path}: {value!r}")
            replacement = b"$ORIGIN"
        else:
            replacement = ELF_STRING_REPLACEMENTS.get(value)
        if replacement is not None:
            if len(replacement) > len(value):
                raise ValueError(f"ELF relocation would lengthen a string in {path}")
            data[entry_offset:entry_end] = replacement + b"\0" * (
                len(value) - len(replacement)
            )
        entry_offset = entry_end + 1

    path.write_bytes(data)


def verify_native_dependencies(native_directory):
    readelf = shutil.which("readelf")
    if readelf is None:
        raise FileNotFoundError("readelf is required to verify Android tool libraries")

    library_paths = sorted(native_directory.glob("*.so"))
    library_names = {path.name for path in library_paths}
    for library_path in library_paths:
        result = subprocess.run(
            [readelf, "-d", str(library_path)],
            check=True,
            text=True,
            capture_output=True,
        )
        dependencies = []
        for line in result.stdout.splitlines():
            if "(NEEDED)" in line:
                start = line.find("[")
                end = line.find("]", start + 1)
                if start < 0 or end < 0:
                    raise ValueError(
                        f"could not read a dynamic dependency in {library_path}"
                    )
                dependencies.append(line[start + 1 : end])
            if "(RPATH)" in line or "(RUNPATH)" in line:
                if "[$ORIGIN]" not in line:
                    raise ValueError(
                        f"{library_path.name} has a non-relocatable search path: "
                        f"{line.strip()}"
                    )

        missing = sorted(
            dependency
            for dependency in dependencies
            if dependency not in library_names
            and dependency not in ANDROID_SYSTEM_LIBRARIES
        )
        if missing:
            raise ValueError(
                f"{library_path.name} has unbundled dependencies: "
                + ", ".join(missing)
            )


def stage_base_assets(source, destination):
    require_directory(source, "Tiko base assets")
    if destination.exists():
        raise FileExistsError(f"refusing to replace existing assets: {destination}")

    def ignore_toolchain(directory, names):
        if Path(directory).resolve() == source.resolve():
            return {"toolchain"} if "toolchain" in names else set()
        return set()

    shutil.copytree(source, destination, symlinks=False, ignore=ignore_toolchain)
    (destination / "toolchain").mkdir()


def stage_apk_builder_assets(template_apk, android_template_dir,
                             apk_build_script, apksig_license, assets_output):
    require_file(template_apk, "FreeBASIC Android APK template")
    require_directory(android_template_dir, "FreeBASIC Android source template")
    require_file(apk_build_script, "on-device APK build script")
    require_file(apksig_license, "apksig license notice")

    with ZipFile(template_apk, "r") as template:
        template_entries = set(template.namelist())
    missing_abis = [
        abi for abi in ANDROID_ABIS
        if f"lib/{abi}/libfreebasicapp.so" not in template_entries
    ]
    if missing_abis:
        raise ValueError(
            "FreeBASIC Android APK template is missing ABIs: "
            + ", ".join(sorted(missing_abis))
        )

    apk_builder_directory = assets_output / "toolchain/apk-builder"
    apk_builder_directory.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(
        android_template_dir / "fb_android_app.c",
        apk_builder_directory / "fb_android_app.c",
    )
    shutil.copyfile(
        apk_build_script,
        apk_builder_directory / "build-android-program.sh",
    )
    shutil.copyfile(
        template_apk,
        apk_builder_directory / "freebasic-program-template.apk",
    )
    license_directory = assets_output / "bin/LICENSES"
    license_directory.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(
        apksig_license,
        license_directory / "Android-ApkSig-Apache-2.0.txt",
    )


def extract_freebasic_packages(compiler_deb, android_deb, destination):
    require_file(compiler_deb, "FreeBASIC package")
    require_file(android_deb, "FreeBASIC Android package")
    destination.mkdir(parents=True, exist_ok=True)
    run_checked(["dpkg-deb", "-x", str(compiler_deb), str(destination)])
    run_checked(["dpkg-deb", "-x", str(android_deb), str(destination)])

    freebasic_include = destination / "usr/include/freebasic"
    android_include = destination / "usr/include/freebasic-android"
    android_runtime = destination / "usr/lib/freebasic-android"
    for path, description in (
        (freebasic_include, "FreeBASIC include tree"),
        (android_include, "FreeBASIC Android include tree"),
        (android_runtime, "FreeBASIC Android runtime tree"),
    ):
        require_directory(path, description)
    return freebasic_include, android_include, android_runtime


def copy_native_file(source, destination, executable=False):
    require_file(source, "toolchain file")
    destination.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(source.resolve(), destination)
    destination.chmod(0o755 if executable else 0o644)


def build_wrapper(compiler, source, destination):
    destination.parent.mkdir(parents=True, exist_ok=True)
    command = [
        str(compiler),
        "-O2",
        "-fPIE",
        "-pie",
        "-Wall",
        "-Wextra",
        str(source),
        "-ldl",
        "-o",
        str(destination),
    ]
    run_checked(command)
    destination.chmod(0o755)


def stage_abi(abi, termux_root, compiler, ndk_root, sysroot_root,
              freebasic_include, android_include, android_runtime,
              wrapper_source_dir, assets_root, native_root, api):
    info = ANDROID_ABIS[abi]
    termux_root = require_directory(termux_root, f"{abi} Termux root")
    compiler = require_file(compiler, f"{abi} self-host compiler")
    require_abi_elf(compiler, abi, "self-host compiler")

    toolchain_directory = assets_root / "toolchain" / abi
    toolchain_directory.mkdir(parents=True)
    freebasic_directory = toolchain_directory / "freebasic"
    freebasic_directory.mkdir()
    copy_tree(freebasic_include, freebasic_directory / "inc")
    copy_tree(android_include, freebasic_directory / "include/freebasic-android")

    runtime_source = android_runtime / info["target"]
    require_directory(runtime_source, f"FreeBASIC runtime for {info['target']}")
    runtime_directory = (
        freebasic_directory / "lib/freebasic" / info["target"]
    )
    copy_tree(runtime_source, runtime_directory)
    for required_runtime in ("libfbpic.a", "libfbgfxpic.a", "libsfxpic.a"):
        require_file(runtime_directory / required_runtime, "FreeBASIC Android runtime")

    sysroot_directory = toolchain_directory / "sysroot"
    copy_tree(sysroot_root, sysroot_directory)
    require_directory(sysroot_directory / "usr/include", "Android sysroot headers")
    require_directory(sysroot_directory / "usr/lib", "Android sysroot libraries")
    require_file(sysroot_directory / "NOTICE", "Android NDK sysroot notices")

    # Termux Clang asks LLD for this target-specific archive during Android
    # links. The NDK sysroot does not ship it, so use the matching Termux
    # archive in the unversioned ABI library directory searched by Clang.
    unwind_archive = require_file(
        termux_root / "lib/libunwind.a",
        f"Termux {abi} libunwind archive",
    )
    copy_native_file(
        unwind_archive,
        sysroot_directory / "usr/lib" /
            info["sysroot_library_directory"] / "libunwind.a",
    )

    clang_resource_source = termux_root / "lib/clang/21"
    clang_resource_destination = toolchain_directory / "clang/21"
    copy_tree(clang_resource_source, clang_resource_destination)
    builtins_path = (
        clang_resource_destination
        / "lib/linux"
        / f"libclang_rt.builtins-{info['termux_arch']}-android.a"
    )
    require_file(builtins_path, f"Clang {abi} Android builtins")

    native_directory = native_root / "lib" / abi
    native_directory.mkdir(parents=True)
    for library_name in TERMUX_NATIVE_LIBRARIES:
        source = termux_root / "lib" / library_name
        destination = native_directory / library_name
        copy_native_file(source, destination)

    copy_native_file(compiler, native_directory / "libfbc.so", executable=True)
    copy_native_file(
        termux_root / "bin/clang-21",
        native_directory / "libclangexec.so",
        executable=True,
    )
    copy_native_file(
        termux_root / "bin/lld",
        native_directory / "liblldraw.so",
        executable=True,
    )

    ndk_bin = ndk_root / "toolchains/llvm/prebuilt/linux-x86_64/bin"
    wrapper_compiler = ndk_bin / f"{info['triplet']}{api}-clang"
    require_file(wrapper_compiler, f"NDK compiler for {abi}")
    for source_name, output_name in WRAPPER_FILES.items():
        build_wrapper(
            wrapper_compiler,
            wrapper_source_dir / source_name,
            native_directory / output_name,
        )

    for executable_name in (
        "libfbc.so",
        "libclangexec.so",
        "liblldraw.so",
        "libtiko-clang-driver.so",
        "liblldexec.so",
    ):
        executable = native_directory / executable_name
        require_abi_elf(executable, abi, executable_name)

    for elf_file in native_directory.glob("*.so"):
        relocate_termux_elf(elf_file)
    verify_native_dependencies(native_directory)

    (toolchain_directory / "abi.txt").write_text(
        f"android_abi={abi}\n"
        f"freebasic_target={info['target']}\n"
        f"termux_arch={info['termux_arch']}\n"
        f"android_api={api}\n",
        encoding="ascii",
    )
    print(f"Staged Tiko self-host toolchain for {abi}")


def main():
    args = parse_arguments()
    if args.api < 21 or args.api > 100:
        raise ValueError("Android API level is outside the supported range")

    termux_roots = parse_mapping_arguments(args.termux_root, "--termux-root")
    compilers = parse_mapping_arguments(args.compiler, "--compiler")
    require_directory(args.ndk_root, "Android NDK")
    require_directory(args.ndk_sysroot, "Android NDK sysroot")
    require_directory(args.wrapper_source_dir, "Android wrapper source directory")
    require_directory(args.android_template_dir, "FreeBASIC Android source template")
    require_file(args.apk_build_script, "on-device APK build script")
    require_file(args.apksig_license, "apksig license notice")
    require_file(args.apk_template, "FreeBASIC Android APK template")
    if args.assets_output.resolve() == args.native_output.resolve():
        raise ValueError("assets and native library output directories must differ")

    args.assets_output.parent.mkdir(parents=True, exist_ok=True)
    args.native_output.parent.mkdir(parents=True, exist_ok=True)
    stage_base_assets(args.base_assets, args.assets_output)
    stage_apk_builder_assets(
        args.apk_template,
        args.android_template_dir,
        args.apk_build_script,
        args.apksig_license,
        args.assets_output,
    )
    args.native_output.mkdir()

    with tempfile.TemporaryDirectory(prefix="tiko-android-packages-") as temporary:
        freebasic_include, android_include, android_runtime = extract_freebasic_packages(
            args.freebasic_deb,
            args.freebasic_android_deb,
            Path(temporary),
        )

        for abi in sorted(ANDROID_ABIS):
            stage_abi(
                abi,
                termux_roots[abi],
                compilers[abi],
                args.ndk_root,
                args.ndk_sysroot,
                freebasic_include,
                android_include,
                android_runtime,
                args.wrapper_source_dir,
                args.assets_output,
                args.native_output,
                args.api,
            )

    print(f"Staged Android assets under {args.assets_output}")
    print(f"Staged Android native libraries under {args.native_output}")


if __name__ == "__main__":
    main()


# end of stage-android-selfhost-product.py
