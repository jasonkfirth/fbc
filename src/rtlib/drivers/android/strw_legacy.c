/*
 * Project: FreeBASIC Android runtime
 * File: drivers/android/strw_legacy.c
 * Purpose: Supply wide conversions missing from early bionic releases.
 * Responsibilities: Bounded UTF-8 output and numeric parsing for VAL.
 * BASIC radix prefixes and exponent syntax belong to the portable runtime.
 */
#include "../../fb.h"

#if __ANDROID_API__ < 21 && !defined(DISABLE_WCHAR)

/* wcstombs counts bytes without the terminator. A NULL destination asks
   for the allocation size. Never copy a partial UTF-8 sequence. */
size_t fb_AndroidWideToBytes( char *dst, const FB_WCHAR *src, size_t capacity )
{
	size_t used = 0;

	while( *src != 0 ) {
		char encoded[4]; /* One Unicode scalar takes at most four bytes. */
		ssize_t bytes = 1;

		if( *src < 128 ) {
			encoded[0] = (char)*src;
		} else if( *src > 0x10FFFF ||
		           (*src >= UTF16_SUR_HIGH_START && *src <= UTF16_SUR_LOW_END) ) {
			return (size_t)-1;
		} else if( fb_WCharToUTF( FB_FILE_ENCOD_UTF8, src, 1, encoded, &bytes ) == NULL ) {
			return (size_t)-1;
		}
		if( (size_t)bytes > SIZE_MAX - used )
			return (size_t)-1;
		if( dst != NULL ) {
			if( (size_t)bytes > capacity - used )
				break;
			memcpy( dst + used, encoded, (size_t)bytes );
		}
		used += (size_t)bytes;
		++src;
	}
	if( dst != NULL && used < capacity )
		dst[used] = 0;
	return used;
}

/* Bionic's C numeric locale only consumes ASCII. Keeping one byte per
   input character also preserves the end pointer for partial conversions. */
static char *hNumber( const FB_WCHAR *src )
{
	size_t len = 0;
	char *text;

	while( src[len] != 0 && src[len] < 128 )
		++len;
	text = malloc( len + 1 );
	if( text != NULL ) {
		for( size_t i = 0; i < len; ++i )
			text[i] = (char)src[i];
		text[len] = 0;
	}
	return text;
}

double fb_AndroidWideToDouble( const FB_WCHAR *src, FB_WCHAR **end )
{
	char *text = hNumber( src );
	char *stop = text;
	double value = 0;

	if( text != NULL )
		value = strtod( text, &stop );
	if( end != NULL )
		*end = (FB_WCHAR *)src + (text == NULL ? 0 : stop - text);
	free( text );
	return value;
}

unsigned long fb_AndroidWideToULong( const FB_WCHAR *src, FB_WCHAR **end, int base )
{
	char *text = hNumber( src );
	char *stop = text;
	unsigned long value = 0;

	if( text != NULL )
		value = strtoul( text, &stop, base );
	if( end != NULL )
		*end = (FB_WCHAR *)src + (text == NULL ? 0 : stop - text);
	free( text );
	return value;
}

unsigned long long fb_AndroidWideToULLong( const FB_WCHAR *src, FB_WCHAR **end, int base )
{
	char *text = hNumber( src );
	char *stop = text;
	unsigned long long value = 0;

	if( text != NULL )
		value = strtoull( text, &stop, base );
	if( end != NULL )
		*end = (FB_WCHAR *)src + (text == NULL ? 0 : stop - text);
	free( text );
	return value;
}
#endif

/* end of drivers/android/strw_legacy.c */
