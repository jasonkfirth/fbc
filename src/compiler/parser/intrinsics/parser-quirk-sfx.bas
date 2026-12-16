'' Project: FreeBASIC compiler - BASIC intrinsic syntax
'' -----------------------------------------
''
'' File: parser/intrinsics/parser-quirk-sfx.bas
''
'' Purpose:
''
''     Parse audio statements and functions before lowering them to runtime
''     calls.
''
'' Responsibilities:
''
''     - parse the intrinsic statement or function family described below
''     - validate arguments before building AST and runtime calls
''
'' This file intentionally does NOT contain:
''
''     - the runtime implementation of those intrinsics
''

''
'' FreeBASIC Compiler
'' ------------------
''
'' File: parser-quirk-sfx.bas
''
'' Purpose:
''
''     Parse multi-word sfxlib statements and function forms.
''
'' Responsibilities:
''
''     - dispatch MUSIC/SFX/MIDI/DEVICE/CAPTURE
''     - normalize optional parenthesized command syntax
''     - build rtl call trees for the corresponding sfxlib entry points
''
'' This file intentionally does NOT contain:
''
''     - sfxlib runtime implementation
''     - single-word intrinsic registration
''     - backend-specific audio behavior
''
'' chng: apr/2026 written

#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "tooling/semantic-intrinsics.bi"
#include once "parser/parser.bi"
#include once "ast/ast.bi"
#include once "runtime/rtl.bi"
#include once "diagnostics/error.bi"


'' ----------------------------------------------------------------------------
'' Small AST helpers
'' ----------------------------------------------------------------------------

private function hSfxCall0 _
	( _
		byval proc as FBSYMBOL ptr _
	) as ASTNODE ptr

	function = astNewCALL( proc )
end function

private function hSfxCall1 _
	( _
		byval proc as FBSYMBOL ptr, _
		byval arg1 as ASTNODE ptr _
	) as ASTNODE ptr

	dim as ASTNODE ptr call_ = astNewCALL( proc )

	if( astNewARG( call_, arg1 ) = NULL ) then
		return NULL
	end if

	return call_
end function

private function hSfxCall2 _
	( _
		byval proc as FBSYMBOL ptr, _
		byval arg1 as ASTNODE ptr, _
		byval arg2 as ASTNODE ptr _
	) as ASTNODE ptr

	dim as ASTNODE ptr call_ = astNewCALL( proc )

	if( astNewARG( call_, arg1 ) = NULL ) then
		return NULL
	end if

	if( astNewARG( call_, arg2 ) = NULL ) then
		return NULL
	end if

	return call_
end function

private function hSfxCall3 _
	( _
		byval proc as FBSYMBOL ptr, _
		byval arg1 as ASTNODE ptr, _
		byval arg2 as ASTNODE ptr, _
		byval arg3 as ASTNODE ptr _
	) as ASTNODE ptr

	dim as ASTNODE ptr call_ = astNewCALL( proc )

	if( astNewARG( call_, arg1 ) = NULL ) then
		return NULL
	end if

	if( astNewARG( call_, arg2 ) = NULL ) then
		return NULL
	end if

	if( astNewARG( call_, arg3 ) = NULL ) then
		return NULL
	end if

	return call_
end function

private sub hSfxOptBeginArgs _
	( _
		byref had_parens as integer _
	)

	had_parens = hMatch( CHAR_LPRNT )
end sub

private sub hSfxOptEndArgs _
	( _
		byval had_parens as integer _
	)

	if( had_parens ) then
		hMatchRPRNT( )
	end if
end sub

private function hSfxVoidInExpr( ) as ASTNODE ptr
	errReport( FB_ERRMSG_SYNTAXERROR )
	function = NULL
end function

private function hSfxAtStmtEnd( ) as integer
	select case as const lexGetToken( )
	case FB_TK_STMTSEP, FB_TK_EOL, FB_TK_EOF, FB_TK_COMMENT, FB_TK_REM
		function = TRUE
	case else
		function = FALSE
	end select
end function

private function hSfxNoArgs _
	( _
		byval had_parens as integer _
	) as integer

	if( had_parens ) then
		if( lexGetToken( ) <> CHAR_RPRNT ) then
			errReport( FB_ERRMSG_SYNTAXERROR )
			return FALSE
		end if

		return TRUE
	end if

	if( hSfxAtStmtEnd( ) ) then
		return TRUE
	end if

	errReport( FB_ERRMSG_SYNTAXERROR )
	return FALSE
end function

private function hSfxOptionalFileCall _
	( _
		byval proc_noarg as FBSYMBOL ptr, _
		byval proc_file as FBSYMBOL ptr _
	) as ASTNODE ptr

	dim as integer had_parens
	dim as ASTNODE ptr expr1

	hSfxOptBeginArgs( had_parens )

	if( had_parens andalso lexGetToken( ) = CHAR_RPRNT ) then
		hSfxOptEndArgs( had_parens )
		return hSfxCall0( proc_noarg )
	end if

	if( (had_parens = FALSE) andalso hSfxAtStmtEnd( ) ) then
		return hSfxCall0( proc_noarg )
	end if

	expr1 = hMatchExpr( FB_DATATYPE_STRING )
	if( expr1 = NULL ) then return NULL
	hSfxOptEndArgs( had_parens )

	return hSfxCall1( proc_file, expr1 )
end function

'' ----------------------------------------------------------------------------
'' MUSIC
'' ----------------------------------------------------------------------------

private function hParseMusic _
	( _
		byval is_func as integer _
	) as ASTNODE ptr

	dim as integer had_parens
	dim as ASTNODE ptr expr1

	lexSkipToken( LEXCHECK_POST_SUFFIX )

	if( hMatchIdOrKw( "LOAD", LEXCHECK_POST_SUFFIX ) ) then
		hSfxOptBeginArgs( had_parens )
		expr1 = hMatchExpr( FB_DATATYPE_STRING )
		if( expr1 = NULL ) then return NULL
		hSfxOptEndArgs( had_parens )
		return hSfxCall1( PROCLOOKUP( SFXMUSICLOAD ), expr1 )
	end if

	if( hMatchIdOrKw( "PLAY", LEXCHECK_POST_SUFFIX ) ) then
		return hSfxOptionalFileCall( PROCLOOKUP( SFXMUSICPLAY ), _
		                             PROCLOOKUP( SFXMUSICPLAYFILE ) )
	end if

	if( hMatchIdOrKw( "LOOP", LEXCHECK_POST_SUFFIX ) ) then
		return hSfxOptionalFileCall( PROCLOOKUP( SFXMUSICLOOP ), _
		                             PROCLOOKUP( SFXMUSICLOOPFILE ) )
	end if

	if( hMatchIdOrKw( "STOP", LEXCHECK_POST_SUFFIX ) ) then
		if( is_func ) then
			return hSfxVoidInExpr( )
		end if

		hSfxOptBeginArgs( had_parens )
		if( hSfxNoArgs( had_parens ) = FALSE ) then
			return NULL
		end if
		hSfxOptEndArgs( had_parens )
		return hSfxCall0( PROCLOOKUP( SFXMUSICSTOP ) )
	end if

	if( hMatchIdOrKw( "PAUSE", LEXCHECK_POST_SUFFIX ) ) then
		if( is_func ) then
			return hSfxVoidInExpr( )
		end if

		hSfxOptBeginArgs( had_parens )
		if( hSfxNoArgs( had_parens ) = FALSE ) then
			return NULL
		end if
		hSfxOptEndArgs( had_parens )
		return hSfxCall0( PROCLOOKUP( SFXMUSICPAUSE ) )
	end if

	if( hMatchIdOrKw( "RESUME", LEXCHECK_POST_SUFFIX ) ) then
		if( is_func ) then
			return hSfxVoidInExpr( )
		end if

		hSfxOptBeginArgs( had_parens )
		if( hSfxNoArgs( had_parens ) = FALSE ) then
			return NULL
		end if
		hSfxOptEndArgs( had_parens )
		return hSfxCall0( PROCLOOKUP( SFXMUSICRESUME ) )
	end if

	if( hMatchIdOrKw( "STATUS", LEXCHECK_POST_SUFFIX ) ) then
		hSfxOptBeginArgs( had_parens )
		if( hSfxNoArgs( had_parens ) = FALSE ) then
			return NULL
		end if
		hSfxOptEndArgs( had_parens )
		return hSfxCall0( PROCLOOKUP( SFXMUSICSTATUS ) )
	end if

	if( hMatchIdOrKw( "POSITION", LEXCHECK_POST_SUFFIX ) ) then
		hSfxOptBeginArgs( had_parens )
		if( hSfxNoArgs( had_parens ) = FALSE ) then
			return NULL
		end if
		hSfxOptEndArgs( had_parens )
		return hSfxCall0( PROCLOOKUP( SFXMUSICPOSITION ) )
	end if

	errReport( FB_ERRMSG_EXPECTEDIDENTIFIER )
	return NULL
end function


'' ----------------------------------------------------------------------------
'' SFX
'' ----------------------------------------------------------------------------

private function hParseSfx _
	( _
		byval is_func as integer _
	) as ASTNODE ptr

	dim as integer had_parens
	dim as ASTNODE ptr expr1, expr2, expr3

	lexSkipToken( LEXCHECK_POST_SUFFIX )

	if( hMatchIdOrKw( "LOAD", LEXCHECK_POST_SUFFIX ) ) then
		hSfxOptBeginArgs( had_parens )
		expr1 = hMatchExpr( FB_DATATYPE_LONG )
		if( expr1 = NULL ) then return NULL
		hMatchCOMMA( )
		expr2 = hMatchExpr( FB_DATATYPE_STRING )
		if( expr2 = NULL ) then
			astDelTree( expr1 )
			return NULL
		end if
		hSfxOptEndArgs( had_parens )
		return hSfxCall2( PROCLOOKUP( SFXSFXLOAD ), expr1, expr2 )
	end if

	if( hMatchIdOrKw( "PLAY", LEXCHECK_POST_SUFFIX ) ) then
		hSfxOptBeginArgs( had_parens )
		expr1 = hMatchExpr( FB_DATATYPE_LONG )
		if( expr1 = NULL ) then return NULL
		if( hMatch( CHAR_COMMA ) ) then
			expr2 = hMatchExpr( FB_DATATYPE_LONG )
			if( expr2 = NULL ) then
				astDelTree( expr1 )
				return NULL
			end if
			if( hMatch( CHAR_COMMA ) ) then
				expr3 = hMatchExpr( FB_DATATYPE_SINGLE )
				if( expr3 = NULL ) then
					astDelTree( expr2 )
					astDelTree( expr1 )
					return NULL
				end if
				hSfxOptEndArgs( had_parens )
				return hSfxCall3( PROCLOOKUP( SFXSFXPLAYCHANNELPITCH ), expr1, expr2, expr3 )
			end if
			hSfxOptEndArgs( had_parens )
			return hSfxCall2( PROCLOOKUP( SFXSFXPLAYCHANNEL ), expr1, expr2 )
		end if
		hSfxOptEndArgs( had_parens )
		return hSfxCall1( PROCLOOKUP( SFXSFXPLAY ), expr1 )
	end if

	if( hMatchIdOrKw( "LOOP", LEXCHECK_POST_SUFFIX ) ) then
		hSfxOptBeginArgs( had_parens )
		expr1 = hMatchExpr( FB_DATATYPE_LONG )
		if( expr1 = NULL ) then return NULL
		if( hMatch( CHAR_COMMA ) ) then
			expr2 = hMatchExpr( FB_DATATYPE_LONG )
			if( expr2 = NULL ) then
				astDelTree( expr1 )
				return NULL
			end if
			if( hMatch( CHAR_COMMA ) ) then
				expr3 = hMatchExpr( FB_DATATYPE_SINGLE )
				if( expr3 = NULL ) then
					astDelTree( expr2 )
					astDelTree( expr1 )
					return NULL
				end if
				hSfxOptEndArgs( had_parens )
				return hSfxCall3( PROCLOOKUP( SFXSFXLOOPCHANNELPITCH ), expr1, expr2, expr3 )
			end if
			hSfxOptEndArgs( had_parens )
			return hSfxCall2( PROCLOOKUP( SFXSFXLOOPCHANNEL ), expr1, expr2 )
		end if
		hSfxOptEndArgs( had_parens )
		return hSfxCall1( PROCLOOKUP( SFXSFXLOOP ), expr1 )
	end if

	if( hMatchIdOrKw( "STOP", LEXCHECK_POST_SUFFIX ) ) then
		if( is_func ) then
			return hSfxVoidInExpr( )
		end if

		hSfxOptBeginArgs( had_parens )
		if( had_parens = FALSE andalso hSfxAtStmtEnd( ) ) then
			return hSfxCall0( PROCLOOKUP( SFXSFXSTOPALL ) )
		end if

		if( had_parens andalso lexGetToken( ) = CHAR_RPRNT ) then
			hSfxOptEndArgs( had_parens )
			return hSfxCall0( PROCLOOKUP( SFXSFXSTOPALL ) )
		end if

		if( hMatchIdOrKw( "CHANNEL", LEXCHECK_POST_SUFFIX ) ) then
			hMatchCOMMA( )
			expr1 = hMatchExpr( FB_DATATYPE_LONG )
			if( expr1 = NULL ) then return NULL
			hSfxOptEndArgs( had_parens )
			return hSfxCall1( PROCLOOKUP( SFXSFXSTOPCHANNEL ), expr1 )
		end if

		expr1 = hMatchExpr( FB_DATATYPE_LONG )
		if( expr1 = NULL ) then return NULL
		hSfxOptEndArgs( had_parens )
		return hSfxCall1( PROCLOOKUP( SFXSFXSTOP ), expr1 )
	end if

	if( hMatchIdOrKw( "PAUSE", LEXCHECK_POST_SUFFIX ) ) then
		if( is_func ) then
			return hSfxVoidInExpr( )
		end if

		hSfxOptBeginArgs( had_parens )
		if( had_parens = FALSE andalso hSfxAtStmtEnd( ) ) then
			return hSfxCall0( PROCLOOKUP( SFXSFXPAUSEALL ) )
		end if

		if( had_parens andalso lexGetToken( ) = CHAR_RPRNT ) then
			hSfxOptEndArgs( had_parens )
			return hSfxCall0( PROCLOOKUP( SFXSFXPAUSEALL ) )
		end if

		if( hMatchIdOrKw( "CHANNEL", LEXCHECK_POST_SUFFIX ) ) then
			hMatchCOMMA( )
			expr1 = hMatchExpr( FB_DATATYPE_LONG )
			if( expr1 = NULL ) then return NULL
			hSfxOptEndArgs( had_parens )
			return hSfxCall1( PROCLOOKUP( SFXSFXPAUSECHANNEL ), expr1 )
		end if

		expr1 = hMatchExpr( FB_DATATYPE_LONG )
		if( expr1 = NULL ) then return NULL
		hSfxOptEndArgs( had_parens )
		return hSfxCall1( PROCLOOKUP( SFXSFXPAUSE ), expr1 )
	end if

	if( hMatchIdOrKw( "RESUME", LEXCHECK_POST_SUFFIX ) ) then
		if( is_func ) then
			return hSfxVoidInExpr( )
		end if

		hSfxOptBeginArgs( had_parens )
		if( had_parens = FALSE andalso hSfxAtStmtEnd( ) ) then
			return hSfxCall0( PROCLOOKUP( SFXSFXRESUMEALL ) )
		end if

		if( had_parens andalso lexGetToken( ) = CHAR_RPRNT ) then
			hSfxOptEndArgs( had_parens )
			return hSfxCall0( PROCLOOKUP( SFXSFXRESUMEALL ) )
		end if

		if( hMatchIdOrKw( "CHANNEL", LEXCHECK_POST_SUFFIX ) ) then
			hMatchCOMMA( )
			expr1 = hMatchExpr( FB_DATATYPE_LONG )
			if( expr1 = NULL ) then return NULL
			hSfxOptEndArgs( had_parens )
			return hSfxCall1( PROCLOOKUP( SFXSFXRESUMECHANNEL ), expr1 )
		end if

		expr1 = hMatchExpr( FB_DATATYPE_LONG )
		if( expr1 = NULL ) then return NULL
		hSfxOptEndArgs( had_parens )
		return hSfxCall1( PROCLOOKUP( SFXSFXRESUME ), expr1 )
	end if

	if( hMatchIdOrKw( "STATUS", LEXCHECK_POST_SUFFIX ) ) then
		hSfxOptBeginArgs( had_parens )
		if( had_parens = FALSE andalso is_func = FALSE andalso hSfxAtStmtEnd( ) ) then
			return hSfxCall0( PROCLOOKUP( SFXSFXANYACTIVE ) )
		end if

		if( had_parens andalso lexGetToken( ) = CHAR_RPRNT ) then
			hSfxOptEndArgs( had_parens )
			return hSfxCall0( PROCLOOKUP( SFXSFXANYACTIVE ) )
		end if

		if( hMatchIdOrKw( "CHANNEL", LEXCHECK_POST_SUFFIX ) ) then
			hMatchCOMMA( )
			expr1 = hMatchExpr( FB_DATATYPE_LONG )
			if( expr1 = NULL ) then return NULL
			hSfxOptEndArgs( had_parens )
			return hSfxCall1( PROCLOOKUP( SFXSFXSTATUSCHANNEL ), expr1 )
		end if

		expr1 = hMatchExpr( FB_DATATYPE_LONG )
		if( expr1 = NULL ) then return NULL
		hSfxOptEndArgs( had_parens )
		return hSfxCall1( PROCLOOKUP( SFXSFXSTATUS ), expr1 )
	end if

	errReport( FB_ERRMSG_EXPECTEDIDENTIFIER )
	return NULL
end function


'' ----------------------------------------------------------------------------
'' MIDI
'' ----------------------------------------------------------------------------

private function hParseMidi _
	() as ASTNODE ptr

	dim as integer had_parens
	dim as ASTNODE ptr expr1, expr2, expr3

	lexSkipToken( LEXCHECK_POST_SUFFIX )

	if( hMatchIdOrKw( "OPEN", LEXCHECK_POST_SUFFIX ) ) then
		hSfxOptBeginArgs( had_parens )
		expr1 = hMatchExpr( FB_DATATYPE_LONG )
		if( expr1 = NULL ) then return NULL
		hSfxOptEndArgs( had_parens )
		return hSfxCall1( PROCLOOKUP( SFXMIDIOPEN ), expr1 )
	end if

	if( hMatchIdOrKw( "CLOSE", LEXCHECK_POST_SUFFIX ) ) then
		hSfxOptBeginArgs( had_parens )
		hSfxOptEndArgs( had_parens )
		return hSfxCall0( PROCLOOKUP( SFXMIDICLOSE ) )
	end if

	if( hMatchIdOrKw( "PLAY", LEXCHECK_POST_SUFFIX ) ) then
		hSfxOptBeginArgs( had_parens )
		expr1 = hMatchExpr( FB_DATATYPE_STRING )
		if( expr1 = NULL ) then return NULL
		hSfxOptEndArgs( had_parens )
		return hSfxCall1( PROCLOOKUP( SFXMIDIPLAY ), expr1 )
	end if

	if( hMatchIdOrKw( "STOP", LEXCHECK_POST_SUFFIX ) ) then
		hSfxOptBeginArgs( had_parens )
		hSfxOptEndArgs( had_parens )
		return hSfxCall0( PROCLOOKUP( SFXMIDISTOP ) )
	end if

	if( hMatchIdOrKw( "PAUSE", LEXCHECK_POST_SUFFIX ) ) then
		hSfxOptBeginArgs( had_parens )
		hSfxOptEndArgs( had_parens )
		return hSfxCall0( PROCLOOKUP( SFXMIDIPAUSE ) )
	end if

	if( hMatchIdOrKw( "RESUME", LEXCHECK_POST_SUFFIX ) ) then
		hSfxOptBeginArgs( had_parens )
		hSfxOptEndArgs( had_parens )
		return hSfxCall0( PROCLOOKUP( SFXMIDIRESUME ) )
	end if

	if( hMatchIdOrKw( "SEND", LEXCHECK_POST_SUFFIX ) ) then
		hSfxOptBeginArgs( had_parens )
		expr1 = hMatchExpr( FB_DATATYPE_LONG )
		if( expr1 = NULL ) then return NULL
		hMatchCOMMA( )
		expr2 = hMatchExpr( FB_DATATYPE_LONG )
		if( expr2 = NULL ) then
			astDelTree( expr1 )
			return NULL
		end if
		hMatchCOMMA( )
		expr3 = hMatchExpr( FB_DATATYPE_LONG )
		if( expr3 = NULL ) then
			astDelTree( expr2 )
			astDelTree( expr1 )
			return NULL
		end if
		hSfxOptEndArgs( had_parens )
		return hSfxCall3( PROCLOOKUP( SFXMIDISEND ), expr1, expr2, expr3 )
	end if

	errReport( FB_ERRMSG_EXPECTEDIDENTIFIER )
	return NULL
end function


'' ----------------------------------------------------------------------------
'' DEVICE
'' ----------------------------------------------------------------------------

private function hParseDevice _
	( _
		byval is_func as integer _
	) as ASTNODE ptr

	dim as integer had_parens
	dim as ASTNODE ptr expr1

	lexSkipToken( LEXCHECK_POST_SUFFIX )

	if( hMatchIdOrKw( "LIST", LEXCHECK_POST_SUFFIX ) ) then
		if( is_func ) then return hSfxVoidInExpr( )
		hSfxOptBeginArgs( had_parens )
		hSfxOptEndArgs( had_parens )
		return hSfxCall0( PROCLOOKUP( SFXDEVICELIST ) )
	end if

	if( hMatchIdOrKw( "SELECT", LEXCHECK_POST_SUFFIX ) ) then
		hSfxOptBeginArgs( had_parens )
		expr1 = hMatchExpr( FB_DATATYPE_LONG )
		if( expr1 = NULL ) then return NULL
		hSfxOptEndArgs( had_parens )
		return hSfxCall1( PROCLOOKUP( SFXDEVICESELECT ), expr1 )
	end if

	if( hMatchIdOrKw( "INFO", LEXCHECK_POST_SUFFIX ) ) then
		if( is_func ) then return hSfxVoidInExpr( )

		hSfxOptBeginArgs( had_parens )
		if( had_parens = FALSE andalso hSfxAtStmtEnd( ) ) then
			return hSfxCall0( PROCLOOKUP( SFXDEVICEINFOCURRENT ) )
		end if

		if( had_parens andalso lexGetToken( ) = CHAR_RPRNT ) then
			hSfxOptEndArgs( had_parens )
			return hSfxCall0( PROCLOOKUP( SFXDEVICEINFOCURRENT ) )
		end if

		expr1 = hMatchExpr( FB_DATATYPE_LONG )
		if( expr1 = NULL ) then return NULL
		hSfxOptEndArgs( had_parens )
		return hSfxCall1( PROCLOOKUP( SFXDEVICEINFO ), expr1 )
	end if

	errReport( FB_ERRMSG_EXPECTEDIDENTIFIER )
	return NULL
end function


'' ----------------------------------------------------------------------------
'' CAPTURE
'' ----------------------------------------------------------------------------

private function hParseCapture _
	( _
		byval is_func as integer _
	) as ASTNODE ptr

	dim as integer had_parens
	dim as ASTNODE ptr expr1, expr2

	lexSkipToken( LEXCHECK_POST_SUFFIX )

	if( hMatchIdOrKw( "START", LEXCHECK_POST_SUFFIX ) ) then
		hSfxOptBeginArgs( had_parens )
		hSfxOptEndArgs( had_parens )
		return hSfxCall0( PROCLOOKUP( SFXCAPTURESTART ) )
	end if

	if( hMatchIdOrKw( "STOP", LEXCHECK_POST_SUFFIX ) ) then
		if( is_func ) then return hSfxVoidInExpr( )
		hSfxOptBeginArgs( had_parens )
		hSfxOptEndArgs( had_parens )
		return hSfxCall0( PROCLOOKUP( SFXCAPTURESTOP ) )
	end if

	if( hMatchIdOrKw( "PAUSE", LEXCHECK_POST_SUFFIX ) ) then
		if( is_func ) then return hSfxVoidInExpr( )
		hSfxOptBeginArgs( had_parens )
		hSfxOptEndArgs( had_parens )
		return hSfxCall0( PROCLOOKUP( SFXCAPTUREPAUSE ) )
	end if

	if( hMatchIdOrKw( "RESUME", LEXCHECK_POST_SUFFIX ) ) then
		if( is_func ) then return hSfxVoidInExpr( )
		hSfxOptBeginArgs( had_parens )
		hSfxOptEndArgs( had_parens )
		return hSfxCall0( PROCLOOKUP( SFXCAPTURERESUME ) )
	end if

	if( hMatchIdOrKw( "STATUS", LEXCHECK_POST_SUFFIX ) ) then
		hSfxOptBeginArgs( had_parens )
		hSfxOptEndArgs( had_parens )
		return hSfxCall0( PROCLOOKUP( SFXCAPTURESTATUS ) )
	end if

	if( hMatchIdOrKw( "SAVE", LEXCHECK_POST_SUFFIX ) ) then
		hSfxOptBeginArgs( had_parens )
		expr1 = hMatchExpr( FB_DATATYPE_STRING )
		if( expr1 = NULL ) then return NULL
		hSfxOptEndArgs( had_parens )
		return hSfxCall1( PROCLOOKUP( SFXCAPTURESAVE ), expr1 )
	end if

	if( hMatchIdOrKw( "AVAILABLE", LEXCHECK_POST_SUFFIX ) ) then
		hSfxOptBeginArgs( had_parens )
		hSfxOptEndArgs( had_parens )
		return hSfxCall0( PROCLOOKUP( SFXCAPTUREAVAILABLE ) )
	end if

	if( hMatchIdOrKw( "READ", LEXCHECK_POST_SUFFIX ) ) then
		hSfxOptBeginArgs( had_parens )
		expr1 = hMatchExpr( typeAddrOf( FB_DATATYPE_SINGLE ) )
		if( expr1 = NULL ) then return NULL
		hMatchCOMMA( )
		expr2 = hMatchExpr( FB_DATATYPE_LONG )
		if( expr2 = NULL ) then
			astDelTree( expr1 )
			return NULL
		end if
		hSfxOptEndArgs( had_parens )
		return hSfxCall2( PROCLOOKUP( SFXCAPTUREREAD ), expr1, expr2 )
	end if

	errReport( FB_ERRMSG_EXPECTEDIDENTIFIER )
	return NULL
end function
'' ----------------------------------------------------------------------------
'' Public parser entry points
'' ----------------------------------------------------------------------------

function cSfxStmt _
	( _
		byval tk as FB_TOKEN _
	) as integer

	dim as SEMANTIC_INTRINSIC_SITE semantic_dispatch
	fbSemanticModelIntrinsicBegin(semantic_dispatch)
	dim as string semantic_route

	dim as ASTNODE ptr expr = NULL

	select case as const tk
	case FB_TK_MUSIC
		semantic_route = "hParseMusic"
		expr = hParseMusic( FALSE )

	case FB_TK_SFX
		semantic_route = "hParseSfx"
		expr = hParseSfx( FALSE )

	case FB_TK_MIDI
		semantic_route = "hParseMidi"
		expr = hParseMidi()

	case FB_TK_DEVICE
		semantic_route = "hParseDevice"
		expr = hParseDevice( FALSE )

	case FB_TK_CAPTURE
		semantic_route = "hParseCapture"
		expr = hParseCapture( FALSE )

	case else
		return FALSE
	end select

	fbSemanticModelIntrinsicEnd(semantic_dispatch, "statement", semantic_route, tk, TRUE)

	if( expr <> NULL ) then
		astAdd( expr )
	end if

	return TRUE
end function

function cSfxFunct _
	( _
		byval tk as FB_TOKEN _
	) as ASTNODE ptr

	dim as SEMANTIC_INTRINSIC_SITE semantic_dispatch
	fbSemanticModelIntrinsicBegin(semantic_dispatch)
	dim as string semantic_route

	dim as ASTNODE ptr expr = NULL

	select case as const tk
	case FB_TK_MUSIC
		semantic_route = "hParseMusic"
		expr = hParseMusic( TRUE )

	case FB_TK_SFX
		semantic_route = "hParseSfx"
		expr = hParseSfx( TRUE )

	case FB_TK_MIDI
		semantic_route = "hParseMidi"
		expr = hParseMidi()

	case FB_TK_DEVICE
		semantic_route = "hParseDevice"
		expr = hParseDevice( TRUE )

	case FB_TK_CAPTURE
		semantic_route = "hParseCapture"
		expr = hParseCapture( TRUE )

	case else
		expr = NULL
	end select
	fbSemanticModelIntrinsicEnd(semantic_dispatch, "function", semantic_route, tk, expr <> NULL, expr)
	function = expr

end function

'' end of parser/intrinsics/parser-quirk-sfx.bas
