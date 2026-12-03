/*
    Project: FreeBASIC AmigaOS runtime
    ----------------------------------

    File: drivers/amiga/sys_hshell.c

    Purpose:

        Execute the BASIC SHELL statement through native AmigaDOS.

    Responsibilities:

        - pass the command string to DOS SystemTagList
        - preserve the current process input and output handles
        - suspend and restore the FreeBASIC console around the child command

    This file intentionally does NOT contain:

        - BASIC string ownership or command construction
        - EXEC, CHAIN, or RUN argument parsing
        - a replacement shell or command search path
*/

#include "../../fb.h"
#include "../unix/fb_private_console.h"

#include <dos/dostags.h>
#include <proto/dos.h>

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

/* end of drivers/amiga/sys_hshell.c */
