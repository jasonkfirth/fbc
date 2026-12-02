Project: FreeBASIC iOS package
File: readme.txt
Purpose: Install fbc-ios and build FreeBASIC apps for Simulator and devices.

Install
-------

Open the macOS installer package or run install-fbc-ios.sh beside the package.
The installer places fbc-ios in /usr/local/bin. Add /usr/local/bin to PATH
if your shell does not search it already.

For a local install without administrator access, extract the tar.xz into
an empty directory and add that directory's bin subdirectory to PATH.

Open Xcode once and complete its initial setup. Then run:

    fbc-ios --setup

If the Simulator runtime is missing, run:

    fbc-ios --setup --download-runtime

Xcode can also install the runtime from its Components settings. Set
DEVELOPER_DIR if Xcode is installed outside the default location.

Build and run
-------------

    fbc-ios --package org.example.game --assets data -x Game.app game.bas

Omit --assets for programs that need no data files. Put additional BASIC
modules and compiler options after the main source file. Use a fresh output
path or move the old app aside before rebuilding.

With one iOS Simulator booted, build, install, and launch in one command:

    fbc-ios --run-on-simulator booted hello.bas

Use a Simulator UDID in place of booted when several devices are running.
Run fbc-ios --help for the standalone compiler and console run options.

Build for iPhone and iPad
------------------------

    fbc-ios --target device --setup
    fbc-ios --target device --package org.example.game --assets data -x Game.app game.bas

The device target uses the iPhoneOS SDK and builds for arm64. Both targets
define __FB_IOS__ in BASIC. The Simulator target also defines
__FB_IOS_SIMULATOR__.

To sign the app for a provisioned device, provide a signing identity from
your Mac's keychain and an Apple provisioning profile that covers the app's
bundle identifier and the device:

    fbc-ios --target device --package org.example.game -x Game.app \
        --sign 'Apple Development: Your Name (TEAMID)' \
        --profile Game.mobileprovision game.bas

Use --entitlements FILE if your app needs additional entitlements covered by
the profile. Leave out the signing flags to prepare a bundle for later signing.
Pair your device with Xcode and enable Developer Mode to test a development
build. Use the device identifier reported by xcrun devicectl list devices:

    xcrun devicectl device install app --device DEVICE_ID Game.app

End of readme.txt
