'' FreeBASIC gfxlib2 Haiku tests: haiku-desktop.bas
'' Check the startup desktop size before a native window exists, then
'' compare it with the live connection. No desktop pixels are sampled.
' TEST_MODE : COMPILE_AND_RUN_OK

#ifdef __FB_HAIKU__
#include once "fbgfx.bi"

dim as integer startupWidth, startupHeight, liveWidth, liveHeight
screencontrol fb.GET_DESKTOP_SIZE, startupWidth, startupHeight
if startupWidth <= 1 orelse startupHeight <= 1 then end 1

'' A temporary connection must leave SCREENRES free to own its GUI loop.
if screenres( 320, 200, 32 ) <> 0 then end 2
screencontrol fb.GET_DESKTOP_SIZE, liveWidth, liveHeight
screen 0
if liveWidth <> startupWidth orelse liveHeight <> startupHeight then end 3
#endif

'' end of haiku-desktop.bas
