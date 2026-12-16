'' Project: FreeBASIC Android graphics tests
'' File: deferred-drawing.bas
'' Purpose: Check visibility of batched primitives and an explicit update.
'' Responsibilities: Time the drawing burst and leave a final label visible.
'' The host captures the screen and compares timings across driver builds.

screenres 320, 240, 32
if screenptr = 0 then end 1
open err for output as #1

'' Each string is drawn outside SCREENLOCK, as in legacy ASCII renderers.
dim as double started = timer
for y as integer = 0 to 9
	for x as integer = 0 to 15
		draw string (x * 20, y * 20), "FB", rgb( 24 + x * 12, 42 + y * 19, 140 )
	next
next

'' The explicit frame boundary must post the entire grid and the blue bar.
screenlock
line (0, 220)-(319, 239), rgb( 70, 150, 200 ), bf
screenunlock
dim as double elapsed = timer - started
if elapsed < 0 then elapsed += 86400
print #1, "DRAW160=" & elapsed

'' No later draw or input should be necessary to see this label.
draw string (80, 225), "AFTER UNLOCK", rgb( 255, 255, 255 )
sleep 3500, 1
close #1
end 0

'' end of deferred-drawing.bas
