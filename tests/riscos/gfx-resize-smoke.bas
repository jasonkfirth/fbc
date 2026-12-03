' FreeBASIC RISC OS gfxlib resize smoke
' --------------------------------------
'
' File: gfx-resize-smoke.bas
'
' Purpose:
'
'     Exercise the installed RISC OS gfxlib2 resize callback and framebuffer
'     replacement path used by OMAGUI resizable windows.
'
' Responsibilities:
'
'     - create a native resizable Wimp window
'     - resize Wimp bounds and publish the resulting client size
'     - verify that the framebuffer and drawing coordinates follow the new size
'
' This file intentionally does NOT contain:
'
'     - Wimp event or window-manager implementation
'     - emulator startup and package installation
'     - game assets or application-specific drawing
'
#include once "fbgfx.bi"

declare function fb_riscos_window_request_resize cdecl _
    alias "fb_riscosGfxWindowRequestResize" ( _
    byval width as integer, byval height as integer _
) as integer

private sub gfxResizeFail(byval messageText as string, byval exitCode as integer)
    screen 0
    print "RISCOS_GFX_RESIZE_FAIL=" & messageText
    end exitCode
end sub

if screenres(360, 320, 32, 1, fb.GFX_RESIZABLE) <> 0 then _
    gfxResizeFail("screen creation", 1)

dim as integer windowHandle, resizeStatus
dim as integer windowWidth, windowHeight, windowDpi, windowRotation
screencontrol fb.GET_WINDOW_HANDLE, windowHandle
if windowHandle <= 0 then gfxResizeFail("Wimp window handle", 2)

screencontrol fb.GET_WINDOW_METRICS, _
    windowWidth, windowHeight, windowDpi, windowRotation
if windowWidth <> 360 or windowHeight <> 320 then _
    gfxResizeFail("initial window metrics", 3)

' Request the same native bounds change that a Wimp size drag performs.  The
' driver publishes the Wimp client size for SCREENUNLOCK to apply through the
' normal framebuffer and sprite resize callback.
screenlock
resizeStatus = fb_riscos_window_request_resize(400, 300)
screenunlock
if resizeStatus <> 0 then
    screencontrol fb.GET_WINDOW_METRICS, _
        windowWidth, windowHeight, windowDpi, windowRotation
    gfxResizeFail( _
        "native resize status " & str( resizeStatus ) & " metrics " & _
        str( windowWidth ) & "x" & str( windowHeight ), 4 _
    )
end if

screencontrol fb.GET_WINDOW_METRICS, _
    windowWidth, windowHeight, windowDpi, windowRotation
if windowWidth <> 400 or windowHeight <> 300 then _
    gfxResizeFail("window metrics did not adopt the resize", 5)

dim as integer screenWidth, screenHeight
screencontrol fb.GET_SCREEN_SIZE, screenWidth, screenHeight
if screenWidth <> 400 or screenHeight <> 300 then _
    gfxResizeFail("framebuffer did not adopt the resize", 6)

screenlock
line (0, 0)-(399, 299), rgb(20, 40, 60), bf
pset (399, 299), rgb(255, 255, 0)
screenunlock
if point(399, 299) <> rgb(255, 255, 0) then _
    gfxResizeFail("resized framebuffer drawing", 7)

screen 0
print "RISCOS_GFX_RESIZE_PASS 360x320->400x300"
end 0

' end of gfx-resize-smoke.bas
