#!/usr/bin/env python3
"""
Project: Tiko Android self-host package
---------------------------------------

File: package-android-selfhost.py

Purpose:

    Add the Android-hosted compiler and linker libraries to an APK produced
    by fbc-android, then align and sign the completed package.

Responsibilities:

    - keep the app's NativeActivity library and add the self-host toolchain
    - remove signatures from the intermediate APK before replacing its zip
    - align and sign the completed APK with the requested Android tools

This file intentionally does NOT contain:

    - FreeBASIC or Tiko compilation
    - Android SDK or NDK installation
    - application installation or launch
"""

import argparse
import io
import os
from pathlib import Path
import shutil
import struct
import stat
import subprocess
import tempfile
from zipfile import ZIP_DEFLATED, ZipFile


ANDROID_ABIS = {"armeabi-v7a", "arm64-v8a", "x86_64"}
REQUIRED_TOOLCHAIN_LIBRARIES = {
    "libLLVM.so",
    "libc++_shared.so",
    "libclang-cpp.so",
    "libclangexec.so",
    "libfbc.so",
    "liblldexec.so",
    "liblldraw.so",
    "libffi.so",
    "libiconv.so",
    "libtiko-clang-driver.so",
    "libxml2.so",
    "libz.so",
    "libzstd.so",
}
EXECUTABLE_TOOLCHAIN_LIBRARIES = {
    "libclangexec.so",
    "libfbc.so",
    "liblldexec.so",
    "liblldraw.so",
    "libtiko-clang-driver.so",
}
ANDROID_ELF_IDENTITIES = {
    "armeabi-v7a": (1, 40),
    "arm64-v8a": (2, 183),
    "x86_64": (2, 62),
}
ANDROID_TOOLCHAIN_ASSETS = {
    "armeabi-v7a": {
        "target": "android-arm",
        "termux_arch": "arm",
        "notice": "sysroot/NOTICE",
        "unwind": "sysroot/usr/lib/arm-linux-androideabi/libunwind.a",
        "runtime": "freebasic/lib/freebasic/android-arm/libfbpic.a",
        "builtins": "clang/21/lib/linux/libclang_rt.builtins-arm-android.a",
    },
    "arm64-v8a": {
        "target": "android-aarch64",
        "termux_arch": "aarch64",
        "notice": "sysroot/NOTICE",
        "unwind": "sysroot/usr/lib/aarch64-linux-android/libunwind.a",
        "runtime": "freebasic/lib/freebasic/android-aarch64/libfbpic.a",
        "builtins": "clang/21/lib/linux/libclang_rt.builtins-aarch64-android.a",
    },
    "x86_64": {
        "target": "android-x86_64",
        "termux_arch": "x86_64",
        "notice": "sysroot/NOTICE",
        "unwind": "sysroot/usr/lib/x86_64-linux-android/libunwind.a",
        "runtime": "freebasic/lib/freebasic/android-x86_64/libfbpic.a",
        "builtins": "clang/21/lib/linux/libclang_rt.builtins-x86_64-android.a",
    },
}


def parse_arguments():
    parser = argparse.ArgumentParser(
        description="Complete and sign a Tiko Android self-host APK."
    )
    parser.add_argument("--base-apk", required=True, type=Path)
    parser.add_argument(
        "--native-libs",
        required=True,
        action="append",
        metavar="ABI=DIR",
        help="native toolchain library directory; repeat once per Android ABI",
    )
    parser.add_argument(
        "--app-library",
        action="append",
        metavar="ABI=FILE",
        help="replace one base APK app library; repeat once per ABI",
    )
    parser.add_argument(
        "--asset",
        action="append",
        metavar="APK-PATH=FILE",
        help="replace an asset in the base APK; repeat as needed",
    )
    parser.add_argument("--keystore", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--zipalign", default="zipalign")
    parser.add_argument("--apksigner", default="apksigner")
    parser.add_argument("--key-alias", default="androiddebugkey")
    parser.add_argument("--keystore-password-env", default="ANDROID_KEYSTORE_PASSWORD")
    parser.add_argument("--key-password-env", default="ANDROID_KEY_PASSWORD")
    return parser.parse_args()


def parse_native_library_directories(native_arguments):
    native_directories = {}
    for argument in native_arguments:
        if "=" not in argument:
            raise ValueError("--native-libs expects ABI=DIR")
        abi, directory = argument.split("=", 1)
        if abi not in ANDROID_ABIS:
            raise ValueError(f"unsupported Android ABI: {abi}")
        if abi in native_directories:
            raise ValueError(f"native libraries were supplied twice for {abi}")
        native_directories[abi] = Path(directory)

    missing_abis = ANDROID_ABIS - set(native_directories)
    if missing_abis:
        raise ValueError(
            "universal APK is missing native toolchain directories for: "
            + ", ".join(sorted(missing_abis))
        )
    return native_directories


def parse_app_library_files(app_arguments):
    app_libraries = {}
    for argument in app_arguments or ():
        if "=" not in argument:
            raise ValueError("--app-library expects ABI=FILE")
        abi, filename = argument.split("=", 1)
        if abi not in ANDROID_ABIS:
            raise ValueError(f"unsupported Android ABI for --app-library: {abi}")
        if abi in app_libraries:
            raise ValueError(f"app library was supplied twice for {abi}")
        app_library = Path(filename)
        if not app_library.is_file():
            raise FileNotFoundError(f"{abi} app library was not found: {app_library}")
        require_abi_elf(app_library.read_bytes()[:64], abi, f"{abi} app library")
        app_libraries[abi] = app_library

    if app_libraries and set(app_libraries) != ANDROID_ABIS:
        missing = ANDROID_ABIS - set(app_libraries)
        raise ValueError(
            "replacement app libraries must include all ABIs: "
            + ", ".join(sorted(missing))
        )
    return app_libraries


def parse_asset_replacements(asset_arguments):
    asset_files = {}
    for argument in asset_arguments or ():
        if "=" not in argument:
            raise ValueError("--asset expects APK-PATH=FILE")
        archive_name, filename = argument.split("=", 1)
        if not archive_name.startswith("assets/") or ".." in Path(archive_name).parts:
            raise ValueError(f"unsafe APK asset path: {archive_name}")
        if archive_name in asset_files:
            raise ValueError(f"APK asset was supplied twice: {archive_name}")
        asset_file = Path(filename)
        if not asset_file.is_file():
            raise FileNotFoundError(f"APK asset replacement was not found: {asset_file}")
        asset_files[archive_name] = asset_file
    return asset_files


def elf_identity(data, description):
    if len(data) < 20 or data[:4] != b"\x7fELF":
        raise ValueError(f"{description} is not an ELF file")
    elf_class = data[4]
    data_encoding = data[5]
    if elf_class not in (1, 2) or data_encoding not in (1, 2):
        raise ValueError(f"{description} has an unsupported ELF header")
    byte_order = "<" if data_encoding == 1 else ">"
    machine = struct.unpack_from(byte_order + "H", data, 18)[0]
    return elf_class, machine


def require_abi_elf(data, abi, description):
    actual = elf_identity(data, description)
    expected = ANDROID_ELF_IDENTITIES[abi]
    if actual != expected:
        raise ValueError(
            f"{description} has ELF class/machine {actual[0]}/{actual[1]}, "
            f"expected {expected[0]}/{expected[1]} for {abi}"
        )


def archive_elf_identity(data, description):
    if not data.startswith(b"!<arch>\n"):
        raise ValueError(f"{description} is not a Unix archive")

    offset = 8
    long_names = b""
    while offset < len(data):
        header_end = offset + 60
        if header_end > len(data):
            raise ValueError(f"{description} has a truncated archive header")

        header = data[offset:header_end]
        if header[58:60] != b"`\n":
            raise ValueError(f"{description} has an invalid archive header")
        try:
            member_size = int(header[48:58].strip() or b"0")
        except ValueError as error:
            raise ValueError(f"{description} has an invalid member size") from error

        member_start = header_end
        member_end = member_start + member_size
        if member_end > len(data):
            raise ValueError(f"{description} has a truncated archive member")

        member_name = header[:16].decode("ascii", "replace").strip()
        if member_name == "//":
            long_names = data[member_start:member_end]
        elif member_name not in ("/", "/SYM64/", "//"):
            object_start = member_start
            if member_name.startswith("#1/"):
                try:
                    name_size = int(member_name[3:])
                except ValueError as error:
                    raise ValueError(
                        f"{description} has an invalid extended member name"
                    ) from error
                object_start += name_size
            elif member_name.startswith("/") and member_name[1:].isdigit():
                name_offset = int(member_name[1:])
                if name_offset >= len(long_names):
                    raise ValueError(f"{description} has an invalid long member name")

            if data[object_start:object_start + 4] == b"\x7fELF":
                return elf_identity(data[object_start:object_start + 64], description)

        offset = member_end + (member_size & 1)

    raise ValueError(f"{description} has no ELF object member")


def require_abi_archive(data, abi, description):
    actual = archive_elf_identity(data, description)
    expected = ANDROID_ELF_IDENTITIES[abi]
    if actual != expected:
        raise ValueError(
            f"{description} contains ELF class/machine {actual[0]}/{actual[1]}, "
            f"expected {expected[0]}/{expected[1]} for {abi}"
        )


def write_completed_apk(base_apk, native_directories, output_apk,
                        app_library_files, asset_files):
    native_libraries_by_abi = {}
    for abi, native_dir in native_directories.items():
        native_libraries = sorted(native_dir.glob("*.so"))
        available_libraries = {library.name for library in native_libraries}
        missing_libraries = REQUIRED_TOOLCHAIN_LIBRARIES - available_libraries
        if missing_libraries:
            raise ValueError(
                f"{abi} native toolchain is missing: "
                + ", ".join(sorted(missing_libraries))
            )
        if "libfreebasicapp.so" in available_libraries:
            raise ValueError(
                f"{abi} toolchain directory must not replace libfreebasicapp.so"
            )
        missing_executables = EXECUTABLE_TOOLCHAIN_LIBRARIES - available_libraries
        if missing_executables:
            raise ValueError(
                f"{abi} toolchain is missing executable tools: "
                + ", ".join(sorted(missing_executables))
            )
        for executable_name in EXECUTABLE_TOOLCHAIN_LIBRARIES:
            executable = native_dir / executable_name
            if not executable.stat().st_mode & (stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH):
                raise ValueError(f"{abi} tool is not executable: {executable}")
            require_abi_elf(
                executable.read_bytes()[:64], abi, f"{abi}/{executable_name}"
            )
        native_libraries_by_abi[abi] = native_libraries

    written_entries = set()

    with ZipFile(base_apk, "r") as source:
        source_names = set(source.namelist())
        apk_builder_assets = (
            "assets/toolchain/apk-builder/build-android-program.sh",
            "assets/toolchain/apk-builder/fb_android_app.c",
            "assets/toolchain/apk-builder/freebasic-program-template.apk",
            "assets/bin/LICENSES/Android-ApkSig-Apache-2.0.txt",
        )
        missing_builder_assets = [
            name for name in apk_builder_assets if name not in source_names
        ]
        if missing_builder_assets:
            raise ValueError(
                "base APK is missing its on-device APK builder files: "
                + ", ".join(missing_builder_assets)
            )

        with source.open(
            "assets/toolchain/apk-builder/freebasic-program-template.apk"
        ) as template_entry:
            template_data = template_entry.read()
        with ZipFile(io.BytesIO(template_data), "r") as program_template:
            template_names = set(program_template.namelist())
        for abi in sorted(ANDROID_ABIS):
            app_library_path = f"lib/{abi}/libfreebasicapp.so"
            if app_library_path not in template_names:
                raise ValueError(
                    f"embedded Android APK template has no {app_library_path}"
                )

        for abi in sorted(ANDROID_ABIS):
            app_library_path = f"lib/{abi}/libfreebasicapp.so"
            if app_library_path not in source_names:
                raise ValueError(f"base APK has no {app_library_path}")
            with source.open(app_library_path) as app_library:
                require_abi_elf(
                    app_library.read(64), abi, app_library_path
                )

            toolchain_info = ANDROID_TOOLCHAIN_ASSETS[abi]
            asset_root = f"assets/toolchain/{abi}"
            required_assets = (
                f"{asset_root}/abi.txt",
                f"{asset_root}/{toolchain_info['runtime']}",
                f"{asset_root}/{toolchain_info['builtins']}",
                f"{asset_root}/{toolchain_info['notice']}",
                f"{asset_root}/{toolchain_info['unwind']}",
                f"{asset_root}/sysroot/usr/include/stdio.h",
            )
            missing_assets = [
                name for name in required_assets
                if name not in source_names and name not in asset_files
            ]
            if missing_assets:
                raise ValueError(
                    f"base APK is missing {abi} build files: "
                    + ", ".join(missing_assets)
                )
            with source.open(f"{asset_root}/abi.txt") as abi_manifest:
                manifest_text = abi_manifest.read().decode("ascii", "replace")
            expected_manifest = (
                f"android_abi={abi}\n"
                f"freebasic_target={toolchain_info['target']}\n"
                f"termux_arch={toolchain_info['termux_arch']}\n"
            )
            if not manifest_text.startswith(expected_manifest):
                raise ValueError(f"base APK has the wrong {abi} toolchain manifest")

        with ZipFile(output_apk, "w", ZIP_DEFLATED, compresslevel=6) as output:
            for info in source.infolist():
                if info.is_dir() or info.filename.startswith("META-INF/"):
                    continue
                if info.filename in written_entries:
                    raise ValueError(f"base APK has a duplicate entry: {info.filename}")
                if info.filename in asset_files:
                    output.write(asset_files[info.filename], info.filename)
                    written_entries.add(info.filename)
                    continue
                replacement_abi = None
                for abi in sorted(app_library_files):
                    if info.filename == f"lib/{abi}/libfreebasicapp.so":
                        replacement_abi = abi
                        break
                if replacement_abi is not None:
                    output.write(
                        app_library_files[replacement_abi], info.filename
                    )
                else:
                    output.writestr(info, source.read(info.filename))
                written_entries.add(info.filename)

            for archive_name, asset_path in asset_files.items():
                if archive_name in written_entries:
                    continue
                output.write(asset_path, archive_name)
                written_entries.add(archive_name)

            for abi in sorted(ANDROID_ABIS):
                for library in native_libraries_by_abi[abi]:
                    if not library.is_file():
                        raise ValueError(f"native library is not a regular file: {library}")
                    archive_name = f"lib/{abi}/{library.name}"
                    if archive_name in written_entries:
                        raise ValueError(f"native library would replace {archive_name}")
                    output.write(library, archive_name)
                    written_entries.add(archive_name)


def verify_completed_apk(apk_path):
    with ZipFile(apk_path, "r") as package:
        package_names = set(package.namelist())
        for abi in sorted(ANDROID_ABIS):
            expected_entries = {
                f"lib/{abi}/libfreebasicapp.so",
                *(f"lib/{abi}/{name}" for name in REQUIRED_TOOLCHAIN_LIBRARIES),
            }
            missing_entries = expected_entries - package_names
            if missing_entries:
                raise ValueError(
                    f"completed APK is missing {abi} files: "
                    + ", ".join(sorted(missing_entries))
                )

            for name in REQUIRED_TOOLCHAIN_LIBRARIES:
                entry_name = f"lib/{abi}/{name}"
                with package.open(entry_name) as library:
                    require_abi_elf(
                        library.read(64), abi, entry_name
                    )

            unwind_entry = (
                f"assets/toolchain/{abi}/"
                f"{ANDROID_TOOLCHAIN_ASSETS[abi]['unwind']}"
            )
            if unwind_entry not in package_names:
                raise ValueError(f"completed APK is missing {unwind_entry}")
            with package.open(unwind_entry) as unwind_archive:
                require_abi_archive(
                    unwind_archive.read(), abi, unwind_entry
                )

            notice_entry = (
                f"assets/toolchain/{abi}/"
                f"{ANDROID_TOOLCHAIN_ASSETS[abi]['notice']}"
            )
            if notice_entry not in package_names:
                raise ValueError(f"completed APK is missing {notice_entry}")
            if package.getinfo(notice_entry).file_size == 0:
                raise ValueError(f"completed APK has an empty {notice_entry}")


def require_tool(tool_name):
    if Path(tool_name).is_file():
        return tool_name
    found = shutil.which(tool_name)
    if not found:
        raise FileNotFoundError(f"required Android tool was not found: {tool_name}")
    return found


def main():
    args = parse_arguments()
    for path, description in (
        (args.base_apk, "base APK"),
        (args.keystore, "signing keystore"),
    ):
        if not path.exists():
            raise FileNotFoundError(f"{description} was not found: {path}")
    native_directories = parse_native_library_directories(args.native_libs)
    app_library_files = parse_app_library_files(args.app_library)
    asset_files = parse_asset_replacements(args.asset)
    for abi, native_dir in native_directories.items():
        if not native_dir.is_dir():
            raise NotADirectoryError(f"{abi}: {native_dir}")
    if args.output.resolve() == args.base_apk.resolve():
        raise ValueError("output APK must not replace the base APK")

    keystore_password = os.environ.get(args.keystore_password_env)
    key_password = os.environ.get(args.key_password_env)
    if keystore_password is None or key_password is None:
        raise ValueError(
            "set the signing password environment variables "
            f"{args.keystore_password_env} and {args.key_password_env}"
        )

    zipalign = require_tool(args.zipalign)
    apksigner = require_tool(args.apksigner)
    args.output.parent.mkdir(parents=True, exist_ok=True)

    with tempfile.TemporaryDirectory(
        prefix=".tiko-android-package-", dir=args.output.parent
    ) as temporary_directory:
        temporary_path = Path(temporary_directory)
        unsigned_apk = temporary_path / "unsigned.apk"
        aligned_apk = temporary_path / "aligned.apk"
        signed_apk = temporary_path / "signed.apk"

        write_completed_apk(
            args.base_apk, native_directories, unsigned_apk,
            app_library_files, asset_files
        )

        subprocess.run(
            [zipalign, "-f", "4", str(unsigned_apk), str(aligned_apk)],
            check=True,
        )
        subprocess.run(
            [
                apksigner,
                "sign",
                "--ks",
                str(args.keystore),
                "--ks-key-alias",
                args.key_alias,
                "--ks-pass",
                f"env:{args.keystore_password_env}",
                "--key-pass",
                f"env:{args.key_password_env}",
                "--out",
                str(signed_apk),
                str(aligned_apk),
            ],
            check=True,
            env=os.environ.copy(),
        )
        subprocess.run(
            [apksigner, "verify", "--verbose", str(signed_apk)], check=True
        )
        verify_completed_apk(signed_apk)
        os.replace(signed_apk, args.output)

    print(f"Created {args.output} ({args.output.stat().st_size} bytes)")


if __name__ == "__main__":
    main()


# end of package-android-selfhost.py
