'' Project: FreeBASIC Android graphics tests
'' File: desktop-gl.bas
'' Purpose: Exercise both OSMesa profiles on Gingerbread.
'' Responsibilities: Check dispatch, pixel readback and context replacement.
'' The emulator harness handles installation and visual inspection.

#include once "fbgfx.bi"
#include once "GL/gl.bi"

for pass as integer = 1 to 2
    if screenres( 320, 240, 32, , fb.GFX_OPENGL ) <> 0 then end 1
    if glGetString( GL_VERSION ) = 0 then end 2
    if screenGlProc( "glCreateShader" ) = 0 then end 3
    if screenGlProc( "glUnknownFreeBasicFunction" ) <> 0 then end 8
    if screenGlProc( "glXSwapIntervalSGI" ) <> 0 then end 4

    '' The lower half should be green on the display. GL reads from the
    '' bottom left even when the native window takes top-down scanlines.
    glClearColor( 0, 0, 1, 1 )
    glClear( GL_COLOR_BUFFER_BIT )
    glEnable( GL_SCISSOR_TEST )
    glScissor( 0, 0, 320, 120 )
    glClearColor( 0, 1, 0, 1 )
    glClear( GL_COLOR_BUFFER_BIT )
    glDisable( GL_SCISSOR_TEST )
    dim pixel(0 to 3) as ubyte
    glReadPixels( 0, 0, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, @pixel(0) )
    if pixel(1) <> 255 or pixel(2) <> 0 then end 5
    glReadPixels( 0, 239, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, @pixel(0) )
    if pixel(1) <> 0 or pixel(2) <> 255 then end 6
    if glGetError() <> GL_NO_ERROR then end 7
    flip
    sleep 2000, 1
    screen 0
next
end 0

'' end of desktop-gl.bas
