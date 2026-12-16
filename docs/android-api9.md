# FreeBASIC Android 2.3 builds

The Linux x86-64 build helper targets ARMv7 with VFPv3-D16 and the Android
softfp calling convention. Check the tablet with `adb shell getprop
ro.product.cpu.abi` and `adb shell getprop ro.build.version.sdk`. Look for
`armeabi-v7a` and API 9 or later. A device advertising only `armeabi`
needs a different build.

## Toolchain

Start with a working source tree build of `bin/fbc`, an Android SDK with a
recent platform jar, build tools, platform tools, and a JDK. The SDK defaults
to `$HOME/android-sdk`. Set `ANDROID_HOME` to override it.

* Set `ANDROID_NDK_HOME` to the current NDK. The default is
  `$ANDROID_HOME/ndk/27.1.12297006`. This supplies Clang, LLD and LLVM ar.
* Set `ANDROID_NDK_R15C` to an extracted
  [NDK r15c](https://dl.google.com/android/repository/android-ndk-r15c-linux-x86_64.zip).
  The default is `$ANDROID_HOME/legacy/android-ndk-r15c`. For the base runtime, only the unified
  `sysroot` and `platforms/android-9/arch-arm` trees are needed.
  The old platform supplies the startup objects and link stubs. Lowering
  minSdkVersion alone would leave newer native imports in the APK.

Run these commands from the source root.

```sh
build_scripts/android-api9.sh compiler
build_scripts/android-api9.sh runtime
build_scripts/android-api9.sh apk -O 2 --landscape \
    --package org.freebasic.gingerbread --label Gingerbread \
    -x out/android-api9/gingerbread.apk tests/android/gingerbread.bas
```

The compiler goes in `out/android-api9`. The separate runtime directory
`lib/freebasic/android-arm-api9` prevents newer ARM libraries from being
linked into a Gingerbread build. The normal multi-ABI APK defaults stay
unchanged. Use the APK command with another BASIC source to build an app.
The output is debug signed.

## Desktop OpenGL on ARMv7

The standard APK uses the device EGL and OpenGL ES libraries. The classic
Gingerbread emulator with GPU emulation off has no matching ES 2 window
configuration. Even on a working ES 2 device, desktop shaders and fixed
function calls require a different GL implementation.

For desktop GL, keep the r15c NDK's `sources/cxx-stl` and
`sources/android/support` directories. Install Python 3, pkg-config, flex,
bison, curl and xz. Build the optional software renderer from the source root.

```sh
python3 -m venv out/android-api9/mesa-tools
. out/android-api9/mesa-tools/bin/activate
python -m pip install meson==0.63.3 ninja mako
build_scripts/android-api9.sh mesa
build_scripts/android-api9.sh apk --desktop-gl core -mt --landscape \
    --package org.freebasic.test.core -x out/android-api9/gl-core.apk \
    tests/android/desktop-gl.bas
build_scripts/android-api9.sh apk --desktop-gl compat -mt --landscape \
    --package org.freebasic.test.compat -x out/android-api9/gl-compat.apk \
    tests/android/desktop-gl.bas
```

The build downloads and verifies Mesa 20.3.5, then links the OSMesa
frontend, softpipe and the r15c C++ support libraries into
`out/android-api9/mesa/fb-osmesa.o`. Only APKs or shared libraries built
with `--desktop-gl` link this object. Keep the applicable Mesa and NDK
notices with redistributed builds. Mesa's license overview is in
`out/android-api9/mesa/mesa-20.3.5/docs/license.rst`.

* Use `compat` for immediate mode, matrix stacks, display lists and older
  shaders. The emulator reports OpenGL 3.1 and GLSL 1.40. The library
  supplies the GLU camera helpers gluLookAt and gluPerspective.
* Use `core` for vertex array objects and GLSL 3.30. The emulator reports
  OpenGL 3.3 core. This profile removes legacy fixed function calls.

Open a 32-bit screen with `FB.GFX_OPENGL`. Create, draw, flip and close the
screen on the same thread. The regression test checks GL pixel values and
opens two successive contexts. Each should show blue above green before
the program reports `FREEBASIC_ANDROID_EXIT:0` in logcat.

To preserve relative paths such as `shaders/model.vs` and `../res/box.bmp`,
package both `lesson/shaders` and `res` under the assets root. Pass
`--assets assets --env FB_ANDROID_ASSET_CWD=lesson`. The directory name
must be one component. HOME and EXEPATH still refer to the app's private
files root.

Softpipe rasterizes on the CPU and FLIP posts an RGBA image to the native
window. Large viewports, blending and complex fragment shaders can be very
slow, especially under ARM emulation. Prefer a game's smaller video mode
when available. There is no multisampling, accumulation buffer, OpenGL
2D framebuffer bridge, GLX or WGL support in this path. Use trusted
assets and shaders with this legacy build.

## Emulator checks

Start a classic Android emulator with an ARMv7 API 9 or 10 system image.
The API 10 image named `system-images;android-10;default;armeabi-v7a`
reports Android 2.3.7. Modern emulator releases may reject this 32-bit
ARM guest. Set `ANDROID_SERIAL` to the emulator listed by `adb devices`.

```sh
export ANDROID_SERIAL=emulator-5554
adb install -r out/android-api9/gingerbread.apk
adb shell am start -n org.freebasic.gingerbread/org.freebasic.android.FreeBasicNativeActivity
sleep 8
adb logcat -d -t 120 | grep FreeBASIC
build_scripts/android-api9.sh fbctests
build_scripts/android-api9.sh examples
```

The smoke test checks wide conversion and a framebuffer pixel, displays a
green circle for five seconds, then logs `FREEBASIC_ANDROID_EXIT:0`.
Match the activity creation and exit messages by PID when repeating a run.

The suites run as ARM executables under the emulator shell. This gives them
command arguments, standard output and writable fixture directories.
The tests use the multithreaded archives and compile generated C at -O2.
The runner serializes ADB transfers because Gingerbread can keep a pushed
binary open for writing while another shell starts. Set `JOBS` to adjust
host build parallelism. Results go to `out/android-api9/results.xml` and
`out/android-api9/examples/report.md`.

Exampleageddon applies its normal selection rules. The runner builds
executables only. External libraries, DLLs and platform-specific examples
need separate dependencies or build rules. Interactive input, display and
audible playback need APK or hardware checks.

## Asset and presentation checks

Gingerbread can leave the NativeActivity internal data path empty. The launcher
queries the activity for its files directory before starting BASIC. To test
this, use a fresh package name so a stale file cannot mask a failed extraction.

```sh
mkdir -p out/android-api9/fixtures/data
cp tests/data/123.txt out/android-api9/fixtures/data/
build_scripts/android-api9.sh apk -O 2 -mt --package org.freebasic.test.assets \
    --assets out/android-api9/fixtures -x out/android-api9/assets.apk \
    tests/android/apk-assets.bas
build_scripts/android-api9.sh apk -O 2 -mt --package org.freebasic.test.frames \
    --landscape -x out/android-api9/frames.apk tests/android/frame-post.bas
```

Install and launch each APK using the package name above and the same activity
class as the smoke test. The asset test checks the working directory, HOME,
EXEPATH and a nested file. Exit status zero means all checks passed. Preserve
filename case when packaging data from older Windows games.

The frame test reports three batches of 30 screen updates with
`ANDROID_FRAME_POST` in each log message. Compare repeated runs on the same emulator
with the same workload. The measurement includes drawing and window posting.
It cannot predict the frame rate of an entire game.

For legacy programs that issue many drawing commands without SCREENLOCK,
the APK event loop posts pending software updates. SCREENUNLOCK and page
flips still request a synchronous update. Rebuild the APK with the current
template as well as the new runtime. Older templates use immediate updates.

Build `tests/android/deferred-drawing.bas` with the same APK flags to exercise
that path. Check for the colored grid, blue bar and AFTER UNLOCK label while
the program sleeps. The DRAW160 measurement includes the grid and explicit
update. It measures elapsed work for a batch, not 160 separate frames.

## Partial window updates

The Android driver tracks changes to 32-bit BASIC pages and software GL
images. It compares marked scanlines when available. OSMesa and unmarked
page updates require checking every visible row. While tracking, identical
images skip the window lock. A newly created or invalidated surface, a
changed viewport or keyboard button, and a failed post require a full repaint.

When shrinking an image, the driver samples only the pixels used by the
integer scaler. It keeps the sampled image in the window's RGBA format.
For example, a 1280×900 page on an 800×480 window becomes a centered
640×450 image. Its retained pixels use 1,152,000 bytes instead of 4,608,000.
An expanded Android damage rectangle can be restored from this image.

At native size or integer zoom, the driver retains the source page.
Android accepts one bounding rectangle per lock. If separate regions cover
at most half their enclosing rectangle, the driver can convert up to eight
rectangles in a retained output image. It copies the requested area,
including gaps and any expansion Android requires, into the current buffer
before posting once. The optional output image is capped at 4 MiB. Both
buffers are released at screen close. Allocation failures fall back to one
rectangle or a full redraw.

The native-size detector shares its row comparison and rectangle grouping
with the [other gfxlib2 presenters](../src/gfxlib2/drivers/README.md).
A clean gap of at least 16 pixels through the middle of a changed span can
separate two objects. The Android driver still computes one enclosing
window lock and handles any expansion requested by the native window.

The driver times updates under the display mutex using the monotonic clock.
At native size and integer zoom the first changed frame after startup
recalibrates the full redraw cost. That keeps a slow first window lock
from skewing later decisions. Three consecutive full conversions or updates
more than 12.5% slower than the estimated full redraw cost trigger 24 direct
posts without comparisons.
The next tracked update rebuilds the retained image before comparing again.
This bounds the time spent retrying an expensive comparison on a moving
scene. A quiet scene can still post redundant frames during the direct run.

Indexed and 16-bit pages keep the shared blitter. Hardware EGL presentation
is unchanged. For desktop GL the comparison happens after rendering, so
fragment shader and rasterization costs remain.

Run the host detector checks and build the two APK benchmarks from the
source root after building the runtime and Mesa.

```sh
cc -fsanitize=address,undefined tests/android/dirty-rect.c -o out/android-api9/rect-check
out/android-api9/rect-check
build_scripts/android-api9.sh apk -O 2 -mt --landscape --package org.freebasic.rectbasic \
    -x out/android-api9/rectbasic.apk tests/android/dirty-rect.bas
build_scripts/android-api9.sh apk -O 2 -mt --landscape --package org.freebasic.rectgl \
    --desktop-gl compat -d TEST_DESKTOP_GL -x out/android-api9/rectgl.apk \
    tests/android/dirty-rect.bas
```

Each RECT_TEST log entry times 16 frames. Modes 0 through 3 exercise a full
fill, one moving box, two opposite corners and a repeated box. Compare
median batch times and inspect the final frame for both corners, the row
of boxes and the extra blue square above it.

## DOS and Windows asset names

The APK builder accepts mixed-case BASIC extensions. For a program that
loads padded filenames from fixed-length strings or uses inconsistent
case, enable the Android runtime fallback explicitly.

```sh
build_scripts/android-api9.sh apk -mt -O 2 --landscape \
    --env FB_ANDROID_LEGACY_FILENAMES=1 --assets game-assets GAME.BAS
build_scripts/android-api9.sh filenames
```

The default preserves normal Android filesystem behavior. With this option,
an existing exact match wins. If the name is missing, the runtime tries
the final component without trailing spaces, then looks for a unique
case-insensitive match. Keep directory names in their original case.
The fallback applies to read and update opens, FILEEXISTS, FILELEN and
single-file DIR queries. Wildcards, output, append, rename and removal
retain their ordinary behavior. The APK must still contain only one spelling
of each asset because the Android packager rejects case collisions.

## Keyboard regression

Build `tests/android/event-ascii.bas` with the APK command above. On the
test screen press Enter, Backspace, Tab and Left in that order within
30 seconds. The program checks each ScreenEvent press against its scan
code and character byte. A zero exit means all four arrived correctly.
Exit codes 10 through 13 identify a wrong character and 20 through 23
identify the first key still missing on timeout.

On the classic emulator with its hardware keyboard enabled, the input
sequence can be sent from the host shell.

```sh
for key in ENTER BACKSPACE TAB LEFT
do
    adb emu event send "EV_KEY:KEY_$key:1"
    sleep 0.15
    adb emu event send "EV_KEY:KEY_$key:0"
done
```

## Resolver and socket checks

Run `build_scripts/android-api9.sh resolver` to test numeric loopback name
resolution and the existing local socket-pair test. Both run entirely
inside the emulator. The Android CRT declarations use bionic's pointer
order for addrinfo and its size_t buffer lengths for getnameinfo.
Byte-order conversions are supplied in the BASIC header because the
Gingerbread libc link stubs lack the corresponding functions.

## Legacy limits

The early build uses 32-bit file offsets, the legacy GFXLib2 driver,
scalar drawing and mixing, and the OpenSL ES fallback. Joystick axes and
notification posting require newer platform interfaces. GFXLib3 is outside
this build. An API 10 emulator run cannot certify the original API 9
firmware or a vendor tablet's display, touch or audio drivers.

<!-- end of android-api9.md -->
