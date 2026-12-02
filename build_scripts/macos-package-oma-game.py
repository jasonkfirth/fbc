#!/usr/bin/env python3
"""
Project: FreeBASIC OMA packages for macOS
File: macos-package-oma-game.py
Purpose: Stage a native Finder app for one OMA game.
Responsibilities: Check the arm64 executable, bundle the curated game data
    and optional MoltenVK runtime, and sign and archive the app.
This file intentionally does NOT build the game or publish its archive.
"""

import argparse
import json
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import tempfile


def run(*command):
    return subprocess.run(command, check=True, text=True, stdout=subprocess.PIPE).stdout


def deployment_target(binary):
    build_info = run("xcrun", "vtool", "-arch", "arm64", "-show-build", binary)
    minimum = re.search(r"^\s*minos\s+([0-9]+(?:\.[0-9]+)+)\s*$", build_info, re.MULTILINE)
    if minimum is None:
        raise ValueError(f"{binary} has no arm64 macOS deployment target")
    return minimum.group(1)


def require_system_libraries(binary, *, dylib=False):
    # The first indented line for a dylib is its own install name.
    for line in run("otool", "-arch", "arm64", "-L", binary).splitlines()[2 if dylib else 1:]:
        if not line.strip().startswith(("/System/Library/", "/usr/lib/")):
            raise ValueError(f"{binary} links to an unbundled library: {line.strip()}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--stage", type=Path, required=True,
                        help="Directory containing game and its curated default assets")
    parser.add_argument("--name", required=True)
    parser.add_argument("--slug", required=True)
    parser.add_argument("--bundle-id", help="Override the default OMA bundle identifier")
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--identity", default="-", help="Developer ID identity, or - for local testing")
    parser.add_argument("--notary-profile", help="Existing notarytool keychain profile")
    parser.add_argument("--zip", action="store_true")
    parser.add_argument("--moltenvk-library", type=Path, help="MoltenVK dylib for a gfxlib3 build")
    parser.add_argument("--moltenvk-license", type=Path, help="License and notices for the supplied MoltenVK dylib")
    args = parser.parse_args()
    if not re.fullmatch(r"[a-z][a-z0-9-]*", args.slug):
        parser.error("--slug must begin with a letter and use lowercase letters, numbers or dashes")
    if args.bundle_id and not re.fullmatch(r"[a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)+", args.bundle_id):
        parser.error("--bundle-id must be a reverse-DNS identifier")
    if args.name in ("", ".", "..") or "/" in args.name or "\\" in args.name:
        parser.error("--name must be a single file name")
    if args.notary_profile and (args.identity == "-" or not args.zip):
        parser.error("notarization requires --zip and a Developer ID identity")
    if bool(args.moltenvk_library) != bool(args.moltenvk_license):
        parser.error("supply both the MoltenVK library and its license")

    game = args.stage / "game"
    if run("lipo", "-archs", game).strip() != "arm64":
        parser.error("game executable is not native arm64")
    require_system_libraries(game)
    targets = ["11.0", deployment_target(game)]
    if args.moltenvk_library:
        if "arm64" not in run("lipo", "-archs", args.moltenvk_library).split():
            parser.error("MoltenVK does not include an arm64 slice")
        require_system_libraries(args.moltenvk_library, dylib=True)
        targets.append(deployment_target(args.moltenvk_library))
        if not args.moltenvk_license.is_file():
            parser.error("MoltenVK license file does not exist")
    minimum = max(targets, key=lambda version: tuple(map(int, version.split("."))))
    slug = args.slug + ("-gfxlib3" if args.moltenvk_library else "")
    args.out.mkdir(parents=True, exist_ok=True)
    app = args.out / f"{args.name}.app"
    archive = args.out / f"{slug}-macos-arm64.zip"
    if app.exists() or (args.zip and archive.exists()):
        parser.error("use a new output directory to avoid overwriting a staged app")
    contents = app / "Contents"
    executables = contents / "MacOS"
    resources = contents / "Resources" / "GameData"
    executables.mkdir(parents=True)
    resources.mkdir(parents=True)
    shutil.copy2(game, executables / "game")
    for entry in args.stage.iterdir():
        if entry == game:
            continue
        if entry.is_dir():
            shutil.copytree(entry, resources / entry.name)
        else:
            shutil.copy2(entry, resources / entry.name)

    launcher = Path(__file__).resolve().with_name("macos-oma-launcher.c")
    run("xcrun", "clang", "-arch", "arm64", "-mmacosx-version-min=11.0",
        "-Wall", "-Wextra", "-O2", launcher, "-framework", "CoreFoundation",
        "-o", executables / "Play")
    with (contents / "Info.plist").open("wb") as stream:
        plistlib.dump({
            "CFBundleDisplayName": args.name,
            "CFBundleExecutable": "Play",
            "CFBundleIdentifier": args.bundle_id or f"net.fbxl.oma.{slug}",
            "CFBundleName": args.name,
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "1",
            "LSMinimumSystemVersion": minimum,
            "OMABundledMoltenVK": bool(args.moltenvk_library),
            "NSHighResolutionCapable": True,
        }, stream)
    options = [] if args.identity == "-" else ["--options", "runtime", "--timestamp"]
    if args.moltenvk_library:
        frameworks = contents / "Frameworks"
        frameworks.mkdir()
        library = frameworks / "libMoltenVK.dylib"
        if run("lipo", "-archs", args.moltenvk_library).strip() == "arm64":
            shutil.copy2(args.moltenvk_library, library)
        else:
            run("lipo", args.moltenvk_library, "-thin", "arm64", "-output", library)
        library.chmod(0o755)
        run("install_name_tool", "-id", "@rpath/libMoltenVK.dylib", library)
        shutil.copy2(args.moltenvk_license, contents / "Resources" / "MoltenVK-LICENSE.txt")
        run("codesign", "--force", "--sign", args.identity, *options, library)
    run("codesign", "--force", "--sign", args.identity, *options, executables / "game")
    run("codesign", "--force", "--sign", args.identity, *options, app)
    run("codesign", "--verify", "--deep", "--strict", app)
    print(app)
    if args.zip:
        if args.notary_profile:
            # The service accepts ZIPs, but the ticket is stapled to the app
            # before creating the final archive that players download.
            with tempfile.TemporaryDirectory() as temporary:
                submission = Path(temporary) / archive.name
                run("ditto", "-c", "-k", "--keepParent", app, submission)
                result = json.loads(run("xcrun", "notarytool", "submit", submission,
                                        "--keychain-profile", args.notary_profile,
                                        "--wait", "--output-format", "json"))
                if result.get("status") != "Accepted":
                    raise RuntimeError(f"Notarization rejected: {result}")
            run("xcrun", "stapler", "staple", app)
            run("xcrun", "stapler", "validate", app)
        run("ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", app, archive)
        print(archive)


if __name__ == "__main__":
    main()

# end of macos-package-oma-game.py
