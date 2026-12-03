/*
    Project: FreeBASIC AmigaOS qualification tools
    ---------------------------------------------

    File: amiga-newshell.c

    Purpose:

        Provide the C:NewShell command in a ROM-only FS-UAE test volume.

    Responsibilities:

        - open the requested CON: console window
        - execute the command file in that window's output context
        - release both the command and console handles

    This file intentionally does NOT contain:

        - AmigaDOS command parsing
        - FreeBASIC compiler or Tiko logic
        - a replacement for the installed operating system's C:NewShell
*/

#include <proto/dos.h>
#include <string.h>

int main(int argc, char **argv)
{
    BPTR console;
    BPTR command_file;
    LONG result;

    if (argc != 4 || argv[1] == NULL || argv[2] == NULL || argv[3] == NULL ||
        argv[1][0] == '\0' || strcmp(argv[2], "FROM") != 0 ||
        argv[3][0] == '\0')
        return 20;

    console = Open((CONST_STRPTR)argv[1], MODE_NEWFILE);
    if (console == 0) return 20;

    command_file = Open((CONST_STRPTR)argv[3], MODE_OLDFILE);
    if (command_file == 0) {
        Close(console);
        return 20;
    }

    result = Execute(NULL, command_file, console);
    Close(command_file);
    Close(console);
    return result != 0 ? 0 : 20;
}

/* end of amiga-newshell.c */
