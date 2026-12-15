'' Project: FreeBASIC CRT tests
'' File: stack-not-executable.bas
'' Purpose: Check the permissions of the running program's main stack.
'' Responsibilities: Read the Linux stack mapping when procfs is available.
'' Ownership: The test closes its maps file before reporting the result.
'' This file intentionally does NOT inspect individual object files.

#include "fbcunit.bi"

#ifdef __FB_LINUX__
SUITE( fbc_tests.crt.stack_not_executable )

	TEST( mainStack )
		dim as long f = freefile( )
		if( open( "/proc/self/maps" for input as #f ) = 0 ) then
			dim as boolean found = false
			dim as string mapping
			while( eof( f ) = false )
				line input #f, mapping
				if( right( mapping, len( " [stack]" ) ) = " [stack]" ) then
					found = true
					exit while
				end if
			wend
			close #f

			CU_ASSERT( found )
			if( found ) then
				'' The address range is followed by a space and the
				'' permissions (rw-p). The third character is execute.
				dim as integer separator = instr( mapping, " " )
				CU_ASSERT_EQUAL( mid( mapping, separator + 3, 1 ), "-" )
			end if
		end if
	END_TEST

END_SUITE
#endif

'' end of stack-not-executable.bas
