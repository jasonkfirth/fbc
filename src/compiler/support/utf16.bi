'' Project: FreeBASIC compiler - wide string literals
'' File: support/utf16.bi
''
'' Split supplementary characters for the literal writers and the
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
private sub hMakeWstrPair _
	( _
		byval ch as uinteger, _
		byref lead as uinteger, _
		byref trail as uinteger _
	)

	const PAYLOAD_BITS = 10
	const PAYLOAD_MASK as uinteger = (1u shl PAYLOAD_BITS) - 1u
	const LEAD_BASE as uinteger = &hD800u
	const TRAIL_BASE as uinteger = &hDC00u

	ch -= FB_UTF16_FIRST_SUPPLEMENTARY
	lead = LEAD_BASE + (ch shr PAYLOAD_BITS)
	trail = TRAIL_BASE + (ch and PAYLOAD_MASK)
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

#endif

'' end of support/utf16.bi
