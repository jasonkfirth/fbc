'' Project: FreeBASIC test suite
'' -----------------------------------------
''
'' File: gosub.bas
''
'' Purpose:
''
''     Verify GOSUB control flow in the FBLite dialect.
''
'' Responsibilities:
''
''     - check direct and nested GOSUB calls
''     - check RETURN to the caller and to an explicit label
''     - check ON GOSUB dispatch and out-of-range selectors
''
'' This file intentionally does NOT contain:
''
''     - QB line-number syntax
''     - GOSUB implementation backend expectations

#lang "fblite"
#include "fbcunit.bi"

Option GoSub

Private Sub fbcTestsComputedGosub(ByVal selector As Integer, ByRef total As Integer)
	On selector GoSub firstTarget, secondTarget
	GoTo finished

firstTarget:
	total += 1
	Return

secondTarget:
	total += 2
	Return

finished:
End Sub

Private Sub fbcTestsNestedGosub(ByRef total As Integer)
	GoSub outerTarget
	GoTo finished

outerTarget:
	total += 3
	GoSub innerTarget
afterInner:
	total += 5
	Return

innerTarget:
	total += 7
	Return afterInner

finished:
End Sub

'' Seven complete groups and seven more entries put the distinct
'' destination in the last slot of the 64-entry dispatch table.
#define EIGHT_TARGETS(t) t, t, t, t, t, t, t, t
#define FIRST_63(t) EIGHT_TARGETS(t), EIGHT_TARGETS(t), EIGHT_TARGETS(t), _
                    EIGHT_TARGETS(t), EIGHT_TARGETS(t), EIGHT_TARGETS(t), _
                    EIGHT_TARGETS(t), t, t, t, t, t, t, t

Private Sub fbcTestsFullTable(ByVal selector As Integer, ByRef total As Integer)
	On selector GoTo FIRST_63(unexpected), lastEntry
	Exit Sub

lastEntry:
	total += 1
	On selector GoSub FIRST_63(unexpected), lastCall
	Exit Sub

lastCall:
	total += 2
	Return

unexpected:
	CU_FAIL( )
End Sub

#undef FIRST_63
#undef EIGHT_TARGETS

SUITE( fbc_tests.quirk.gosub_flow )

	TEST( full_dispatch_table )
		Dim As Integer total
		fbcTestsFullTable( 64, total )
		CU_ASSERT_EQUAL( total, 3 )
		fbcTestsFullTable( 65, total )
		CU_ASSERT_EQUAL( total, 3 )
	END_TEST

	TEST( direct_nested_and_computed_calls )
		Dim As Integer total, selector, passValue

		For passValue = 1 To 50
			For selector = -1 To 3
				fbcTestsComputedGosub( selector, total )
			Next
			fbcTestsNestedGosub( total )
		Next

		CU_ASSERT_EQUAL( total, 50 * (3 + 15) )
	END_TEST

END_SUITE

'' end of gosub.bas
