'' Project: FreeBASIC Android input tests
'' File: event-ascii.bas
'' Purpose: Check the character codes consumed by in-game text fields.
'' Responsibilities: Exercise the real ScreenEvent queue with control keys.
'' Input injection and log collection belong to the emulator runner.

#include once "fbgfx.bi"

dim codes(0 to 3) as integer = { fb.SC_ENTER, fb.SC_BACKSPACE, fb.SC_TAB, fb.SC_LEFT }
dim bytes(0 to 3) as integer = { 13, 8, 9, 0 }
dim as fb.event e
dim as integer expected = 0

screenres 320, 200, 32
if screenptr = 0 then end 1
print "Press Enter, Backspace, Tab, Left"

'' Ignore releases and unrelated platform events. Bound the wait so a
'' missing key cannot leave the smoke suite running indefinitely.
for attempt as integer = 1 to 3000
	while screenevent( @e )
		if e.type <> fb.EVENT_KEY_PRESS then continue while
		if e.scancode <> codes(expected) then continue while
		if e.ascii <> bytes(expected) then end 10 + expected
		expected += 1
		if expected > ubound(codes) then end 0
	wend
	sleep 10, 1
next
end 20 + expected

'' end of event-ascii.bas
