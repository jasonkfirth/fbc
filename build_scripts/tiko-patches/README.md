# Tiko odd platform patches

These patches target the Tiko Editor 1.3.2 source archive. Apply both from the
extracted `Tiko-Editor-1.3.2` directory, in this order:

```sh
patch -p1 < /path/to/odd-platform-window-places.patch
patch -p1 < /path/to/odd-platform-amigados-launch.patch
```

The first patch sizes the fixed Intuition window from the public display, uses
`FB.GET_WINDOW_METRICS` for the active client area, handles AmigaDOS volume
roots in the file picker and build/run paths, provides OS-specific Places, and
opens console programs in a native `NewShell` window on AmigaOS and AROS.

The second patch quotes AmigaDOS command arguments with native double quotes,
joins volume-root paths without inserting a slash after the colon, and uses
native CLI commands for F5. F5 builds and runs console programs in a `NewShell`
window. F5 starts `NewShell` through `Run`, so the editor reads the build result
from its status file instead of treating the shell launch result as the build
result. Build-only actions run in a separate CLI and return the compiler status
through a small file, keeping the editor responsive. Project builds use
`C:Execute` command files so they can change into the project directory first.
The compiler changes into the source or project directory and receives relative
source and output names, matching the AmigaDOS command-line format.
AROS builds select the `aros` compiler target unless the profile already chooses
one. This keeps paths with spaces intact, preserves session and temporary files
on volume roots, avoids POSIX command separators, and uses native compiler log
redirection (`>` on AROS and `*>` on AmigaOS). The AROS Shell does not support
the AmigaOS `*>` operator. It uses `T:` for temporary scripts when no temporary
directory is configured and gives the compiler and F5 console a 1 MiB CLI stack,
matching the AROS package smoke setup. The matching FreeBASIC runtime changes are
in `src/gfxlib2`.

For the AROS x86_64 package build, select the `aros` target and use gfxlib2.
The AROS package currently does not ship the gfxlib3 archive selected by
`-gfx3`, so omit that option when compiling Tiko for AROS.
