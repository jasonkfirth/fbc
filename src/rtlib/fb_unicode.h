/*
 * Project: FreeBASIC runtime library
 * File: fb_unicode.h
 * Purpose: Unicode definitions.
 * Responsibilities: Shared runtime types, ABI declarations and internal contracts.
 * This file intentionally does NOT contain: Platform implementations or compiler parsing.
 */
typedef uint32_t UTF_32;
typedef uint16_t UTF_16;
typedef uint8_t  UTF_8;

#define UTF8_BYTEMASK            0xBF
#define UTF8_BYTEMARK            0x80

#define UTF16_MAX_BMP            ((UTF_32)0x0000FFFF)
#define UTF16_SUR_HIGH_START     ((UTF_32)0xD800)
#define UTF16_SUR_HIGH_END       ((UTF_32)0xDBFF)
#define UTF16_SUR_LOW_START      ((UTF_32)0xDC00)
#define UTF16_SUR_LOW_END        ((UTF_32)0xDFFF)
#define UTF16_HALFSHIFT          10
#define UTF16_HALFBASE           ((UTF_32)0x0010000UL)
#define UTF16_HALFMASK           ((UTF_32)0x3FFUL)

/* Callers provide two or four accessible bytes. Fixed byte copies keep
   unaligned access and little-endian layout independent of the host scalar ABI. */
static __inline__ UTF_16 fb_UTF16FromLE( const unsigned char *src )
{
	unsigned char bytes[2];

	memcpy( bytes, src, sizeof( bytes ) );
	return (UTF_16)((UTF_16)bytes[0] | ((UTF_16)bytes[1] << 8));
}

static __inline__ UTF_32 fb_UTF32FromLE( const unsigned char *src )
{
	unsigned char bytes[4];

	memcpy( bytes, src, sizeof( bytes ) );
	return ((UTF_32)bytes[0]) |
	       ((UTF_32)bytes[1] << 8) |
	       ((UTF_32)bytes[2] << 16) |
	       ((UTF_32)bytes[3] << 24);
}

static __inline__ void fb_UTF16ToLE( unsigned char *dst, UTF_16 c )
{
	const unsigned char bytes[2] = {
	    (unsigned char)(c & 0x00FF),
	    (unsigned char)((c >> 8) & 0x00FF)
	};

	memcpy( dst, bytes, sizeof( bytes ) );
}

static __inline__ void fb_UTF32ToLE( unsigned char *dst, UTF_32 c )
{
	const unsigned char bytes[4] = {
	    (unsigned char)(c & 0x000000FF),
	    (unsigned char)((c >> 8) & 0x000000FF),
	    (unsigned char)((c >> 16) & 0x000000FF),
	    (unsigned char)((c >> 24) & 0x000000FF)
	};

	memcpy( dst, bytes, sizeof( bytes ) );
}

#ifdef DISABLE_WCHAR
#	include <ctype.h>
#	define FB_WINT int
#	define FB_WCHAR char
#	define FB_WCHAR_LITERAL(c) c
#	define FB_WEOF ((FB_WCHAR)EOF)
#	define wcslen(s) strlen(s)
#	define iswlower(c) islower(c)
#	define iswupper(c) isupper(c)
#	define towlower(c) tolower(c)
#	define towupper(c) toupper(c)
#	define wmemcmp(a,b,c) memcmp(a,b,c)
#	define wmemchr(a,b,c) memchr(a,b,c)
#	define mbstowcs __dos_mbstowcs
#	define wcstombs __dos_wcstombs
#	define wcsstr(str, strSearch) strstr(str, strSearch)
#	define wcsncmp(str1, str2, count) strncmp(str1, str2, count)
#	define wcstod   strtod
#	define wcstol   strtol
#	define wcstoll  strtoll
#	define wcstoul  strtoul
#	define wcstoull strtoull
#	define wcschr   strchr
#	define wcscspn  strcspn
	static __inline__ size_t __dos_mbstowcs(FB_WCHAR *wcstr, const char *mbstr, size_t count)
	{
		return memcpy(wcstr,mbstr,count), count;
	}
	static __inline__ size_t __dos_wcstombs(char *mbstr, const FB_WCHAR *wcstr, size_t count)
	{
		return memcpy(mbstr,wcstr,count), count;
	}
	static __inline__ int swprintf(FB_WCHAR *buffer, size_t n, const FB_WCHAR *format, ...)
	{
		int result;
		va_list ap;
		va_start(ap, format);
		/* DOS narrow-wide mode stores one byte per FB_WCHAR. Keep the
		   caller's character bound and report truncation like swprintf(). */
		result = vsnprintf( buffer, n, format, ap );
		va_end(ap);
		if( (result >= 0) && ((size_t)result >= n) )
			return -1;
		return result;
	}
#elif defined HOST_MINGW || defined HOST_CYGWIN
#	include <wchar.h>
#	include <wctype.h>
#	define FB_WINT wint_t
/*
 * GCC and Clang expose the exact native type used for wchar_t. Keep internal
 * C declarations compatible with wide APIs without spelling a C++ keyword.
 */
#	if defined __GNUC__ || defined __clang__
#		define FB_WCHAR __WCHAR_TYPE__
#	else
#		define FB_WCHAR wchar_t
#	endif
#	define FB_WCHAR_LITERAL(c) L ## c
#	if defined HOST_MINGW
#		define FB_WEOF ((FB_WCHAR)WEOF)
#		define swprintf _snwprintf
#		define FB_WSTR_FROM_INT( buffer, num )        _itow( num, buffer, 10 )
#		define FB_WSTR_FROM_UINT( buffer, num )       _ultow( (unsigned int) num, buffer, 10 )
#		define FB_WSTR_FROM_UINT_OCT( buffer, num )   _itow( num, buffer, 8 )
#		define FB_WSTR_FROM_INT64( buffer, num )      _i64tow( num, buffer, 10 )
#		define FB_WSTR_FROM_UINT64( buffer, num )     _ui64tow( num, buffer, 10 )
#		define FB_WSTR_FROM_UINT64_OCT( buffer, num ) _ui64tow( num, buffer, 8 )
#	else
#		define FB_WEOF ((FB_WCHAR)-1)
#	endif
#else
#	define __USE_ISOC99 1
#	define __USE_ISOC95 1
#	include <wchar.h>
#	include <wctype.h>
#	define FB_WINT wint_t
#	define FB_WCHAR wchar_t
#	define FB_WCHAR_LITERAL(c) L ## c
#	define FB_WEOF ((FB_WCHAR)WEOF)
#	if defined(HOST_SOLARIS) || (defined(HOST_ANDROID) && __ANDROID_API__ < 21)
	static __inline__ int fb_numeric_swprintf( FB_WCHAR *buffer, size_t chars, const FB_WCHAR *format, ... )
	{
		char fmt[64];
		char *tmp;
		size_t i;
		int result;
		va_list ap;

		if( (buffer == NULL) || (chars == 0) )
			return -1;

		buffer[0] = FB_WCHAR_LITERAL('\0');

		/*
		   Solaris has a two-argument ABI and Gingerbread returns -1. These runtime
		   call sites only use ASCII numeric formats, so format through
		   vsnprintf() and widen the ASCII result ourselves.
		*/

		for( i = 0; i < sizeof( fmt ) - 1; i++ )
		{
			FB_WCHAR c = format[i];
			if( c == FB_WCHAR_LITERAL('\0') )
				break;
			if( c > 127 )
				return -1;
			fmt[i] = (char)c;
		}

		if( format[i] != FB_WCHAR_LITERAL('\0') )
			return -1;

		fmt[i] = '\0';

		tmp = (char *)malloc( chars );
		if( tmp == NULL )
			return -1;

		va_start( ap, format );
		result = vsnprintf( tmp, chars, fmt, ap );
		va_end( ap );

		if( result >= 0 )
		{
			for( i = 0; (i < chars - 1) && (tmp[i] != '\0'); i++ )
				buffer[i] = (FB_WCHAR)(unsigned char)tmp[i];
			buffer[i] = FB_WCHAR_LITERAL('\0');
		}

		free( tmp );
		return result;
	}
#		define swprintf fb_numeric_swprintf
#	endif
#endif

#ifdef HOST_ANDROID
#ifndef DISABLE_WCHAR
/* API 9 widened wchar_t to 32 bits, but several old bionic conversions
   still interpret the buffer as bytes. Keep the workarounds inside rtlib. */
#if __ANDROID_API__ < 21
size_t fb_AndroidWideToBytes( char *, const FB_WCHAR *, size_t );
double fb_AndroidWideToDouble( const FB_WCHAR *, FB_WCHAR ** );
unsigned long fb_AndroidWideToULong( const FB_WCHAR *, FB_WCHAR **, int );
unsigned long long fb_AndroidWideToULLong( const FB_WCHAR *, FB_WCHAR **, int );
#	define wcstombs fb_AndroidWideToBytes
#	define wcstod fb_AndroidWideToDouble
#	define wcstoul fb_AndroidWideToULong
#	define wcstoull fb_AndroidWideToULLong
#else
/* Early NDKs (before Android 2.3?) declared mbstowcs and wcstombs in <stdlib.h>, but didn't actually provide an
   implementation in libc; however all Android versions have mbsrtowcs and wcsrtombs. */
#	define mbstowcs __android_mbstowcs
#	define wcstombs __android_wcstombs
	static __inline__ size_t __android_mbstowcs(FB_WCHAR *dst, const char *src, size_t count)
	{
		mbstate_t state = { 0 };

		return mbsrtowcs(dst, &src, count, &state);
	}
	static __inline__ size_t __android_wcstombs(char *dst, const FB_WCHAR *src, size_t count)
	{
		mbstate_t state = { 0 };

		return wcsrtombs(dst, &src, count, &state);
	}
#endif
#endif
#endif

#ifdef HOST_XBOX
#include "drivers/xbox/fb_unicode_xbox.h"
#endif

#ifndef FB_WSTR_FROM_INT
#define FB_WSTR_FROM_INT( buffer, num ) \
    swprintf( buffer, sizeof( int ) * 3 + 1, FB_WCHAR_LITERAL("%d"), (int) (num) )
#endif

#ifndef FB_WSTR_FROM_UINT
#define FB_WSTR_FROM_UINT( buffer, num ) \
    swprintf( buffer, sizeof( unsigned int ) * 3 + 1, FB_WCHAR_LITERAL("%u"), (unsigned) (num) )
#endif

#ifndef FB_WSTR_FROM_UINT_OCT
#define FB_WSTR_FROM_UINT_OCT( buffer, num ) \
    swprintf( buffer, sizeof( int ) * 4 + 1, FB_WCHAR_LITERAL("%o"), (unsigned) (num) )
#endif

#ifndef FB_WSTR_FROM_INT64
#define FB_WSTR_FROM_INT64( buffer, num ) \
    swprintf( buffer, sizeof( long long ) * 3 + 1, FB_WCHAR_LITERAL("%lld"), (long long) (num) )
#endif

#ifndef FB_WSTR_FROM_UINT64
#define FB_WSTR_FROM_UINT64( buffer, num ) \
    swprintf( buffer, sizeof( unsigned long long ) * 3 + 1, FB_WCHAR_LITERAL("%llu"), (unsigned long long) (num) )
#endif

#ifndef FB_WSTR_FROM_UINT64_OCT
#define FB_WSTR_FROM_UINT64_OCT( buffer, num ) \
    swprintf( buffer, sizeof( long long ) * 4 + 1, FB_WCHAR_LITERAL("%llo"), (unsigned long long) (num) )
#endif

#ifndef FB_WSTR_FROM_FLOAT
#define FB_WSTR_FROM_FLOAT( buffer, num ) \
    swprintf( buffer, 7+8 + 1, FB_WCHAR_LITERAL("%.7g"), (double) (num) )
#endif

#ifndef FB_WSTR_FROM_DOUBLE
#define FB_WSTR_FROM_DOUBLE( buffer, num ) \
    swprintf( buffer, 16+8 + 1, FB_WCHAR_LITERAL("%.16g"), (double) (num) )
#endif

/* Calculate the number of characters between two pointers. */
static __inline__ ssize_t fb_wstr_CalcDiff( const FB_WCHAR *ini, const FB_WCHAR *end )
{
	return end - ini;
}

static __inline__ FB_WCHAR *fb_wstr_AllocTemp( ssize_t chars )
{
	/* Include the terminator without overflowing signed lengths or the
	   allocation size. Runtime buffers must support pointer differences. */
	if( (chars < 0) ||
	    ((size_t)chars > (size_t)PTRDIFF_MAX / sizeof( FB_WCHAR ) - 1) )
		return NULL;

	return (FB_WCHAR *)malloc( ((size_t)chars + 1) * sizeof( FB_WCHAR ) );
}

static __inline__ void fb_wstr_Del( FB_WCHAR *s )
{
	free( (void *)s );
}

/* Return the length of a WSTRING. */
static __inline__ ssize_t fb_wstr_Len( const FB_WCHAR *s )
{
	/* Packed BASIC fields may begin between native wchar_t boundaries.
	   C library wide-string functions require properly aligned pointers. */
	if( (uintptr_t)s % sizeof( FB_WCHAR ) != 0 ) {
		const unsigned char *p = (const unsigned char *)s;
		ssize_t chars = 0;
		FB_WCHAR value;
		do {
			memcpy( &value, p, sizeof( value ) );
			if( value == 0 ) return chars;
			p += sizeof( value );
			++chars;
		} while( TRUE );
	}
	/* The runtime represents character counts with ssize_t. Its buffers
	   and caller-supplied string lengths must fit that signed range. */
	return (ssize_t)wcslen( s );
}

ssize_t fb_wstr_ConvFromA( FB_WCHAR *dst, ssize_t dst_chars, const char *src );
ssize_t fb_wstr_ConvToA( char *dst, ssize_t dst_chars, const FB_WCHAR *src );

/* Wide classification uses wint_t, whose signedness can differ from FB_WCHAR.
   Native mappings return a character or WEOF, stored in the existing FB_WCHAR
   representation. The narrow configuration uses the int domain of ctype.h. */
static __inline__ int fb_wstr_IsLower( FB_WCHAR c )
{
	return iswlower( (FB_WINT)c );
}

static __inline__ int fb_wstr_IsUpper( FB_WCHAR c )
{
	return iswupper( (FB_WINT)c );
}

static __inline__ FB_WCHAR fb_wstr_ToLower( FB_WCHAR c )
{
	return (FB_WCHAR)towlower( (FB_WINT)c );
}

static __inline__ FB_WCHAR fb_wstr_ToUpper( FB_WCHAR c )
{
	return (FB_WCHAR)towupper( (FB_WINT)c );
}

/* Copy n characters from A to B and terminate with NUL. */
static __inline__ void fb_wstr_Copy( FB_WCHAR *dst, const FB_WCHAR *src, ssize_t chars )
{
	const FB_WCHAR terminator = (FB_WCHAR)FB_WCHAR_LITERAL('\0');

	if( (src != NULL) && (chars > 0) )
		dst = (FB_WCHAR *) FB_MEMCPYX( dst, src, (size_t)chars * sizeof( FB_WCHAR ) );

	/* The destination may be a packed field, so do not dereference it. */
	memcpy( dst, &terminator, sizeof( terminator ) );
}

/* Copy n characters from A to B. */
static __inline__ FB_WCHAR *fb_wstr_Move( FB_WCHAR *dst, const FB_WCHAR *src, ssize_t chars )
{
	if( chars > 0 )
		dst = (FB_WCHAR *) FB_MEMCPYX( dst, src, (size_t)chars * sizeof( FB_WCHAR ) );

	return dst;
}

static __inline__ void fb_wstr_Fill( FB_WCHAR *dst, FB_WCHAR c, ssize_t chars )
{
	ssize_t i;
	for( i = 0; i < chars; i++ )
		*dst++ = c;
	/* add null-term */
	*dst = (FB_WCHAR)FB_WCHAR_LITERAL('\0');
}

/* Skip all characters (c) from the beginning of the string, max 'n' chars. */
static __inline__ const FB_WCHAR *fb_wstr_SkipChar( const FB_WCHAR *s, ssize_t chars, FB_WCHAR c )
{
	const FB_WCHAR *p = s;

	if( s == NULL )
		return NULL;

	while( chars > 0 )
	{
		if( *p != c )
			return p;
		++p;
		--chars;
	}

	return p;
}

/* Skip all characters (c) from the end of the string, max 'n' chars. */
static __inline__ const FB_WCHAR *fb_wstr_SkipCharRev( const FB_WCHAR *s, ssize_t chars, FB_WCHAR c )
{
	const FB_WCHAR *p;

	if( (s == NULL) || (chars <= 0) )
		return s;

	/* fixed-len's are filled with null's as in PB, strip them too */
	p = &s[chars];
	while( chars > 0 )
	{
		--p;
		if( *p != c )
			return ++p;
		--chars;
	}

	return p;
}

static __inline__ const FB_WCHAR *fb_wstr_Instr( const FB_WCHAR *s, const FB_WCHAR *patt )
{
	/*
	   The source is const and INSTR only uses the match position. Keep the
	   result const so it is safe with both historical and const-preserving
	   wcsstr() declarations.
	 */
	return wcsstr( s, patt );
}

static __inline__ size_t fb_wstr_InstrAny( const FB_WCHAR *s, const FB_WCHAR *sset )
{
	return wcscspn( s, sset );
}

static __inline__ int fb_wstr_Compare( const FB_WCHAR *str1, const FB_WCHAR *str2, ssize_t chars )
{
	/* Match the packed path and avoid a library call for an empty range. */
	if( chars <= 0 )
		return 0;

	if( ((uintptr_t)str1 % sizeof( FB_WCHAR ) != 0) ||
	    ((uintptr_t)str2 % sizeof( FB_WCHAR ) != 0) ) {
		const unsigned char *left = (const unsigned char *)str1;
		const unsigned char *right = (const unsigned char *)str2;
		while( chars > 0 ) {
			FB_WCHAR a, b;
			memcpy( &a, left, sizeof( a ) );
			memcpy( &b, right, sizeof( b ) );
			if( a != b ) return (a < b) ? -1 : 1;
			if( a == 0 ) return 0;
			left += sizeof( a );
			right += sizeof( b );
			--chars;
		}
		return 0;
	}
	return wcsncmp( str1, str2, (size_t)chars );
}

/* end of fb_unicode.h */
