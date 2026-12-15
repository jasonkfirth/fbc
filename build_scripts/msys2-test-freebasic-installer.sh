#!/usr/bin/env bash
#
#   Project: FreeBASIC MSYS2 package tests
#   --------------------------------------
#
#   File: msys2-test-freebasic-installer.sh
#
#   Purpose:
#
#       Smoke-test one generated Windows installer in an isolated temporary
#       directory and validate the package contents and compiler launchers.
#
#   Responsibilities:
#
#       * install the package or extract its embedded payload for validation
#       * verify expected installed files and launchers
#       * run local compiler smoke tests where the host can execute them
#       * restore global PATH/profile state after an elevated installation
#
#   This file intentionally does NOT contain:
#
#       * package build logic
#       * emulator-based target runtime tests
#       * release upload or signing logic
#

set -euo pipefail
trap 'echo "ERROR: failed at line $LINENO: $BASH_COMMAND" >&2' ERR

SELF_DIR="$(CDPATH='' cd -- "$(dirname "$0")" && pwd)"
ROOT="$(CDPATH='' cd -- "$SELF_DIR/.." && pwd)"

cd "$ROOT"

if [ ! -d "$ROOT/build_scripts" ] || [ ! -f "$ROOT/GNUmakefile" ]; then
	echo "ERROR: could not locate the FreeBASIC project root." >&2
	exit 1
fi

case "$(uname -s)" in
	MINGW*|MSYS*) ;;
	*)
		echo "ERROR: this script must be run inside an MSYS2 environment." >&2
		exit 1
		;;
esac

INSTALLER=""
KIND=""

# Keep the default close to the drive root.  The bundled toolchains contain
# deep directory trees, and Windows archive APIs can still trip over long
# install paths even on current Windows builds.
WORKROOT="${WORKROOT:-${INSTALLER_SMOKE_WORKROOT:-/c/fbc-installer-smoke}}"
POWERSHELL_EXE="${POWERSHELL_EXE:-}"
SEVENZIP_EXE="${SEVENZIP_EXE:-$(command -v 7z.exe || command -v 7z || true)}"
KEEP_WORK=0
PACKAGE_ONLY="${FBC_INSTALLER_PACKAGE_ONLY:-0}"

usage()
{
	cat <<EOF
Usage: ./build_scripts/msys2-test-freebasic-installer.sh --installer PATH --kind KIND [options]

Options:
  --installer PATH  NSIS installer to test
  --kind KIND       windows-gcc, windows-arm64, android, js, wii, or xbox
  --workroot PATH   temporary smoke-test root
  --keep-work       keep smoke-test files after success
  --package-only    extract the installer payload without elevating or installing
  -h, --help        show this help text

Environment:
  POWERSHELL_EXE    optional path to powershell.exe or pwsh.exe
  FBC_INSTALLER_PACKAGE_ONLY=1 select package-only mode without elevation

By default, the test installs into a temporary directory, validates the
installed copy, runs the generated uninstaller, and restores the global
Windows PATH and MSYS2 profile fragments that the installers may touch.
Package-only mode extracts the payload embedded in the NSIS installer and
validates that copy without modifying machine-wide state.
EOF
}

fail()
{
	echo "ERROR: $*" >&2
	exit 1
}

msg()
{
	echo ""
	echo "==> $*"
}

to_msys_path()
{
	cygpath -au "$1"
}

to_win_path()
{
	cygpath -aw "$1"
}

find_powershell_exe()
{
	local candidate
	local converted
	local candidates=(
		powershell.exe
		pwsh.exe
		/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe
		/c/Windows/Sysnative/WindowsPowerShell/v1.0/powershell.exe
		/c/Windows/SysWOW64/WindowsPowerShell/v1.0/powershell.exe
		"/c/Program Files/PowerShell/7/pwsh.exe"
	)

	if [ -n "$POWERSHELL_EXE" ]; then
		if command -v "$POWERSHELL_EXE" >/dev/null 2>&1; then
			command -v "$POWERSHELL_EXE"
			return 0
		fi

		converted="$(cygpath -au "$POWERSHELL_EXE" 2>/dev/null || printf '%s' "$POWERSHELL_EXE")"
		if [ -f "$converted" ]; then
			printf '%s\n' "$converted"
			return 0
		fi

		fail "POWERSHELL_EXE was set but was not found: $POWERSHELL_EXE"
	fi

	for candidate in "${candidates[@]}"; do
		if command -v "$candidate" >/dev/null 2>&1; then
			command -v "$candidate"
			return 0
		fi
		if [ -f "$candidate" ]; then
			printf '%s\n' "$candidate"
			return 0
		fi
	done

	fail "could not find powershell.exe or pwsh.exe; set POWERSHELL_EXE to its full path"
}

safe_name()
{
	printf '%s\n' "$1" | sed -e 's/[^A-Za-z0-9_.-]/_/g'
}

remove_tree_with_retry()
{
	local path="$1"
	local _cleanup_attempt

	# Windows compiler and antivirus processes can retain generated files for
	# a short time after their parent exits.  Treat that as transient both when
	# entering and leaving a reused installer-test directory.
	for _cleanup_attempt in $(seq 1 120); do
		rm -rf -- "$path" 2>/dev/null || true
		[ ! -e "$path" ] && return 0
		sleep 1
	done

	return 1
}

assert_nonempty_file()
{
	local path="$1"
	local description="$2"

	[ -s "$path" ] || fail "missing or empty $description: $path"
}

run_package_payload_smoke()
{
	local sevenzip
	local extract_directory="$TESTDIR/nsis-payload"
	local payload_filename=freebasic-payload.zip
	local embedded_payload_path='$PLUGINSDIR\freebasic-payload.zip'
	local payload_zip
	local compiler
	local source
	local executable
	local output
	local architecture

	if [ "$KIND" = js ]; then
		payload_filename=freebasic-js-payload.zip
		embedded_payload_path='$0\freebasic-js-payload.zip'
	elif [ "$KIND" = wii ]; then
		payload_filename=freebasic-wii-payload.zip
		embedded_payload_path='$PLUGINSDIR\freebasic-wii-payload.zip'
	elif [ "$KIND" = xbox ]; then
		payload_filename=freebasic-xbox-payload.zip
		embedded_payload_path='$PLUGINSDIR\freebasic-xbox-payload.zip'
	elif [ "$KIND" = android ]; then
		payload_filename=freebasic-android-payload.zip
		embedded_payload_path='$PLUGINSDIR\freebasic-android-payload.zip'
	fi
	payload_zip="$extract_directory/$payload_filename"
	sevenzip="${SEVENZIP_EXE:-$(command -v 7z.exe || command -v 7z || true)}"
	[ -n "$sevenzip" ] || fail "package-only mode requires 7-Zip"

	mkdir -p "$extract_directory" "$INSTALLDIR"
	msg "Extracting the payload embedded in $(basename "$INSTALLER")"
	"$sevenzip" e -y "-o$extract_directory" "$INSTALLER" "$embedded_payload_path"
	assert_nonempty_file "$payload_zip" "embedded FreeBASIC payload"
	"$sevenzip" x -y "-o$INSTALLDIR" "$payload_zip"

	case "$KIND" in
		windows-gcc)
			for architecture in win64 win32; do
				for source in libsfx.a libsfxmt.a; do
					assert_nonempty_file "$INSTALLDIR/lib/$architecture/$source" "$architecture SFXLib archive"
				done
			done
			assert_nonempty_file "$INSTALLDIR/inc/sfxlib_raw.bi" "SFXLib raw header"
			assert_nonempty_file "$INSTALLDIR/inc/sfxlib_effects.bi" "SFXLib effects header"

			for architecture in 64 32; do
				compiler="$INSTALLDIR/fbc$architecture.exe"
				assert_nonempty_file "$compiler" "Win$architecture compiler"
				source="$TESTDIR/hello$architecture.bas"
				executable="$TESTDIR/hello$architecture.exe"
				cat > "$source" <<'EOF'
print "FreeBASIC installer smoke OK"
EOF
				"$compiler" "$source" -x "$executable"
				output="$("$executable")"
				[ "$output" = "FreeBASIC installer smoke OK" ] ||
					fail "Win$architecture compiler from installer payload produced bad output"

				source="$TESTDIR/sfx$architecture.bas"
				executable="$TESTDIR/sfx$architecture.exe"
				cat > "$source" <<'EOF'
sound 440, 0.05
sleep 100
print "SFXLIB_PACKAGE=PASS"
EOF
				"$compiler" "$source" -x "$executable"
				output="$(SFXLIB_DRIVER=null "$executable")"
				[ "$output" = "SFXLIB_PACKAGE=PASS" ] ||
					fail "Win$architecture SFXLib program from installer payload failed"
			done
			;;
		windows-arm64)
			assert_nonempty_file "$INSTALLDIR/fbcarm64.exe" "Windows ARM64 compiler"
			for source in libsfx.a libsfxmt.a; do
				assert_nonempty_file "$INSTALLDIR/lib/win32-aarch64/$source" "ARM64 SFXLib archive"
			done
			assert_nonempty_file "$INSTALLDIR/inc/sfxlib_raw.bi" "SFXLib raw header"
			assert_nonempty_file "$INSTALLDIR/inc/sfxlib_effects.bi" "SFXLib effects header"
			echo "ARM64 execution skipped on this x64 Windows host; installer payload and SFXLib files are present."
			;;
		android)
			assert_nonempty_file "$INSTALLDIR/fbc-android.cmd" "Android launcher"
			assert_nonempty_file "$INSTALLDIR/fbc-android.exe" "Android driver"
			assert_nonempty_file "$INSTALLDIR/setup-android-sdk.cmd" "Android SDK setup launcher"
			assert_nonempty_file "$INSTALLDIR/setup-android-sdk.ps1" "Android SDK setup script"
			assert_nonempty_file "$INSTALLDIR/lib/freebasic-android/bin/fbc-android-compiler.exe" "Android compiler"
			for architecture in android-arm android-aarch64 android-x86_64; do
				for source in libsfxpic.a libsfxmtpic.a; do
					assert_nonempty_file "$INSTALLDIR/lib/freebasic-android/$architecture/$source" "$architecture SFXLib archive"
				done
			done
			assert_nonempty_file "$INSTALLDIR/include/freebasic-android/sfxlib_raw.bi" "Android SFXLib raw header"
			assert_nonempty_file "$INSTALLDIR/include/freebasic-android/sfxlib_effects.bi" "Android SFXLib effects header"
			;;
		js)
			assert_nonempty_file "$INSTALLDIR/fbc-js.cmd" "JavaScript launcher"
			assert_nonempty_file "$INSTALLDIR/fbc-js-app.cmd" "JavaScript app launcher"
			assert_nonempty_file "$INSTALLDIR/toolchain/ucrt64/bin/node.exe" "bundled node.exe"
			assert_nonempty_file "$INSTALLDIR/toolchain/ucrt64/lib/emscripten/emcc.exe" "native Emscripten compiler launcher"
			assert_nonempty_file "$INSTALLDIR/toolchain/ucrt64/lib/emscripten/em++.exe" "native Emscripten C++ launcher"
			assert_nonempty_file "$INSTALLDIR/toolchain/ucrt64/lib/emscripten/emar.exe" "native Emscripten archive launcher"
			assert_nonempty_file "$INSTALLDIR/toolchain/ucrt64/lib/emscripten/emranlib.exe" "native Emscripten ranlib launcher"
			assert_nonempty_file "$INSTALLDIR/toolchain/ucrt64/lib/emscripten/tools/file_packager.exe" "native Emscripten file packager launcher"
			assert_nonempty_file "$INSTALLDIR/toolchain/ucrt64/lib/emscripten/tools/emnm.exe" "native Emscripten symbol launcher"
			assert_nonempty_file "$INSTALLDIR/toolchain/ucrt64/lib/emscripten/fbc-js-toolchain.cmake" "relocatable Emscripten CMake toolchain"
			assert_nonempty_file "$INSTALLDIR/include/freebasic-js/sfxlib_raw.bi" "JavaScript SFXLib raw header"
			assert_nonempty_file "$INSTALLDIR/include/freebasic-js/sfxlib_effects.bi" "JavaScript SFXLib effects header"
			assert_nonempty_file "$INSTALLDIR/lib/freebasic-js/js-asmjs/libsfx.a" "JavaScript SFXLib archive"
			;;
		wii)
			assert_nonempty_file "$INSTALLDIR/fbc-wii.cmd" "Wii launcher"
			for source in libsfx.a libsfxmt.a; do
				assert_nonempty_file "$INSTALLDIR/lib/freebasic-wii/wii-powerpc/$source" "Wii SFXLib archive"
			done
			assert_nonempty_file "$INSTALLDIR/include/freebasic-wii/sfxlib_raw.bi" "Wii SFXLib raw header"
			assert_nonempty_file "$INSTALLDIR/include/freebasic-wii/sfxlib_effects.bi" "Wii SFXLib effects header"
			;;
		xbox)
			assert_nonempty_file "$INSTALLDIR/fbc-xbox.cmd" "Xbox launcher"
			assert_nonempty_file "$INSTALLDIR/fbc-xbox-xiso.cmd" "Xbox XISO launcher"
			for source in libsfx.a libsfxmt.a; do
				assert_nonempty_file "$INSTALLDIR/lib/freebasic/xbox/$source" "Xbox SFXLib archive"
			done
			assert_nonempty_file "$INSTALLDIR/inc/sfxlib_raw.bi" "Xbox SFXLib raw header"
			assert_nonempty_file "$INSTALLDIR/inc/sfxlib_effects.bi" "Xbox SFXLib effects header"
			;;
	esac

	msg "Embedded $KIND payload checks passed"
	if [ "$KEEP_WORK" -eq 0 ]; then
		remove_tree_with_retry "$TESTROOT" || echo "WARNING: could not remove smoke root: $TESTROOT" >&2
	else
		msg "Keeping smoke-test files: $TESTROOT"
	fi
}

while [ $# -gt 0 ]; do
	case "$1" in
		--installer)
			[ $# -ge 2 ] || fail "--installer requires a path"
			INSTALLER="$(to_msys_path "$2")"
			shift 2
			;;
		--kind)
			[ $# -ge 2 ] || fail "--kind requires a value"
			KIND="$2"
			shift 2
			;;
		--workroot)
			[ $# -ge 2 ] || fail "--workroot requires a path"
			WORKROOT="$(to_msys_path "$2")"
			shift 2
			;;
		--keep-work)
			KEEP_WORK=1
			shift
			;;
		--package-only)
			PACKAGE_ONLY=1
			shift
			;;
		-h|--help)
			usage
			exit 0
			;;
		*)
			fail "unknown option: $1"
			;;
	esac
done

[ -n "$INSTALLER" ] || fail "--installer is required"
[ -f "$INSTALLER" ] || fail "installer not found: $INSTALLER"
case "$KIND" in
	windows-gcc|windows-arm64|android|js|wii|xbox) ;;
	"") fail "--kind is required" ;;
	*) fail "unsupported installer kind: $KIND" ;;
esac

case "$PACKAGE_ONLY" in
	0|1) ;;
	*) fail "FBC_INSTALLER_PACKAGE_ONLY must be 0 or 1" ;;
esac

# A previous elevated compiler may have left files that the unelevated caller
# cannot inspect or remove.  Give every invocation its own root so stale ACLs
# cannot block a later release test or a concurrent package lane.
TESTROOT="$WORKROOT/$(safe_name "$(basename "$INSTALLER" .exe)")-${BASHPID}"
INSTALLDIR="$TESTROOT/install"
TESTDIR="$TESTROOT/work"
PS1="$TESTROOT/installer-smoke.ps1"

case "$INSTALLDIR" in
	*" "*) fail "installer smoke workroot cannot contain spaces: $INSTALLDIR" ;;
esac

remove_tree_with_retry "$TESTROOT" || \
	fail "could not remove stale installer smoke workroot: $TESTROOT"
mkdir -p "$TESTDIR"

if [ "$PACKAGE_ONLY" -eq 1 ]; then
	trap 'if [ "$KEEP_WORK" -eq 0 ]; then remove_tree_with_retry "$TESTROOT" || echo "WARNING: could not remove smoke root: $TESTROOT" >&2; else msg "Keeping smoke-test files: $TESTROOT"; fi' EXIT
	run_package_payload_smoke
	exit 0
fi

POWERSHELL_EXE="$(find_powershell_exe)"

cat > "$PS1" <<'EOF'
param(
	[string] $Installer,
	[string] $InstallDir,
	[string] $WorkDir,
	[string] $Kind,
	[string] $ElevationArguments,
	[string] $SevenZipExe,
	[switch] $PackageOnly
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = "Stop"

if ($ElevationArguments) {
	$savedArguments = Import-Clixml -LiteralPath $ElevationArguments
	$Installer = [string] $savedArguments.Installer
	$InstallDir = [string] $savedArguments.InstallDir
	$WorkDir = [string] $savedArguments.WorkDir
	$Kind = [string] $savedArguments.Kind
	$PackageOnly = [bool] $savedArguments.PackageOnly
	$SevenZipExe = [string] $savedArguments.SevenZipExe
}

function Fail {
	param([string] $Message)
	throw $Message
}

function Msg {
	param([string] $Message)
	Write-Host ""
	Write-Host "==> $Message"
}

function Assert-Path {
	param(
		[string] $Path,
		[string] $Description
	)

	if (-not (Test-Path -LiteralPath $Path)) {
		Fail "missing ${Description}: ${Path}"
	}
}

function Remove-PathWithRetry {
	param(
		[string] $Path,
		[switch] $Recurse,
		[switch] $NonFatal
	)

	if (-not (Test-Path -LiteralPath $Path)) {
		return
	}

	$lastError = $null
	for ($attempt = 1; $attempt -le 120; $attempt++) {
		try {
			if ($Recurse) {
				Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction Stop
			} else {
				Remove-Item -LiteralPath $Path -Force -ErrorAction Stop
			}
			return
		} catch {
			$lastError = $_
			[GC]::Collect()
			[GC]::WaitForPendingFinalizers()
			Start-Sleep -Seconds 1
		}
	}

	if ($NonFatal) {
		Write-Warning "could not remove path after retries: ${Path}: ${lastError}"
		return
	}

	Fail "could not remove path after retries: ${Path}: ${lastError}"
}

function Invoke-Native {
	param(
		[string] $FilePath,
		[string[]] $Arguments = @()
	)

	Write-Host "==> $FilePath $($Arguments -join ' ')"
	& $FilePath @Arguments
	$status = $LASTEXITCODE
	if ($null -ne $status -and $status -ne 0) {
		Fail "command failed with exit code ${status}: ${FilePath}"
	}
}

function Invoke-SilentInstaller {
	param(
		[string] $FilePath,
		[string[]] $Arguments = @()
	)

	Write-Host "==> $FilePath $($Arguments -join ' ')"
	$process = Start-Process -FilePath $FilePath -ArgumentList $Arguments -Wait -PassThru
	if ($null -ne $process.ExitCode -and $process.ExitCode -ne 0) {
		Fail "installer command failed with exit code $($process.ExitCode): ${FilePath}"
	}
}

function Extract-InstallerPayload {
	Assert-Path $SevenZipExe "7-Zip executable"

	$extractDirectory = Join-Path $WorkDir "nsis-payload"
	New-Item -ItemType Directory -Force -Path $extractDirectory | Out-Null
	$payloadFilename = "freebasic-payload.zip"
	$embeddedPayloadPath = '$PLUGINSDIR\freebasic-payload.zip'
	if ($Kind -eq "js") {
		$payloadFilename = "freebasic-js-payload.zip"
		$embeddedPayloadPath = '$0\freebasic-js-payload.zip'
	} elseif ($Kind -eq "wii") {
		$payloadFilename = "freebasic-wii-payload.zip"
		$embeddedPayloadPath = '$PLUGINSDIR\freebasic-wii-payload.zip'
	} elseif ($Kind -eq "xbox") {
		$payloadFilename = "freebasic-xbox-payload.zip"
		$embeddedPayloadPath = '$PLUGINSDIR\freebasic-xbox-payload.zip'
	} elseif ($Kind -eq "android") {
		$payloadFilename = "freebasic-android-payload.zip"
		$embeddedPayloadPath = '$PLUGINSDIR\freebasic-android-payload.zip'
	}
	Invoke-Native $SevenZipExe @(
		"e",
		"-y",
		"-o$extractDirectory",
		$Installer,
		$embeddedPayloadPath
	)

	$payloadZip = Join-Path $extractDirectory $payloadFilename
	Assert-Path $payloadZip "embedded FreeBASIC payload"
	New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
	Invoke-Native $SevenZipExe @("x", "-y", "-o$InstallDir", $payloadZip)
}

function Write-BasicProgram {
	param(
		[string] $Path,
		[string] $Message
	)

	Set-Content -LiteralPath $Path -Encoding ASCII -Value "print ""${Message}"""
}

function Invoke-ProgramAndExpect {
	param(
		[string] $FilePath,
		[string] $Expected
	)

	$output = & $FilePath
	$status = $LASTEXITCODE
	if ($null -ne $status -and $status -ne 0) {
		Fail "program failed with exit code ${status}: ${FilePath}"
	}
	if (($output -join "`n").Trim() -ne $Expected) {
		Fail "program output did not match for ${FilePath}"
	}
}

function Get-HostArchitectureLabel {
	$parts = @()
	if (-not [string]::IsNullOrEmpty($env:PROCESSOR_ARCHITECTURE)) {
		$parts += "PROCESSOR_ARCHITECTURE=$env:PROCESSOR_ARCHITECTURE"
	}
	if (-not [string]::IsNullOrEmpty($env:PROCESSOR_ARCHITEW6432)) {
		$parts += "PROCESSOR_ARCHITEW6432=$env:PROCESSOR_ARCHITEW6432"
	}

	try {
		$processors = @(Get-CimInstance Win32_Processor -ErrorAction Stop)
		foreach ($processor in $processors) {
			$parts += "Win32_Processor.Architecture=$($processor.Architecture)"
		}
	} catch {
	}

	if ($parts.Count -eq 0) {
		return "unknown host"
	}
	return ($parts -join ", ")
}

function Test-HostCanRunWindowsArm64 {
	if ($env:PROCESSOR_ARCHITECTURE -eq "ARM64") {
		return $true
	}
	if ($env:PROCESSOR_ARCHITEW6432 -eq "ARM64") {
		return $true
	}

	try {
		$processors = @(Get-CimInstance Win32_Processor -ErrorAction Stop)
		foreach ($processor in $processors) {
			if ($processor.Architecture -eq 12) {
				return $true
			}
		}
	} catch {
	}

	return $false
}

function Snapshot-File {
	param([string] $Path)

	if (Test-Path -LiteralPath $Path) {
		return [Convert]::ToBase64String([IO.File]::ReadAllBytes($Path))
	}

	return $null
}

function Restore-File {
	param(
		[string] $Path,
		[AllowNull()] [string] $Snapshot
	)

	if ($null -eq $Snapshot) {
		if (Test-Path -LiteralPath $Path) {
			Remove-PathWithRetry $Path
		}
		return
	}

	$dir = Split-Path -Parent $Path
	if (-not (Test-Path -LiteralPath $dir)) {
		New-Item -ItemType Directory -Force -Path $dir | Out-Null
	}

	[IO.File]::WriteAllBytes($Path, [Convert]::FromBase64String($Snapshot))
}

function Test-WindowsGcc {
	$fbc64 = Join-Path $InstallDir "fbc64.exe"
	$fbc32 = Join-Path $InstallDir "fbc32.exe"
	$src = Join-Path $WorkDir "hello.bas"
	$out64 = Join-Path $WorkDir "hello64.exe"
	$out32 = Join-Path $WorkDir "hello32.exe"

	Assert-Path $fbc64 "win64 compiler"
	Assert-Path $fbc32 "win32 compiler"
	Assert-Path (Join-Path $InstallDir "bin\win64") "win64 tool directory"
	Assert-Path (Join-Path $InstallDir "bin\win32") "win32 tool directory"
	Assert-SfxLibraryFiles "win64"
	Assert-SfxLibraryFiles "win32"

	Write-BasicProgram $src "FreeBASIC installer smoke OK"
	Invoke-Native $fbc64 @($src, "-x", $out64)
	Invoke-ProgramAndExpect $out64 "FreeBASIC installer smoke OK"
	Invoke-Native $fbc32 @($src, "-x", $out32)
	Invoke-ProgramAndExpect $out32 "FreeBASIC installer smoke OK"
	Test-SfxLibraryProgram $fbc64 "sfx64"
	Test-SfxLibraryProgram $fbc32 "sfx32"
}

function Assert-SfxLibraryFiles {
	param([string] $Architecture)

	$libraryDirectory = Join-Path $InstallDir "lib\$Architecture"
	foreach ($archive in @("libsfx.a", "libsfxmt.a")) {
		$archivePath = Join-Path $libraryDirectory $archive
		Assert-Path $archivePath "$Architecture SFXLib archive"
		if ((Get-Item -LiteralPath $archivePath).Length -le 0) {
			Fail "empty $Architecture SFXLib archive: $archivePath"
		}
	}

	foreach ($header in @("sfxlib_raw.bi", "sfxlib_effects.bi")) {
		Assert-Path (Join-Path $InstallDir "inc\$header") "$header header"
	}
}

function Test-SfxLibraryProgram {
	param(
		[string] $Compiler,
		[string] $Name
	)

	$src = Join-Path $WorkDir "$Name.bas"
	$out = Join-Path $WorkDir "$Name.exe"
	@(
		"sound 440, 0.05"
		"sleep 100"
		'print "SFXLIB_PACKAGE=PASS"'
	) | Set-Content -LiteralPath $src -Encoding ASCII

	Invoke-Native $Compiler @($src, "-x", $out)
	$hadDriver = Test-Path Env:\SFXLIB_DRIVER
	$previousDriver = $env:SFXLIB_DRIVER
	try {
		$env:SFXLIB_DRIVER = "null"
		Invoke-ProgramAndExpect $out "SFXLIB_PACKAGE=PASS"
	} finally {
		if ($hadDriver) {
			$env:SFXLIB_DRIVER = $previousDriver
		} else {
			Remove-Item Env:\SFXLIB_DRIVER -ErrorAction SilentlyContinue
		}
	}
}

function Test-WindowsArm64 {
	$fbc = Join-Path $InstallDir "fbcarm64.exe"
	Assert-Path $fbc "Windows ARM64 compiler"
	Assert-Path (Join-Path $InstallDir "bin\win32-aarch64") "Windows ARM64 tool directory"
	Assert-SfxLibraryFiles "win32-aarch64"

	if (Test-HostCanRunWindowsArm64) {
		$src = Join-Path $WorkDir "hello.bas"
		$out = Join-Path $WorkDir "helloarm64.exe"
		Write-BasicProgram $src "FreeBASIC ARM64 installer smoke OK"
		Invoke-Native $fbc @($src, "-x", $out)
		Invoke-ProgramAndExpect $out "FreeBASIC ARM64 installer smoke OK"
		Test-SfxLibraryProgram $fbc "sfxarm64"
	} else {
		Write-Host "Windows ARM64 compiler execution skipped on $(Get-HostArchitectureLabel)."
	}
}

function Test-Android {
	Assert-Path (Join-Path $InstallDir "fbc-android.cmd") "Android launcher"
	Assert-Path (Join-Path $InstallDir "fbc-android.exe") "Android driver"
	Assert-Path (Join-Path $InstallDir "setup-android-sdk.cmd") "Android SDK setup launcher"
	Assert-Path (Join-Path $InstallDir "setup-android-sdk.ps1") "Android SDK setup script"
	Assert-Path (Join-Path $InstallDir "lib\freebasic-android\bin\fbc-android-compiler.exe") "Android FreeBASIC compiler"
	foreach ($architecture in @("android-arm", "android-aarch64", "android-x86_64")) {
		foreach ($archive in @("libsfxpic.a", "libsfxmtpic.a")) {
			$archivePath = Join-Path $InstallDir "lib\freebasic-android\$architecture\$archive"
			Assert-Path $archivePath "$architecture SFXLib archive"
			if ((Get-Item -LiteralPath $archivePath).Length -le 0) {
				Fail "empty $architecture SFXLib archive: $archivePath"
			}
		}
	}
	foreach ($header in @("sfxlib_raw.bi", "sfxlib_effects.bi")) {
		Assert-Path (Join-Path $InstallDir "include\freebasic-android\$header") "Android SFXLib header"
	}
	Write-Host "Android compile smoke skipped because the installer intentionally omits the SDK/NDK cache."
}

function Test-JavaScript {
	$src = Join-Path $WorkDir "hello.bas"
	$out = Join-Path $WorkDir "hello.js"
	$result = Join-Path $WorkDir "hello.out"
	$app = Join-Path $WorkDir "app"
	$assets = Join-Path $WorkDir "assets"
	$node = Join-Path $InstallDir "toolchain\ucrt64\bin\node.exe"

	Assert-Path (Join-Path $InstallDir "fbc-js.cmd") "JavaScript launcher"
	Assert-Path (Join-Path $InstallDir "fbc-js-app.cmd") "JavaScript app launcher"
	Assert-Path $node "bundled node.exe"
	foreach ($header in @("sfxlib_raw.bi", "sfxlib_effects.bi")) {
		Assert-Path (Join-Path $InstallDir "include\freebasic-js\$header") "JavaScript SFXLib header"
	}
	Assert-Path (Join-Path $InstallDir "lib\freebasic-js\js-asmjs\libsfx.a") "JavaScript SFXLib archive"

	New-Item -ItemType Directory -Force -Path $assets | Out-Null
	Set-Content -LiteralPath (Join-Path $assets "readme.txt") -Encoding ASCII -Value "asset smoke"
	Write-BasicProgram $src "FreeBASIC JS installer smoke OK"

	$env:EMCC_TEMP_DIR = Join-Path $WorkDir "emcc-temp"
	$env:EM_CACHE = Join-Path $WorkDir "em-cache"
	$env:BINARYEN_CORES = "1"
	$env:EMCC_BATCH_BUILD = "0"

	Invoke-Native (Join-Path $InstallDir "fbc-js.cmd") @($src, "-x", $out)
	& $node $out > $result
	$status = $LASTEXITCODE
	if ($null -ne $status -and $status -ne 0) {
		Fail "generated JavaScript failed with exit code ${status}"
	}
	if ((Get-Content -LiteralPath $result -Raw).Trim() -ne "FreeBASIC JS installer smoke OK") {
		Fail "generated JavaScript output was wrong"
	}

	Invoke-Native (Join-Path $InstallDir "fbc-js-app.cmd") @("--out", $app, "--assets", $assets, $src)
	Assert-Path (Join-Path $app "index.html") "generated JavaScript app"
}

function Test-Wii {
	$src = Join-Path $WorkDir "hello.bas"
	$out = Join-Path $WorkDir "hello.dol"
	$assets = Join-Path $WorkDir "assets"
	$bundle = Join-Path $WorkDir "bundle"

	Assert-Path (Join-Path $InstallDir "fbc-wii.cmd") "Wii launcher"
	$libraryDirectory = Join-Path $InstallDir "lib\freebasic-wii\wii-powerpc"
	foreach ($archive in @("libsfx.a", "libsfxmt.a")) {
		$archivePath = Join-Path $libraryDirectory $archive
		Assert-Path $archivePath "Wii SFXLib archive"
		if ((Get-Item -LiteralPath $archivePath).Length -le 0) {
			Fail "empty Wii SFXLib archive: $archivePath"
		}
	}
	foreach ($header in @("sfxlib_raw.bi", "sfxlib_effects.bi")) {
		Assert-Path (Join-Path $InstallDir "include\freebasic-wii\$header") "Wii SFXLib header"
	}
	Write-BasicProgram $src "FreeBASIC Wii installer smoke OK"
	Invoke-Native (Join-Path $InstallDir "fbc-wii.cmd") @($src, "-x", $out)
	Assert-Path $out "Wii DOL output"

	New-Item -ItemType Directory -Force -Path $assets | Out-Null
	Set-Content -LiteralPath (Join-Path $assets "readme.txt") -Encoding ASCII -Value "asset smoke"
	Invoke-Native (Join-Path $InstallDir "fbc-wii.cmd") @("--bundle", $bundle, "--assets", $assets, $src)
	Assert-Path (Join-Path $bundle "boot.dol") "Wii bundle boot.dol"
	Assert-Path (Join-Path $bundle "readme.txt") "Wii bundle asset"
}

function Test-Xbox {
	$src = Join-Path $WorkDir "hello.bas"
	$xbe = Join-Path $WorkDir "hello.xbe"
	$iso = Join-Path $WorkDir "hello.iso"
	$assets = Join-Path $WorkDir "assets"

	Assert-Path (Join-Path $InstallDir "fbc-xbox.cmd") "Xbox launcher"
	Assert-Path (Join-Path $InstallDir "fbc-xbox-xiso.cmd") "Xbox XISO launcher"
	$libraryDirectory = Join-Path $InstallDir "lib\freebasic\xbox"
	foreach ($archive in @("libsfx.a", "libsfxmt.a")) {
		$archivePath = Join-Path $libraryDirectory $archive
		Assert-Path $archivePath "Xbox SFXLib archive"
		if ((Get-Item -LiteralPath $archivePath).Length -le 0) {
			Fail "empty Xbox SFXLib archive: $archivePath"
		}
	}
	foreach ($header in @("sfxlib_raw.bi", "sfxlib_effects.bi")) {
		Assert-Path (Join-Path $InstallDir "inc\$header") "Xbox SFXLib header"
	}

	New-Item -ItemType Directory -Force -Path $assets | Out-Null
	Set-Content -LiteralPath (Join-Path $assets "readme.txt") -Encoding ASCII -Value "asset smoke"
	Write-BasicProgram $src "FreeBASIC Xbox installer smoke OK"
	Invoke-Native (Join-Path $InstallDir "fbc-xbox.cmd") @($src, "-x", $xbe)
	Assert-Path $xbe "Xbox XBE output"
	Invoke-Native (Join-Path $InstallDir "fbc-xbox-xiso.cmd") @($xbe, $iso, "--assets", $assets)
	Assert-Path $iso "Xbox XISO output"
}

$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
if (-not $PackageOnly -and -not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
	if ($ElevationArguments) {
		Fail "installer smoke test elevation did not produce an administrator token"
	}

	#
	# The release installers update the machine PATH and MSYS2 profile hooks,
	# so testing the shipped executable requires the same administrator token
	# that a normal installation requests.  Serialize the original arguments
	# instead of rebuilding a quoted Windows command line from arbitrary paths.
	#
	$scriptDirectory = Split-Path -Parent $PSCommandPath
	$elevationFile = Join-Path $scriptDirectory "installer-smoke-elevation.xml"
	$transcriptFile = Join-Path $scriptDirectory "installer-smoke-elevated.log"
	$currentPowerShell = (Get-Process -Id $PID).Path
	$arguments = [pscustomobject] @{
		Installer = $Installer
		InstallDir = $InstallDir
		WorkDir = $WorkDir
		Kind = $Kind
		PackageOnly = [bool] $PackageOnly
		SevenZipExe = $SevenZipExe
	}

	$arguments | Export-Clixml -LiteralPath $elevationFile
	Remove-Item -LiteralPath $transcriptFile -Force -ErrorAction SilentlyContinue

	$childArguments = @(
		"-NoProfile",
		"-ExecutionPolicy", "Bypass",
		"-File", $PSCommandPath,
		"-ElevationArguments", $elevationFile
	)

	Write-Host "Requesting administrator access for the installer smoke test."
	$child = Start-Process -FilePath $currentPowerShell `
		-Verb RunAs `
		-WindowStyle Hidden `
		-ArgumentList $childArguments `
		-Wait `
		-PassThru

	if (Test-Path -LiteralPath $transcriptFile) {
		Get-Content -LiteralPath $transcriptFile
	}
	Remove-Item -LiteralPath $elevationFile -Force -ErrorAction SilentlyContinue

	exit $child.ExitCode
}

$transcriptFile = $null
if ($ElevationArguments) {
	$transcriptFile = Join-Path (Split-Path -Parent $PSCommandPath) "installer-smoke-elevated.log"
	Start-Transcript -LiteralPath $transcriptFile -Force | Out-Null
}

$envKey = $null
$oldPath = $null
$oldPathKind = $null
$profilePaths = @()
$profileSnapshots = @{}
if (-not $PackageOnly) {
	$envKeyName = "SYSTEM\CurrentControlSet\Control\Session Manager\Environment"
	$envKey = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($envKeyName, $true)
	if ($null -eq $envKey) {
		Fail "could not open machine environment registry key"
	}

	$oldPath = $envKey.GetValue("Path", $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
	if ($null -ne $oldPath) {
		$oldPathKind = $envKey.GetValueKind("Path")
	}
	$profilePaths = @(
		"C:\msys64\etc\profile.d\freebasic.sh",
		"C:\msys64\etc\profile.d\freebasic-js.sh",
		"C:\msys32\etc\profile.d\freebasic.sh",
		"C:\msys32\etc\profile.d\freebasic-js.sh"
	)
	foreach ($path in $profilePaths) {
		$profileSnapshots[$path] = Snapshot-File $path
	}
}

$installed = $false

try {
	New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null

	if ($PackageOnly) {
		Msg "Extracting embedded $Kind package payload"
		if (Test-Path -LiteralPath $InstallDir) {
			Remove-PathWithRetry $InstallDir -Recurse
		}
		Extract-InstallerPayload
	} else {
		Msg "Installing $Kind package smoke root"
		if (Test-Path -LiteralPath $InstallDir) {
			Remove-PathWithRetry $InstallDir -Recurse
		}

		Invoke-SilentInstaller $Installer @("/S", "/D=$InstallDir")
		$installed = $true

		Assert-Path (Join-Path $InstallDir "uninstall.exe") "uninstaller"
	}

	Msg "Validating $Kind package"
	switch ($Kind) {
		"windows-gcc" { Test-WindowsGcc }
		"windows-arm64" { Test-WindowsArm64 }
		"android" { Test-Android }
		"js" { Test-JavaScript }
		"wii" { Test-Wii }
		"xbox" { Test-Xbox }
		default { Fail "unsupported installer kind: $Kind" }
	}
} finally {
	if ($installed) {
		Msg "Uninstalling $Kind package smoke root"
		$uninstaller = Join-Path $InstallDir "uninstall.exe"
		if (Test-Path -LiteralPath $uninstaller) {
			try {
				Invoke-SilentInstaller $uninstaller @("/S")
			} catch {
				Write-Warning $_
			}
		}
	}

	if (Test-Path -LiteralPath $InstallDir) {
		Remove-PathWithRetry $InstallDir -Recurse -NonFatal
	}
	if (Test-Path -LiteralPath $WorkDir) {
		# Generated Emscripten files can inherit the elevated compiler's ACL.
		# Remove them while this administrator token still owns the tree.
		Remove-PathWithRetry $WorkDir -Recurse -NonFatal
	}

	if (-not $PackageOnly) {
		if ($null -ne $oldPath) {
			$envKey.SetValue("Path", $oldPath, $oldPathKind)
		} else {
			try {
				$envKey.DeleteValue("Path", $false)
			} catch {
				Write-Warning $_
			}
		}

		foreach ($path in $profilePaths) {
			Restore-File $path $profileSnapshots[$path]
		}

		$envKey.Close()
	}
}

Write-Host ""
if ($PackageOnly) {
	Write-Host "Installer payload smoke test passed: $Installer"
} else {
	Write-Host "Installer smoke test passed: $Installer"
}

if ($transcriptFile) {
	Stop-Transcript | Out-Null
}
EOF

msg "Running installer smoke test for $(basename "$INSTALLER")"
POWERSHELL_ARGS=(
	-NoProfile
	-ExecutionPolicy Bypass
	-File "$(to_win_path "$PS1")"
	-Installer "$(to_win_path "$INSTALLER")"
	-InstallDir "$(to_win_path "$INSTALLDIR")"
	-WorkDir "$(to_win_path "$TESTDIR")"
	-Kind "$KIND"
	-SevenZipExe "$SEVENZIP_EXE"
)
if [ "$PACKAGE_ONLY" -eq 1 ]; then
	POWERSHELL_ARGS+=(-PackageOnly)
fi

"$POWERSHELL_EXE" "${POWERSHELL_ARGS[@]}"

if [ "$KEEP_WORK" -eq 0 ]; then
	if ! remove_tree_with_retry "$TESTROOT"; then
		echo "WARNING: could not remove installer smoke workroot: $TESTROOT" >&2
	fi
else
	msg "Keeping installer smoke workroot: $TESTROOT"
fi

# end of msys2-test-freebasic-installer.sh
