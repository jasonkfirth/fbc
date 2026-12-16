'' Project: FreeBASIC compiler tests
'' File: gas64-memory-blocks.bas
'' Purpose: Exercise fixed-size record copies and fills at the GAS64 size boundaries.
'' Check unaligned destinations, adjacent fields and live arguments.
'' Instruction selection and timing are outside the scope of these tests.

#include "fbcunit.bi"

SUITE( fbc_tests.optimizations.gas64_memory_blocks )

	private function matches( byval p as const ubyte ptr, byval n as integer, byval value as ubyte ) as integer
		if( p = 0 ) then return FALSE
		for i as integer = 0 to n - 1
			if( p[i] <> value ) then return FALSE
		next
		return TRUE
	end function

	'' A sequence makes a repeated or skipped piece visible even when a
	'' transfer starts and ends with the expected bytes.
	private sub writeSequence( byval p as ubyte ptr, byval n as integer )
		if( p = 0 ) then
			CU_FAIL( missing source )
			exit sub
		end if
		for i as integer = 0 to n - 1
			p[i] = cubyte(i)
		next
	end sub

	private function hasSequence( byval p as const ubyte ptr, byval n as integer ) as integer
		if( p = 0 ) then return FALSE
		for i as integer = 0 to n - 1
			if( p[i] <> cubyte(i) ) then return FALSE
		next
		return TRUE
	end function

	#macro checkBlock( n )
		scope
			type Block##n field = 1
				as ubyte data_(0 to n - 1)
			end type

			'' Misalign the payload and place a guard immediately at each end.
			type Guarded##n field = 1
				as ubyte first
				as Block##n payload
				as ubyte last
			end type

			'' Fixed strings use the compiler's nonzero inline fill.
			dim as string * n spaces
			CU_ASSERT( matches( cast(const ubyte ptr, @spaces), n, asc(" ") ) )

			dim as Block##n src
			dim as Guarded##n dst
			CU_ASSERT( matches( @dst.payload.data_(0), n, 0 ) )
			dst.first = &h12
			dst.last = &h34
			clear( dst.payload, &ha5, n )
			CU_ASSERT( matches( @dst.payload.data_(0), n, &ha5 ) )
			CU_ASSERT_EQUAL( dst.first, &h12 )
			CU_ASSERT_EQUAL( dst.last, &h34 )

			writeSequence( @src.data_(0), n )
			dst.payload = src
			CU_ASSERT( hasSequence( @dst.payload.data_(0), n ) )
			CU_ASSERT_EQUAL( dst.first, &h12 )
			CU_ASSERT_EQUAL( dst.last, &h34 )

			clear( dst.payload, 0, n )
			CU_ASSERT( matches( @dst.payload.data_(0), n, 0 ) )
			CU_ASSERT_EQUAL( dst.first, &h12 )
			CU_ASSERT_EQUAL( dst.last, &h34 )
		end scope
	#endmacro

	TEST( boundaries )
		checkBlock( 3 )
		checkBlock( 7 )
		checkBlock( 8 )
		checkBlock( 9 )
		checkBlock( 15 )
		checkBlock( 16 )
		checkBlock( 17 )
		checkBlock( 31 )
		checkBlock( 63 )
		checkBlock( 64 )
		checkBlock( 127 )
		checkBlock( 128 )
		checkBlock( 129 )
		checkBlock( 257 )
		checkBlock( 2048 )
		checkBlock( 2049 )
	END_TEST

	type SmallBlock field = 1
		as ubyte data_(0 to 16)
	end type

	type LargeBlock field = 1
		as ubyte data_(0 to 128)
	end type

	'' Copying an argument must preserve the other arguments, including
	'' register arguments and any stack slot after a partial eightbyte.
	private sub receive( byval a as double, byval b as SmallBlock, byval c as integer, _
	                     byval d as LargeBlock, byval e as integer )
		CU_ASSERT_EQUAL( a, 1.25 )
		CU_ASSERT( matches( @b.data_(0), sizeof(b), &h15 ) )
		CU_ASSERT_EQUAL( c, 42 )
		CU_ASSERT( matches( @d.data_(0), sizeof(d), &h31 ) )
		CU_ASSERT_EQUAL( e, 79 )
	end sub

	TEST( byval_arguments )
		dim as SmallBlock b
		dim as LargeBlock d
		clear( b, &h15, sizeof(b) )
		clear( d, &h31, sizeof(d) )
		receive( 1.25, b, 42, d, 79 )
	END_TEST

	'' Six integers force even a three-byte record onto the System V stack.
	type TinyBlock field = 1
		as ubyte data_(0 to 2)
	end type

	private sub receiveStack( byval a as integer, byval b as integer, byval c as integer, _
	                          byval d as integer, byval e as integer, byval f as integer, _
	                          byval g as TinyBlock, byval h as SmallBlock, byval i as integer )
		CU_ASSERT_EQUAL( a + b + c + d + e + f, 21 )
		CU_ASSERT( matches( @g.data_(0), sizeof(g), &h7b ) )
		CU_ASSERT( matches( @h.data_(0), sizeof(h), &h6a ) )
		CU_ASSERT_EQUAL( i, 91 )
	end sub

	TEST( stack_arguments )
		dim as TinyBlock g
		dim as SmallBlock h
		clear( g, &h7b, sizeof(g) )
		clear( h, &h6a, sizeof(h) )
		receiveStack( 1, 2, 3, 4, 5, 6, g, h, 91 )
	END_TEST

	'' A named memory-class record consumes three stack slots on System V.
	'' Reading past the integer registers must skip all three of them.
	private sub receiveExtra cdecl( byval b as SmallBlock, byval count as integer, ... )
		dim as cva_list args
		cva_start( args, count )
		for i as integer = 1 to count
			dim as integer value = cva_arg( args, integer )
			CU_ASSERT_EQUAL( value, i )
		next
		cva_end( args )
		CU_ASSERT_EQUAL( b.data_(16), 27 )
	end sub

	TEST( variadic_arguments )
		dim as SmallBlock b
		b.data_(16) = 27
		receiveExtra( b, 7, 1, 2, 3, 4, 5, 6, 7 )
	END_TEST

END_SUITE

'' end of gas64-memory-blocks.bas
