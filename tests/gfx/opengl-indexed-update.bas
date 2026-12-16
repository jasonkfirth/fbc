/'
    FreeBASIC gfxlib2 tests
    File: opengl-indexed-update.bas
    Exercise partial uploads from a paletted software page. Read back the
    retained texture so the check is independent of window position and
    compositor timing. This test does not measure presentation speed.

    Build with fbc tests/gfx/opengl-indexed-update.bas and run under
    LIBGL_ALWAYS_SOFTWARE=1 xvfb-run -a tests/gfx/opengl-indexed-update
'/
#lang "fb"
#include once "fbgfx.bi"
#include once "GL/gl.bi"

'' Power-of-two dimensions keep the whole retained texture inside the
'' readback array. Manual sync leaves the GL context on the test thread.
Const page_w = 256, page_h = 128
ScreenControl FB.SET_GL_2D_MODE, FB.OGL_2D_MANUAL_SYNC
If ScreenRes(page_w, page_h, 8, 1, FB.GFX_OPENGL) <> 0 Then End 1
Palette 0, 0, 0, 0
Palette 1, 255, 0, 0
Cls
Flip
Flip

'' The narrow rectangle has a different width from the source pitch.
'' A bad unpack stride reads the following lines from unrelated pixels.
Line (27,31)-(49,72), 1, BF
Flip

Dim As GLint tex_w, tex_h
glGetTexLevelParameteriv(GL_TEXTURE_2D, 0, GL_TEXTURE_WIDTH, @tex_w)
glGetTexLevelParameteriv(GL_TEXTURE_2D, 0, GL_TEXTURE_HEIGHT, @tex_h)
If tex_w <> page_w OrElse tex_h <> page_h Then End 2

Dim As UByte pixels(0 To page_w * page_h - 1)
glPixelStorei(GL_PACK_ALIGNMENT, 1)
glGetTexImage(GL_TEXTURE_2D, 0, GL_RED, GL_UNSIGNED_BYTE, @pixels(0))
If glGetError() <> GL_NO_ERROR Then End 3
For y As Integer = 0 To page_h - 1
    For x As Integer = 0 To page_w - 1
        Dim As Integer inside = (x >= 27 And x <= 49 And y >= 31 And y <= 72)
        If (pixels(y * page_w + x) > 0) <> inside Then End 4
    Next
Next
Screen 0
Print "OPENGL_INDEXED_UPDATE_PASS"

'' end of opengl-indexed-update.bas
