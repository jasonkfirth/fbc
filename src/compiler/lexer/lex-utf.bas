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
#include once "support/source-encoding.bi"

'' Store one validated scalar. The caller checks the remaining space
'' before consuming the input, so a surrogate pair stays in one refill.
private sub hStoreScalar( byval c as ulong, byref chars as integer )
	#if sizeof(wstring) = 1
		const SINGLE_BYTE_CODEPOINT_MAX = &hFFul
		if( c > SINGLE_BYTE_CODEPOINT_MAX ) then c = asc( "?" )
		lex.ctx->buffw[chars] = cubyte( c )
	#elseif sizeof(wstring) = 2
		if( c >= FB_UTF16_FIRST_SUPPLEMENTARY ) then
			dim as uinteger lead, trail
			hMakeWstrPair( c, lead, trail )
			lex.ctx->buffw[chars] = cushort( lead )
			chars += 1
			c = culng( trail )
		end if
		lex.ctx->buffw[chars] = cushort( c )
	#else
		lex.ctx->buffw[chars] = c
	#endif
	chars += 1
end sub

sub lexReadUnicode( byval source_format as FBFILE_FORMAT )
	const REPLACEMENT_CHARACTER = &hFFFDul
	const MAX_SCALAR_BYTES = sizeof( ulong )
	const MAX_POSITION = cint( (not cuint( 0 )) shr 1 )
	'' A refill is synchronous. The lexer keeps only decoded characters
	'' between calls, never a reference to this scratch buffer.
	static as ubyte raw(0 to LEX_MAXBUFFCHARS * MAX_SCALAR_BYTES - 1)
	var unit_bytes = fbSourceUnitBytes( source_format )
	var requested = LEX_MAXBUFFCHARS * unit_bytes
	dim as uinteger bytesread
	dim as integer chars = 0, consumed = 0

	lex.ctx->bufflen = 0
	if( get( #env.inf.num, , raw(0), requested, bytesread ) <> 0 ) then
		errReportEx( FB_ERRMSG_FILEACCESSERROR, env.inf.name, -1 )
		exit sub
	end if
	if( (bytesread > cuint( requested )) orelse _
	    (bytesread > cuint( MAX_POSITION - lex.ctx->filepos )) ) then
		errReportEx( FB_ERRMSG_FILEACCESSERROR, env.inf.name, -1 )
		exit sub
	end if

	var count = cint( bytesread )
	while( (chars < LEX_MAXBUFFCHARS) andalso (consumed < count) )
		var available = count - consumed
		if( available < unit_bytes ) then
			'' A partial final unit counts towards the physical file
			'' position but cannot supply a source character.
			consumed = count
			exit while
		end if

		dim as ulong scalar
		var used = fbSourceDecode( @raw(consumed), available, source_format, scalar )
		if( used = 0 ) then
			'' A full block may end in the middle of a scalar. Retry
			'' that prefix at the start of the next block. At EOF a
			'' short read makes the same prefix unambiguously invalid.
			if( (count = requested) andalso (available < MAX_SCALAR_BYTES) ) then exit while
			scalar = REPLACEMENT_CHARACTER
			used = unit_bytes
		end if

		#if sizeof(wstring) = 2
			if( (scalar >= FB_UTF16_FIRST_SUPPLEMENTARY) andalso _
			    (chars > LEX_MAXBUFFCHARS - FB_UTF16_PAIR_UNITS) ) then exit while
		#endif
		hStoreScalar( scalar, chars )
		consumed += used
	wend

	'' The next refill and a restored lookahead context both need the
	'' byte after the last complete scalar, independent of host width.
	lex.ctx->physfilepos = lex.ctx->filepos + consumed
	if( consumed < count ) then
		seek #env.inf.num, lex.ctx->physfilepos
	end if
	lex.ctx->buffw[chars] = 0
	lex.ctx->buffptrw = @lex.ctx->buffw
	lex.ctx->bufflen = chars
end sub

'' end of lexer/lex-utf.bas
