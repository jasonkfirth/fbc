'' Project: FreeBASIC Android runtime tests
'' File: legacy-filenames.bas
'' Purpose: Exercise optional filename compatibility in a private test directory.
'' Responsibilities: Check binary and text opens, exact matches and collisions.
'' The caller supplies an empty working directory and removes the fixtures.

#include once "file.bi"

private sub writeFixture( byref path as const string, byref value as const string )
	dim as integer f = freefile()
	if open( path for output as #f ) then end 1
	print #f, value
	close #f
end sub

private function readFixture( byref path as const string ) as string
	dim as integer f = freefile()
	dim as string value
	if open( path for input as #f ) then return ""
	line input #f, value
	close #f
	return value
end function

if mkdir( "maps" ) <> 0 then end 2
writeFixture( "maps/Room.map", "original" )
dim as string * 15 name_ = "Room.map"
if fileexists( "maps/" & name_ ) then end 3
if fileexists( "maps/ROOM.MAP" ) then end 4
if dir( "maps/ROOM.MAP" ) <> "" then end 16

if setenviron( "FB_ANDROID_LEGACY_FILENAMES=1" ) <> 0 then end 5
if readFixture( "maps/room.MAP" ) <> "original" then end 6
if fileexists( "maps\Room.map" ) = 0 then end 7
if filelen( "maps\room.map" ) <> filelen( "maps/Room.map" ) then end 8

if dir( "maps/room.MAP" ) <> "Room.map" then end 17

'' The existing file must be found before BINARY falls back to creation.
dim as integer f = freefile()
if open( "maps/" & name_ for binary as #f ) then end 9
if lof( f ) = 0 then end 10
close #f

'' Explicit output keeps its spelling. A third case variant is ambiguous.
writeFixture( "maps/ROOM.MAP", "second" )
if readFixture( "maps/Room.map" ) <> "original" then end 11
if readFixture( "maps/ROOM.MAP" ) <> "second" then end 12
if fileexists( "maps/room.map" ) then end 13
if dir( "maps/room.map" ) <> "" then end 18
writeFixture( "maps/" & name_, "padded" )
if readFixture( "maps/" & name_ ) <> "padded" then end 14
if readFixture( "maps/Room.map" ) <> "original" then end 15
print "ANDROID_LEGACY_FILENAMES=PASS"
end 0

'' end of legacy-filenames.bas
