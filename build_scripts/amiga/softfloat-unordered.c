/*
    FreeBASIC classic AmigaOS toolchain support
    ------------------------------------------

    File: softfloat-unordered.c

    Purpose:
        Supply the unordered comparisons that GCC-Pack's libgcc omits.

    Responsibilities:
        - report whether either IEEE binary32 or binary64 operand is a NaN
        - use the GCC soft-float calling convention on Amiga m68k

    This file intentionally does NOT contain:
        - floating point arithmetic, conversions, or exception handling
*/

#include <limits.h>
#include <string.h>

/* GCC-Pack predates stdint.h. On its Amiga m68k ABI long has 32 bits
   and long long has 64 bits, matching float and double respectively. */
#if CHAR_BIT != 8 || ULONG_MAX != 0xffffffffUL
#error "Expected the Amiga m68k integer layout"
#endif
typedef char softfloat_single_layout[sizeof(float) == sizeof(unsigned long) ? 1 : -1];
typedef char softfloat_double_layout[sizeof(double) == sizeof(unsigned long long) ? 1 : -1];

/*
    Once the sign is cleared, IEEE values whose encoding exceeds positive
    infinity have a nonzero NaN payload. Comparing the integer bits also
    keeps GCC from emitting an unordered comparison call inside the helper.
*/
int __unordsf2(float left, float right)
{
    unsigned long left_bits, right_bits;

    memcpy(&left_bits, &left, sizeof(left_bits));
    memcpy(&right_bits, &right, sizeof(right_bits));
    return (left_bits & 0x7fffffffUL) > 0x7f800000UL ||
           (right_bits & 0x7fffffffUL) > 0x7f800000UL;
}

int __unorddf2(double left, double right)
{
    unsigned long long left_bits, right_bits;

    memcpy(&left_bits, &left, sizeof(left_bits));
    memcpy(&right_bits, &right, sizeof(right_bits));
    return (left_bits & 0x7fffffffffffffffULL) > 0x7ff0000000000000ULL ||
           (right_bits & 0x7fffffffffffffffULL) > 0x7ff0000000000000ULL;
}

/* end of softfloat-unordered.c */
