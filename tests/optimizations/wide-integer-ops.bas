'' Project: FreeBASIC compiler tests
'' File: wide-integer-ops.bas
'' Check the values of widened shifts, quotients and remainders.
'' These tests use runtime inputs and check results independently of
'' backend instruction selection. Every divisor is nonzero.

#include "fbcunit.bi"

#ifdef __FB_64BIT__
SUITE( fbc_tests.optimizations.wide_integer_ops )

	private function shiftLow( byval value as ulong, byval amount as ulong ) as ulong
		return culng( cuint( value ) shl amount )
	end function

	private function shiftByte( byval value as ulong, byval amount as ulong ) as ubyte
		return cubyte( cuint( value ) shl amount )
	end function

	TEST( shiftBeforeTruncation )
		'' A 32-bit instruction would wrap the count at 32 instead of 64.
		CU_ASSERT_EQUAL( shiftLow( 1, 31 ), &h80000000ul )
		CU_ASSERT_EQUAL( shiftLow( 3, 32 ), 0 )
		CU_ASSERT_EQUAL( shiftLow( 7, 63 ), 0 )
		CU_ASSERT_EQUAL( shiftLow( 3, 0 ), 3 )
		CU_ASSERT_EQUAL( shiftByte( 3, 33 ), 0 )
	END_TEST

	private function quotient( byval a as long, byval b as long ) as integer
		return cint( a ) \ cint( b )
	end function

	private function remainder( byval a as long, byval b as long ) as integer
		return cint( a ) mod cint( b )
	end function

	TEST( signedLimit )
		'' The positive quotient fits INTEGER but overflows LONG.
		'' A 32-bit IDIV would also trap when only MOD is wanted.
		const minimum as long = &h80000000
		CU_ASSERT_EQUAL( quotient( minimum, -1 ), 2147483648ll )
		CU_ASSERT_EQUAL( remainder( minimum, -1 ), 0 )
		CU_ASSERT_EQUAL( quotient( minimum, 3 ), -715827882 )
		CU_ASSERT_EQUAL( remainder( minimum, 3 ), -2 )
	END_TEST

	private function unsignedQuotient( byval a as long, byval b as long ) as uinteger
		return cuint( a ) \ cuint( b )
	end function

	private function unsignedRemainder( byval a as long, byval b as long ) as uinteger
		return cuint( a ) mod cuint( b )
	end function

	TEST( signedInputToUnsigned )
		'' Converting -8 to UINTEGER produces 2^64 - 8.
		CU_ASSERT_EQUAL( unsignedQuotient( -8, 2 ), &h7FFFFFFFFFFFFFFCull )
		CU_ASSERT_EQUAL( unsignedRemainder( -8, 3 ), 2 )
		CU_ASSERT_EQUAL( unsignedQuotient( 9, -2 ), 0 )
		CU_ASSERT_EQUAL( unsignedRemainder( 9, -2 ), 9 )
	END_TEST

	'' Keep earlier results live across division. At these depths GAS64
	'' can have the divisor address in RDX, or an earlier term in RBX.
	private function indirectQuotient( byval a as integer, byval b as integer, byval x as integer ) as integer
		dim as integer ptr divisor = @b
		return (x + 4) xor ((x + 3) xor ((x + 2) xor ((x + 1) xor (a \ *divisor))))
	end function

	private function nestedRemainder( byval a as integer, byval b as integer, byval x as integer ) as integer
		return (x + 9) xor ((x + 8) xor ((x + 7) xor _
		       ((x + 6) xor ((x + 5) xor ((x + 4) xor _
		       ((x + 3) xor ((x + 2) xor ((x + 1) xor (a mod b)))))))))
	end function

	TEST( liveOperands )
		'' For x = 1 the four terms cancel. The nine terms leave 10.
		'' Use both widths, including a divisor wider than a LONG.
		const wide as integer = (1ll shl 43) + 9
		CU_ASSERT_EQUAL( indirectQuotient( 83, 3, 1 ), 27 )
		CU_ASSERT_EQUAL( indirectQuotient( wide, 3, 1 ), 2932031007405ll )
		CU_ASSERT_EQUAL( indirectQuotient( -wide, 1ll shl 35, 1 ), -256 )
		CU_ASSERT_EQUAL( nestedRemainder( 83, 3, 1 ), 2 xor 10 )
		CU_ASSERT_EQUAL( nestedRemainder( -wide, 3, 1 ), (-2) xor 10 )
		CU_ASSERT_EQUAL( nestedRemainder( wide, 1ll shl 35, 1 ), 9 xor 10 )
	END_TEST

	TEST( constantLimits )
		'' Width matters before the folded result is assigned. The smaller
		'' minimum can change sign after promotion. For LONGINT only the
		'' original sign bit is representable in the selected width.
		const minimumLong as long = &h80000000
		const minimumLongInt as longint = -&h7FFFFFFFFFFFFFFFll - 1
		CU_ASSERT_EQUAL( -minimumLong, 2147483648ll )
		CU_ASSERT_EQUAL( abs( minimumLong ), 2147483648ll )
		CU_ASSERT_EQUAL( -minimumLongInt, minimumLongInt )
		CU_ASSERT_EQUAL( abs( minimumLongInt ), minimumLongInt )
		CU_ASSERT_EQUAL( -(minimumLongInt + 1), &h7FFFFFFFFFFFFFFFll )
		CU_ASSERT_EQUAL( abs( minimumLongInt + 1 ), &h7FFFFFFFFFFFFFFFll )
	END_TEST

END_SUITE
#endif

'' end of wide-integer-ops.bas
