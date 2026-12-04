/*
    Project: FreeBASIC AROS runtime

    File: sys_delay.c

    Purpose:
        Suspend the calling task for a positive interval in milliseconds.

    Responsibilities:
        - wait using the AROS timer device through its POSIX wrapper
        - fall back to DOS ticks if the timer request cannot be started

    Keyboard and graphics event handling belong to the callers.
*/

#include "../../fb.h"

#include <errno.h>
#include <proto/dos.h>
#include <time.h>

FBCALL void fb_Delay( int msecs )
{
	struct timespec request;
	struct timespec remaining;
	ULONG ticks;

	if( msecs <= 0 )
		return;

	/*
	 * AROS posixc's select() returns immediately. nanosleep() submits
	 * a timer.device request and supports millisecond intervals.
	 */
	request.tv_sec = msecs / 1000;
	request.tv_nsec = (msecs % 1000) * 1000000L;
	while( nanosleep( &request, &remaining ) != 0 ) {
		if( errno == EINTR ) {
			request = remaining;
			continue;
		}

		/* DOS Delay() uses 20 ms ticks. Round the remainder up. */
		ticks = (ULONG)(request.tv_sec * 50);
		ticks += (ULONG)((request.tv_nsec + 19999999L) / 20000000L);
		Delay( ticks );
		break;
	}
}

/* end of sys_delay.c */
