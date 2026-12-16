'' Project: FreeBASIC compiler - Unicode source input
'' File: support/source-encoding.bi
'' Decode complete source units and Unicode scalars for the lexer and
'' semantic coordinates. Callers own I/O, error recovery and output storage.
'' No native WSTRING layout is assumed for the source bytes.

#ifndef __SOURCE_ENCODING_BI__
#define __SOURCE_ENCODING_BI__

#include once "support/utf8.bi"
#include once "support/utf16.bi"

private function fbSourceUnitBytes( byval source_format as FBFILE_FORMAT ) as integer
	select case source_format
	case FBFILE_FORMAT_UTF16LE, FBFILE_FORMAT_UTF16BE: return sizeof( ushort )
	case FBFILE_FORMAT_UTF32LE, FBFILE_FORMAT_UTF32BE: return sizeof( ulong )
	case else: return sizeof( ubyte )
	end select
end function

'' Byte positions in a source file need not be naturally aligned. Build
'' the unit in file order and use a value outside Unicode for a short read.
private function fbSourceCodeUnit _
	( _
		byval bytes as const ubyte ptr, _
		byval available as integer, _
		byval source_format as FBFILE_FORMAT _
	) as ulong

	const BITS_PER_BYTE = 8
	var unit_bytes = fbSourceUnitBytes( source_format )
	if( (bytes = NULL) orelse (available < unit_bytes) ) then return &hFFFFFFFFul
	if( unit_bytes = 1 ) then return bytes[0]

	dim as ulong value = 0
	if( (source_format = FBFILE_FORMAT_UTF16BE) orelse (source_format = FBFILE_FORMAT_UTF32BE) ) then
		for i as integer = 0 to unit_bytes - 1
			value = (value shl BITS_PER_BYTE) or bytes[i]
		next
	else
		for i as integer = unit_bytes - 1 to 0 step -1
			value = (value shl BITS_PER_BYTE) or bytes[i]
		next
	end if
	return value
end function

'' Return the number of bytes in one scalar, or zero on malformed or
'' incomplete input. A leading surrogate never owns the next code unit
'' unless it is a valid trail. This keeps delimiters available to the lexer.
private function fbSourceDecode _
	( _
		byval bytes as const ubyte ptr, _
		byval available as integer, _
		byval source_format as FBFILE_FORMAT, _
		byref scalar as ulong _
	) as integer

	'' The byte lexer keeps unmarked input raw. Its coordinate reader
	'' accepts only verified UTF-8 boundaries when projecting edits.
	if( (source_format = FBFILE_FORMAT_UTF8) orelse (source_format = FBFILE_FORMAT_ASCII) ) then
		return fbUtf8Decode( bytes, available, scalar )
	end if

	var unit_bytes = fbSourceUnitBytes( source_format )
	if( (bytes = NULL) orelse (available < unit_bytes) ) then return 0
	var first = fbSourceCodeUnit( bytes, available, source_format )
	if( first > FB_UNICODE_MAX ) then return 0
	if( (first < FB_UTF16_LEAD_BASE) orelse (first > FB_UTF16_TRAIL_END) ) then
		scalar = first
		return unit_bytes
	end if

	if( (unit_bytes <> FB_UTF16_UNIT_BYTES) orelse (first >= FB_UTF16_TRAIL_BASE) ) then return 0
	if( available < FB_UTF16_PAIR_UNITS * unit_bytes ) then return 0
	var trail = fbSourceCodeUnit( bytes + unit_bytes, available - unit_bytes, source_format )
	scalar = fbUtf16PairScalar( first, trail )
	if( scalar = 0 ) then return 0
	return FB_UTF16_PAIR_UNITS * unit_bytes
end function

#endif

'' end of support/source-encoding.bi
