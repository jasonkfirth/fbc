/*
    Project: FreeBASIC AmigaOS qualification tools
    ---------------------------------------------

    File: amiga-gcc-probe.c

    Purpose:

        Provide a small input file for checking GCC-Pack's native compiler
        and assembler independently of the FreeBASIC driver.

    Responsibilities:

        - expose a minimal C translation unit
        - avoid SDK headers and runtime references in the compile-only probe

    This file intentionally does NOT contain:

        - FreeBASIC-generated C code
        - runtime or linker qualification
        - test harness or emulator control
*/

int main(void)
{
    return 0;
}

/* end of amiga-gcc-probe.c */
