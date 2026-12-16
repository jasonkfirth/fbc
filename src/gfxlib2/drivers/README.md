<!--
Project: FreeBASIC gfxlib2
File: drivers/README.md
Purpose: Map native graphics adapters and CPU-specific implementations.
Responsibilities: Explain source selection, platform boundaries and shared hooks.
This file intentionally does NOT define BASIC drawing or image semantics.
-->

# Native graphics drivers

This directory owns platform-facing implementations. Start with the
[shared runtime map](../README.md) for drawing, image and console behavior.
Public contracts remain in the gfxlib2 root headers.

| Directories | Responsibility |
| --- | --- |
| OS names, such as `win32`, `linux`, `darwin`, `freebsd`, `haiku` and `dos` | Windows, input, native presentation, mode queries and OS-specific replacements |
| `unix` | Shared Unix/X11 adapters, event handling and joystick helpers |
| `x86`, `x86_64`, `arm`, `aarch64` | MMX, SSE2 and NEON pixel kernels |
| `aros/m68k` | Architecture-specific overrides within an OS adapter |

Make selects the target's OS/CPU implementation before its OS implementation,
then the shared Unix layer, then the shared subsystem implementation. Overrides
use the same basename. CPU kernels are selected independently; their special
instruction flags must stay confined to the kernel objects. ARMv7 generic code
must remain usable on systems without NEON.

Native callbacks report events and presentation requests through the shared
interfaces. The common graphics API applies BASIC coordinate rules and owns
mode-storage replacement. Observe the graphics, driver and event lock ordering
described in the [maintenance guide](../../../docs/gfx-maintenance.md).

Some adapters include another implementation's source deliberately. In
particular, `aros/m68k/gfx_bload.c` wraps the shared image decoder. Preserve the
included implementation's header paths when moving either side. Local quoted
includes resolve relative to the including source file, including those used
by the assembler preprocessor.

Headers and `.inc` fragments below this directory are clean-build dependencies.
Haiku's runtime debug module also consumes `haiku/fb_gfx_haiku.h`; update its
include search and structural checks when changing that contract.

## Updating a software display

Keep the driver lock from the first change to the visible page through the
corresponding dirty mark. Use `SET_DIRTY_RECT` for clipped pixel extents and
`SET_DIRTY` when only the affected rows are known. A native exposure, palette
change or lost surface requires a forced repaint. Set the affected dirty
bytes to TRUE even if the application pixels are identical.

The helpers in [fb_gfx_damage.h](../fb_gfx_damage.h) use logical page
coordinates. Right and bottom edges are exclusive. The dirty row keeps a
single extent for conversion. When the saved page shows two distant changes
on the same row, the presenter can transfer them separately. The middle
gap must cover at least half a span of 128 pixels or more.

[fb_gfx_regions.h](../fb_gfx_regions.h) groups matching spans into bands.
Overlapping spans on adjacent rows can share a transfer when their widths
are comparable and the union adds at most 256 source pixels. On overflow
the planner joins the neighbouring pair with the lowest extra area, keeping
at most eight rectangles. A final pass can spend up to one eighth of the
planned area to avoid more calls. This last budget applies after overflow
merging. Conversion still uses the original dirty rows.

The same region helpers support rotating console buffers and Android.
A pending repair that already contains a new change needs no extra entry.
Android uses its own gap threshold because it can convert several regions
under one native window lock.

1. Acquire a writable target before calling `fb_hDamageBegin`. It may clear
   unchanged rows. Keep the driver lock until `fb_hDamageEnd`, including
   when the resulting list is empty.
2. Convert or upload the affected regions. Multiply vertical coordinates by
   `scanline_size` for a repeated-row display, including SCREEN 2 and 8.
   Preserve the full source pitch when offsetting the first pixel.
3. Call `fb_hDamageEnd` with the result. Failure forces reconstruction.
   A rotating buffer also needs the changes missed while it was on display.
   Wayland tracks these rows per slot. Wii and Xbox keep per-buffer lists.

Broad updates such as SCREENUNLOCK can use a saved page of up to 8 MiB.
After three slow updates covering at least half the page, comparison pauses
for 24 broad submissions. The next broad update rebuilds the reference.
Sparse work breaks the streak. Allocation failure leaves ordinary dirty
rows usable. DOS interrupt handlers read spans directly and never allocate
or time comparisons. Haiku and Amiga use their retained images. Android
keeps its native comparison and pacing code. NuttX scans memory continuously.

The OpenGL 2D bridge retains its texture. Explicit flips still draw the
quad because the system can discard the back buffer after a swap.
For indexed modes, upload the full width of each dirty band. Some software
GL implementations mishandle a partial-width GL_COLOR_INDEX upload when
the source row length exceeds the width. The manual-sync regression in
`tests/gfx/opengl-indexed-update.bas` checks the retained texture directly.
Application-owned GPU rendering does not expose a software page to compare.

## Verification

Run the portable planner test from the repository root with a host C compiler.

```sh
cc -std=gnu11 -Wall -Wextra -Werror tests/gfx/damage-regions.c -o /tmp/fb-damage
/tmp/fb-damage
```

The fbdev damage test checks overlapping byte ranges using a mock writer.
The X11 idle update and Wayland buffer presentation tests in `tests/gfx`
check native coordinates and the distinction between pending buffer repairs
and damage to the currently displayed frame. Each includes build instructions.

Run `make gfx-structure-test` after changing driver placement or selection.
Native compilation and rendering checks are still required for changed driver
behavior on the affected platform.

<!-- end of drivers/README.md -->
