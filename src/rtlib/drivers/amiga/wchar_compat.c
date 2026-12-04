/*
    Project: FreeBASIC classic AmigaOS runtime
    -----------------------------------------

    File: drivers/amiga/wchar_compat.c

    Purpose:

        Supply the wide-string length routine missing from GCC-Pack's Libnix.

    Responsibilities:

        - count native wchar_t code units up to the terminating zero

    This file intentionally does NOT contain:

        - wide-character conversion, classification, or locale handling
*/

#include "../../fb.h"

#if defined(__libnix__)
size_t wcslen(const wchar_t *text)
{
    size_t length = 0;

    if (text == NULL)
        return 0;

    while (text[length] != L'\0')
        ++length;

    return length;
}
#endif

/* end of drivers/amiga/wchar_compat.c */
