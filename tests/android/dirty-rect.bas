'' Project: FreeBASIC Android graphics tests
'' File: dirty-rect.bas
'' Purpose: Check changed regions across rotating Android window buffers.
'' Responsibilities: Time small, distant, repeated and full screen draws.
'' The host compares the captured display with the original driver.

#include once "fbgfx.bi"
#ifdef TEST_DESKTOP_GL
#include once "GL/gl.bi"
#endif

const w = 640, h = 400, frames = 16
sub box( x as integer, y as integer, wide as integer, high as integer, red as integer )
#ifdef TEST_DESKTOP_GL
	'' GL's scissor origin is at the bottom of the framebuffer.
	glScissor( x, h - y - high, wide, high )
	glClearColor( red / 255.0, 0.3, 0.7, 1 )
	glClear( GL_COLOR_BUFFER_BIT )
#else
	line (x, y)-(x+wide-1, y+high-1), rgb( red, 77, 179 ), bf
#endif
end sub

#ifdef TEST_DESKTOP_GL
screenres w, h, 32, , fb.GFX_OPENGL
if glGetString( GL_VERSION ) = 0 then end 1
glEnable( GL_SCISSOR_TEST )
#else
screenres w, h, 32
if screenptr = 0 then end 1
#endif
open err for output as #1
for batch as integer = 1 to 3
	for mode as integer = 0 to 3
		dim as double started = timer
		for i as integer = 0 to frames - 1
#ifndef TEST_DESKTOP_GL
			screenlock
#endif
			select case mode
			case 0
				box 0, 0, w, h, i * 16
			case 1
				box i * 40, 184, 32, 32, i * 12
			case 2
				box 0, 0, 32, 32, i * 8
				box w - 32, h - 32, 32, 32, i * 8
			case 3
				box 200, 50, 32, 32, 0
			end select
#ifdef TEST_DESKTOP_GL
			flip
#else
			'' Direct page writers are allowed to mark the entire page.
			screenunlock
#endif
		next
		dim as double elapsed = timer - started
		if elapsed < 0 then elapsed += 86400
		print #1, "RECT_TEST mode=" & mode & " seconds=" & elapsed
	next
next
close #1
sleep 12000, 1
end 0

'' end of dirty-rect.bas
