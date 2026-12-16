'' Project: FreeBASIC compiler - compiler character buffers and literal encoding
'' -----------------------------------------
''
'' File: support/strings/hlp-str.bas
''
'' Purpose:
''
''     Convert, escape, unescape, and split compiler byte and wide text.
''
'' Responsibilities:
''
''     - manage compiler-owned byte and wide character text
''     - provide explicit conversion, escaping, and buffer operations
''
'' This file intentionally does NOT contain:
''
''     - the language-level STRING, ZSTRING, or WSTRING runtime ABI
''

'' string helpers
''
'' Ownership: Conversion helpers write into caller-owned DSTRING buffers.
'' Local temporary buffers are released before the helper returns.


#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "support/strings/dstr.bi"
#include once "support/utf16.bi"
#include once "crt/string.bi"

#if sizeof(wstring) = 4
	type WSTRING_CHAR as ulong
#elseif sizeof(wstring) = 2
	type WSTRING_CHAR as ushort
#else
	type WSTRING_CHAR as ubyte
#endif

'':::::
'' src may refer to part of the buffer being replaced. Finish the
'' conversion before releasing that buffer, including on a self-append.
#macro hAssignText( dst, src, chartype )
	if( dst = NULL ) then
		exit sub
	end if

	dim as integer chars = 0
	if( src <> NULL ) then
		chars = len( *src )
	end if
	dim as chartype ptr replacement = NULL
	if( chars > 0 ) then
		replacement = xallocate( xcheckedMultiply( xcheckedAdd( chars, 1 ), sizeof( chartype ) ) )
		*replacement = *src
	end if
	if( *dst <> NULL ) then
		deallocate( *dst )
	end if
	*dst = replacement
#endmacro

#macro hAppendText( dst, src, chartype )
	if( (dst = NULL) orelse (src = NULL) ) then
		exit sub
	end if
	var chars = len( *src )
	if( chars = 0 ) then
		exit sub
	end if

	dim as integer prefix = 0
	if( *dst <> NULL ) then
		prefix = len( **dst )
	end if
	var total = xcheckedAdd( prefix, chars )
	dim as chartype ptr replacement = xallocate( xcheckedMultiply( xcheckedAdd( total, 1 ), sizeof( chartype ) ) )
	if( prefix > 0 ) then
		memcpy( replacement, *dst, cuint( prefix ) * sizeof( chartype ) )
	end if
	*(replacement + prefix) = *src
	if( *dst <> NULL ) then
		deallocate( *dst )
	end if
	*dst = replacement
#endmacro

'':::::
sub ZstrAssign _
	( _
		byval dst as zstring ptr ptr, _
		byval src as const zstring ptr _
	)

	hAssignText( dst, src, zstring )

end sub

'':::::
sub ZstrAssignW _
	( _
		byval dst as zstring ptr ptr, _
		byval src as wstring ptr _
	)

	hAssignText( dst, src, zstring )

end sub

'':::::
sub ZstrConcatAssign _
	( _
		byval dst as zstring ptr ptr, _
		byval src as zstring ptr _
	)

	hAppendText( dst, src, zstring )

end sub

'':::::
sub ZstrConcatAssignW _
	( _
		byval dst as zstring ptr ptr, _
		byval src as wstring ptr _
	)

	hAppendText( dst, src, zstring )

end sub


'':::::
sub WstrAssign _
	( _
		byval dst as wstring ptr ptr, _
		byval src as wstring ptr _
	)

	hAssignText( dst, src, wstring )

end sub

'':::::
sub WstrAssignA _
	( _
		byval dst as wstring ptr ptr, _
		byval src as zstring ptr _
	)

	hAssignText( dst, src, wstring )

end sub

'':::::
sub WstrConcatAssign _
	( _
		byval dst as wstring ptr ptr, _
		byval src as wstring ptr _
	)

	hAppendText( dst, src, wstring )

end sub

'':::::
sub WstrConcatAssignW _
	( _
		byval dst as wstring ptr ptr, _
		byval src as zstring ptr _
	)

	hAppendText( dst, src, wstring )

end sub

'':::::
function ZstrDup _
	( _
		byval s as const zstring ptr _
	) as zstring ptr

	dim as integer chars = 0
	if( s <> NULL ) then
		chars = len( *s )
	end if
	dim as zstring ptr dst = xallocate( xcheckedMultiply( xcheckedAdd( chars, 1 ), sizeof( zstring ) ) )
	if( chars > 0 ) then
		*dst = *s
	else
		(*dst)[0] = CHAR_NULL
	end if
	return dst
end function

'':::::
sub ZstrFree( byref p as zstring ptr )
	if( p <> NULL ) then
		deallocate( p )
		p = NULL
	end if
end sub

'':::::
sub WstrFree( byref p as wstring ptr )
	if( p <> NULL ) then
		deallocate( p )
		p = NULL
	end if
end sub

'':::::
function WstrDup _
	( _
		byval s as wstring ptr _
	) as wstring ptr

	dim as integer chars = 0
	if( s <> NULL ) then
		chars = len( *s )
	end if
	dim as wstring ptr dst = xallocate( xcheckedMultiply( xcheckedAdd( chars, 1 ), sizeof( wstring ) ) )
	if( chars > 0 ) then
		*dst = *s
	else
		(*dst)[0] = CHAR_NULL
	end if
	return dst
end function

'':::::
function hReplace _
	( _
		byval orgtext as const zstring ptr, _
		byval oldtext as const zstring ptr, _
		byval newtext as const zstring ptr _
	) as string static

	dim as integer oldlen, newlen, p
	static as string text, remtext

	oldlen = len( *oldtext )
	newlen = len( *newtext )

	text = *orgtext
	p = 0
	do
		p = instr( p+1, text, *oldtext )
		if( p = 0 ) then
			exit do
		end if

		remtext = mid( text, p + oldlen )
		text = left( text, p-1 )
		text += *newtext
		text += remtext
		p += newlen-1
	loop

	function = text

end function

'':::::
function hReplaceW _
	( _
		byval orgtext as wstring ptr, _
		byval oldtext as wstring ptr, _
		byval newtext as wstring ptr, _
		byval orglen as integer _
	) as wstring ptr static

	dim as integer oldlen, newlen, inputlen
	dim as integer sourcepos, destpos, matched, i
	dim as longint replacements, resultlen
	dim as WSTRING_CHAR ptr sourcechars, oldchars, orgchars, newchars, textchars
	static as DWSTRING text, source

	if( orgtext = NULL ) then
		DWstrAssign( text, NULL )
		function = text.data
		exit function
	end if

	'' Keep the input separate in case it aliases the previous result.
	inputlen = orglen
	if( inputlen < 0 ) then
		inputlen = len( *orgtext )
	end if
	orgchars = cast( WSTRING_CHAR ptr, orgtext )
	DWstrAllocate( source, inputlen )
	sourcechars = cast( WSTRING_CHAR ptr, source.data )
	if( inputlen > 0 ) then
		for i = 0 to inputlen - 1
			sourcechars[i] = orgchars[i]
		next
	end if
	if( sourcechars <> NULL ) then
		sourcechars[inputlen] = 0
	end if
	source.len = inputlen
	orgtext = source.data

	if( (oldtext = NULL) orelse (newtext = NULL) ) then
		DWstrAssign( text, orgtext )
		function = text.data
		exit function
	end if

	oldlen = len( *oldtext )
	if( oldlen = 0 ) then
		DWstrAssign( text, orgtext )
		function = text.data
		exit function
	end if

	sourcechars = cast( WSTRING_CHAR ptr, orgtext )
	oldchars = cast( WSTRING_CHAR ptr, oldtext )
	newchars = cast( WSTRING_CHAR ptr, newtext )

	newlen = len( *newtext )
	inputlen = source.len

	'' Instr() calls wcslen() for each search, which is expensive while nested
	'' macros are being loaded. Scan the source by wchar index instead.
	sourcepos = 0
	replacements = 0
	do while( sourcepos <= inputlen - oldlen )
		matched = TRUE
		for i = 0 to oldlen - 1
			if( sourcechars[sourcepos + i] <> oldchars[i] ) then
				matched = FALSE
				exit for
			end if
		next

		if( matched ) then
			replacements += 1
			sourcepos += oldlen
		else
			sourcepos += 1
		end if
	loop

	resultlen = cast( longint, inputlen ) + _
	            replacements * (cast( longint, newlen ) - oldlen)
	if( (resultlen < 0) orelse (resultlen > &h7FFFFFFF) ) then
		error( 4 )
	end if

	DWstrAllocate( text, cast( integer, resultlen ) )
	textchars = cast( WSTRING_CHAR ptr, text.data )

	'' Copy untouched source ranges and replacement text into the final buffer.
	sourcepos = 0
	destpos = 0
	do while( sourcepos < inputlen )
		matched = FALSE
		if( sourcepos <= inputlen - oldlen ) then
			matched = TRUE
			for i = 0 to oldlen - 1
				if( sourcechars[sourcepos + i] <> oldchars[i] ) then
					matched = FALSE
					exit for
				end if
			next
		end if

		if( matched ) then
			if( newlen > 0 ) then
				for i = 0 to newlen - 1
					textchars[destpos] = newchars[i]
					destpos += 1
				next
			end if

			sourcepos += oldlen
		else
			textchars[destpos] = sourcechars[sourcepos]
			sourcepos += 1
			destpos += 1
		end if
	loop

	assert( destpos = cast( integer, resultlen ) )
	if( textchars <> NULL ) then
		textchars[destpos] = 0
	end if
	text.len = destpos

	function = text.data

end function

'':::::
function hReplaceChar _
	( _
		byval orgtext as zstring ptr, _
		byval oldchar as integer, _
		byval newchar as integer _
	) as zstring ptr

	if( orgtext = NULL ) then return NULL
	for i as integer = 0 to len( *orgtext ) - 1
		if( orgtext[i] = oldchar ) then
			orgtext[i] = cubyte( newchar )
		end if
	next

	return orgtext

end function

'' Internal escapes store either a count followed by octal digits, or
'' a u/U tag followed by four or eight hexadecimal digits.
const BITS_PER_BYTE = 8
const BYTE_MASK = &hFF
const OCTAL_MASK = &o7
const BINARY_RADIX = 2
const OCTAL_RADIX = 8
const DECIMAL_RADIX = 10
const HEX_RADIX = 16
const OCTAL_BYTE_DIGITS = 3
const OCTAL_WCHAR_DIGITS = 11  '' up to 32 bits from compile-time WCHR()
const OCTAL_DIGIT_BITS = 3
const HEX_DIGIT_BITS = 4
const UNICODE_SHORT_DIGITS = 4
const UNICODE_LONG_DIGITS = 8

private function hRemapChar _
	( _
		byval char as integer _
	) as integer static

	select case as const char
	case asc( "r" )
		function = CHAR_CR

	case asc( "l" ), asc( "n" )
		function = CHAR_LF

	case asc( "t" )
		function = CHAR_TAB

	case asc( "b" )
		function = CHAR_BKSPC

	case asc( "a" )
		function = CHAR_BELL

	case asc( "f" )
		function = CHAR_FORMFEED

	case asc( "v" )
		function = CHAR_VTAB

	case else
		function = char
	end select

end function

'':::::
private function hHexChar( byval value as integer ) as ubyte
	value and= &hF
	if( value < DECIMAL_RADIX ) then
		return cubyte( CHAR_0 + value )
	end if
	return cubyte( CHAR_AUPP + value - DECIMAL_RADIX )
end function

private function hEscapeDigit( byval ch as integer ) as integer
	select case ch
	case CHAR_0 to CHAR_9
		return ch - CHAR_0
	case CHAR_ALOW to CHAR_FLOW
		return ch - CHAR_ALOW + DECIMAL_RADIX
	case CHAR_AUPP to CHAR_FUPP
		return ch - CHAR_AUPP + DECIMAL_RADIX
	end select
	return -1
end function

'' The character width changes the pointer stride. Keep the narrow and
'' wide scanners on the same escape format without casting their cursors.
'' The caller has already written FB_INTSCAPECHAR and consumed the letter.
#macro hReEscapeUnicode( marker, source, source_end, dest, decoded_length, warning_msg )
	scope
		const DIGITS_PER_BYTE = 2
		dim as integer hex_digits, count, digit
		dim as ulong codepoint

		hex_digits = iif( marker = CHAR_ULOW, UNICODE_SHORT_DIGITS, UNICODE_LONG_DIGITS )
		count = 0
		codepoint = 0

		'' Validate the entire escape before writing any of its digits.
		'' A truncated \U may have less space than a complete \u escape.
		while( (count < hex_digits) andalso (source + count < source_end) )
			digit = hEscapeDigit( source[count] )
			if( digit < 0 ) then exit while
			codepoint = (codepoint shl HEX_DIGIT_BITS) or culng( digit )
			count += 1
		wend

		if( count <> hex_digits ) then
			warning_msg = FB_WARNINGMSG_INVALIDUNICODESEQUENCE
			'' Discard the pending escape marker. The first non-digit is
			'' still available to the outer scanner for error recovery.
			dest -= 1
		else
			if( marker = CHAR_ULOW ) then
				'' Preserve the spelling of a written four-digit escape.
				*dest = CHAR_ULOW
				dest += 1
				for offset as integer = 0 to hex_digits - 1
					dest[offset] = source[offset]
				next
			else
				'' Use the short internal form for values in the BMP.
				if( codepoint <= &hFFFFul ) then hex_digits = UNICODE_SHORT_DIGITS
				*dest = iif( hex_digits = UNICODE_SHORT_DIGITS, CHAR_ULOW, CHAR_UUPP )
				dest += 1
				for offset as integer = hex_digits - 1 to 0 step -1
					dest[offset] = hHexChar( codepoint and &hFul )
					codepoint shr= HEX_DIGIT_BITS
				next
			end if
			dest += hex_digits
			decoded_length += hex_digits \ DIGITS_PER_BYTE
		end if
		source += count
	end scope
#endmacro

'' Return the number of source units occupied by one internal character.
'' A truncated escape returns zero with the available prefix in ch. The
'' assembly and string builders stop at that point. hReadWstrChar retains
'' its partial-value recovery and advances the caller to the end.
private function hDecodeWstrChar _
	( _
		byval src as const wstring ptr, _
		byval src_end as const wstring ptr, _
		byref ch as uinteger _
	) as integer

	ch = 0
	if( src = NULL ) then return 0
	if( src >= src_end ) then return 0
	ch = (*src)[0]
	if( ch <> FB_INTSCAPECHAR ) then
		#if sizeof( wstring ) = FB_UTF16_UNIT_BYTES
			'' A supplementary source character occupies two raw host
			'' units. Explicit escapes and WCHR operands instead start
			'' with FB_INTSCAPECHAR and must remain separate values.
			if( (ch >= FB_UTF16_LEAD_BASE) andalso (ch < FB_UTF16_TRAIL_BASE) andalso _
			    (src + 1 < src_end) ) then
				var scalar = fbUtf16PairScalar( culng( ch ), culng( (*src)[1] ) )
				if( scalar <> 0 ) then
					ch = scalar
					return FB_UTF16_PAIR_UNITS
				end if
			end if
		#endif
		return 1
	end if
	if( src + 1 >= src_end ) then return 0

	ch = (*src)[1]
	dim as integer digits, shift_bits
	select case ch
	case 1 to OCTAL_WCHAR_DIGITS
		digits = cint( ch )
		shift_bits = OCTAL_DIGIT_BITS
	case CHAR_ULOW
		digits = UNICODE_SHORT_DIGITS
		shift_bits = HEX_DIGIT_BITS
	case CHAR_UUPP
		digits = UNICODE_LONG_DIGITS
		shift_bits = HEX_DIGIT_BITS
	case else
		ch = cuint( hRemapChar( cint( ch ) ) )
		return 2
	end select

	ch = 0
	const PREFIX_UNITS = 2  '' escape marker and count or tag
	dim as integer available = src_end - src
	for i as integer = PREFIX_UNITS to PREFIX_UNITS + digits - 1
		if( i >= available ) then return 0
		var digit = hEscapeDigit( (*src)[i] )
		if( (digit < 0) orelse (digit >= (1 shl shift_bits)) ) then return 0
		ch = (ch shl shift_bits) or cuint( digit )
	next
	return PREFIX_UNITS + digits
end function

'':::::
'' GAS expects octal bytes in memory order. Raw control bytes require
'' three digits so a following digit cannot extend the escape. Each wide
'' byte is followed by a backslash or the end of the string.
private sub hWriteOctalByte( byref dst as zstring ptr, byval value as ubyte, byval pad as integer )
	if( pad orelse (value >= OCTAL_RADIX * OCTAL_RADIX) ) then
		*dst = cubyte( CHAR_0 + (value shr (2 * OCTAL_DIGIT_BITS)) )
		dst += 1
	end if
	if( pad orelse (value >= OCTAL_RADIX) ) then
		*dst = cubyte( CHAR_0 + ((value shr OCTAL_DIGIT_BITS) and OCTAL_MASK) )
		dst += 1
	end if
	*dst = cubyte( CHAR_0 + (value and OCTAL_MASK) )
	dst += 1
end sub

private sub hWriteWcharOctal( byval char as uinteger, byref dst as zstring ptr, byval wcharlen as integer )
	for i as integer = 0 to wcharlen - 1
		var offset = i
		if( fbIsHostBigEndian( ) ) then
			offset = wcharlen - 1 - i
		end if
		*dst = CHAR_RSLASH
		dst += 1
		hWriteOctalByte( dst, cubyte( char shr (offset * BITS_PER_BYTE) ), FALSE )
	next
end sub

'':::::
private function hIsEscapeCode( byval ch as uinteger ) as integer
	select case as const ch
	case asc( "r" ), asc( "l" ), asc( "n" ), asc( "t" ), _
	     asc( "b" ), asc( "a" ), asc( "f" ), asc( "v" ), _
	     CHAR_QUOTE, CHAR_0 to CHAR_9, CHAR_AMP, _
	     CHAR_ULOW, CHAR_UUPP, CHAR_RSLASH
		return TRUE
	end select
	return FALSE
end function

'' Look ahead only from a nonzero character. Skipping two units for an
'' unrecognized pair used to carry the scan beyond the string terminator.
function hHasEscape( byval text as zstring ptr ) as integer
	if( text = NULL ) then return FALSE
	dim as integer i = 0
	while( (*text)[i] <> CHAR_NULL )
		if( (*text)[i] = CHAR_RSLASH ) then
			if( hIsEscapeCode( (*text)[i + 1] ) ) then return TRUE
		end if
		i += 1
	wend
	return FALSE
end function

function hHasEscapeW( byval text as wstring ptr ) as integer
	if( text = NULL ) then return FALSE
	dim as integer i = 0
	while( (*text)[i] <> CHAR_NULL )
		if( (*text)[i] = CHAR_RSLASH ) then
			if( hIsEscapeCode( (*text)[i + 1] ) ) then return TRUE
		end if
		i += 1
	wend
	return FALSE
end function

'':::::
'' Re-escaping is a state machine; its branches are ordered by escape syntax.
''
'' The source grammar limits numeric escapes to a byte or a 16-bit
'' word, even where the compiler uses a 32-bit host WSTRING. Unicode
'' escapes have their own length and validation rules.
const DECIMAL_BYTE_DIGITS = 3
const DECIMAL_WORD_DIGITS = 5
const WORD_BITS = 16
const WORD_MASK = &hFFFF
const ESCAPE_EXPANSION = 2  '' \9 becomes marker, count and two octal digits

#macro hReEscapeText( unit, bits, decimal_digits, max_value, iswide )
	if( text = NULL ) then
		return NULL
	end if
	dim as integer lgt = len( *text )
	if( lgt = 0 ) then return text

	#if iswide
		DWstrAllocate( res, xcheckedMultiply( lgt, ESCAPE_EXPANSION ) )
	#else
		DZstrAllocate( res, xcheckedMultiply( lgt, ESCAPE_EXPANSION ) )
	#endif
	dim as const unit ptr src = cast( const unit ptr, text )
	dim as const unit ptr src_end = src + lgt
	dim as unit ptr dst = cast( unit ptr, res.data )
	while( src < src_end )
		dim as integer char = *src
		src += 1
		if( char = CHAR_RSLASH ) then
			if( src >= src_end ) then exit while
			*dst = FB_INTSCAPECHAR
			dst += 1

			char = *src
			src += 1
			dim as integer radix = 0, digits = 0, value = 0
			select case char
			case CHAR_0 to CHAR_9
				radix = DECIMAL_RADIX
				digits = decimal_digits - 1
				value = char - CHAR_0
			case CHAR_AMP, CHAR_XUPP, CHAR_XLOW
				if( src >= src_end ) then exit while
				if( char = CHAR_AMP ) then
					char = *src
					src += 1
				else
					'' \x and \X are aliases for \&H.
					char = CHAR_HUPP
				end if
				select case char
				case CHAR_HUPP, CHAR_HLOW
					radix = HEX_RADIX
					digits = bits \ HEX_DIGIT_BITS
				case CHAR_OUPP, CHAR_OLOW
					radix = OCTAL_RADIX
					digits = (bits + OCTAL_DIGIT_BITS - 1) \ OCTAL_DIGIT_BITS
				case CHAR_BUPP, CHAR_BLOW
					radix = BINARY_RADIX
					digits = bits
				end select
			#if not iswide
			case CHAR_ALOW
				'' GAS does not support \a.
				radix = OCTAL_RADIX
				value = CHAR_BELL
			#endif
			case CHAR_ULOW, CHAR_UUPP
				#if not iswide
					isunicode = TRUE
				#endif
				hReEscapeUnicode( char, src, src_end, dst, textlen, wrnmsg )
				continue while
			end select

			if( radix <> 0 ) then
				while( (digits > 0) andalso (src < src_end) )
					var digit = hEscapeDigit( *src )
					if( (digit < 0) orelse (digit >= radix) ) then exit while
					value = value * radix + digit
					src += 1
					digits -= 1
				wend
				if( value > max_value ) then
					errReportWarn( FB_WARNINGMSG_NUMBERTOOBIG )
					value = max_value
				end if

				'' Prefix the octal digits with their exact count so
				'' adjacent text starting with a digit stays separate.
				digits = 1
				var remaining = value
				while( remaining > OCTAL_MASK )
					remaining shr= OCTAL_DIGIT_BITS
					digits += 1
				wend
				*dst = cast( unit, digits )
				for i as integer = digits to 1 step -1
					dst[i] = cast( unit, CHAR_0 + (value and OCTAL_MASK) )
					value shr= OCTAL_DIGIT_BITS
				next
				dst += digits + 1
				textlen += 1
				continue while
			end if
		end if
		*dst = cast( unit, char )
		dst += 1
		textlen += 1
	wend
	*dst = CHAR_NULL
	return res.data
#endmacro

function hReEscape _
	( _
		byval text as zstring ptr, _
		byref textlen as integer, _
		byref isunicode as integer, _
		byref wrnmsg as FB_WARNINGMSG _
	) as zstring ptr

	static as DZSTRING res
	textlen = 0
	isunicode = FALSE
	hReEscapeText( ubyte, BITS_PER_BYTE, DECIMAL_BYTE_DIGITS, BYTE_MASK, FALSE )
end function

function hReEscapeW _
	( _
		byval text as wstring ptr, _
		byref textlen as integer, _
		byref wrnmsg as FB_WARNINGMSG _
	) as wstring ptr

	static as DWSTRING res
	textlen = 0
	hReEscapeText( WSTRING_CHAR, WORD_BITS, DECIMAL_WORD_DIGITS, WORD_MASK, TRUE )
end function

function hEscape _
	( _
		byval text as const zstring ptr, _
		byval maxlen as integer _
	) as const zstring ptr

	static as DZSTRING res
	dim as integer octlen, lgt, n
	dim as ubyte c
	dim as const zstring ptr src, src_end
	dim as zstring ptr dst

	'' convert the internal escape sequences to GAS format

	octlen = 0
	n = 0

	if( text = NULL ) then return NULL
	lgt = len( *text )
	if( lgt = 0 ) then
		return text
	end if

	DZstrAllocate( res, xcheckedMultiply( lgt, 1 + OCTAL_BYTE_DIGITS ) )

	src = text
	dst = res.data

	src_end = src + lgt
	do while( src < src_end )
		c = *src
		src += 1

		dim as integer rawbyte = FALSE
		select case c
		case CHAR_RSLASH, CHAR_QUOTE
			*dst = CHAR_RSLASH
			dst += 1

		case FB_INTSCAPECHAR
			*dst = CHAR_RSLASH
			dst += 1

			if( src >= src_end ) then exit do
			c = *src
			src += 1

			'' Octal escape with a digit count
			if( c >= 1 andalso c <= OCTAL_BYTE_DIGITS ) then
				octlen = c
				if( src >= src_end ) then exit do
				c = *src
				src += 1
			end if

		case 0 to FB_INTSCAPECHAR - 1, FB_INTSCAPECHAR + 1 to 31, 128 to 255
			*dst = CHAR_RSLASH
			dst += 1
			rawbyte = TRUE
		end select

		if( rawbyte ) then
			hWriteOctalByte( dst, c, TRUE )
		else
			*dst = c
			dst += 1
		end if

		n += 1
		if( (maxlen > 0) andalso (n >= maxlen) ) then exit do

		'' End the octal escape before a following digit.
		if( octlen > 0 ) then
			octlen -= 1
			if( octlen = 0 ) then
				dst[0] = CHAR_QUOTE
				dst[1] = CHAR_QUOTE
				dst += 2
			end if
		end if
	loop

	'' null-term
	*dst = 0

	return res.data

end function

'':::::
function hEscapeW _
	( _
		byval text as const wstring ptr, _
		byval maxlen as integer _
	) as zstring ptr static

	static as DZSTRING res
	dim as uinteger char
	dim as integer lgt, wcharlen, n
	dim as const wstring ptr src, src_end
	dim as zstring ptr dst

	'' convert the internal escape sequences to GAS format

	if( text = NULL ) then return NULL
	wcharlen = fbGetTargetWcharSize( )
	select case wcharlen
	case sizeof(ubyte), FB_UTF16_UNIT_BYTES, sizeof(ulong)
	case else
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return NULL
	end select
	n = 0

	lgt = len( *text )
	if( lgt = 0 ) then
		return NULL
	end if

	'' UTF-16 can emit two WCHAR units for one host UTF-32 element. Each byte
	'' needs at most a backslash and three octal digits. Keep space for both
	'' units, the terminator and the dynamic buffer's allocation rounding.
	dim as integer bytes_per_character
	bytes_per_character = (1 + OCTAL_BYTE_DIGITS) * wcharlen
	if( wcharlen = FB_UTF16_UNIT_BYTES ) then bytes_per_character *= FB_UTF16_PAIR_UNITS
	const MAX_LITERAL_BYTES = &h7FFFFFFF  '' Keep the 32-bit string length limit on all hosts.
	const ALLOCATION_MARGIN = 32  '' terminator plus dynamic string alignment
	if( lgt > (MAX_LITERAL_BYTES - ALLOCATION_MARGIN) \ bytes_per_character ) then
		errReportEx( FB_ERRMSG_INTERNAL, "wide assembly literal allocation exceeds the compiler limit" )
		return NULL
	end if
	DZstrAllocate( res, lgt * bytes_per_character )
	if( res.data = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, "wide assembly literal allocation failed" )
		return NULL
	end if

	src = text
	dst = res.data

	src_end = src + lgt
	do while( src < src_end )
		dim as integer consumed
		consumed = hDecodeWstrChar( src, src_end, char )
		if( consumed = 0 ) then exit do
		src += consumed

		'' convert every char to octal form as GAS can't
		'' handle unicode literal strings
		dim as uinteger lead, trail
		if( hSplitWstrSurrogates( char, wcharlen, lead, trail ) ) then
			hWriteWcharOctal( lead, dst, wcharlen )
			'' The output limit counts target code units, not input scalars.
			'' A short fixed buffer may only have room for the first half.
			n += 1
			if( (maxlen > 0) andalso (n >= maxlen) ) then exit do
			hWriteWcharOctal( trail, dst, wcharlen )
		else
			hWriteWcharOctal( char, dst, wcharlen )
		end if

		n += 1
		if( (maxlen > 0) andalso (n >= maxlen) ) then exit do

	loop

	'' null=term
	*dst = 0

	return res.data

end function

'':::::
function hUnescape _
	( _
		byval text as zstring ptr, _
		byref textlen as integer _
	) as zstring ptr static

	static as DZSTRING res
	dim as integer char, lgt, i
	dim as zstring ptr src, dst, src_end

	textlen = 0

	lgt = len( *text )
	if( lgt = 0 ) then
		return text
	end if

	DZstrAllocate( res, lgt )

	src = text
	dst = res.data

	src_end = src + lgt
	do while( src < src_end )
		char = *src
		src += 1

		if( char = FB_INTSCAPECHAR ) then

			if( src >= src_end ) then exit do
			char = *src
			src += 1

			'' The count belongs to the marker, not to the source buffer.
			if( (char >= 1) andalso (char <= OCTAL_BYTE_DIGITS) ) then
				i = char
				if( i > src_end - src ) then exit do
				char = 0
				do while( i > 0 )
					char = (char shl OCTAL_DIGIT_BITS) + (src[0] - CHAR_0)
					src += 1
					i -= 1
				loop

			else
				'' remap char
				char = hRemapChar( char )

				'' note: zstring's won't contain \u seqs
			end if

		end if

		*dst = cubyte( char )
		dst += 1

	loop

	'' null-term
	*dst = 0

	textlen = (cast(integer, dst) - cast(integer, res.data))
	return res.data

end function

'':::::
function hUnescapeW _
	( _
		byval text as const wstring ptr, _
		byref textlen as integer _
	) as wstring ptr static

	static as DWSTRING res
	static as wstring * 1 empty_result
	dim as uinteger char
	dim as integer lgt
	dim as const wstring ptr src, src_end
	dim as wstring ptr dst

	textlen = 0

	lgt = 0
	if( text <> NULL ) then lgt = len( *text )
	if( lgt = 0 ) then
		'' Keep mutable scratch results separate from read-only input.
		'' An empty decode must not reallocate a previous nonempty result.
		empty_result[0] = 0
		return @empty_result
	end if

	DWstrAllocate( res, lgt )

	src = text
	dst = res.data

	src_end = src + lgt
	do while( src < src_end )
		dim as integer consumed
		consumed = hDecodeWstrChar( src, src_end, char )
		if( consumed = 0 ) then exit do
		src += consumed

		#if sizeof( wstring ) = FB_UTF16_UNIT_BYTES
			'' Raw WCHR escape values may exceed the Unicode range.
			'' Preserve the host decoder's truncation for those values.
			if( char >= FB_UTF16_FIRST_SUPPLEMENTARY ) then
				dim as uinteger lead, trail
				hMakeWstrPair( char, lead, trail )
				dst[0] = cushort( lead )
				dst[1] = cushort( trail )
				dst += FB_UTF16_PAIR_UNITS
				continue do
			end if
		#endif
		*dst = cast( WSTRING_CHAR, char )
		dst += 1

	loop

	'' null-term
	*dst = 0

	textlen = (cast(integer, dst) - cast(integer, res.data)) \ sizeof(wstring)
	return res.data

end function

'' The sidecar and C emitter share this internal-escape decoder. Host
'' HUNESCAPEW units can merge distinct spellings into the same surrogate
'' sequence, so they cannot establish the target's actual literal prefix.
'' The cursor is advanced by reference. Keep the pointer itself non-const here:
'' generated C cannot safely pass a T ** cursor to a const T ** parameter, and
'' recent GCC versions reject that mismatch while compiling bootstrap sources.
function hReadWstrChar _
	( _
		byref src as wstring ptr, _
		byval src_end as const wstring ptr _
	) as uinteger

	dim as uinteger ch
	dim as integer consumed = hDecodeWstrChar( src, src_end, ch )
	if( consumed > 0 ) then
		src += consumed
	elseif( (src <> NULL) andalso (src < src_end) ) then
		src += src_end - src
	end if
	return ch
end function

'' Return the number of wchar code units needed by an internally escaped
'' WSTRING literal on the selected target. This is distinct from the host
'' compiler's LEN() whenever a cross compiler bridges UTF-16 and UTF-32.
function hGetTargetWstrLength _
	( _
		byval text as const wstring ptr _
	) as integer

	'' Count the same internal characters that the emitters read. Going
	'' through a host WSTRING would collapse two explicit surrogate escapes
	'' and a single supplementary scalar into identical UTF-16 storage.
	if( text = NULL ) then return 0
	dim as const wstring ptr src = text, src_end = text + len( *text )
	dim as integer units = 0
	var wcharlen = fbGetTargetWcharSize( )
	while( src < src_end )
		dim as uinteger ch
		var consumed = hDecodeWstrChar( src, src_end, ch )
		if( consumed = 0 ) then exit while
		src += consumed
		if( (wcharlen = FB_UTF16_UNIT_BYTES) andalso _
		    (ch >= FB_UTF16_FIRST_SUPPLEMENTARY) andalso (ch <= FB_UNICODE_MAX) ) then
			units += FB_UTF16_PAIR_UNITS
		else
			units += 1
		end if
	wend
	return units
end function

function hCharNeedsEscaping _
	( _
		byval ch as integer, _
		byval quotechar as integer _
	) as integer

	'' Any special char, backslashes and single/double quotes (depending on
	'' context) must be escaped. Also any high (i.e. non-ASCII) codepage or
	'' Unicode chars should be escaped, to be safe.
	function = (ch < 32) orelse (ch >= 127) orelse _
		(ch = CHAR_RSLASH) orelse (ch = quotechar)
end function

function hIsValidHexDigit( byval ch as integer ) as integer
	return (hEscapeDigit( ch ) >= 0)
end function

function hStr2long( byref txt as string, byref value as long ) as integer
	'' VALINT cannot distinguish an invalid macro index from a valid zero.
	'' Accumulate the magnitude so LONG_MIN never has to be negated as LONG.
	if( len( txt ) = 0 ) then
		return FALSE
	end if

	dim as integer first = 0
	dim as longint limit = 2147483647
	if( txt[0] = CHAR_MINUS ) then
		first = 1
		limit += 1
		if( len( txt ) = first ) then
			return FALSE
		end if
	end if

	dim as longint magnitude = 0
	for i as integer = first to len( txt ) - 1
		if( hIsCharNumeric( txt[i] ) = FALSE ) then
			return FALSE
		end if
		magnitude = magnitude * DECIMAL_RADIX + (clngint( txt[i] ) - CHAR_0)
		if( magnitude > limit ) then
			return FALSE
		end if
	next

	if( first <> 0 ) then
		magnitude = -magnitude
	end if
	value = clng( magnitude )
	return TRUE
end function

function hWStr2long( byref txt as wstring, byref value as long ) as integer
	dim as string ztxt = txt
	return hStr2long( ztxt, value )
end function

'':::::
function hSplitStr(byref txt as string, byref del as string, res() as string) as integer

	var dellen = len(del)

	if( dellen = 0 ) then
		redim res(0 to 0)
		res(0) = txt
		return 1
	end if

	var cnt = 0
	var p = 1
	do
		p = instr(p, txt, del)
		if( p = 0 ) then
			exit do
		end if
		cnt += 1
		p += dellen
	loop

	if( cnt = 0 ) then
		redim res(0 to 0)
		res(0) = txt
		return 1
	end if

	redim res(0 to cnt)
	p = 1
	for i as integer = 0 to cnt - 1
		var nextp = instr(p, txt, del)
		res(i) = mid(txt, p, nextp - p)
		p = nextp + dellen
	next
	res(cnt) = mid(txt, p)

	return cnt + 1
end function

'':::::
private sub hCopyToken( byref dst as string, byval first as const ubyte ptr, byval count as integer )
	if( count > 0 ) then
		dst = space( count )
		memcpy( strptr( dst ), first, cuint( count ) )
	end if
end sub

private sub hCopyWideToken( byref dst as DWSTRING, byval first as const WSTRING_CHAR ptr, byval count as integer )
	if( count > 0 ) then
		DWstrAllocate( dst, count )
		memcpy( dst.data, first, cuint( count ) * sizeof( WSTRING_CHAR ) )
		(*dst.data)[count] = CHAR_NULL
	end if
end sub

function hStr2Tok( byval txt as const zstring ptr, res() as string ) as integer
	if( txt = NULL ) then
		return 0
	end if

	'' The preprocessor also uses a bell to separate tokens. Keep both
	'' separators out of the text returned to LEFTTOF and RIGHTTOF.
	dim as const ubyte ptr s = cast( const ubyte ptr, txt )
	dim as integer t = 0
	do
		while( (*s = CHAR_SPACE) orelse (*s = CHAR_BELL) )
			s += 1
		wend
		if( *s = CHAR_NULL ) then
			exit do
		end if

		var first = s
		do
			s += 1
		loop until( (*s = CHAR_NULL) orelse (*s = CHAR_SPACE) orelse (*s = CHAR_BELL) )

		if( t = 0 ) then
			redim res(0 to 0)
		elseif( t > ubound( res ) ) then
			redim preserve res(0 to xcheckedAdd( t, t ) - 1)
		end if
		hCopyToken( res(t), first, s - first )
		t += 1
	loop

	return t
end function

'' -------------------------------------------------------------------------
'' Preprocessor argument lists
'' -------------------------------------------------------------------------

'' A comma only separates arguments outside parentheses, strings and
'' comments. Keep the original spelling, including spaces after a comma.
'' Both scanners copy spans once and grow by argument count. A long literal
'' needs just one descriptor irrespective of the number of characters.
#macro hSplitArgs( chartype, copyToken )
	if( txt = NULL ) then
		return 0
	end if

	dim as const chartype ptr s = cast( const chartype ptr, txt )
	while( (*s = CHAR_TAB) orelse (*s = CHAR_SPACE) )
		s += 1
	wend

	redim res(0 to 0)
	if( *s = CHAR_NULL ) then
		return 0
	end if

	dim as const chartype ptr first = s
	dim as integer t = 0, depth = 0
	do
		dim as integer c = *s
		select case c
		case CHAR_NULL, CHAR_COMMA
			if( (c = CHAR_NULL) orelse (depth = 0) ) then
				if( t > ubound( res ) ) then
					redim preserve res(0 to xcheckedAdd( t, t ) - 1)
				end if
				copyToken( res(t), first, s - first )
				t += 1
				if( c = CHAR_NULL ) then
					exit do
				end if
				first = s + 1
			end if
		case CHAR_LPRNT
			depth += 1
		case CHAR_RPRNT
			if( depth > 0 ) then
				depth -= 1
			end if
		case CHAR_QUOTE, CHAR_EXCL, CHAR_DOLAR
			dim as integer escaped = env.opt.escapestr
			if( c <> CHAR_QUOTE ) then
				escaped = (c = CHAR_EXCL)
				s += 1
				if( *s <> CHAR_QUOTE ) then
					continue do
				end if
			end if
			s += 1
			while( *s <> CHAR_NULL )
				c = *s
				s += 1
				if( c = CHAR_QUOTE ) then
					if( *s <> CHAR_QUOTE ) then
						exit while
					end if
					s += 1
				elseif( (c = CHAR_RSLASH) andalso escaped ) then
					if( (*s = CHAR_QUOTE) orelse (*s = CHAR_RSLASH) ) then
						s += 1
					end if
				end if
			wend
			continue do
		case CHAR_SLASH
			s += 1
			if( *s = CHAR_APOST ) then
				s += 1
				while( *s <> CHAR_NULL )
					c = *s
					s += 1
					if( (c = CHAR_APOST) andalso (*s = CHAR_SLASH) ) then
						s += 1
						exit while
					end if
				wend
			end if
			continue do
		case CHAR_APOST
			while( *s <> CHAR_NULL )
				s += 1
			wend
			continue do
		end select
		s += 1
	loop
	return t
#endmacro

function hStr2Args( byval txt as const zstring ptr, res() as string ) as integer
	hSplitArgs( ubyte, hCopyToken )
end function

function hWStr2Args( byval txt as const wstring ptr, res() as DWSTRING ) as integer
	hSplitArgs( WSTRING_CHAR, hCopyWideToken )
end function

'' end of support/strings/hlp-str.bas
