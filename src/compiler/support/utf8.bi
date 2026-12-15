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
const FB_UTF8_SUPPLEMENTARY_TRAILS = 3

'' The upper bound on a four-byte lead is set by U+10FFFF. C0 and C1
'' would encode an ASCII character in two bytes.
private function fbUtf8TrailingBytes( byval lead as uinteger ) as integer
	select case lead
	case 0 to FB_UTF8_ASCII_MAX: return 0
	case &hC2 to &hDF: return 1
	case &hE0 to &hEF: return 2
	case &hF0 to &hF4: return FB_UTF8_SUPPLEMENTARY_TRAILS
	end select
	return -1
end function

private function fbUtf8ValidContinuation _
	( byval lead as uinteger, byval value as uinteger, byval isfirst as integer ) as integer

	if( (value < &h80) orelse (value > &hBF) ) then return FALSE
	if( isfirst ) then
		'' Only the first continuation needs a narrower range. Exclude
		'' overlong encodings, surrogate halves and values above U+10FFFF.
		select case lead
		case &hE0: return value >= &hA0
		case &hED: return value <= &h9F
		case &hF0: return value >= &h90
		case &hF4: return value <= &h8F
		end select
	end if
	return TRUE
end function

#endif
'' end of utf8.bi
