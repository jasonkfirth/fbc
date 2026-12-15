/'
    Project: FreeBASIC compiler tests
    File: crt/varargs.bas
    Purpose: Check CRT variadic calls with the compiler's native va_list.
    Responsibilities: Verify snprintf and vsprintf values and argument traversal.
    This file intentionally does NOT implement formatting or variadic ABI lowering.
'/

#include "fbcunit.bi"
#include once "crt/stdio.bi"

SUITE( fbc_tests.crt.varargs )

	TEST( call_snprintf )

		'' To test varargs even under -gen gcc, when other vararg tests are
		'' disabled due to va_first() being disallowed in -gen gcc
		const BUFFER_SIZE = 128
		dim as zstring * BUFFER_SIZE z
		dim as long i = 123
		dim as zstring ptr pz = @"hello"
		snprintf( @z, BUFFER_SIZE, "%i %s %i", i, pz, clng( 456 ) )
		CU_ASSERT( z = "123 hello 456" )

	END_TEST

	TEST( call_snprintf_float )

		'' On Win64 the first variadic argument to snprintf occupies the fourth
		'' slot. The callee reads it from R9, the next one from the stack.
		const BUFFER_SIZE = 128
		dim as zstring * BUFFER_SIZE z
		snprintf( @z, BUFFER_SIZE, "%g %g", 1.5, 2.25 )
		CU_ASSERT( z = "1.5 2.25" )

		dim as double d1 = 3.5
		dim as double d2 = -0.75
		snprintf( @z, BUFFER_SIZE, "%g %g", d1, d2 )
		CU_ASSERT( z = "3.5 -0.75" )

		dim as long i = 7
		snprintf( @z, BUFFER_SIZE, "%g %i %g", 0.5, i, d1 )
		CU_ASSERT( z = "0.5 7 3.5" )

	END_TEST

	sub call_vsprintf_proc cdecl( byval z as zstring ptr, byval fmt as const zstring ptr, ... )
		dim as cva_list args
		cva_start( args, fmt )
		#ifndef vsprintf
			CU_FAIL( snprintf not available for this target )
		#else
			vsprintf( z, fmt, args )
		#endif

		cva_end( args )
	end sub

	TEST( call_vsprintf )

		dim z as zstring * 1024
		dim i as long = 123
		dim pz as zstring ptr = @"hello"

		call_vsprintf_proc( @z, "%i %s %i", i, pz, clng( 456 ) )
		CU_ASSERT( z = "123 hello 456" )

	END_TEST

END_SUITE




'' end of crt/varargs.bas
