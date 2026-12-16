'' Project: FreeBASIC compiler regression tests
'' File: dim/redim-default-storage.bas
'' Check how ERASE and REDIM initialize fixed strings and records.
'' Use the resulting bytes and callback order, independently of backend code.
'' TEST_MODE : COMPILE_AND_RUN_OK

#lang "fb"

type TextPair
	first as string * 3
	second as string * 5
end type

type MixedRecord
	key as integer
	text as TextPair
end type

private sub checkSpaces( byref pair as const TextPair )
	dim as const ubyte ptr bytes = cptr( const ubyte ptr, @pair )
	for i as integer = 0 to sizeof( pair ) - 1
		if( bytes[i] <> asc( " " ) ) then end 1
	next
end sub

dim as TextPair localPair, pairs(1 to 2)
checkSpaces( localPair )
pairs(1).first = "old"
erase pairs
checkSpaces( pairs(1) )
checkSpaces( pairs(2) )

'' The original entries must survive a resize. Only new entries get filled.
redim as TextPair items(-1 to 0)
checkSpaces( items(-1) )
items(-1).first = "old"
redim preserve as TextPair items(-1 to 2)
if( items(-1).first <> "old" ) then end 2
checkSpaces( items(1) )
checkSpaces( items(2) )
erase items
if( ubound( items ) <> -1 ) then end 3

'' A mixed record needs both zero and space fills, even in an array.
redim as MixedRecord records(1 to 2, -1 to 0)
for i as integer = 1 to 2
	for j as integer = -1 to 0
		if( records(i, j).key <> 0 ) then end 4
		checkSpaces( records(i, j).text )
	next
next
erase records

dim shared as integer serial
dim shared as string released
type Tracked
	id as integer
	declare constructor( )
	declare destructor( )
end type

constructor Tracked( )
	serial += 1
	id = serial
end constructor

destructor Tracked( )
	released &= str( id )
end destructor

redim as Tracked trackedItems(1 to 2)
redim preserve as Tracked trackedItems(1 to 3)
if( (serial <> 3) orelse (released <> "") ) then end 5
erase trackedItems
if( released <> "321" ) then end 6

'' end of dim/redim-default-storage.bas
