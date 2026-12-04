'' Project: FreeBASIC date/time runtime tests
'' File: sleep-aros.bas
'' Purpose: Check that a timed AROS Sleep waits for the requested interval.
'' This file does not exercise keyboard input or change the system clock.

#include "fbcunit.bi"

#ifdef __FB_AROS__
SUITE( fbc_tests.datetime.sleep_aros )
	TEST( timed_sleep )
		dim as double started = timer
		sleep 120, 1

		'' Leave room for clock granularity while rejecting an immediate return.
		CU_ASSERT( timer - started >= 0.09 )
	END_TEST
END_SUITE
#endif

'' end of sleep-aros.bas
