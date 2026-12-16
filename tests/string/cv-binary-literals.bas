'' FreeBASIC compiler tests
'' File: string/cv-binary-literals.bas
'' Compare folded integer conversions with the runtime byte reader.
'' Floating-point bit reinterpretation has its own tests in mkcv.bas.

#include "fbcunit.bi"

SUITE( fbc_tests.string_.cv_binary_literals )

	TEST( zeroBytes )
		'' A literal passed by reference retains its full byte count.
		'' CHR builds the same descriptor without a ZSTRING assignment.
		const as short s = cvshort( !"\0\128" )
		const as long l = cvl( !"\128\0A\255" )
		const as longint ll = cvlongint( !"\255AB\0CDE\128" )
		dim as string bytes16 = chr( 0, 128 )
		dim as string bytes32 = chr( 128, 0, 65, 255 )
		dim as string bytes64 = chr( 255, 65, 66, 0, 67, 68, 69, 128 )

		CU_ASSERT_EQUAL( s, cvshort( bytes16 ) )
		CU_ASSERT_EQUAL( l, cvl( bytes32 ) )
		CU_ASSERT_EQUAL( ll, cvlongint( bytes64 ) )
	END_TEST

	TEST( explicitWidths )
		'' The zero at the end belongs to the value. Extra bytes are ignored.
		const as short s = cvi<16>( !"A\0B" )
		const as long l = cvi<32>( !"ABC\0D" )
		const as longint ll = cvi<64>( !"ABCDEFG\0H" )
		dim as string bytes_ = chr( 65, 66, 67, 68, 69, 70, 71, 0 )

		CU_ASSERT_EQUAL( s, cvshort( chr( 65, 0 ) ) )
		CU_ASSERT_EQUAL( l, cvl( chr( 65, 66, 67, 0 ) ) )
		CU_ASSERT_EQUAL( ll, cvlongint( bytes_ ) )
		CU_ASSERT_EQUAL( cvl( !"A\0B" ), 0 )
	END_TEST

END_SUITE

'' end of string/cv-binary-literals.bas
