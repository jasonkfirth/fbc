'' Project: FreeBASIC Android graphics tests
'' File: frame-post.bas
'' Purpose: Time complete software framebuffer updates on a NativeActivity.
'' Responsibilities: Draw a known workload and report elapsed wall time.
'' Device startup and frame capture are outside the timed region.

'' Choose a landscape mode with borders on the 800 by 480 test device.
'' A changing fill forces each unlock to present the visible page.
const as integer frameCount = 30
screenres 640, 400, 32
if screenptr = 0 then end 1

open err for output as #1
for batch as integer = 1 to 3
	dim as double started = timer
	for i as integer = 1 to frameCount
		screenlock
		line (0, 0)-(639, 399), rgb( i * 7, 80, 140 ), bf
		screenunlock
	next
	dim as double elapsed = timer - started
	'' TIMER wraps at midnight. Do not report negative sample times.
	if elapsed < 0 then elapsed += 86400
	print #1, "ANDROID_FRAME_POST frames=" & frameCount & " seconds=" & elapsed
next
close #1
end 0

'' end of frame-post.bas
