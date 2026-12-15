'' FreeBASIC compiler tests
'' File: bitfield-misc.bas
'' Check bitfield reads, updates, swaps and full-width masks.
'' The layout and packing tests live in separate modules.

#include "fbcunit.bi"

SUITE( fbc_tests.structs.bitfield_misc )

	type foo
		f0 as integer
		f1:5 as integer
		f2:20 as integer
		f3:2 as ubyte
	end type

	TEST( test1 )
		dim as foo f
		f.f2 = 72
		f.f1 = f.f2

		dim as integer fs = f.f1 = 8, fs2 = f.f2 = 72

		CU_ASSERT( fs )
		CU_ASSERT( fs2 )
	END_TEST

	TEST( test2 )
		dim as foo f
		f.f1 = 8
		f.f2 = 67

		swap f.f1, f.f2

		dim as integer fs = f.f1 = 3, fs2 = f.f2 = 8

		CU_ASSERT( fs )
		CU_ASSERT( fs2 )
	END_TEST

	'' A full-width mask cannot be constructed by shifting 1 by the
	'' word size. Check the top bit independently in a shared container.
	type word_fields
		#ifdef __FB_64BIT__
			whole : 64 as uinteger
			lowpart : 63 as uinteger
		#else
			whole : 32 as uinteger
			lowpart : 31 as uinteger
		#endif
		highbit : 1 as uinteger
	end type

	TEST( word_masks )
		dim as word_fields f
		dim as uinteger allbits = not cuint( 0 )
		f.whole = allbits
		f.lowpart = allbits
		f.highbit = 1
		CU_ASSERT( f.whole = allbits )
		CU_ASSERT( f.lowpart = (allbits shr 1) )
		CU_ASSERT( f.highbit = 1 )

		f.lowpart = 0
		CU_ASSERT( f.highbit = 1 )
		f.highbit = 0
		CU_ASSERT( f.lowpart = 0 )
		CU_ASSERT( f.highbit = 0 )
	END_TEST

END_SUITE

'' end of bitfield-misc.bas
