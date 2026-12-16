/' Project: FreeBASIC compiler regression tests
   File: assignment-overlap.bas
   Purpose: Preserve the source bytes during overlapping record assignment.
   Check both directions and exact aliases using byte-aligned records.
   This test deliberately avoids an explicit library copy. '/
' TEST_MODE : COMPILE_AND_RUN_OK
#lang "fb"

#macro check_size( width_ )
namespace record_##width_
	type block
		bytes(0 to (width_) - 1) as ubyte
	end type

	private sub transfer( byref destination as block, byref source as const block )
		destination = source
	end sub

	private function check( ) as integer
		dim bytes(0 to width_) as ubyte
		for offset as integer = -1 to 1
			for i as integer = 0 to width_
				bytes(i) = cubyte(i)
			next
			var first = iif(offset < 0, 1, 0)
			var last = first + offset
			transfer( *cptr(block ptr, @bytes(last)), *cptr(block ptr, @bytes(first)) )
			for i as integer = 0 to width_
				var expected = i
				if( i >= last andalso i < last + (width_) ) then expected -= offset
				if( bytes(i) <> cubyte(expected) ) then return 1
			next
		next
		return 0
	end function
end namespace
#endmacro

'' Exercise short moves with trailing bytes and the larger block paths.
check_size( 3 )
check_size( 7 )
check_size( 15 )
check_size( 16 )
check_size( 17 )
check_size( 63 )
check_size( 128 )
check_size( 129 )
check_size( 257 )

if( record_3.check() ) then end 1
if( record_7.check() ) then end 2
if( record_15.check() ) then end 3
if( record_16.check() ) then end 4
if( record_17.check() ) then end 5
if( record_63.check() ) then end 6
if( record_128.check() ) then end 7
if( record_129.check() ) then end 8
if( record_257.check() ) then end 9

/' end of assignment-overlap.bas '/
