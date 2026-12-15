'' Project: FreeBASIC compiler - BASIC lexical scanner
'' -----------------------------------------
''
'' File: lexer/lex-utf.bas
''
'' Purpose:
''
''     Decode UTF source encodings into the scanner character stream.
''
'' Responsibilities:
''
''     - decode source text and provide bounded tokens with source locations
''     - coordinate character lookahead and macro input contexts
''
'' This file intentionally does NOT contain:
''
''     - declaration grammar or AST lowering
''

'' lex's UTF readers
''
''
'' chng: nov/2005 written [v1ctor]
''


#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "lexer/lex.bi"

#define UTF16_SUR_HIGH_START (&hD800)
#define UTF16_SUR_HIGH_END   (&hDBFF)
#define UTF16_SUR_LOW_START  (&hDC00)
#define UTF16_SUR_LOW_END    (&hDFFF)
#define UTF16_HALFSHIFT      10
#define UTF16_HALFBASE       (&h0010000UL)
#define UTF32_BYTE3_SHIFT    24
#define UTF8_CONTINUATION_PAYLOAD_BITS 6
#define SINGLE_BYTE_CODEPOINT_MAX 255

#define U16_SWAP(c) (((c) shr 8) or ((c) shl 8) and &hFF00)

#define U32_SWAP(c) (((c) shr UTF32_BYTE3_SHIFT) or (((c) shl 8) and &h00FF0000) or _
					(((c) shr 8) and &h0000FF00) or ((c) shl UTF32_BYTE3_SHIFT))

'' Source files have explicit byte order, but lex.ctx->buffw is native WSTRING
'' storage.  Swap values while reading from the file, not after writing them
'' through a typed WSTRING buffer pointer.
#ifdef __FB_BIGENDIAN__
	#define U16_FROM_LE(c) U16_SWAP( c )
	#define U16_FROM_BE(c) (c)
	#define U32_FROM_LE(c) U32_SWAP( c )
	#define U32_FROM_BE(c) (c)
#else
	#define U16_FROM_LE(c) (c)
	#define U16_FROM_BE(c) U16_SWAP( c )
	#define U32_FROM_LE(c) (c)
	#define U32_FROM_BE(c) U32_SWAP( c )
#endif

'' Converter bodies follow the native WSTRING element width. File byte order
'' still belongs to U16_FROM_* and U32_FROM_* above. Keep the selection in
'' the preprocessor so inactive helper calls cannot retain unused converters.

''::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::
'' UTF-8
''::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::

	dim shared as const ubyte utf8_trailingTb(0 to 255) => _
	{ _
		0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,_
		0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,_
		0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,_
		0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,_
		0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,_
		0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,_
		1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1, 1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,_
		2,2,2,2,2,2,2,2,2,2,2,2,2,2,2,2, 3,3,3,3,3,3,3,3,4,4,4,4,5,5,5,5 _
	}

	dim shared as const uinteger utf8_offsetsTb(0 to 5) => _
	{ _
		&h00000000UL, &h00003080UL, &h000E2080UL, &h03C82080UL, &hFA082080UL, &h82082080UL _
	}

#if sizeof(wstring) = 2
#include once "support/utf16.bi"

'' Do not consume the first byte of a character unless the entire pair
'' will fit. The scanner requests a new buffer as soon as bufflen runs out.
const LAST_SCALAR_START = LEX_MAXBUFFCHARS - FB_UTF16_PAIR_UNITS

private sub hStoreUTF16( byval c as uinteger, byref chars as integer )
	if( c >= FB_UTF16_FIRST_SUPPLEMENTARY ) then
		dim as uinteger lead, trail
		hMakeWstrPair( c, lead, trail )
		lex.ctx->buffw[chars] = cushort( lead )
		chars += 1
		c = trail
	end if
	lex.ctx->buffw[chars] = cushort( c )
	chars += 1
end sub
#else
const LAST_SCALAR_START = LEX_MAXBUFFCHARS - 1
#endif

'':::::
sub lexReadUTF8( )
	dim as ubyte src(0 to ubound( utf8_offsetsTb ))
	dim as integer chars = 0
	dim as uinteger bytesread

	do while( chars <= LAST_SCALAR_START )
		if( eof( env.inf.num ) ) then exit do
		if( get( #env.inf.num, , src(0), , bytesread ) <> 0 ) then exit do
		if( bytesread <> sizeof(ubyte) ) then exit do

		dim as integer extbytes = utf8_trailingTb(src(0))
		if( extbytes > 0 ) then
			if( get( #env.inf.num, , src(1), extbytes, bytesread ) <> 0 ) then exit do
			if( bytesread <> cuint(extbytes) ) then exit do
		end if

		'' Each continuation byte contributes six bits. The table
		'' subtracts the accumulated prefix bits for this sequence.
		dim as uinteger c = src(0)
		for i as integer = 1 to extbytes
			c shl= UTF8_CONTINUATION_PAYLOAD_BITS
			c += src(i)
		next
		c -= utf8_offsetsTb(extbytes)

		#if sizeof(wstring) = 1
			if( c > SINGLE_BYTE_CODEPOINT_MAX ) then c = asc( "?" )
			lex.ctx->buffw[chars] = cubyte( c )
			chars += 1
		#elseif sizeof(wstring) = 2
			hStoreUTF16( c, chars )
		#else
			lex.ctx->buffw[chars] = culng( c )
			chars += 1
		#endif
	loop

	lex.ctx->bufflen = chars
	lex.ctx->buffptrw = @lex.ctx->buffw
end sub

''::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::
'' UTF-16LE
''::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::

'':::::
#if sizeof(wstring) = 1
private function hUTF16LEToChar( ) as integer static
	dim as ushort c
	dim as ubyte ptr dst
	dim as integer chars

	dst = cast( ubyte ptr, @lex.ctx->buffw )
	chars = 0

	do while( chars < LEX_MAXBUFFCHARS )
		if( eof( env.inf.num ) ) then
			exit do
		end if

		if( get( #env.inf.num, , c ) <> 0 ) then
			exit do
		end if

		c = U16_FROM_LE( c )

		if( c > SINGLE_BYTE_CODEPOINT_MAX ) then
			'' surrogate?
			if( c >= UTF16_SUR_HIGH_START ) then
				if( c <= UTF16_SUR_HIGH_END ) then
					if( get( #env.inf.num, , c ) <> 0 ) then
						exit do
					end if
				end if
			end if

			c = asc( "?" )
		end if

		*dst = c
		dst += 1
		chars += 1
	loop

	function = chars

end function
#endif

#if (not defined(__FB_BIGENDIAN__)) and ((sizeof(wstring) = 2) or (sizeof(wstring) = 4))
private function hReadNativeWide( ) as integer
	'' GET on a fixed WSTRING reserves the last code unit for NUL.
	'' The returned count is in bytes, even for a partial unit at EOF.
	'' Keep that byte in the physical offset but expose only whole units.
	const MAX_POSITION = cint((not cuint(0)) shr 1)
	dim as uinteger bytesread = 0
	if( get( #env.inf.num, , lex.ctx->buffw, , bytesread ) <> 0 ) then return 0
	if( (bytesread > LEX_MAXBUFFCHARS * sizeof(wstring)) orelse _
	    (bytesread > cuint(MAX_POSITION - lex.ctx->filepos)) ) then
		errReportEx( FB_ERRMSG_FILEACCESSERROR, env.inf.name, -1 )
		return 0
	end if
	lex.ctx->physfilepos = lex.ctx->filepos + cint(bytesread)
	return cint(bytesread \ sizeof(wstring))
end function
#endif

'':::::
'':::::
#if sizeof(wstring) = 2
private function hUTF16LEToUTF16LE( ) as integer static

#ifdef __FB_BIGENDIAN__
	dim as ushort ptr dst
	dim as ushort c
	dim as integer chars

	dst = cast( ushort ptr, @lex.ctx->buffw )
	chars = 0

	do while( chars < LEX_MAXBUFFCHARS )
		if( eof( env.inf.num ) ) then
			exit do
		end if

		if( get( #env.inf.num, , c ) <> 0 ) then
			exit do
		end if

		*dst = U16_FROM_LE( c )
		dst += 1
		chars += 1
	loop

	function = chars
#else
	function = hReadNativeWide( )
#endif

end function
#endif

'':::::
#if sizeof(wstring) = 4
private function hUTF16LEToUTF32LE( ) as integer static
	dim as ushort c
	dim as uinteger wc
	dim as ulong ptr dst
	dim as integer chars

	dst = cast( ulong ptr, @lex.ctx->buffw )
	chars = 0

	do while( chars < LEX_MAXBUFFCHARS )
		if( eof( env.inf.num ) ) then
			exit do
		end if

		if( get( #env.inf.num, , c ) <> 0 ) then
			exit do
		end if

		c = U16_FROM_LE( c )
		wc = c
		'' surrogate?
		if( wc >= UTF16_SUR_HIGH_START ) then
			if( wc <= UTF16_SUR_HIGH_END ) then
				if( get( #env.inf.num, , c ) <> 0 ) then
					exit do
				end if

				c = U16_FROM_LE( c )
				wc = ((wc - UTF16_SUR_HIGH_START) shl UTF16_HALFSHIFT) + _
				      (cuint( c ) - UTF16_SUR_LOW_START) + UTF16_HALFBASE
			end if
		end if

		*dst = wc
		dst += 1
		chars += 1
	loop

	function = chars

end function
#endif

'':::::
#if sizeof(wstring) = 4
private function hUTF16LEToUTF32BE( ) as integer static
	dim as ulong ptr dst
	dim as uinteger c
	dim as integer i, chars

	chars = hUTF16LEToUTF32LE( )

	dst = cast( ulong ptr, @lex.ctx->buffw )
	for i = 1 to chars
		c = *dst
		*dst = U32_SWAP( c )
		dst += 1
	next

	function = chars

end function
#endif

'':::::
sub lexReadUTF16LE( ) static
	dim as integer chars

	#if sizeof(wstring) = 1
		chars = hUTF16LEToChar( )
	#elseif sizeof(wstring) = 2
		chars = hUTF16LEToUTF16LE( )
	#else
		chars = hUTF16LEToUTF32LE( )
	#endif

	lex.ctx->bufflen = chars
	lex.ctx->buffptrw = @lex.ctx->buffw

end sub

''::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::
'' UTF-16BE
''::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::

'':::::
#if sizeof(wstring) = 1
private function hUTF16BEToChar( ) as integer static
	dim as ushort c
	dim as ubyte ptr dst
	dim as integer chars

	dst = cast( ubyte ptr, @lex.ctx->buffw )
	chars = 0

	do while( chars < LEX_MAXBUFFCHARS )
		if( eof( env.inf.num ) ) then
			exit do
		end if

		if( get( #env.inf.num, , c ) <> 0 ) then
			exit do
		end if

		c = U16_FROM_BE( c )

		if( c > SINGLE_BYTE_CODEPOINT_MAX ) then
			'' surrogate?
			if( c >= UTF16_SUR_HIGH_START ) then
				if( c <= UTF16_SUR_HIGH_END ) then
					if( get( #env.inf.num, , c ) <> 0 ) then
						exit do
					end if
				end if
			end if

			c = asc( "?" )
		end if

		*dst = c
		dst += 1
		chars += 1
	loop

	function = chars

end function
#endif

'':::::
#if sizeof(wstring) = 2
private function hUTF16BEToUTF16LE( ) as integer static
	dim as ushort ptr dst
	dim as ushort c
	dim as integer chars

	dst = cast( ushort ptr, @lex.ctx->buffw )
	chars = 0

	do while( chars < LEX_MAXBUFFCHARS )
		if( eof( env.inf.num ) ) then
			exit do
		end if

		if( get( #env.inf.num, , c ) <> 0 ) then
			exit do
		end if

		*dst = U16_FROM_BE( c )
		dst += 1
		chars += 1
	loop

	function = chars

end function
#endif

'':::::
#if sizeof(wstring) = 4
private function hUTF16BEToUTF32LE( ) as integer static
	dim as ushort c
	dim as uinteger wc
	dim as ulong ptr dst
	dim as integer chars

	dst = cast( ulong ptr, @lex.ctx->buffw )
	chars = 0

	do while( chars < LEX_MAXBUFFCHARS )
		if( eof( env.inf.num ) ) then
			exit do
		end if

		if( get( #env.inf.num, , c ) <> 0 ) then
			exit do
		end if

		wc = U16_FROM_BE( c )

		'' surrogate?
		if( wc >= UTF16_SUR_HIGH_START ) then
			if( wc <= UTF16_SUR_HIGH_END ) then
				if( get( #env.inf.num, , c ) <> 0 ) then
					exit do
				end if

				wc = ((wc - UTF16_SUR_HIGH_START) shl UTF16_HALFSHIFT) + _
				      (cuint( U16_FROM_BE( c ) ) - UTF16_SUR_LOW_START) + UTF16_HALFBASE
			end if
		end if

		*dst = wc
		dst += 1
		chars += 1
	loop

	function = chars

end function
#endif

'':::::
#if sizeof(wstring) = 4
private function hUTF16BEToUTF32BE( ) as integer static

	function = hUTF16BEToUTF32LE( )

end function
#endif

'':::::
sub lexReadUTF16BE( ) static
	dim as integer chars

	#if sizeof(wstring) = 1
		chars = hUTF16BEToChar( )
	#elseif sizeof(wstring) = 2
		chars = hUTF16BEToUTF16LE( )
	#else
		chars = hUTF16BEToUTF32LE( )
	#endif

	lex.ctx->bufflen = chars
	lex.ctx->buffptrw = @lex.ctx->buffw

end sub

''::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::
'' UTF-32LE
''::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::

'':::::
#if sizeof(wstring) = 1
private function hUTF32LEToChar( ) as integer static
	dim as ulong c
	dim as ubyte ptr dst
	dim as integer chars

	dst = cast( ubyte ptr, @lex.ctx->buffw )
	chars = 0

	do while( chars < LEX_MAXBUFFCHARS )
		if( eof( env.inf.num ) ) then
			exit do
		end if

		if( get( #env.inf.num, , c ) <> 0 ) then
			exit do
		end if

		c = U32_FROM_LE( c )

		if( c > SINGLE_BYTE_CODEPOINT_MAX ) then
			c = asc( "?" )
		end if

		*dst = c
		dst += 1
		chars += 1
	loop

	function = chars

end function
#endif

'':::::
#if sizeof(wstring) = 2
private function hUTF32ToUTF16( byval swapbytes as integer ) as integer
	dim as integer chars = 0
	dim as ulong c
	dim as uinteger bytesread

	do while( chars <= LAST_SCALAR_START )
		if( eof( env.inf.num ) ) then exit do
		if( get( #env.inf.num, , c, , bytesread ) <> 0 ) then exit do
		if( bytesread <> sizeof(ulong) ) then exit do

		if( swapbytes ) then c = U32_SWAP( c )
		hStoreUTF16( c, chars )
	loop

	function = chars
end function
#endif

'':::::
#if sizeof(wstring) = 4
private function hUTF32LEToUTF32LE( ) as integer static

#ifdef __FB_BIGENDIAN__
	dim as ulong ptr dst
	dim as ulong c
	dim as integer chars

	dst = cast( ulong ptr, @lex.ctx->buffw )
	chars = 0

	do while( chars < LEX_MAXBUFFCHARS )
		if( eof( env.inf.num ) ) then
			exit do
		end if

		if( get( #env.inf.num, , c ) <> 0 ) then
			exit do
		end if

		*dst = U32_FROM_LE( c )
		dst += 1
		chars += 1
	loop

	function = chars
#else
	function = hReadNativeWide( )
#endif

end function
#endif

'':::::
#if sizeof(wstring) = 4
private function hUTF32LEToUTF32BE( ) as integer static

	function = hUTF32LEToUTF32LE( )

end function
#endif

'':::::
sub lexReadUTF32LE( )
	dim as integer chars

	#if sizeof(wstring) = 1
		chars = hUTF32LEToChar( )
	#elseif sizeof(wstring) = 2
		#ifdef __FB_BIGENDIAN__
			chars = hUTF32ToUTF16( TRUE )
		#else
			chars = hUTF32ToUTF16( FALSE )
		#endif
	#else
		chars = hUTF32LEToUTF32LE( )
	#endif

	lex.ctx->bufflen = chars
	lex.ctx->buffptrw = @lex.ctx->buffw

end sub

''::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::
'' UTF-32BE
''::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::

'':::::
#if sizeof(wstring) = 1
private function hUTF32BEToChar( ) as integer static
	dim as ulong c
	dim as ubyte ptr dst
	dim as integer chars

	dst = cast( ubyte ptr, @lex.ctx->buffw )
	chars = 0

	do while( chars < LEX_MAXBUFFCHARS )
		if( eof( env.inf.num ) ) then
			exit do
		end if

		if( get( #env.inf.num, , c ) <> 0 ) then
			exit do
		end if

		c = U32_FROM_BE( c )

		if( c > SINGLE_BYTE_CODEPOINT_MAX ) then
			c = asc( "?" )
		end if

		*dst = c
		dst += 1
		chars += 1
	loop

	function = chars

end function
#endif

'':::::
#if sizeof(wstring) = 4
private function hUTF32BEToUTF32LE( ) as integer static
	dim as ulong ptr dst
	dim as ulong c
	dim as integer chars

	dst = cast( ulong ptr, @lex.ctx->buffw )
	chars = 0

	do while( chars < LEX_MAXBUFFCHARS )
		if( eof( env.inf.num ) ) then
			exit do
		end if

		if( get( #env.inf.num, , c ) <> 0 ) then
			exit do
		end if

		*dst = U32_FROM_BE( c )
		dst += 1
		chars += 1
	loop

	function = chars

end function
#endif

'':::::
#if sizeof(wstring) = 4
private function hUTF32BEToUTF32BE( ) as integer static

	function = hUTF32BEToUTF32LE( )

end function
#endif

'':::::
sub lexReadUTF32BE( )
	dim as integer chars

	#if sizeof(wstring) = 1
		chars = hUTF32BEToChar( )
	#elseif sizeof(wstring) = 2
		#ifdef __FB_BIGENDIAN__
			chars = hUTF32ToUTF16( FALSE )
		#else
			chars = hUTF32ToUTF16( TRUE )
		#endif
	#else
		chars = hUTF32BEToUTF32LE( )
	#endif

	lex.ctx->bufflen = chars
	lex.ctx->buffptrw = @lex.ctx->buffw

end sub

'' end of lexer/lex-utf.bas
