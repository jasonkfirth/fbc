/*
    FreeBASIC classic AmigaOS toolchain support
    ------------------------------------------

    File: softfloat-convert.c

    Purpose:
        Convert IEEE binary32 and binary64 values without an FPU or OS library.

    Responsibilities:
        - preserve signs, infinities, NaNs, and subnormal values
        - round narrowing conversions to nearest with ties to even
        - provide the GCC soft-float conversion calling convention

    This file intentionally does NOT contain:
        - floating arithmetic, exceptions, or BASIC numeric conversion policy

    The pinned SDK's conversion routines do not handle all exponent limits.
    Integer operations make those limits explicit and avoid recursively
    invoking the floating conversion helpers implemented here.

    IEEE layouts:
        binary32: sign bit 31, exponent bits 30..23, fraction bits 22..0
        binary64: sign bit 63, exponent bits 62..52, fraction bits 51..0
    The exponent biases are 127 and 1023 respectively. Subnormal values
    have exponent zero and omit the normal implicit leading significand bit.
*/

#include <stdint.h>
#include <string.h>

double __extendsfdf2(float value)
{
    uint32_t source, fraction, exponent;
    uint64_t result, significand;
    double converted;

    memcpy(&source, &value, sizeof(source));
    fraction = source & UINT32_C(0x007fffff);
    exponent = (source >> 23) & 255U;
    result = (uint64_t)(source >> 31) << 63;
    if (exponent == 255U) {
        result |= UINT64_C(0x7ff0000000000000) | ((uint64_t)fraction << 29);
        if (fraction != 0) result |= UINT64_C(0x0008000000000000);
    } else if (exponent != 0) {
        result |= (uint64_t)(exponent + 896U) << 52;
        result |= (uint64_t)fraction << 29;
    } else if (fraction != 0) {
        /* The smallest normal float has double exponent 897. Normalize a
           subnormal fraction before assigning its smaller double exponent. */
        exponent = 897U;
        significand = fraction;
        while ((significand & UINT64_C(0x00800000)) == 0) {
            significand <<= 1;
            --exponent;
        }
        result |= (uint64_t)exponent << 52;
        result |= (significand & UINT64_C(0x007fffff)) << 29;
    }
    memcpy(&converted, &result, sizeof(converted));
    return converted;
}

float __truncdfsf2(double value)
{
    uint64_t source, fraction, significand, remainder, half, rounded;
    uint32_t result, exponent;
    int target_exponent, shift;
    float converted;

    memcpy(&source, &value, sizeof(source));
    fraction = source & UINT64_C(0x000fffffffffffff);
    exponent = (uint32_t)((source >> 52) & 2047U);
    result = (uint32_t)(source >> 32) & UINT32_C(0x80000000);
    if (exponent == 2047U) {
        result |= UINT32_C(0x7f800000) | (uint32_t)(fraction >> 29);
        if (fraction != 0) result |= UINT32_C(0x00400000);
    } else if (exponent != 0) {
        target_exponent = (int)exponent - 896;
        if (target_exponent >= 255) {
            result |= UINT32_C(0x7f800000);
        } else if (target_exponent >= -23) {
            significand = fraction | UINT64_C(0x0010000000000000);
            shift = target_exponent > 0 ? 29 : 30 - target_exponent;
            rounded = significand >> shift;
            remainder = significand & ((UINT64_C(1) << shift) - 1);
            half = UINT64_C(1) << (shift - 1);
            if (remainder > half || (remainder == half && (rounded & 1)))
                ++rounded;
            if (target_exponent > 0) {
                if (rounded == UINT64_C(0x01000000)) {
                    rounded >>= 1;
                    ++target_exponent;
                }
                result |= (uint32_t)target_exponent << 23;
                result |= (uint32_t)rounded & UINT32_C(0x007fffff);
            } else {
                /* Rounding the largest subnormal can reach the smallest
                   normal float, whose complete encoding is 0x00800000. */
                result |= (uint32_t)rounded;
            }
        }
    }
    memcpy(&converted, &result, sizeof(converted));
    return converted;
}

/* ------------------------------------------------------------------------- */
/* Integer and IEEE conversion helpers                                       */
/* ------------------------------------------------------------------------- */

static uint64_t fb_softfloat_double_from_u32(uint32_t magnitude, int negative)
{
    uint32_t leading_bit = 0;
    uint32_t remaining = magnitude;
    uint64_t result;

    if (magnitude == 0)
        return 0;

    while (remaining > 1U) {
        remaining >>= 1;
        ++leading_bit;
    }

    result = (uint64_t)(leading_bit + 1023U) << 52;
    result |= ((uint64_t)magnitude << (52U - leading_bit)) &
        UINT64_C(0x000fffffffffffff);
    if (negative)
        result |= UINT64_C(0x8000000000000000);
    return result;
}

static uint32_t fb_softfloat_single_from_u32(uint32_t magnitude, int negative)
{
    uint32_t leading_bit = 0;
    uint32_t remaining = magnitude;
    uint32_t significand;
    uint32_t exponent;
    uint32_t result;

    if (magnitude == 0)
        return 0;

    while (remaining > 1U) {
        remaining >>= 1;
        ++leading_bit;
    }

    exponent = leading_bit;
    if (leading_bit <= 23U) {
        significand = magnitude << (23U - leading_bit);
    } else {
        uint32_t shift = leading_bit - 23U;
        uint32_t remainder_mask = (UINT32_C(1) << shift) - 1U;
        uint32_t remainder;
        uint32_t halfway;

        significand = magnitude >> shift;
        remainder = magnitude & remainder_mask;
        halfway = UINT32_C(1) << (shift - 1U);

        /* Round integer-to-single conversions to nearest, ties to even. */
        if ((remainder > halfway) ||
            ((remainder == halfway) && (significand & 1U)))
            ++significand;

        if (significand == UINT32_C(0x01000000)) {
            significand >>= 1;
            ++exponent;
        }
    }

    result = (exponent + 127U) << 23;
    result |= significand & UINT32_C(0x007fffff);
    if (negative)
        result |= UINT32_C(0x80000000);
    return result;
}

static int32_t fb_softfloat_signed_result(uint64_t magnitude, int negative)
{
    if (negative) {
        if (magnitude > UINT64_C(0x80000000))
            return (-2147483647 - 1);
        if (magnitude == UINT64_C(0x80000000))
            return (-2147483647 - 1);
        return -(int32_t)magnitude;
    }

    if (magnitude > UINT64_C(0x7fffffff))
        return (-2147483647 - 1);
    return (int32_t)magnitude;
}

int32_t __fixdfsi(double value)
{
    uint64_t source;
    uint64_t fraction;
    uint64_t significand;
    uint64_t magnitude;
    uint32_t exponent;
    int unbiased_exponent;
    int negative;

    memcpy(&source, &value, sizeof(source));
    exponent = (uint32_t)((source >> 52) & 2047U);
    fraction = source & UINT64_C(0x000fffffffffffff);
    negative = (int)(source >> 63);

    if (exponent == 2047U)
        return (-2147483647 - 1);
    if (exponent == 0U)
        return 0;

    unbiased_exponent = (int)exponent - 1023;
    if (unbiased_exponent < 0)
        return 0;
    if (unbiased_exponent > 31)
        return (-2147483647 - 1);

    significand = fraction | UINT64_C(0x0010000000000000);
    magnitude = significand >> (52 - unbiased_exponent);
    return fb_softfloat_signed_result(magnitude, negative);
}

int32_t __fixsfsi(float value)
{
    uint32_t source;
    uint32_t fraction;
    uint64_t magnitude;
    uint32_t exponent;
    uint32_t significand;
    int unbiased_exponent;
    int negative;

    memcpy(&source, &value, sizeof(source));
    exponent = (source >> 23) & 255U;
    fraction = source & UINT32_C(0x007fffff);
    negative = (int)(source >> 31);

    if (exponent == 255U)
        return (-2147483647 - 1);
    if (exponent == 0U)
        return 0;

    unbiased_exponent = (int)exponent - 127;
    if (unbiased_exponent < 0)
        return 0;
    if (unbiased_exponent > 31)
        return (-2147483647 - 1);

    significand = fraction | UINT32_C(0x00800000);
    if (unbiased_exponent >= 23)
        magnitude = (uint64_t)significand << (unbiased_exponent - 23);
    else
        magnitude = significand >> (23 - unbiased_exponent);
    return fb_softfloat_signed_result(magnitude, negative);
}

double __floatsidf(int32_t value)
{
    uint32_t magnitude;
    uint64_t result;
    double converted;
    int negative = value < 0;

    if (negative)
        magnitude = (uint32_t)(-(value + 1)) + 1U;
    else
        magnitude = (uint32_t)value;

    result = fb_softfloat_double_from_u32(magnitude, negative);
    memcpy(&converted, &result, sizeof(converted));
    return converted;
}

float __floatsisf(int32_t value)
{
    uint32_t magnitude;
    uint32_t result;
    float converted;
    int negative = value < 0;

    if (negative)
        magnitude = (uint32_t)(-(value + 1)) + 1U;
    else
        magnitude = (uint32_t)value;

    result = fb_softfloat_single_from_u32(magnitude, negative);
    memcpy(&converted, &result, sizeof(converted));
    return converted;
}

double __floatunsidf(uint32_t value)
{
    uint64_t result = fb_softfloat_double_from_u32(value, 0);
    double converted;

    memcpy(&converted, &result, sizeof(converted));
    return converted;
}

float __floatunsisf(uint32_t value)
{
    uint32_t result = fb_softfloat_single_from_u32(value, 0);
    float converted;

    memcpy(&converted, &result, sizeof(converted));
    return converted;
}

/* end of softfloat-convert.c */
