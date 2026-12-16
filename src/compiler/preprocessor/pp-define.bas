'' Project: FreeBASIC compiler - source preprocessing
'' -----------------------------------------
''
'' File: preprocessor/pp-define.bas
''
'' Purpose:
''
''     Parse, expand, and compare definitions and function-like macros.
''
'' Responsibilities:
''
''     - evaluate directives and expand macros through the lexer
''     - track conditional compilation and preprocessing state
''
'' This file intentionally does NOT contain:
''
''     - BASIC procedure grammar or target code generation
''

'' pre-processor #define parsing (including macros)
''
'' chng: dec/2004 written [v1ctor]


#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "tooling/semantic-hooks.bi"

declare sub fbSemanticModelExportBinding _
	( byval sym as FBSYMBOL ptr, byref source as LEX_LOCATION, byval is_declaration as integer )
#include once "lexer/lex.bi"
#include once "parser/parser.bi"
#include once "preprocessor/pp.bi"
#include once "support/containers/list.bi"
#include once "support/strings/dstr.bi"
#include once "tooling/semantic-macros.bi"
#include once "tooling/semantic-comments.bi"

#define LEX_FLAGS (LEXCHECK_NOWHITESPC or _
				   LEXCHECK_NOSUFFIX or _
				   LEXCHECK_NODEFINE or _
				   LEXCHECK_NOQUOTES or _
				   LEXCHECK_NOSYMBOL)

''::::
sub ppDefineInit( )

	'' Nested macro expansion takes one argument table per active call.
	'' Grow on demand so simple inputs need only the initial block.
	const INITIAL_ARG_TABLES = 8
	listInit( @pp.argtblist, INITIAL_ARG_TABLES, len( LEXPP_ARGTB ), LIST_FLAGS_NOCLEAR )

end sub

''::::
sub ppDefineEnd( )

	listEnd( @pp.argtblist )

end sub

private sub hReportMacroError(byref s as FBSYMBOL, byval errnum as integer)
	errReportEx( errnum, "expanding: " + *symbGetName( @s ) )
end sub

private function isMacroAllowed(byref s as FBSYMBOL) as integer
	'' VA_ARG and VA_NEXT require the legacy stack cursor from VA_FIRST.
	'' Error recovery: continue parsing as usual
	if (pp.skipping = FALSE) then
		if (s.def.flags and FB_DEFINE_FLAGS_NOGCC) then
			if( (env.clopt.backend = FB_BACKEND_GCC) orelse _
			    (env.clopt.backend = FB_BACKEND_CLANG) orelse _
			    (env.clopt.backend = FB_BACKEND_LLVM) ) then
				errReport( FB_ERRMSG_STMTUNSUPPORTEDINC )
				return FALSE
			end if
		end if
	end if
	return TRUE
end function

private function hMacroIsActive _
	( _
		byref s as FBSYMBOL, _
		byref saved as const PP_MACROSTACK _
	) as integer

	for i as integer = saved.depth - 1 to 0 step -1
		if( @s = saved.frame(i).sym ) then
			'' readId() snapshots the stack before consuming the identifier. It may
			'' therefore include a frame whose replacement text ended at that token.
			if( lex.ctx->deflen > saved.frame(i).resume_len ) then
				if( i = saved.depth - 1 ) then
					'' A function-like macro can remain as the tail of its own
					'' replacement while the caller's next argument group is read.
					if( symbGetDefineParams( @s ) > 0 ) then
						return FALSE
					end if

					return TRUE
				end if

				if( pp.skipping ) then
					'' Skipped conditional text can contain nested template helpers.
					'' Keep scanning them; the stack limit still bounds real cycles.
					return FALSE
				end if

				if( symbGetDefineParams( saved.frame(saved.depth - 1).sym ) = 0 ) then
					return FALSE
				end if

				if( symbGetDefineParams( @s ) > 0 ) then
					'' Template helpers can re-enter this macro for a different
					'' dependent type. The stack limit still bounds recursive calls.
					return FALSE
				end if
			end if
		end if
	next

	if( @s = saved.currmacro ) then
		for i as integer = saved.depth - 1 to 0 step -1
			if( saved.frame(i).sym = @s ) then
				return (lex.ctx->deflen > saved.frame(i).resume_len)
			end if
		next
	end if

	return FALSE

end function

private sub hMacroPush _
	( _
		byval s as FBSYMBOL ptr, _
		byval resume_len as integer, _
		byref saved as const PP_MACROSTACK _
	)

	for i as integer = 0 to saved.depth - 1
		lex.ctx->macrostack(i) = saved.frame(i).sym
		lex.ctx->macroresume(i) = saved.frame(i).resume_len
	next

	lex.ctx->macrostack(saved.depth) = s
	lex.ctx->macroresume(saved.depth) = resume_len
	lex.ctx->macrodepth = saved.depth + 1
	lex.ctx->currmacro = s

end sub

'' A nested expansion has its own caller position and result. Keep
'' the number of arguments supplied separate from the number of occupied
'' table slots, since the final variadic slot can contain many arguments.
type PPMACROEXPANSION
	observation as longint
	ending as LEX_LOCATION
	outcome as string
	argument_count as integer
	replacement_units as integer
end type

type PPMACROARGS
	argtb as LEXPP_ARGTB ptr
	last as integer
	hasparens as boolean
	variadic as boolean
	wide as boolean
	depth as integer
	delimiter as uinteger   '' zero when no character belongs to the caller
end type

private function hMacroInvocationStart _
	( byref s as FBSYMBOL, byref hasparens as boolean ) as boolean

	var whitespace = lexEatWhitespace( )
	hasparens = (lexCurrentChar( ) = CHAR_LPRNT)
	if( symbGetDefineFlags( @s ) and FB_DEFINE_FLAGS_NEEDPARENS ) then
		'' A bare macro name may itself be passed as an argument.
		return hasparens
	end if

	'' With optional parentheses, whitespace makes '(' part of arg 1.
	if( whitespace ) then hasparens = FALSE
	return TRUE
end function

private function hMatchEmptyMacroCall( byref s as FBSYMBOL ) as boolean
	dim as boolean hasparens
	if( hMacroInvocationStart( s, hasparens ) = FALSE ) then return FALSE
	if( hasparens ) then
		lexEatChar( )
		lexEatWhitespace( )
		if( lexCurrentChar( ) <> CHAR_RPRNT ) then
			errReport( FB_ERRMSG_EXPECTEDRPRNT )
		else
			lexEatChar( )
		end if
	end if
	return TRUE
end function

private sub hTrimMacroArg( byref argument as LEXPP_ARG, byval is_wide as boolean )
	with argument
		if( is_wide ) then
			if( (.textw.data <> NULL) andalso (.textw.len > 0) ) then
				fbSemanticModelMacroNumericTrim(.semantic_numeric_head, _
					.textw.len - len(ltrim(*.textw.data, any wchr(CHAR_SPACE, CHAR_TAB))))
				if( (.textw.data[0][0] = CHAR_SPACE) or _
				    (.textw.data[0][0] = CHAR_TAB) or _
				    (.textw.data[0][.textw.len-1] = CHAR_SPACE) or _
				    (.textw.data[0][.textw.len-1] = CHAR_TAB) ) then
					'' Macro indentation is lexical whitespace.  Preserve internal
					'' tabs, but do not let leading or trailing indentation become
					'' part of an argument expanded across a line continuation.
					DWstrAssign( .textw, trim( *.textw.data, _
					                          any wchr( CHAR_SPACE, CHAR_TAB ) ) )
				end if
			end if
		else
			if( (.text.data <> NULL) andalso (.text.len > 0) ) then
				fbSemanticModelMacroNumericTrim(.semantic_numeric_head, _
					.text.len - len(ltrim(*.text.data, any chr(CHAR_SPACE, CHAR_TAB))))
				if( (.text.data[0][0] = CHAR_SPACE) or _
				    (.text.data[0][0] = CHAR_TAB) or _
				    (.text.data[0][.text.len-1] = CHAR_SPACE) or _
				    (.text.data[0][.text.len-1] = CHAR_TAB) ) then
					DZstrAssign( .text, trim( *.text.data, _
					                         any chr( CHAR_SPACE, CHAR_TAB ) ) )
				end if
			end if
		end if
	end with
end sub

private sub hInitMacroArg( byref argument as LEXPP_ARG, byval is_wide as boolean )
	'' The list reuses uncleared storage. Only one side of the text
	'' union is active for the entire lifetime of this argument.
	if( is_wide ) then
		DWstrZero( argument.textw )
	else
		DZstrZero( argument.text )
	end if
	dim as LEX_LOCATION blank
	argument.semantic_first = blank
	argument.semantic_last = blank
	argument.semantic_has_source = FALSE
	argument.semantic_numeric_head = 0
end sub

private sub hObserveMacroSource( byref argument as LEXPP_ARG, byref source as LEX_LOCATION )
	if( argument.semantic_has_source = FALSE ) then
		argument.semantic_first = source
	else
		argument.semantic_first.is_physical and= source.is_physical
		if( argument.semantic_first.source_file <> source.source_file ) then argument.semantic_first.is_physical = FALSE
	end if
	argument.semantic_last = source
	argument.semantic_has_source = TRUE
end sub

private sub hAppendMacroArgToken _
	( byref argument as LEXPP_ARG, byref t as FBTOKEN, byval is_wide as boolean )

	hObserveMacroSource( argument, t.source )
	if( is_wide ) then
		fbSemanticModelMacroArgumentCapture(argument.semantic_numeric_head, @t, argument.textw.len)
		if( t.dtype = FB_DATATYPE_WCHAR ) then
			DWstrConcatAssign( argument.textw, t.textw )
		else
			DWstrConcatAssignA( argument.textw, t.text )
		end if
	else
		fbSemanticModelMacroArgumentCapture(argument.semantic_numeric_head, @t, argument.text.len)
		if( t.dtype = FB_DATATYPE_WCHAR ) then
			DZstrConcatAssignW( argument.text, t.textw )
		else
			DZstrConcatAssign( argument.text, t.text )
		end if
	end if
end sub

'' Return TRUE when the current argument ends. At depth one a comma
'' separates formal parameters, except inside the final variadic slot.
'' An optional call can end on a delimiter belonging to its caller.
private function hMacroArgumentEnds _
	( _
		byref s as FBSYMBOL, _
		byref args as PPMACROARGS, _
		byref t as FBTOKEN, _
		byval in_vararg as boolean _
	) as boolean

	select case as const t.id
	case CHAR_LPRNT
		args.depth += 1

	case CHAR_RPRNT
		args.depth -= 1
		if( args.depth = 0 ) then
			if( (args.hasparens = FALSE) andalso (pp.invoking > 1) andalso _
			    (args.argtb->count >= symbGetDefineParams( @s )) ) then
				args.delimiter = CHAR_RPRNT
			end if
			return TRUE
		end if

	case CHAR_COMMA
		if( args.depth <> 1 ) then return FALSE
		if( (args.hasparens = FALSE) andalso (args.variadic = FALSE) andalso _
		    (args.argtb->count >= symbGetDefineParams( @s )) ) then
			if( pp.invoking > 1 ) then args.delimiter = CHAR_COMMA
			args.depth = 0
			return TRUE
		end if

		'' A leading comma still supplies an empty first argument.
		if( args.argtb->count = 0 ) then args.argtb->count = 1
		args.argtb->count += 1
		return not in_vararg

	case FB_TK_EOF to FB_TK_COMMENT
		if( args.hasparens ) then
			if( (t.id <> FB_TK_EOL) andalso (t.id <> FB_TK_EOF) ) then return FALSE
			hReportMacroError( s, FB_ERRMSG_EXPECTEDRPRNT )
			args.depth = 0
			return TRUE
		end if

		if( t.id = FB_TK_COMMENT ) then
			fbSemanticModelAcceptComment(t.id, t.source)
			do
				lexNextToken( @t, LEX_FLAGS or LEXCHECK_NOMULTILINECOMMENT )
			loop until( (t.id = FB_TK_EOL) orelse (t.id = FB_TK_EOF) )
		end if

		if( t.id = FB_TK_STMTSEP ) then
			args.delimiter = CHAR_COLON
		elseif( t.id = FB_TK_EOL ) then
			args.delimiter = CHAR_LF
		end if
		'' EOF has no code unit to restore. Appending a terminator
		'' would put it inside the expansion's reported length.
		args.depth -= 1
		return TRUE
	end select

	return FALSE
end function

private function hReadMacroArgs _
	( _
		byref s as FBSYMBOL, _
		byref expansion as PPMACROEXPANSION, _
		byref args as PPMACROARGS, _
		byval is_wide as boolean _
	) as boolean

	if( hMacroInvocationStart( s, args.hasparens ) = FALSE ) then
		expansion.outcome = "not-invoked"
		return FALSE
	end if
	if( isMacroAllowed( s ) = FALSE ) then
		expansion.outcome = "unsupported"
		return FALSE
	end if

	'' Validate the declared slots before consuming the opening delimiter.
	'' The actual count can exceed this limit for a variadic macro.
	var param = symbGetDefineHeadParam( @s )
	var slots = symbGetDefineParams( @s )
	if( (param = NULL) orelse (slots <= 0) orelse (slots > FB_MAXDEFINEARGS) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		expansion.outcome = "failed"
		return FALSE
	end if

	args.argtb = listNewNode( @pp.argtblist )
	if( args.argtb = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		expansion.outcome = "failed"
		return FALSE
	end if
	args.argtb->count = 0
	args.last = 0
	args.wide = is_wide
	args.variadic = ((s.def.flags and FB_DEFINE_FLAGS_VARIADIC) <> 0)
	args.delimiter = 0
	args.depth = 1
	pp.invoking += 1
	if( args.hasparens ) then lexEatChar( )

	dim as FBTOKEN t
	do
		dim byref argument as LEXPP_ARG = args.argtb->tb(args.last)
		hInitMacroArg( argument, is_wide )
		var nextparam = symbGetDefParamNext( param )
		var in_vararg = args.variadic andalso (nextparam = NULL)
		do
			lexNextToken( @t, LEXCHECK_NOWHITESPC or LEXCHECK_NOSUFFIX or _
			                  LEXCHECK_NOQUOTES or LEXCHECK_NOPERIOD )
			if( hMacroArgumentEnds( s, args, t, in_vararg ) ) then exit do
			if( (args.argtb->count = 0) andalso (t.id <> CHAR_SPACE) andalso (t.id <> CHAR_TAB) ) then
				args.argtb->count = 1
			end if
			hAppendMacroArgToken( argument, t, is_wide )
		loop

		hTrimMacroArg( argument, is_wide )
		if( args.depth = 0 ) then
			'' Only the final variadic argument can be omitted. All
			'' remaining slots must still be safe to expand and free.
			if( nextparam <> NULL ) then
				if( (args.variadic = FALSE) orelse (symbGetDefParamNext( nextparam ) <> NULL) ) then
					hReportMacroError( s, FB_ERRMSG_ARGCNTMISMATCH )
				end if
			end if
			exit do
		end if

		if( (nextparam = NULL) orelse (args.last >= slots - 1) ) then
			hReportMacroError( s, FB_ERRMSG_ARGCNTMISMATCH )
			hSkipUntil( CHAR_RPRNT, TRUE, LEX_FLAGS )
			exit do
		end if
		param = nextparam
		args.last += 1
	loop

	while( args.last < slots - 1 )
		args.last += 1
		hInitMacroArg( args.argtb->tb(args.last), is_wide )
	wend
	expansion.ending = t.source
	expansion.argument_count = args.argtb->count
	for i as integer = 0 to args.last
		fbSemanticModelMacroArgument(expansion.observation, i, @args.argtb->tb(i), is_wide)
	next
	return TRUE
end function

private sub hEndMacroInvocation( byref args as PPMACROARGS )
	'' Replacement text, including callback output, has been copied.
	'' Free every initialized slot before returning the table to the pool.
	for i as integer = 0 to args.last
		if( args.wide ) then
			DWstrAssign( args.argtb->tb(i).textw, NULL )
		else
			DZstrAssign( args.argtb->tb(i).text, NULL )
		end if
	next
	listDelNode( @pp.argtblist, args.argtb )
	pp.invoking -= 1
end sub

'' Expansion owns a scratch buffer for each representation. Copy the
'' complete text into the lexer before the next invocation can reuse it.
type PPMACROTEXT
	narrow as DZSTRING
	wide as DWSTRING
end type

private function hMacroTextLength( byref text as PPMACROTEXT, byval wide as boolean ) as integer
	if( wide ) then return text.wide.len
	return text.narrow.len
end function

private sub hAppendQuotedArgument _
	( byref text as PPMACROTEXT, byref argument as LEXPP_ARG, byval wide as boolean )

	'' Stringification preserves escape sequences and doubles only
	'' embedded quotes. An omitted variadic argument becomes "".
	if( wide ) then
		if( argument.textw.data = NULL ) then
			DWstrConcatAssignA( text.wide, QUOTE + QUOTE )
			exit sub
		end if
		static as DWSTRING quotew, quotequotew
		if( quotew.data = NULL ) then
			DWstrAssignA( quotew, QUOTE )
			DWstrAssignA( quotequotew, QUOTE + QUOTE )
		end if
		DWstrConcatAssignA( text.wide, "$" + QUOTE )
		DWstrConcatAssign( text.wide, hReplaceW( argument.textw.data, quotew.data, _
		                                        quotequotew.data, argument.textw.len ) )
		DWstrConcatAssign( text.wide, quotew.data )
	else
		if( argument.text.data = NULL ) then
			DZstrConcatAssign( text.narrow, QUOTE + QUOTE )
			exit sub
		end if
		DZstrConcatAssign( text.narrow, "$" + QUOTE )
		DZstrConcatAssign( text.narrow, hReplace( argument.text.data, QUOTE, QUOTE + QUOTE ) )
		DZstrConcatAssign( text.narrow, QUOTE )
	end if
end sub

private function hExpandMacroTokens _
	( _
		byref s as FBSYMBOL, _
		byref args as PPMACROARGS, _
		byref text as PPMACROTEXT, _
		byval observation as longint _
	) as integer

	'' Only hReadMacroArgs can start an invocation. Keep the table
	'' live until the text and its numeric provenance have been copied.
	if( args.argtb = NULL ) then return -1
	dim byref argtb as LEXPP_ARGTB = *args.argtb
	dim as integer ordinal = 0
	var dt = symbGetDefineHeadToken( @s )
	do while( dt <> NULL )
		var offset = hMacroTextLength( text, args.wide )
		dim as integer parameter = -1
		dim as string segment_kind = "text"
		var kind = symbGetDefTokType( dt )
		select case as const kind
		case FB_DEFTOK_TYPE_PARAM, FB_DEFTOK_TYPE_PARAMSTR
			parameter = symbGetDefTokParamNum( dt )
			if( (parameter < 0) orelse (parameter > args.last) ) then return -1
			dim byref argument as LEXPP_ARG = argtb.tb(parameter)
			if( kind = FB_DEFTOK_TYPE_PARAMSTR ) then
				segment_kind = "stringify"
				hAppendQuotedArgument( text, argument, args.wide )
			else
				segment_kind = "parameter"
				if( args.wide ) then
					if( argument.textw.data <> NULL ) then DWstrConcatAssign( text.wide, argument.textw.data )
				else
					if( argument.text.data <> NULL ) then DZstrConcatAssign( text.narrow, argument.text.data )
				end if
			end if

		case FB_DEFTOK_TYPE_TEX
			if( args.wide ) then
				DWstrConcatAssignA( text.wide, symbGetDefTokText( dt ) )
			else
				DZstrConcatAssign( text.narrow, symbGetDefTokText( dt ) )
			end if
		case FB_DEFTOK_TYPE_TEXW
			if( args.wide ) then
				DWstrConcatAssign( text.wide, symbGetDefTokTextW( dt ) )
			else
				DZstrConcatAssign( text.narrow, str( *symbGetDefTokTextW( dt ) ) )
			end if
		case else
			return -1
		end select

		var units = hMacroTextLength( text, args.wide ) - offset
		fbSemanticModelMacroSegment(observation, ordinal, ordinal, parameter, segment_kind, offset, units)
		if( kind = FB_DEFTOK_TYPE_PARAM ) then
			fbSemanticModelMacroNumericSegment(observation, argtb.tb(parameter).semantic_numeric_head, offset, units)
		elseif( parameter < 0 ) then
			fbSemanticModelMacroNumericSegment(observation, dt->semantic_numeric_head, offset, units)
		end if
		ordinal += 1
		dt = symbGetDefTokNext( dt )
	loop
	return ordinal
end function

private sub hExpandMacroCallback _
	( _
		byref s as FBSYMBOL, _
		byref expansion as PPMACROEXPANSION, _
		byref args as PPMACROARGS, _
		byref text as PPMACROTEXT _
	)

	fbSemanticModelMacroPhase("callback")
	dim as integer errnum = FB_ERRMSG_OK
	if( args.wide andalso (symbGetMacroCallbackW( @s ) <> NULL) ) then
		var res = symbGetMacroCallbackW( @s )( args.argtb, errnum )
		fbSemanticModelMacroCallbackW(expansion.observation, res, errnum)
		if( errnum = FB_ERRMSG_OK ) then DWstrAssign( text.wide, res )
	else
		var res = symbGetMacroCallbackZ( @s )( args.argtb, errnum )
		fbSemanticModelMacroCallback(expansion.observation, res, errnum)
		if( errnum = FB_ERRMSG_OK ) then
			if( args.wide ) then
				DWstrAssignA( text.wide, res )
			else
				DZstrAssign( text.narrow, res )
			end if
		end if
	end if

	'' A callback can expand other macros before failing. Their text
	'' belongs to the nested invocation, even on the error path.
	if( errnum <> FB_ERRMSG_OK ) then
		expansion.outcome = "failed"
		hReportMacroError( s, errnum )
		if( args.wide ) then
			DWstrReset( text.wide )
		else
			DZstrReset( text.narrow )
		end if
	end if
	fbSemanticModelMacroSegment(expansion.observation, 0, -1, -1, "callback", 0, hMacroTextLength( text, args.wide ))
end sub

private function hLoadMacro _
	( byref s as FBSYMBOL, byref expansion as PPMACROEXPANSION, byval wide as boolean ) as integer

	dim as PPMACROARGS args
	if( hReadMacroArgs( s, expansion, args, wide ) = FALSE ) then return -1

	'' The argument scan above can recurse. Reset the reusable buffer
	'' only after it returns, before writing this invocation's result.
	static as PPMACROTEXT text
	dim as integer segments = 1
	if( symbGetMacroCallbackZ( @s ) <> NULL ) then
		hExpandMacroCallback( s, expansion, args, text )
	else
		if( wide ) then
			DWstrReset( text.wide )
		else
			DZstrReset( text.narrow )
		end if
		segments = hExpandMacroTokens( s, args, text, expansion.observation )
		if( segments < 0 ) then
			errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
			expansion.outcome = "failed"
			hEndMacroInvocation( args )
			return -1
		end if
	end if

	if( args.delimiter <> 0 ) then
		fbSemanticModelMacroSegment(expansion.observation, segments, -1, -1, "restored-delimiter", hMacroTextLength( text, wide ), 1)
		if( wide ) then
			DWstrConcatAssignC( text.wide, args.delimiter )
		else
			DZstrConcatAssignC( text.narrow, args.delimiter )
		end if
	end if
	hEndMacroInvocation( args )

	'' The remaining suffix was already counted by the enclosing macro.
	'' Append it before replacing the lexer buffer that owns the suffix.
	var units = hMacroTextLength( text, wide )
	if( wide ) then
		if( lex.ctx->deflen > 0 ) then DWstrConcatAssign( text.wide, lex.ctx->defptrw )
		DWstrAssign( lex.ctx->deftextw, text.wide.data )
	else
		if( lex.ctx->deflen > 0 ) then DZstrConcatAssign( text.narrow, lex.ctx->defptr )
		DZstrAssign( lex.ctx->deftext, text.narrow.data )
	end if
	return units
end function

''::::
private function hLoadDefine _
	( byref s as FBSYMBOL, byref expansion as PPMACROEXPANSION ) as integer

	var observation = expansion.observation
	var wide = (env.inf.format <> FBFILE_FORMAT_ASCII)
	dim as integer lgt = any

	if( symbGetDefineParams( @s ) > 0 ) then
		lgt = hLoadMacro( s, expansion, wide )
		if( lgt < 0 ) then return FALSE

	elseif( symbGetDefineCallback( @s ) <> NULL ) then
		'' Built-in text callbacks always produce a narrow string. Quote
		'' it before conversion so both input formats see the same text.
		fbSemanticModelMacroPhase("callback")
		var text = symbGetDefineCallback( @s )( )
		fbSemanticModelMacroCallback(observation, text, FB_ERRMSG_OK)
		if( symbGetDefineFlags( @s ) and FB_DEFINE_FLAGS_STR ) then
			text = "$" + QUOTE + text + QUOTE
		end if

		if( wide ) then
			static as DWSTRING converted
			DWstrAssignA( converted, text )
			if( lex.ctx->deflen = 0 ) then
				DWstrAssign( lex.ctx->deftextw, converted.data )
			else
				DWstrAssign( lex.ctx->deftextw, *converted.data + *lex.ctx->defptrw )
			end if
			lgt = converted.len
		else
			if( lex.ctx->deflen = 0 ) then
				DZstrAssign( lex.ctx->deftext, text )
			else
				DZstrAssign( lex.ctx->deftext, text + *lex.ctx->defptr )
			end if
			lgt = len( text )
		end if
		fbSemanticModelMacroSegment(observation, 0, -1, -1, "callback", 0, lgt)

	else
		if( symbGetDefineIsArgless( @s ) ) then
			if( hMatchEmptyMacroCall( s ) = FALSE ) then return FALSE
		end if

		'' Includes can switch source encodings. Preserve any unread
		'' suffix from the enclosing expansion in the current format.
		if( wide ) then
			if( symbGetType( @s ) = FB_DATATYPE_WCHAR ) then
				if( lex.ctx->deflen = 0 ) then
					DWstrAssign( lex.ctx->deftextw, symbGetDefineTextW( @s ) )
				else
					DWstrAssign( lex.ctx->deftextw, *symbGetDefineTextW( @s ) + *lex.ctx->defptrw )
				end if
			else
				if( lex.ctx->deflen = 0 ) then
					DWstrAssignA( lex.ctx->deftextw, symbGetDefineText( @s ) )
				else
					DWstrAssign( lex.ctx->deftextw, wstr( *symbGetDefineText( @s ) ) + *lex.ctx->defptrw )
				end if
			end if
		else
			if( symbGetType( @s ) = FB_DATATYPE_WCHAR ) then
				if( lex.ctx->deflen = 0 ) then
					DZstrAssignW( lex.ctx->deftext, symbGetDefineTextW( @s ) )
				else
					DZstrAssign( lex.ctx->deftext, str( *symbGetDefineTextW( @s ) ) + *lex.ctx->defptr )
				end if
			else
				if( lex.ctx->deflen = 0 ) then
					DZstrAssign( lex.ctx->deftext, symbGetDefineText( @s ) )
				else
					DZstrAssign( lex.ctx->deftext, *symbGetDefineText( @s ) + *lex.ctx->defptr )
				end if
			end if
		end if
		lgt = symbGetSizeOf( @s )
		fbSemanticModelMacroSegment(observation, 0, -1, -1, "definition-text", 0, lgt)
		fbSemanticModelMacroNumericSegment(observation, s.def.semantic_numeric_head, 0, lgt)
	end if

	if( wide ) then
		lex.ctx->defptrw = lex.ctx->deftextw.data
	else
		lex.ctx->defptr = lex.ctx->deftext.data
	end if
	with expansion.ending
		.end_line = lex.ctx->linenum
		.end_column = lex.ctx->column
		.raw_end_line = lex.ctx->raw_linenum
		.raw_end_column = lex.ctx->column
	end with
	expansion.replacement_units = lgt
	fbSemanticModelMacroPushOrigin(observation, lex.ctx->deflen, lgt)
	lex.ctx->deflen += lgt
	return TRUE
end function

''::::
function ppDefineLoad _
	( _
		byval s as FBSYMBOL ptr, _
		byref saved as const PP_MACROSTACK, _
		byref source as LEX_LOCATION _
	) as integer

	if( (s = NULL) orelse (saved.depth < 0) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return FALSE
	end if

	dim as integer loaded = any
	dim as PPMACROEXPANSION expansion
	expansion.observation = fbSemanticModelMacroBegin(s, source)
	expansion.ending = source
	dim as integer previous_errors = errGetCount( )

	'' Check the snapshot size before walking either of its arrays.
	if( (saved.depth >= LEX_MAXMACROSTACK) orelse hMacroIsActive( *s, saved ) ) then
		fbSemanticModelMacroResult(expansion.observation, "recursive", NULL, 0, FALSE, 0, expansion.ending)
		errReport( FB_ERRMSG_RECURSIVEMACRO )
		'' error recovery: skip
		hSkipUntil( INVALID, FALSE, LEX_FLAGS )
		return TRUE
	end if

	var olddeflen = lex.ctx->deflen
	expansion.outcome = "expanded"
	dim as string previous_phase = fbSemanticModelMacroCurrentPhase( )
	dim as longint previous_loader
	fbSemanticModelMacroEnter(expansion.observation, previous_loader)

	loaded = hLoadDefine( *s, expansion )
	fbSemanticModelMacroLeave(previous_loader, previous_phase)
	if( (loaded = FALSE) and (expansion.outcome = "expanded") ) then expansion.outcome = "not-invoked"
	if( (expansion.outcome = "expanded") and (errGetCount( ) <> previous_errors) ) then expansion.outcome = "recovered"
	fbSemanticModelMacroResult(expansion.observation, expansion.outcome, lex.ctx->defptr, expansion.replacement_units, _
		env.inf.format <> FBFILE_FORMAT_ASCII, expansion.argument_count, expansion.ending)

	'' Not empty?
	if( (loaded <> FALSE) and (lex.ctx->deflen > olddeflen) ) then
		'' Remember the active macro chain while the replacement text is being
		'' scanned.  A single "current macro" pointer catches direct
		'' self-recursion.  The wider stack is used to stop ancestor cycles when
		'' a false conditional block is being skipped.
		hMacroPush( s, olddeflen, saved )
	end if

	'' force a re-read
	lex.ctx->currchar = cuint( INVALID )
	return loaded
end function

'':::::
private function hRtrimMacroText _
	( _
		byval toktail as FB_DEFTOK ptr _
	) as FB_DEFTOK ptr

	'' remove the white-spaces
	do while( toktail <> NULL )
		'' not ascii text?
		if( symbGetDefTokType( toktail ) <> FB_DEFTOK_TYPE_TEX ) then
			exit do
		end if

		select case as const (*symbGetDefTokText( toktail ))[0]
		'' space or nl?
		case CHAR_SPACE, CHAR_TAB, CHAR_LF
			toktail = symbDelDefineTok( toktail )

		case else
			exit do
		end select
	loop

	return toktail
end function

'':::::
private function hReadMacroText _
	( _
		byval ismultiline as integer _
	) as FB_DEFTOK ptr

	static as zstring * FB_MAXNAMELEN+1 arg
	dim as FB_DEFPARAM ptr param = any
	dim as FB_DEFTOK ptr toktail = NULL, tokhead = NULL
	dim as integer addquotes = any, nestedcnt = 0
	dim as integer paste_pending = FALSE

	do
		addquotes = FALSE

		select case as const lexGetToken( LEX_FLAGS )
		case FB_TK_EOF
			if( ismultiline ) then
				errReport( FB_ERRMSG_EXPECTEDMACRO )
			end if

			exit do

		case FB_TK_EOL
			if( ismultiline = FALSE ) then
				exit do
			end if

			'' multi-line, only add if it's not at the beginning
			if( tokhead <> NULL ) then
				toktail = symbAddDefineTok( toktail, FB_DEFTOK_TYPE_TEX )
				'' just lf
				ZstrAssign( @toktail->text, LFCHAR )
			end if

			lexSkipToken( LEX_FLAGS )

			continue do

		case FB_TK_COMMENT, FB_TK_REM
			dim as LEX_LOCATION comment_source = lexGetCurrentLocation( )
			fbSemanticModelAcceptComment(lexGetToken(LEX_FLAGS), comment_source)
			if( ismultiline = FALSE ) then
				exit do
			end if

			do
				lexSkipToken( LEX_FLAGS )

				select case lexGetToken( LEX_FLAGS )
				case FB_TK_EOL, FB_TK_EOF
					exit do
				end select
			loop

			continue do

		case CHAR_SHARP
			select case lexGetLookAhead( 1, (LEX_FLAGS or LEXCHECK_KWDNAMESPC) and _
			                                (not LEXCHECK_NOWHITESPC) )
			'' '##'?
			case CHAR_SHARP
				paste_pending = TRUE
				lexSkipToken( LEX_FLAGS )
				lexSkipToken( LEX_FLAGS or LEXCHECK_NOLINECONT)
				continue do

			'' '#' macro?
			case FB_TK_PP_MACRO
				if( ismultiline ) then
					nestedcnt += 1
				end if

			'' '#' endmacro?
			case FB_TK_PP_ENDMACRO
				if( ismultiline ) then
					'' not nested?
					if( nestedcnt = 0 ) then
						lexSkipToken( LEX_FLAGS )
						'' no LEX_FLAGS, white-spaces must be skipped
						lexSkipToken( )

						toktail = hRtrimMacroText( toktail )
						if( toktail = NULL ) then tokhead = NULL

						exit do
					end if

					nestedcnt -= 1
				end if

			'' '#' id?
			case FB_TK_ID
				'' note: using the PP hashtb here, non-PP keyword will be ID's
				lexSkipToken( LEX_FLAGS )
				addquotes = TRUE
			end select

		'' white space?
		case CHAR_SPACE, CHAR_TAB

			'' only add if it's not at the beginning
			if( tokhead <> NULL ) then
				toktail = symbAddDefineTok( toktail, FB_DEFTOK_TYPE_TEX )
				'' condensed to a single white-space
				ZstrAssign( @toktail->text, " " )
			end if

			lexSkipToken( LEX_FLAGS )

			continue do

		end select

		select case as const lexGetClass( LEX_FLAGS )
		'' string literal? preserve quotes
		case FB_TKCLASS_STRLITERAL

			'' ascii?
			if( env.inf.format = FBFILE_FORMAT_ASCII ) then
				toktail = symbAddDefineTok( toktail, FB_DEFTOK_TYPE_TEX )
				if( tokhead = NULL ) then
					tokhead = toktail
				end if

				ZstrAssign( @toktail->text, lexGetText( ) )

			'' unicode..
			else
				toktail = symbAddDefineTok( toktail, FB_DEFTOK_TYPE_TEXW )
				if( tokhead = NULL ) then
					tokhead = toktail
				end if

				WstrAssign( @toktail->textw, lexGetTextW( ) )
			end if

			fbSemanticModelMacroNumericCapture(toktail->semantic_numeric_head, lexGetHead(), 0)
			lexSkipToken( LEX_FLAGS )

		'' identifier? check if it's a parameter (params can be keywords too)
		case FB_TKCLASS_IDENTIFIER to FB_TKCLASS_QUIRKWD
			toktail = symbAddDefineTok( toktail, FB_DEFTOK_TYPE_TEX )
			if( tokhead = NULL ) then
				tokhead = toktail
			end if

			arg = ucase( *lexGetText( ) )

			'' look up..
			param = hashLookup( @symb.def.paramhash, arg )

			'' found?
			if( param <> NULL ) then
				if( addquotes = FALSE ) then
					symbSetDefTokType( toktail, FB_DEFTOK_TYPE_PARAM )
				else
					symbSetDefTokType( toktail, FB_DEFTOK_TYPE_PARAMSTR )
				end if

				symbSetDefTokParamNum( toktail, symbGetDefParamNum( param ) )

			'' none matched, read as-is
			else
				'' restore the '#'?
				if( addquotes ) then
					ZstrAssign( @toktail->text, "#" )
					ZstrConcatAssign( @toktail->text, lexGetText( ) )
				else
					ZstrAssign( @toktail->text, lexGetText( ) )
				end if
			end if

			lexSkipToken( LEX_FLAGS )

		'' anything else, read as-is
		case else
			toktail = symbAddDefineTok( toktail, FB_DEFTOK_TYPE_TEX )
			if( tokhead = NULL ) then
				tokhead = toktail
			end if

			ZstrAssign( @toktail->text, lexGetText( ) )
			fbSemanticModelMacroNumericCapture(toktail->semantic_numeric_head, lexGetHead( ), 0)
			lexSkipToken( LEX_FLAGS )

		end select
		if( toktail <> NULL ) then toktail->semantic_paste_before = paste_pending
		paste_pending = FALSE
	loop

	function = tokhead

end function

private function hGetRedefinitionErr _
	( _
		byval sym as FBSYMBOL ptr _
	) as FB_ERRMSG

	function = symbGetIllegalRedefErr( sym )
end function

private function hLookupRedefinition _
	( _
		byval defname as zstring ptr _
	) as FBSYMBOL ptr

	dim as FB_TOKEN tk = any
	dim as FB_TKCLASS tk_class = any
	dim as FBSYMCHAIN ptr chain_ = any

	chain_ = symbLookup( defname, tk, tk_class )
	if( chain_ <> NULL ) then
		return chain_->sym
	end if

	return NULL
end function

private sub hReportRedefinition _
	( _
		byval sym as FBSYMBOL ptr, _
		byval defname as zstring ptr _
	)

	if( sym = NULL ) then
		sym = hLookupRedefinition( defname )
	end if

	errReportEx( hGetRedefinitionErr( sym ), defname )
end sub

private function hFindDisabledCommandReplacement _
	( _
		byval sym as FBSYMBOL ptr _
	) as FBSYMBOL ptr

	while( sym <> NULL )
		'' Keep active symbols visible when a disabled intrinsic shares its name.
		if( symbIsDefine( sym ) or (symbIsDisabledCommand( sym ) = FALSE) ) then
			return sym
		end if

		sym = sym->hash.next
	wend

	return NULL
end function

'':::::
'' The temporary parameter list belongs to this declaration until
'' symbAddDefineMacro accepts it. A plain name and a name followed by
'' empty parentheses have the same count but different invocation rules.
type PPDEFINEHEADER
	paramhead as FB_DEFPARAM ptr
	params as integer
	flags as FB_DEFINE_FLAGS
	isargless as boolean
	rejected as boolean
	previous_errors as integer
end type

private function hDefinitionRejected( byref header as const PPDEFINEHEADER ) as boolean
	return header.rejected orelse (errGetCount( ) <> header.previous_errors)
end function

private sub hReadDefineText _
	( _
		byval sym as FBSYMBOL ptr, _
		byval defname as zstring ptr, _
		byref header as const PPDEFINEHEADER, _
		byval ismultiline as integer _
	)

	dim as integer numeric_head = 0
	dim as zstring ptr text = NULL
	dim as wstring ptr textw = NULL
	var narrow = (env.inf.format = FBFILE_FORMAT_ASCII)
	if( narrow ) then
		text = ppReadLiteral( ismultiline, @numeric_head )
	else
		textw = ppReadLiteralW( ismultiline, @numeric_head )
	end if

	'' Consume the body for recovery, but never publish a failed read.
	if( hDefinitionRejected( header ) ) then exit sub

	if( sym <> NULL ) then
		'' A zero-argument macro consumes parentheses. Repeating just its
		'' replacement text as an object-like define would change expansion.
		var different = (symbGetDefineParams( sym ) <> 0) orelse _
			(cbool( symbGetDefineIsArgless( sym ) ) <> header.isargless)
		if( header.isargless ) then
			different or= (((symbGetDefineFlags( sym ) xor header.flags) and FB_DEFINE_FLAGS_NEEDPARENS) <> 0)
		end if
		if( different = FALSE ) then
			if( narrow ) then
				different = (symbGetType( sym ) <> FB_DATATYPE_CHAR) orelse _
					(*symbGetDefineText( sym ) <> *text)
			else
				different = (symbGetType( sym ) <> FB_DATATYPE_WCHAR) orelse _
					(*symbGetDefineTextW( sym ) <> *textw)
			end if
		end if
		if( different ) then errReportEx( FB_ERRMSG_DUPDEFINITION, defname )
		exit sub
	end if

	dim as FBSYMBOL ptr added
	if( narrow ) then
		added = symbAddDefine( *defname, text, header.isargless, , header.flags )
	else
		added = symbAddDefineW( *defname, textw, header.isargless, , header.flags )
	end if

	if( added = NULL ) then
		hReportRedefinition( NULL, defname )
	else
		added->def.semantic_numeric_head = numeric_head
	end if
end sub

private function hMatchParamEllipsis( ) as integer
	const FLAGS = LEXCHECK_NODEFINE or LEXCHECK_NOSYMBOL
	const DOTS = len( "..." )

	'' Leave an incomplete ellipsis for the closing-parenthesis check.
	if( lexGetToken( FLAGS ) <> CHAR_DOT ) then return FALSE
	for i as integer = 1 to DOTS - 1
		if( lexGetLookAhead( i, FLAGS ) <> CHAR_DOT ) then return FALSE
	next
	for i as integer = 1 to DOTS
		lexSkipToken( FLAGS )
	next
	return TRUE
end function

private sub hReadDefineParams( byref header as PPDEFINEHEADER )
	const FLAGS = LEXCHECK_NODEFINE or LEXCHECK_NOSYMBOL
	dim as FB_DEFPARAM ptr lastparam = NULL

	lexSkipToken( FLAGS )
	if( lexGetToken( FLAGS ) = CHAR_RPRNT ) then
		header.isargless = TRUE
	else
		do
			'' The temporary parameter hash has exactly FB_MAXDEFINEARGS
			'' slots. Recover through the rest of the header before reading
			'' a multiline body, so its directives cannot run at file scope.
			if( header.params >= FB_MAXDEFINEARGS ) then
				errReport( FB_ERRMSG_TOOMANYPARAMS )
				header.rejected = TRUE
				hSkipUntil( CHAR_RPRNT, TRUE, LEX_FLAGS )
				exit sub
			end if

			dim as FB_DEFPARAM ptr param
			select case as const lexGetClass( )
			case FB_TKCLASS_IDENTIFIER to FB_TKCLASS_QUIRKWD
				param = symbAddDefineParam( lastparam, lexGetText( ) )
			case else
				errReport( FB_ERRMSG_EXPECTEDIDENTIFIER )
				header.rejected = TRUE
				hSkipUntil( CHAR_RPRNT, TRUE, LEX_FLAGS )
				exit sub
			end select
			if( param = NULL ) then
				errReport( FB_ERRMSG_DUPDEFINITION )
				header.rejected = TRUE
			else
				if( header.paramhead = NULL ) then header.paramhead = param
				lastparam = param
			end if
			header.params += 1
			lexSkipToken( FLAGS )
			if( lexGetToken( FLAGS ) <> CHAR_COMMA ) then exit do
			lexSkipToken( FLAGS )
		loop

		'' Only the final named argument may be variadic.
		if( hMatchParamEllipsis( ) ) then header.flags or= FB_DEFINE_FLAGS_VARIADIC
	end if

	if( lexGetToken( LEX_FLAGS ) <> CHAR_RPRNT ) then
		errReport( FB_ERRMSG_EXPECTEDRPRNT )
		header.rejected = TRUE
		hSkipUntil( CHAR_RPRNT, TRUE, LEX_FLAGS )
	else
		lexSkipToken( LEX_FLAGS and (not LEXCHECK_NOWHITESPC) )
	end if
end sub

private function hMacroDefinitionsMatch _
	( _
		byref sym as FBSYMBOL, _
		byval tokhead as FB_DEFTOK ptr, _
		byval params as integer, _
		byval flags as FB_DEFINE_FLAGS _
	) as integer

	if( symbGetDefineParams( @sym ) <> params ) then
		return FALSE
	end if

	if( symbGetDefineFlags( @sym ) <> flags ) then
		return FALSE
	end if

	var oldtok = symbGetDefineHeadToken( @sym )
	var newtok = tokhead

	while( (oldtok <> NULL) andalso (newtok <> NULL) )
		if( symbGetDefTokType( oldtok ) <> symbGetDefTokType( newtok ) ) then
			return FALSE
		end if

		select case as const symbGetDefTokType( oldtok )
		case FB_DEFTOK_TYPE_PARAM, FB_DEFTOK_TYPE_PARAMSTR
			if( symbGetDefTokParamNum( oldtok ) <> _
			    symbGetDefTokParamNum( newtok ) ) then
				return FALSE
			end if

		case FB_DEFTOK_TYPE_TEX
			if( *symbGetDefTokText( oldtok ) <> *symbGetDefTokText( newtok ) ) then
				return FALSE
			end if

		case FB_DEFTOK_TYPE_TEXW
			if( *symbGetDefTokTextW( oldtok ) <> *symbGetDefTokTextW( newtok ) ) then
				return FALSE
			end if

		case else
			'' An unknown payload has no equivalence rule.
			return FALSE
		end select

		oldtok = symbGetDefTokNext( oldtok )
		newtok = symbGetDefTokNext( newtok )
	wend

	return (oldtok = NULL) andalso (newtok = NULL)
end function

'':::::
'' Define           =   DEFINE ID (!WHITESPC '(' ID (',' ID)* ')')? LITERAL+
''                  |   MACRO ID '?'? '(' ID (',' ID)* ')' Comment? EOL
''                          MacroBody*
''                      ENDMACRO .
sub ppDefine( byval ismultiline as integer )
	static as zstring * FB_MAXNAMELEN+1 defname
	dim as integer flags = any
	dim as FBSYMBOL ptr sym = NULL
	dim as FBSYMCHAIN ptr chain_ = any
	dim as FBSYMBOL ptr base_parent = any
	dim as PPDEFINEHEADER header
	header.previous_errors = errGetCount( )
	header.flags = FB_DEFINE_FLAGS_NEEDPARENS

	'' note: using the PP hashtb here, so any non-PP keyword won't be found

	'' don't allow explicit namespaces
	chain_ = cIdentifier( base_parent, FB_IDOPT_ISDECL or FB_IDOPT_DEFAULT )

	flags = LEX_FLAGS
	dim as LEX_LOCATION semantic_site = lexGetCurrentLocation( )
	if( ismultiline ) then
		flags and= not LEXCHECK_NOWHITESPC
	end if

	lexEatToken( @defname, flags )

	if( hIsValidSymbolName( defname ) = FALSE ) then
		errReport( FB_ERRMSG_EXPECTEDIDENTIFIER )
		exit sub
	end if

	'' contains a period? (with LEX_FLAGS it won't skip white spaces)
	if( lexGetToken( flags ) = CHAR_DOT ) then
		errReport( FB_ERRMSG_CANTINCLUDEPERIODS )
		header.rejected = TRUE
	end if

	if( chain_ <> NULL ) then
		sym = chain_->sym
		if( (sym <> NULL) andalso symbIsDisabledCommand( sym ) ) then
			sym = hFindDisabledCommandReplacement( sym )
		end if
		if( symbCanMacroShadowKeyword( sym ) ) then
			sym = NULL
		end if
		if( (sym <> NULL) andalso (symbIsDefine( sym ) = FALSE) ) then
			'' defines have no dups or respect namespaces
			if( symbGetCanRedef( sym ) ) then
				errReportWarn( FB_WARNINGMSG_REDEFINITIONOFINTRINSIC )
				'' remove from lookup, but not type symbol data, it
				'' may be referenced from elsewhere
				symbDelFromHash( sym )
				sym = NULL
			else
				hReportRedefinition( sym, @defname )
				header.rejected = TRUE
				sym = NULL
			end if
		end if
	end if
	var was_defined = (sym <> NULL)

	'' A question mark allows a multiline macro to omit parentheses.
	if( ismultiline andalso (lexGetToken( flags ) = CHAR_QUESTION) ) then
		lexSkipToken( LEXCHECK_NODEFINE )
		header.flags and= not FB_DEFINE_FLAGS_NEEDPARENS
	end if

	if( lexGetToken( flags ) = CHAR_LPRNT ) then
		hReadDefineParams( header )
	elseif( (ismultiline = FALSE) andalso (lexGetToken( LEX_FLAGS ) = CHAR_SPACE) ) then
		lexSkipToken( LEX_FLAGS and not LEXCHECK_NOWHITESPC )
	end if

	if( header.params = 0 ) then
		hReadDefineText( sym, @defname, header, ismultiline )
		sym = hLookupRedefinition( @defname )
	else
		'' Always consume the body, including #ENDMACRO. Only a successful
		'' insertion transfers the lists to the symbol table.
		var tokhead = hReadMacroText( ismultiline )
		if( hDefinitionRejected( header ) ) then
			symbDelDefineMacroData( tokhead, header.paramhead )
		elseif( sym <> NULL ) then
			'' Tokens refer to argument numbers, so local parameter names
			'' may differ between otherwise identical definitions.
			if( hMacroDefinitionsMatch( *sym, tokhead, header.params, header.flags ) = FALSE ) then
				errReportEx( FB_ERRMSG_DUPDEFINITION, defname )
			end if
			symbDelDefineMacroData( tokhead, header.paramhead )
		else
			sym = symbAddDefineMacro( @defname, tokhead, header.params, header.paramhead, header.flags )
			if( sym = NULL ) then
				hReportRedefinition( NULL, @defname )
				symbDelDefineMacroData( tokhead, header.paramhead )
			end if
		end if
	end if

	'' A reserved name can be rejected without a diagnostic. Only a
	'' selected definition can supply a binding for this source range.
	dim as string action = "definition-rejected"
	if( (sym <> NULL) andalso symbIsDefine( sym ) ) then
		fbSemanticModelExportBinding(sym, semantic_site, TRUE)
		if( hDefinitionRejected( header ) = FALSE ) then
			action = iif( was_defined, "identical", "define" )
		end if
	else
		sym = NULL
	end if
	dim as LEX_LOCATION ending = lexGetLastLocation( )
	dim as LEX_LOCATION definition_site = semantic_site
	if( definition_site.source_file = ending.source_file ) then
		definition_site.end_line = ending.end_line
		definition_site.end_column = ending.end_column
		definition_site.raw_end_line = ending.raw_end_line
		definition_site.raw_end_column = ending.raw_end_column
		definition_site.raw_valid and= ending.raw_valid
		definition_site.is_physical and= ending.is_physical
	end if
	fbSemanticModelMacroLifecycle(sym, action, defname, definition_site)
end sub

'' end of preprocessor/pp-define.bas
