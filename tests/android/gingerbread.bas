'' Project: FreeBASIC Android runtime tests
'' File: gingerbread.bas
'' Purpose: Verify a native APK can enter BASIC and draw on Gingerbread.
'' Responsibilities: Check wide conversion and a 32-bit software framebuffer.
'' Installation and exit status collection belong to the emulator harness.

dim as wstring * 32 number = wstr( 4294967297ull )
if str( number ) <> "4294967297" then end 1
if valulng( number ) <> 4294967297ull then end 2

screenres 640, 400, 32
if screenptr = 0 then end 3

dim as integer green = rgb( 70, 185, 140 )
color rgb( 255, 240, 150 ), rgb( 15, 45, 82 )
cls
circle (320, 180), 95, green, , , , f
if point( 320, 180 ) <> green then end 4
draw string (200, 320), "FreeBASIC on Android Gingerbread"

'' Allow a visual check before NativeActivity reports the process result.
sleep 5000, 1
end 0

'' end of gingerbread.bas
