'' Project: FreeBASIC compiler - wide string literals
'' File: support/utf16.bi
''
'' Join and split supplementary characters for source readers, literal writers and the
'' semantic model. The caller owns the buffer, byte order and length.
'' No escape parsing or text allocation is done here.

#ifndef __FB_UTF16_BI__
#define __FB_UTF16_BI__

const FB_UTF16_UNIT_BYTES = 2
const FB_UTF16_PAIR_UNITS = 2
const FB_UTF16_FIRST_SUPPLEMENTARY as uinteger = &h10000u
const FB_UNICODE_MAX as uinteger = &h10FFFFu

'' Each half holds ten bits of the offset from U+10000. The host
'' escape decoder also uses this arithmetic on raw WCHR values.
const FB_UTF16_PAYLOAD_BITS = 10
const FB_UTF16_LEAD_BASE = &hD800ul
const FB_UTF16_TRAIL_BASE = &hDC00ul
const FB_UTF16_TRAIL_END = &hDFFFul

'' No pair can represent zero. Return it for a malformed pair so the
'' caller can leave the second unit available for ordinary processing.
private function fbUtf16PairScalar( byval lead as ulong, byval trail as ulong ) as ulong
	if( (lead < FB_UTF16_LEAD_BASE) orelse (lead >= FB_UTF16_TRAIL_BASE) ) then return 0
	if( (trail < FB_UTF16_TRAIL_BASE) orelse (trail > FB_UTF16_TRAIL_END) ) then return 0
	return culng( FB_UTF16_FIRST_SUPPLEMENTARY ) + _
	       ((lead - FB_UTF16_LEAD_BASE) shl FB_UTF16_PAYLOAD_BITS) + (trail - FB_UTF16_TRAIL_BASE)
end function

private sub hMakeWstrPair _
	( _
		byval ch as uinteger, _
		byref lead as uinteger, _
		byref trail as uinteger _
	)

	const PAYLOAD_MASK as uinteger = (1u shl FB_UTF16_PAYLOAD_BITS) - 1u

	ch -= FB_UTF16_FIRST_SUPPLEMENTARY
	lead = FB_UTF16_LEAD_BASE + (ch shr FB_UTF16_PAYLOAD_BITS)
	trail = FB_UTF16_TRAIL_BASE + (ch and PAYLOAD_MASK)
end sub

'' Code generation must use the target width, independent of the host.
'' Leave the outputs untouched for characters emitted as a single unit.
private function hSplitWstrSurrogates _
	( _
		byval ch as uinteger, _
		byval wcharsize as integer, _
		byref lead as uinteger, _
		byref trail as uinteger _
	) as integer

	if( wcharsize <> FB_UTF16_UNIT_BYTES ) then return FALSE
	if( (ch < FB_UTF16_FIRST_SUPPLEMENTARY) orelse (ch > FB_UNICODE_MAX) ) then return FALSE
	hMakeWstrPair( ch, lead, trail )
	return TRUE
end function

'' Map a decoded literal character to the units visible to LEN and ASC.
'' Explicit surrogate escapes stay independent. Values outside the Unicode
'' range follow the target's storage width, including the DOS byte ABI.
private function hTargetWstrUnits _
	( _
		byval ch as uinteger, _
		byval unit_bytes as integer, _
		byref first_unit as uinteger, _
		byref second_unit as uinteger _
	) as integer

	if( hSplitWstrSurrogates( ch, unit_bytes, first_unit, second_unit ) ) then
		return FB_UTF16_PAIR_UNITS
	end if
	select case unit_bytes
	case sizeof(ubyte)
		first_unit = cubyte( ch )
	case FB_UTF16_UNIT_BYTES
		first_unit = cushort( ch )
	case else
		first_unit = culng( ch )
	end select
	return 1
end function

#endif

'' end of support/utf16.bi
