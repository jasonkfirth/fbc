/*
    Project: FreeBASIC AmigaOS runtime
    ----------------------------------

    File: drivers/amiga/sys_hshell.c

    Purpose:

        Execute synchronous and detached BASIC SHELL commands through AmigaDOS.

    Responsibilities:

        - pass synchronous commands to DOS SystemTagList
        - preserve the current process input and output handles
        - start detached Shell commands with private DOS handles
        - suspend and restore the FreeBASIC console around each launch

    This file intentionally does NOT contain:

        - BASIC string ownership or command construction
        - EXEC, CHAIN, or command argument parsing
        - a replacement shell or command search path
*/

#include "../../fb.h"
#include "../unix/fb_private_console.h"

#include <dos/dostags.h>
#include <proto/dos.h>
#include <string.h>

static int fb_hAmigaShellDebugEnabled(void)
{
    static int initialized;
    static int enabled;
    char setting[4];
    LONG length;

    if (initialized) return enabled;
    length = GetVar((CONST_STRPTR)"FB_AMIGA_SHELL_DEBUG", setting,
        sizeof(setting), 0);
    enabled = length > 0 && setting[0] != '0';
    initialized = TRUE;
    return enabled;
}

static void fb_hAmigaShellDebug(const char *message)
{
    BPTR output;

    if (message == NULL || !fb_hAmigaShellDebugEnabled()) return;
    output = Output();
    if (output != 0)
        Write(output, (APTR)message, (LONG)strlen(message));
}

int fb_hShell(char *command)
{
    struct TagItem tags[] = {
        { SYS_Input, (ULONG)Input() },
        { SYS_Output, (ULONG)Output() },
        { SYS_Asynch, FALSE },
        { TAG_DONE, 0 }
    };
    LONG result;

    if (command == NULL || command[0] == '\0')
        return -1;

    /*
        The shared Unix implementation delegates to system(), but AmigaDOS
        commands belong to DOS. SystemTagList keeps redirection and the caller's
        CLI handles available to native commands such as C:Run and C:Execute.
    */
    FB_LOCK();
    fb_hExitConsole();
    FB_UNLOCK();

    result = SystemTagList((CONST_STRPTR)command, tags);

    FB_LOCK();
    fb_hInitConsole();
    FB_UNLOCK();

    return (int)result;
}

int fb_hAmigaShellAsync(char *command)
{
	struct TagItem tags[] = {
		{ SYS_Input, 0 },
		{ SYS_Output, 0 },
		{ SYS_Asynch, TRUE },
		{ SYS_UserShell, TRUE },
		{ TAG_DONE, 0 }
	};
	BPTR input, output;
	LONG result;

	if (command == NULL || command[0] == '\0')
		return -1;
	fb_hAmigaShellDebug("fb_hAmigaShellAsync: opening NIL handles\n");

	/* The detached Shell owns these handles until it exits. */
	input = Open((CONST_STRPTR)"NIL:", MODE_OLDFILE);
	if (input == 0) {
		fb_hAmigaShellDebug("fb_hAmigaShellAsync: input open failed\n");
		return -1;
	}
	output = Open((CONST_STRPTR)"NIL:", MODE_NEWFILE);
	if (output == 0) {
		fb_hAmigaShellDebug("fb_hAmigaShellAsync: output open failed\n");
		Close(input);
		return -1;
	}

	tags[0].ti_Data = (ULONG)input;
	tags[1].ti_Data = (ULONG)output;

	fb_hAmigaShellDebug("fb_hAmigaShellAsync: SystemTagList begin\n");
	result = SystemTagList((CONST_STRPTR)command, tags);
	if (result == -1)
		fb_hAmigaShellDebug("fb_hAmigaShellAsync: SystemTagList failed\n");
	else
		fb_hAmigaShellDebug("fb_hAmigaShellAsync: SystemTagList returned\n");

	/* On launch failure DOS leaves the streams owned by the caller. */
	if (result == -1) {
		Close(input);
		Close(output);
	}

	return (int)result;
}

/* end of drivers/amiga/sys_hshell.c */
