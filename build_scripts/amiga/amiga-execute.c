/*
    Project: FreeBASIC AmigaOS qualification tools
    ---------------------------------------------

    File: amiga-execute.c

    Purpose:

        Provide the C:Execute command in a ROM-only FS-UAE test volume.

    Responsibilities:

        - open a named AmigaDOS command file
        - execute its commands through dos.library
        - preserve the CLI's selected output handle

    This file intentionally does NOT contain:

        - AmigaDOS command parsing
        - FreeBASIC compiler or Tiko logic
        - a replacement for the installed operating system's C:Execute
*/

#include <proto/dos.h>

int main(int argc, char **argv)
{
    BPTR command_file;
    LONG result;

    if (argc != 2 || argv[1] == NULL || argv[1][0] == '\0') return 20;

    command_file = Open((CONST_STRPTR)argv[1], MODE_OLDFILE);
    if (command_file == 0) return 20;

    result = Execute(NULL, command_file, Output());
    Close(command_file);
    return result != 0 ? 0 : 20;
}

/* end of amiga-execute.c */
