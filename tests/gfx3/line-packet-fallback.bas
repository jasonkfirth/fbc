''
'' FreeBASIC gfxlib3 tests
'' File: line-packet-fallback.bas
'' Check that a rejected line packet leaves the renderer usable.
'' The selected native driver owns presentation. No timing is measured.
''
#include once "fbgfx.bi"
#include once "fbgfx3.bi"

if screenres( 320, 200, 32 ) <> 0 then end 1
dim stroke as fb.Gfx3Line = (10, 20, 35, 20, rgb(255,0,0), &hffff)
dim rejected as integer = fb.Gfx3DrawLines( @stroke, 1 )
if rejected <> 0 then line (10,20)-(35,20), rgb(255,0,0)
pset (48,48), rgb(0,255,0)
screensync
if (point(20,20) and &hffffff) <> &hff0000 then end 2
if (point(48,48) and &hffffff) <> &h00ff00 then end 3
screen 0
print "LINE_PACKET_PASS fallback="; rejected <> 0
'' end of line-packet-fallback.bas
