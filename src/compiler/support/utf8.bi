'' Project: FreeBASIC compiler - source and literal decoding
'' File: support/utf8.bi
''
'' Validate UTF-8 byte sequences for the lexer, source coordinates and
'' constant strings. The caller owns the input cursor and decides whether
'' to reject an invalid sequence or preserve its bytes.
'' This file does not read files or convert between character sets.

#ifndef __FB_UTF8_BI__
#define __FB_UTF8_BI__

const FB_UTF8_ASCII_MAX = &h7Ful
'' The six low bits of 10xxxxxx carry the next part of the scalar.
const FB_UTF8_PAYLOAD_BITS = 6
const FB_UTF8_PAYLOAD_MASK = (1ul shl FB_UTF8_PAYLOAD_BITS) - 1ul
const FB_UTF8_TRAIL_MIN = FB_UTF8_ASCII_MAX + 1ul
const FB_UTF8_TRAIL_MAX = FB_UTF8_TRAIL_MIN or FB_UTF8_PAYLOAD_MASK

const FB_UTF8_TWO_BYTE_MIN = &hC2ul
const FB_UTF8_THREE_BYTE_MIN = &hE0ul
const FB_UTF8_SURROGATE_LEAD = &hEDul
const FB_UTF8_FOUR_BYTE_MIN = &hF0ul
const FB_UTF8_FOUR_BYTE_MAX = &hF4ul
const FB_UTF8_MAX_BMP_TRAILS = 2
const FB_UTF8_SUPPLEMENTARY_TRAILS = FB_UTF8_MAX_BMP_TRAILS + 1

'' The upper bound on a four-byte lead is set by U+10FFFF. C0 and C1
'' would encode an ASCII character in two bytes.
private function fbUtf8TrailingBytes( byval lead as uinteger ) as integer
	select case lead
	case 0 to FB_UTF8_ASCII_MAX: return 0
	case FB_UTF8_TWO_BYTE_MIN to FB_UTF8_THREE_BYTE_MIN - 1: return 1
	case FB_UTF8_THREE_BYTE_MIN to FB_UTF8_FOUR_BYTE_MIN - 1: return FB_UTF8_MAX_BMP_TRAILS
	case FB_UTF8_FOUR_BYTE_MIN to FB_UTF8_FOUR_BYTE_MAX: return FB_UTF8_SUPPLEMENTARY_TRAILS
	end select
	return -1
end function

private function fbUtf8ValidContinuation _
	( byval lead as uinteger, byval value as uinteger, byval isfirst as integer ) as integer

	'' At E0 and ED the first continuation selects a half of the
	'' range. At F0 and F4 the boundary is one quarter of the range.
	const BMP_BOUNDARY = &hA0ul
	const SUPPLEMENTARY_BOUNDARY = &h90ul

	if( (value < FB_UTF8_TRAIL_MIN) orelse (value > FB_UTF8_TRAIL_MAX) ) then return FALSE
	if( isfirst ) then
		'' Only the first continuation needs a narrower range. Exclude
		'' overlong encodings, surrogate halves and values above U+10FFFF.
		select case lead
		case FB_UTF8_THREE_BYTE_MIN: return value >= BMP_BOUNDARY
		case FB_UTF8_SURROGATE_LEAD: return value < BMP_BOUNDARY
		case FB_UTF8_FOUR_BYTE_MIN: return value >= SUPPLEMENTARY_BOUNDARY
		case FB_UTF8_FOUR_BYTE_MAX: return value < SUPPLEMENTARY_BOUNDARY
		end select
	end if
	return TRUE
end function

'' Return the byte count only for a complete scalar. A caller folding
'' an escaped string may need the raw lead byte when this returns zero.
private function fbUtf8Decode _
	( _
		byval bytes as const ubyte ptr, _
		byval available as integer, _
		byref codepoint as ulong _
	) as integer

	if( (bytes = NULL) orelse (available <= 0) ) then return 0
	dim as ulong lead = bytes[0]
	if( lead <= FB_UTF8_ASCII_MAX ) then
		codepoint = lead
		return 1
	end if

	dim as integer trailing = fbUtf8TrailingBytes( lead )
	if( (trailing < 0) orelse (trailing >= available) ) then return 0

	'' Each additional continuation takes one more bit from the lead
	'' byte's payload, leaving five, four or three bits respectively.
	dim as ulong value = lead and (FB_UTF8_PAYLOAD_MASK shr trailing)
	for i as integer = 1 to trailing
		dim as ulong b = bytes[i]
		if( fbUtf8ValidContinuation( lead, b, i = 1 ) = FALSE ) then return 0
		value = (value shl FB_UTF8_PAYLOAD_BITS) or (b and FB_UTF8_PAYLOAD_MASK)
	next
	codepoint = value
	return trailing + 1
end function

#endif
'' end of utf8.bi
