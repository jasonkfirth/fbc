'' Project: FreeBASIC compiler tests
'' File: functions/float-const-args.bas
'' Purpose: Check the sign and value of floating-point constant arguments.
'' Responsibilities: Exercise SINGLE and DOUBLE in registers and stack slots.
'' This file intentionally does NOT inspect target-specific assembly.

#include "fbcunit.bi"

SUITE( fbc_tests.functions.float_const_args )

	'' IEEE-754 stores the sign in the high bit. Comparing with zero
	'' would accept either sign, which is the bug under test.
	private function signS( byval x as single ) as integer
		return cint( (*cptr( ulong ptr, @x )) shr 31 )
	end function

	private function signD( byval x as double ) as integer
		return cint( (*cptr( ulongint ptr, @x )) shr 63 )
	end function

	'' Argument nine is on the stack with both the Win64 and System V ABIs.
	private function lastS( byval a as single, byval b as single, byval c as single, byval d as single, _
		byval e as single, byval f as single, byval g as single, byval h as single, byval x as single ) as single
		return x
	end function

	private function lastD( byval a as double, byval b as double, byval c as double, byval d as double, _
		byval e as double, byval f as double, byval g as double, byval h as double, byval x as double ) as double
		return x
	end function

	private function lastS2( byval a as single, byval b as single, byval c as single, byval d as single, _
		byval e as single, byval f as single, byval g as single, byval h as single, byval x as single, byval y as single ) as single
		return x * 1000 + y
	end function

	TEST( negativeZero )
		CU_ASSERT_EQUAL( signS( -0.0! ), 1 )
		CU_ASSERT_EQUAL( signS( 0.0! ), 0 )
		CU_ASSERT_EQUAL( signD( -0.0 ), 1 )
		CU_ASSERT_EQUAL( signD( 0.0 ), 0 )

		dim as single s = lastS( 1, 2, 3, 4, 5, 6, 7, 8, -0.0! )
		CU_ASSERT_EQUAL( signS( s ), 1 )
		dim as double d = lastD( 1, 2, 3, 4, 5, 6, 7, 8, -0.0 )
		CU_ASSERT_EQUAL( signD( d ), 1 )
	END_TEST

	'' Negative SINGLE bit patterns need a signed immediate for PUSH on x86-64.
	TEST( onStack )
		CU_ASSERT_EQUAL( lastS( 1, 2, 3, 4, 5, 6, 7, 8, -1.5! ), -1.5! )
		CU_ASSERT_EQUAL( lastS( 1, 2, 3, 4, 5, 6, 7, 8, 2.5! ), 2.5! )
		CU_ASSERT_EQUAL( lastS( -1, -2, -3, -4, -5, -6, -7, -8, -1e30! ), -1e30! )
		CU_ASSERT_EQUAL( lastD( 1, 2, 3, 4, 5, 6, 7, 8, -1.5 ), -1.5 )
		CU_ASSERT_EQUAL( lastD( 1, 2, 3, 4, 5, 6, 7, 8, 2.5 ), 2.5 )

		'' 2 SINGLEs on the stack: each must keep its own value
		CU_ASSERT_EQUAL( lastS2( 1, 2, 3, 4, 5, 6, 7, 8, -1.5!, -2.5! ), -1502.5! )
		CU_ASSERT_EQUAL( lastS2( 1, 2, 3, 4, 5, 6, 7, 8, -1.5!, 2.5! ), -1497.5! )
		CU_ASSERT_EQUAL( lastS2( 1, 2, 3, 4, 5, 6, 7, 8, 1.5!, -2.5! ), 1497.5! )
	END_TEST

END_SUITE

'' end of functions/float-const-args.bas
