'' Project: FreeBASIC compiler - symbol and type model
'' -----------------------------------------
''
'' File: symbols/symb-define.bas
''
'' Purpose:
''
''     Manage the symbol table module for defines and macros.
''
'' Responsibilities:
''
''     - maintain the symbol family described below and its ownership
''     - resolve identity, visibility, types, layout, or ABI metadata
''
'' This file intentionally does NOT contain:
''
''     - token scanning or instruction text emission
''

'' symbol table module for defines and macros
''
'' chng: sep/2004 written [v1ctor]
''       jan/2005 updated to use real linked-lists [v1ctor]


#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "tooling/semantic-hooks.bi"
#include once "tooling/semantic-evaluations.bi"

'' These inputs cannot be replayed from a source-content hash. Report actual
'' expansion, including expansion through another macro, to the model owner.
declare sub fbSemanticModelVolatileInput( )
#include once "parser/parser.bi"
#include once "support/containers/hash.bi"
#include once "support/containers/list.bi"
#include once "lexer/lex.bi"
#include once "support/hlp.bi"
#include once "preprocessor/pp.bi"

#include once "datetime.bi"
#include once "string.bi"

declare function fbcGetVerbose() as integer
declare function fbcGetSourceCmdline() as string
declare function fbcGetEntry() as string

type SYMBDEF
	name            as const zstring ptr
	value           as const zstring ptr
	flags           as integer  '' FB_DEFINE_FLAGS_*
	proc            as FBS_DEFINE_PROCZ
end type

private function hDefFile_cb() as string static
	function = env.inf.name
end function

private function hDefPath_cb() as string static
	function = fbGetInputFileParentDir( )
end function

private function hDefFunction_cb() as string
	if( symbGetIsMainProc( parser.currproc ) ) then
		function = FB_MAINPROCNAME
	elseif( symbGetIsModLevelProc( parser.currproc ) ) then
		function = FB_MODLEVELNAME
	else
		function = *symbGetFullProcName( parser.currproc )
	end if
end function

private function hDefLine_cb() as string static
	function = str( lexLineNum( ) )
end function

private function UnixTimeToDateSerial( byval dat as longint ) as double
	'' FreeBASIC date serial zero is 1899-12-30; Unix epoch is serial 25569.
	const UNIX_EPOCH_DATE_SERIAL = 25569#
	const SECONDS_PER_DAY = 86400#
	return UNIX_EPOCH_DATE_SERIAL + (cdbl(dat) / SECONDS_PER_DAY)
end function

private function hParseSourceDateEpoch( byref s as const string, byref seconds as longint ) as boolean
	'' 9999-12-31 23:59:59 UTC is the last second with a four-digit year.
	const LAST_SECOND = 253402300799LL
	const RADIX = 10
	dim as string digits = trim( s )
	dim as longint value = 0

	if( len(digits) = 0 ) then return FALSE

	'' Check before multiplying. Converting a long decimal string to an
	'' unsigned integer first can lose the overflow before we see it.
	for i as integer = 0 to len(digits) - 1
		if( (digits[i] < CHAR_0) or (digits[i] > CHAR_9) ) then return FALSE
		dim as longint digit = digits[i] - CHAR_0
		if( value > (LAST_SECOND - digit) \ RADIX ) then return FALSE
		value = value * RADIX + digit
	next

	seconds = value
	return TRUE
end function

private function hGetCompileTime() as double
	'' Cache the environment setting across modules. Without a fixed
	'' timestamp each expansion still reads the current local time.
	static as integer checked = FALSE, fixedtime = FALSE
	static as double source_date_epoch

	if( checked = FALSE ) then
		checked = TRUE
		dim as string setting = environ( "SOURCE_DATE_EPOCH" )
		if( len(setting) > 0 ) then
			dim as longint seconds
			if( hParseSourceDateEpoch( setting, seconds ) ) then
				source_date_epoch = UnixTimeToDateSerial( seconds )
				fixedtime = TRUE
			else
				errReportEx( FB_ERRMSG_MALFORMEDSOURCEDATEEPOCH, NULL )
			end if
		end if
	end if

	if( fixedtime ) then return source_date_epoch
	return now()
end function

private function hDefDate_cb() as string static
	fbSemanticModelVolatileInput( )
	function = format( hGetCompileTime(), "mm-dd-yyyy" )
end function

private function hDefDateISO_cb() as string static
	fbSemanticModelVolatileInput( )
	function = format( hGetCompileTime(), "yyyy-mm-dd" )
end function

private function hDefTime_cb() as string static
	fbSemanticModelVolatileInput( )
	function = format( hGetCompileTime(), "hh:nn:ss" )
end function

private function hDefMultithread_cb() as string static
	function = str( env.clopt.multithreaded )
end function

private function hDefCmdline_cb() as string
	fbSemanticModelVolatileInput( )
	dim as string cmdline = fbcGetSourceCmdline()
	'' String defines are literals, so quotes in the source text must be doubled.
	function = hReplace( cmdline, QUOTE, QUOTE + QUOTE )
end function

private function hDefVerbose_cb() as string
	function = str( fbcGetVerbose() )
end function

private function hDefArch_cb() as string
	dim as const zstring ptr arch = fbGetFbcArch()
	if( arch = NULL ) then
		function = ""
	else
		function = *arch
	end if
end function

private function hDefEntry_cb() as string
	dim as string entry = fbcGetEntry()
	function = hReplace( entry, QUOTE, QUOTE + QUOTE )
end function

private function hDefExport_cb() as string
	function = str( fbGetOption( FB_COMPOPT_EXPORT ) )
end function

private function hDefPic_cb() as string
	function = str( fbGetOption( FB_COMPOPT_PIC ) )
end function

private function hDefGosubSetjmp_cb() as string
	function = str( fbGetOption( FB_COMPOPT_GOSUBSETJMP ) )
end function

private function hDefVaListAsPtr_cb() as string
	function = str( fbGetOption( FB_COMPOPT_VALISTASPTR ) )
end function

private function hDefNoThiscall_cb() as string
	function = str( fbGetOption( FB_COMPOPT_NOTHISCALL ) )
end function

private function hDefNoFastcall_cb() as string
	function = str( fbGetOption( FB_COMPOPT_NOFASTCALL ) )
end function

private function hDefReturnInFlts_cb() as string
	function = str( fbGetOption( FB_COMPOPT_RETURNINFLTS ) )
end function

private function hDefNoBuiltins_cb() as string
	function = str( fbGetOption( FB_COMPOPT_NOBUILTINS ) )
end function

private function hDefNoCmdline_cb() as string
	function = str( fbGetOption( FB_COMPOPT_NOCMDLINE ) )
end function

private function hDefOptAbstract_cb() as string
	function = str( fbGetOption( FB_COMPOPT_OPTABSTRACT ) )
end function

private function hDefOptByval_cb() as string
	function = str( env.opt.parammode = FB_PARAMMODE_BYVAL )
end function

private function hDefOptDynamic_cb() as string
	function = str( env.opt.dynamic = TRUE )
end function

private function hDefOptEscape_cb() as string
	function = str( env.opt.escapestr = TRUE )
end function

private function hDefOptExplicit_cb() as string
	function = str( env.opt.explicit = TRUE )
end function

private function hDefOptPrivate_cb() as string
	function = str( env.opt.procpublic = FALSE )
end function

private function hDefOptProfile_cb() as string
	function = str( env.opt.procprofile = TRUE )
end function

private function hDefOptGosub_cb() as string
	function = str( env.opt.gosub = TRUE )
end function

private function hDefGui_cb () as string
	function = str( env.clopt.modeview = FB_MODEVIEW_GUI )
end function

private function hDefOptimize_cb () as string
	function = str( fbGetOption( FB_COMPOPT_OPTIMIZELEVEL ) )
end function

private function hDefProfile_cb () as string
	function = str( fbGetOption( FB_COMPOPT_PROFILE ) )
end function

private function hDefOutExe_cb() as string
	function = str( env.clopt.outtype = FB_OUTTYPE_EXECUTABLE )
end function

private function hDefOutLib_cb() as string
	function = str( env.clopt.outtype = FB_OUTTYPE_STATICLIB )
end function

private function hDefOutDll_cb() as string
	function = str( env.clopt.outtype = FB_OUTTYPE_DYNAMICLIB )
end function

private function hDefOutObj_cb() as string
	function = str( env.clopt.outtype = FB_OUTTYPE_OBJECT )
end function

private function hDefDebug_cb() as string
	function = str( env.clopt.debug )
end function

'' __FB_ERR__ is a public bit mask. Keep the bit values independent
'' of the option table order and of FreeBASIC's all-bits-set TRUE.
enum FB_ERR_FLAG explicit
	errorcheck      = &h0001
	resumeerr       = &h0002
	extraerrchk     = &h0004
	arrayboundchk   = &h0008
	nullptrchk      = &h0010
	assertions      = &h0020
	debuginfo       = &h0040
	debug           = &h0080
	errlocation     = &h0100
	unwindinfo      = &h0200
	arraydimschk    = &h0400
end enum

private function hDefErr_cb() as string
	dim as integer res = 0

	if( env.clopt.errorcheck ) then
		res or= FB_ERR_FLAG.errorcheck
	end if

	if( env.clopt.resumeerr ) then
		res or= FB_ERR_FLAG.resumeerr
	end if

	if( env.clopt.extraerrchk ) then
		res or= FB_ERR_FLAG.extraerrchk
	end if

	if( env.clopt.arrayboundchk ) then
		res or= FB_ERR_FLAG.arrayboundchk
	end if

	if( env.clopt.nullptrchk ) then
		res or= FB_ERR_FLAG.nullptrchk
	end if

	if( env.clopt.assertions ) then
		res or= FB_ERR_FLAG.assertions
	end if

	if( env.clopt.debuginfo ) then
		res or= FB_ERR_FLAG.debuginfo
	end if

	if( env.clopt.debug ) then
		res or= FB_ERR_FLAG.debug
	end if

	if( env.clopt.errlocation ) then
		res or= FB_ERR_FLAG.errlocation
	end if

	if( env.clopt.unwindinfo ) then
		res or= FB_ERR_FLAG.unwindinfo
	end if

	if( env.clopt.arraydimschk ) then
		res or= FB_ERR_FLAG.arraydimschk
	end if

	function = str( res )
end function

private function hDefLang_cb() as string static
	function = fbGetLangName( env.clopt.lang )
end function

private function hDefBackend_cb() as string static
	function = fbGetBackendName( env.clopt.backend )
end function

private function hDefFpu_cb() as string static
	function = ""

	select case fbGetOption( FB_COMPOPT_FPUTYPE )
	case FB_FPUTYPE_FPU
		return "x87"
	case FB_FPUTYPE_SSE
		return "sse"
	case FB_FPUTYPE_NEON
		return "neon"
	case else
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
	end select
end function

private function hDefFpmode_cb() as string static
	function = ""

	select case fbGetOption( FB_COMPOPT_FPMODE )
	case FB_FPMODE_PRECISE
		return "precise"
	case FB_FPMODE_FAST
		return "fast"
	case else
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
	end select
end function

private function hDefGcc_cb() as string static
	function = str( (env.clopt.backend = FB_BACKEND_GCC) )
end function

private function hDefAsm_cb() as string
	function = ""

	select case( env.clopt.asmsyntax )
	case FB_ASMSYNTAX_INTEL : function = "intel"
	case FB_ASMSYNTAX_ATT   : function = "att"
	case else
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
	end select
end function

private function hMacro_getArgZ( byval argtb as LEXPP_ARGTB ptr, byval num as integer = 0 ) as zstring ptr
	dim as zstring ptr res = NULL
	if( (argtb = NULL) orelse (num < 0) orelse (num >= FB_MAXDEFINEARGS) orelse (num >= argtb->count) ) then
		return NULL
	end if

	if( env.inf.format = FBFILE_FORMAT_ASCII ) then
		var dt = argtb->tb(num).text.data
		if( dt = NULL ) then
			return null
		end if
		ZstrAssign(@res, dt)
	else
		var dt = argtb->tb(num).textw.data
		if( dt = NULL ) then
			return null
		end if
		ZstrAssignW(@res, dt)
	end if

	return res

end function

private function hMacro_getArgW( byval argtb as LEXPP_ARGTB ptr, byval num as integer = 0, byref arglen as integer = 0 ) as wstring ptr

	static as DWSTRING res
	DWstrAssign( res, NULL )
	arglen = 0
	if( (argtb = NULL) orelse (num < 0) orelse (num >= FB_MAXDEFINEARGS) orelse (num >= argtb->count) ) then
		return NULL
	end if

	if( env.inf.format = FBFILE_FORMAT_ASCII ) then
		var dt = argtb->tb(num).text.data
		if( dt = NULL ) then
			return null
		end if
		DWstrConcatAssignA(res, dt)
	else
		var dt = argtb->tb(num).textw.data
		if( dt = NULL ) then
			return null
		end if
		DWstrConcatAssign(res, dt)
	end if
	arglen = res.len

	return res.data

end function

#define hIsTokenEndOfStream()  ((lexGetToken() = FB_TK_EOL) orelse (lexGetToken() = FB_TK_EOF))

private sub hArgAppendLFCHAR( )
	'' Add an end of expression marker so that the parser
	'' doesn't read past the end of the expression text
	'' by appending an LFCHAR to the end of the expression
	'' It would be better to use the explicit EOF character,
	'' but we can't appened an extra NUL character to a zstring

	'' ascii
	if( env.inf.format = FBFILE_FORMAT_ASCII ) then
		DZstrConcatAssign( lex.ctx->deftext, LFCHAR )
		lex.ctx->defptr = lex.ctx->deftext.data
		lex.ctx->deflen += len( LFCHAR )
	'' unicode
	else
		DWstrConcatAssignA( lex.ctx->deftextw, LFCHAR )
		lex.ctx->defptrw = lex.ctx->deftextw.data
		lex.ctx->deflen += len( LFCHAR )
	end if
end sub

private sub hArgInsertArgA( byval arg as zstring ptr )
	'' ascii
	if( env.inf.format = FBFILE_FORMAT_ASCII ) then
		DZstrAssign( lex.ctx->deftext, *arg )
		lex.ctx->defptr = lex.ctx->deftext.data
		lex.ctx->deflen += len( *arg )
	'' unicode
	else
		DWstrAssignA( lex.ctx->deftextw, *arg )
		lex.ctx->defptrw = lex.ctx->deftextw.data
		lex.ctx->deflen += len( *arg )
	end if
end sub

private sub hArgInsertArgW( byval arg as wstring ptr )
	'' ascii
	if( env.inf.format = FBFILE_FORMAT_ASCII ) then
		DZstrAssignW( lex.ctx->deftext, *arg )
		lex.ctx->defptr = lex.ctx->deftext.data
		lex.ctx->deflen += len( *arg )
	'' unicode
	else
		DWstrAssign( lex.ctx->deftextw, *arg )
		lex.ctx->defptrw = lex.ctx->deftextw.data
		lex.ctx->deflen += len( *arg )
	end if
end sub


private function hCanPushEvalCtx( ) as integer
	'' Evaluation pushes share the include context array, but do not increase
	'' env.includerec. Checking only named include depth misses nested callback
	'' evaluations at the last allocated slot. Equality also remains defined
	'' when the current lexer is an isolated token probe outside that array.
	return (env.includerec < FB_MAXINCRECLEVEL) and _
		(lex.ctx <> @lex.ctxTB(FB_MAXINCRECLEVEL))
end function

private function hMacro_EvalZ( byval arg as zstring ptr, byref errnum as integer ) as string

	'' the expression should have already been handled in hLoadMacro|hLoadMacroW
	'' so, if we do get here, just pass the argument back as-is
	dim as string res = ""

	if( hCanPushEvalCtx( ) = FALSE ) then
		errnum = FB_ERRMSG_RECLEVELTOODEEP
		return res
	end if

	if( arg ) then

		'' create a lightweight context push for the lexer
		'' like an include file, but no named include file
		'' - text to expand is to be loaded in LEX.CTX->DEFTEXT[W]
		'' - use the parser to build an AST for the literal result

		dim as longint semantic_evaluation = fbSemanticModelEvaluationBegin(lex.ctx, "constant-expression", arg, len(*arg), FALSE)
		lexPushCtx( )
		lexInit( LEX_TKCTX_CONTEXT_EVAL )

		'' prevent cExpression from writing to .pp.bas file
		lex.ctx->reclevel += 1

		hArgInsertArgA( arg )
		hArgAppendLFCHAR()
		fbSemanticModelEvaluationBuffer(semantic_evaluation)

		dim expr as ASTNODE ptr = cExpression( )
		var errmsg = FB_ERRMSG_OK

		if( expr <> NULL ) then
			expr = astOptimizeTree( expr )

			if( astIsCONST( expr ) ) then
				res = astConstFlushToStr( expr )

				'' any tokens still in the buffer? cExpression() should have used them all
				if( not hIsTokenEndOfStream() ) then
					errmsg = FB_ERRMSG_SYNTAXERROR
				end if
			elseif( astIsConstant( expr ) ) then
				res = *symbGetConstStrAsStr( expr->sym )
				'' any tokens still in the buffer? cExpression() should have used them all
				if( not hIsTokenEndOfStream() ) then
					errmsg = FB_ERRMSG_SYNTAXERROR
				end if
				astDelTree( expr )
			else
				astDelTree( expr )
				errmsg = FB_ERRMSG_EXPECTEDCONST
				res = !"\000"
			end if
		else
			errmsg = FB_ERRMSG_SYNTAXERROR
		end if

		lex.ctx->reclevel -= 1

		fbSemanticModelEvaluationEnd(semantic_evaluation, strptr(res), len(res), FALSE, errmsg)
		lexPopCtx( )

		if( errmsg <> FB_ERRMSG_OK ) then
			'' The evaluation context has already been popped. Scanning here
			'' would re-enter the outer macro while its callback is still active.
			'' Let the macro loader report the failure and discard this result.
			errnum = errmsg
		end if

	end if

	return res

end function

private function hMacro_EvalW( byval arg as wstring ptr, byref errnum as integer ) as wstring ptr

	'' the expression should have already been handled in hLoadMacro|hLoadMacroW
	'' so, if we do get here, just pass the argument back as-is
	'' The compiler has no built-in variable-length WSTRING type. Keep the
	'' callback result in DWSTRING so it remains valid until the lexer consumes it.

	static as DWSTRING res
	DWStrAssign( res, NULL )

	if( hCanPushEvalCtx( ) = FALSE ) then
		errnum = FB_ERRMSG_RECLEVELTOODEEP
		return res.data
	end if

	if( arg ) then

		'' create a lightweight context push for the lexer
		'' like an include file, but no named include file
		'' - text to expand is to be loaded in LEX.CTX->DEFTEXT[W]
		'' - use the parser to build an AST for the literal result

		dim as longint semantic_evaluation = fbSemanticModelEvaluationBegin(lex.ctx, "constant-expression", arg, len(*arg), TRUE)
		lexPushCtx( )
		lexInit( LEX_TKCTX_CONTEXT_EVAL )

		'' prevent cExpression from writing to .pp.bas file
		lex.ctx->reclevel += 1

		hArgInsertArgW( arg )
		hArgAppendLFCHAR()
		fbSemanticModelEvaluationBuffer(semantic_evaluation)

		dim expr as ASTNODE ptr = cExpression( )
		var errmsg = FB_ERRMSG_OK

		if( expr <> NULL ) then
			expr = astOptimizeTree( expr )

			if( astIsCONST( expr ) ) then
				DWStrAssign( res, astConstFlushToWstr( expr ) )

				'' any tokens still in the buffer? cExpression() should have used them all
				if( not hIsTokenEndOfStream() ) then
					errmsg = FB_ERRMSG_SYNTAXERROR
				end if
			elseif( astIsConstant( expr ) ) then
				DWStrAssign( res, symbGetConstStrAsWstr( expr->sym ) )
				'' any tokens still in the buffer? cExpression() should have used them all
				if( not hIsTokenEndOfStream() ) then
					errmsg = FB_ERRMSG_SYNTAXERROR
				end if
				astDelTree( expr )
			else
				astDelTree( expr )
				errmsg = FB_ERRMSG_EXPECTEDCONST
				DWStrAssign( res, !"\u0000" )
			end if
		else
			errmsg = FB_ERRMSG_SYNTAXERROR
		end if

		lex.ctx->reclevel -= 1

		fbSemanticModelEvaluationEnd(semantic_evaluation, res.data, res.len, TRUE, errmsg)
		lexPopCtx( )

		if( errmsg <> FB_ERRMSG_OK ) then
			'' Recovery belongs to the caller after this callback returns, not
			'' to the restored outer lexer context while expansion is active.
			errnum = errmsg
		end if

	end if

	return res.data

end function

private function hDefUniqueIdPush_cb( byval argtb as LEXPP_ARGTB ptr, byref errnum as integer ) as string

	'' __FB_UNIQUEID_PUSH__( STACKID )

	''  if skipping over code, don't cause side effects
	if( pp.skipping ) then
		return ""
	end if

	var id = hMacro_getArgZ( argtb )
	if( id = null ) then
		errnum = FB_ERRMSG_ARGCNTMISMATCH
		return ""
	end if

	var stk = cast(SYMB_DEF_UniqueId_Stack ptr, hashLookup(@symb.def.uniqueid.dict, id))

	if( stk = NULL ) then
		stk = xcallocate(len(SYMB_DEF_UniqueId_Stack))
		hashAdd(@symb.def.uniqueid.dict, id, stk, cuint( INVALID ))
	else
		ZstrFree(id)
	end if

	var elm = cast(SYMB_DEF_UniqueId_Elm ptr, xallocate(len(SYMB_DEF_UniqueId_Elm)))

	var uid = symbUniqueId(true)
	elm->name = xallocate(len(*uid)+1)
	*elm->name = *uid
	elm->prev = stk->top

	stk->top = elm

	return ""
end function

private function hDefUniqueId_cb( byval argtb as LEXPP_ARGTB ptr, byref errnum as integer ) as string

	'' __FB_UNIQUEID__( STACKID )

	''  if skipping over code, don't cause side effects
	if( pp.skipping ) then
		return ""
	end if

	var id = hMacro_getArgZ( argtb )
	if( id = null ) then
		errnum = FB_ERRMSG_ARGCNTMISMATCH
		return ""
	end if

	var stk = cast(SYMB_DEF_UniqueId_Stack ptr, hashLookup(@symb.def.uniqueid.dict, id))

	ZstrFree(id)

	if( stk <> NULL ) then
		if( stk->top <> NULL ) then
			return *stk->top->name
		end if
	end if

	return ""
end function

private function hDefUniqueIdPop_cb( byval argtb as LEXPP_ARGTB ptr, byref errnum as integer ) as string

	'' __FB_UNIQUEID_POP__( STACKID )

	''  if skipping over code, don't cause side effects
	if( pp.skipping ) then
		return ""
	end if

	var id = hMacro_getArgZ( argtb )
	if( id = null ) then
		errnum = FB_ERRMSG_ARGCNTMISMATCH
		return ""
	end if

	var stk = cast(SYMB_DEF_UniqueId_Stack ptr, hashLookup(@symb.def.uniqueid.dict, id))

	ZstrFree(id)

	if( stk <> NULL ) then
		if( stk->top <> NULL ) then
			deallocate(stk->top->name)
			stk->top = stk->top->prev
		else
			errnum = FB_ERRMSG_SYNTAXERROR
		end if
	else
		errnum = FB_ERRMSG_SYNTAXERROR
	end if

	return ""
end function

private function hDefArgCount_cb( byval argtb as LEXPP_ARGTB ptr, byref errnum as integer ) as string

	'' __FB_ARG_COUNT__( ARGS... )

	if( argtb ) then
		return str( argtb->count )
	end if
	return str(0)
end function

private function hDefArgExtract_cb( byval argtb as LEXPP_ARGTB ptr, byref errnum as integer ) as string

	'' __FB_ARG_EXTRACT__(NUMARG, ARGS...)
	'' Returns empty string on invalid index, rather than compile error

	var res = ""
	var numStr = hMacro_getArgZ( argtb, 0 )

	if( numStr <> NULL ) then
		'' Is NUMARG a number
		'' Val returns 0 on failure which we can't detect from a valid 0
		'' so check and construct the number manually

		dim as string varstr = hMacro_EvalZ( numStr, errnum )
		dim as long index

		if( (hStr2long( varstr, index ) = FALSE) orelse (index < 0) ) then
			errnum = FB_ERRMSG_SYNTAXERROR
		elseif( (argtb <> NULL) andalso (index < argtb->count - 1) ) then
			var argString = hMacro_getArgZ( argtb, 1 )
			dim varArgs() as string
			'' The variadic tail is stored as one string. Only index
			'' arguments actually found when splitting that string.
			if( index < hStr2Args( argString, varArgs() ) ) then
				res = varArgs(index)
			end if
			ZstrFree( argString )
		end if

		ZStrFree(numStr)

	else '' No args
		errnum = FB_ERRMSG_ARGCNTMISMATCH
	end if
	return res

end function

'' A positive count emits fixed-size groups, a negative one emits
'' successive tails. Limit the step before negating it so LONG_MIN is
'' safe even on 32-bit hosts. A count of zero bypasses splitting.
private function hArgListStep( byval amount as long, byval remaining as integer ) as integer
	if( (amount >= remaining) orelse (amount <= -remaining) ) then
		return remaining
	end if
	return abs( amount )
end function

'' These zero-based positions must match the intrinsic parameter table.
'' Narrow and wide callbacks use the same calling convention.
const LISTEXPAND_ARGS = 2
const SPLIT_DEFAULT = 2
const IIF_FALSE_EXPR = 2

private function hDefArgListExpandZ_cb( byval argtb as LEXPP_ARGTB ptr, byref errnum as integer ) as string

	'' __FB_ARG_LISTEXPAND__(MACRONAME, MACROARGCOUNT, ARGS...)
	'' MacroName     : the name of the macro used for extension calls.
	'' MacroArgCount : the number of parameters for the MacroName macro.Expand the parameter list Args according to the MacroArgCount value.
	''                 1, MacroArgCount>0, pass MacroArgCount parameters each time;
	'                  2, MacroArgCount=0, pass all parameters;
	''                 3, MacroArgCount<0, for each parameter passed, the previous MacroArgCount parameters are automatically removed on the next pass.
	'' args...       : argument list(The number of Args parameters passed may not be an integer multiple of MacroArgCount.)

	/'
	#macro m( arg... )
	    #print "   "##arg
	#endmacro

	#print "1. MacroArgCount=0:"
	__FB_ARG_LISTEXPAND__( m, 0, Hello1, Hello2, Hello3, Hello4)
	#print "2. MacroArgCount>0:"
	__FB_ARG_LISTEXPAND__( m, 1, Hello1, Hello2, Hello3, Hello4)
	#print "3. MacroArgCount<0:"
	__FB_ARG_LISTEXPAND__( m, -1, Hello1, Hello2, Hello3, Hello4)
	'/

	/' Compiler output:
	   1. MacroArgCount=0:
	      Hello1, Hello2, Hello3, Hello4
	   2. MacroArgCount>0:
	      Hello1
	      Hello2
	      Hello3
	      Hello4
	   3. MacroArgCount<0:
	      Hello1, Hello2, Hello3, Hello4
	      Hello2, Hello3, Hello4
	      Hello3, Hello4
	      Hello4
	'/

	dim as DZSTRING res
	var macroName = hMacro_getArgZ( argtb, 0 )
	var numStr = hMacro_getArgZ( argtb, 1 )

	if( (macroName = NULL) orelse (numStr = NULL) orelse (argtb = NULL) orelse (argtb->count <= LISTEXPAND_ARGS) ) then
		errnum = FB_ERRMSG_ARGCNTMISMATCH
	else
		dim as long amount
		dim as string number = hMacro_EvalZ( numStr, errnum )
		if( hStr2long( number, amount ) ) then
			var argStr = hMacro_getArgZ( argtb, LISTEXPAND_ARGS )
			if( amount = 0 ) then
				DZstrConcatAssign( res, macroName )
				DZstrConcatAssign( res, "(" )
				DZstrConcatAssign( res, argStr )
				DZstrConcatAssign( res, ")" )
			else
				dim varArgs() as string
				var count = hStr2Args( argStr, varArgs() )
				dim as integer first = 0
				while( first < count )
					var advance = hArgListStep( amount, count - first )
					var last = count - 1
					if( amount > 0 ) then
						last = first + advance - 1
					end if
					if( first > 0 ) then
						DZstrConcatAssign( res, NEWLINE )
					end if
					DZstrConcatAssign( res, macroName )
					DZstrConcatAssign( res, "(" )
					for i as integer = first to last
						if( i > first ) then
							DZstrConcatAssign( res, "," )
						end if
						DZstrConcatAssign( res, strptr( varArgs(i) ) )
					next
					DZstrConcatAssign( res, ")" )
					first += advance
				wend
			end if
			ZstrFree( argStr )
		end if
	end if

	ZstrFree( numStr )
	ZstrFree( macroName )
	dim as string result
	if( res.data <> NULL ) then
		result = *res.data
		DZstrAllocate( res, 0 )
	end if
	return result
end function

private function hDefArgListExpandW_cb( byval argtb as LEXPP_ARGTB ptr, byref errnum as integer ) as wstring ptr

	'' __FB_ARG_LISTEXPAND__(MACRONAME, MACROARGCOUNT, ARGS...)
	'' Returns empty string on invalid index, rather than compile error

	static as DWSTRING res
	DWstrAllocate( res, 0 )
	'' hMacro_getArgW reuses its buffer on the next call.
	dim as DWSTRING macroName
	DWstrAssign( macroName, hMacro_getArgW( argtb, 0 ) )
	var numStr = hMacro_getArgW( argtb, 1 )

	if( (macroName.data = NULL) orelse (numStr = NULL) orelse (argtb = NULL) orelse (argtb->count <= LISTEXPAND_ARGS) ) then
		errnum = FB_ERRMSG_ARGCNTMISMATCH
	else
		dim as long amount
		var number = hMacro_EvalW( numStr, errnum )
		if( (number <> NULL) andalso hWStr2long( *number, amount ) ) then
			var argStr = hMacro_getArgW( argtb, LISTEXPAND_ARGS )
			if( amount = 0 ) then
				DWstrConcatAssign( res, macroName.data )
				DWstrConcatAssignA( res, "(" )
				DWstrConcatAssign( res, argStr )
				DWstrConcatAssignA( res, ")" )
			else
				dim varArgs() as DWSTRING
				var count = hWStr2Args( argStr, varArgs() )
				dim as integer first = 0
				while( first < count )
					var advance = hArgListStep( amount, count - first )
					var last = count - 1
					if( amount > 0 ) then
						last = first + advance - 1
					end if
					if( first > 0 ) then
						DWstrConcatAssignA( res, NEWLINE )
					end if
					DWstrConcatAssign( res, macroName.data )
					DWstrConcatAssignA( res, "(" )
					for i as integer = first to last
						if( i > first ) then
							DWstrConcatAssignA( res, "," )
						end if
						DWstrConcatAssign( res, varArgs(i).data )
					next
					DWstrConcatAssignA( res, ")" )
					first += advance
				wend
				'' DWSTRING has no destructor. Each copied argument owns its data.
				for i as integer = 0 to count - 1
					DWstrAllocate( varArgs(i), 0 )
				next
			end if
		end if
	end if

	DWstrAllocate( macroName, 0 )
	return res.data
end function

private function hDefArgLeft_cb( byval argtb as LEXPP_ARGTB ptr, byref errnum as integer) as string

	'' __FB_ARG_LEFTTOF__( ARG, SEP [, RET = ""] )

	dim as DZSTRING res
	DZstrZero( res )
	var arg = hMacro_getArgZ( argtb, 0 )
	var sep = hMacro_getArgZ( argtb, 1 )
	var ret = hMacro_getArgZ( argtb, SPLIT_DEFAULT )

	if( (arg <> NULL) andalso (sep <> NULL) ) then
		dim tokens() as string
		var numtoks = hStr2Tok(arg, tokens())

		if( numtoks > 0 ) then
			hUcase(sep, sep)

			for i as integer = 0 to numtoks-1
				if( ucase(tokens(i)) = *sep ) then
					for j as integer = 0 to i - 1
						if( j > 0 ) then
							DZstrConcatAssign( res, " " )
						end if
						DZstrConcatAssign( res, strptr( tokens(j) ) )
					next
					exit for
				end if
			next

			if( (res.len = 0) andalso (ret <> NULL) ) then
				DZstrAssign( res, ret )
			end if
		else
			errnum = FB_ERRMSG_SYNTAXERROR
		end if
	else
		errnum = FB_ERRMSG_ARGCNTMISMATCH
	end if

	ZstrFree(ret)
	ZstrFree(sep)
	ZstrFree(arg)

	if( res.data <> NULL ) then
		function = *res.data
		DZstrAllocate( res, 0 )
	else
		function = ""
	end if

end function

private function hDefArgRight_cb( byval argtb as LEXPP_ARGTB ptr, byref errnum as integer ) as string

	'' __FB_ARG_RIGHTOF__( ARG, SEP [, RET = ""] )

	dim as DZSTRING res
	DZstrZero( res )
	var arg = hMacro_getArgZ( argtb, 0 )
	var sep = hMacro_getArgZ( argtb, 1 )
	var ret = hMacro_getArgZ( argtb, SPLIT_DEFAULT )

	if( (arg <> NULL) andalso (sep <> NULL) ) then
		dim tokens() as string
		var numtoks = hStr2Tok(arg, tokens())

		if( numtoks > 0 ) then
			hUcase(sep, sep)

			for i as integer = 0 to numtoks-1
				if( ucase(tokens(i)) = *sep ) then
					for j as integer = i + 1 to numtoks-1
						if( res.len > 0 ) then
							DZstrConcatAssign( res, " " )
						end if
						DZstrConcatAssign( res, strptr( tokens(j) ) )
					next
					exit for
				end if
			next
			if( (res.len = 0) andalso (ret <> NULL) ) then
				DZstrAssign( res, ret )
			end if
		else
			errnum = FB_ERRMSG_SYNTAXERROR
		end if
	else
		errnum = FB_ERRMSG_ARGCNTMISMATCH
	end if

	ZstrFree(ret)
	ZstrFree(sep)
	ZstrFree(arg)

	if( res.data <> NULL ) then
		function = *res.data
		DZstrAllocate( res, 0 )
	else
		function = ""
	end if

end function

private function hDefJoinZ_cb( byval argtb as LEXPP_ARGTB ptr, byref errnum as integer ) as string

	'' __FB_JOIN__( L, R )

	var res = ""
	var l = hMacro_getArgZ( argtb, 0 )
	var r = hMacro_getArgZ( argtb, 1 )

	if( (l <> NULL) andalso (r <> NULL) ) then
		res = *l + *r
	else
		errnum = FB_ERRMSG_ARGCNTMISMATCH
	end if

	ZstrFree(l)
	ZstrFree(r)

	function = res

end function

private function hDefJoinW_cb( byval argtb as LEXPP_ARGTB ptr, byref errnum as integer ) as wstring ptr

	'' __FB_JOIN__( L, R )

	static as DWSTRING res, l, r

	DWstrAssign( res, NULL )
	DWstrAssign( l, hMacro_getArgW( argtb, 0 ) )
	DWstrAssign( r, hMacro_getArgW( argtb, 1 ) )

	if( (l.data <> NULL) and (r.data <> NULL) ) then
		DWstrConcatAssign( res, l.data )
		DWstrConcatAssign( res, r.data )
	else
		errnum = FB_ERRMSG_ARGCNTMISMATCH
	end if

	function = res.data

end function

private function hDefQuoteZ_cb( byval argtb as LEXPP_ARGTB ptr, byref errnum as integer ) as string

	'' __FB_QUOTE__( arg )

	var arg = hMacro_getArgZ( argtb, 0 )
	var res = ""

	if( arg <> NULL ) then
		'' don't escape, preserve the sequences as-is
		res += "$" + QUOTE
		res += hReplace( arg, QUOTE, QUOTE + QUOTE )
		res += QUOTE
	else
		'' If it's empty, produce an empty string ("")
		res += QUOTE + QUOTE
	end if

	ZstrFree(arg)

	function = res

end function

private function hDefQuoteW_cb( byval argtb as LEXPP_ARGTB ptr, byref errnum as integer ) as wstring ptr

	'' __FB_QUOTE__( arg )

	dim as integer arglen
	var arg = hMacro_getArgW( argtb, 0, arglen )
	static as DWSTRING res, quotew, quotequotew, dollarquotew

	DWstrAssign( res, NULL )
	if( quotew.data = NULL ) then
		DWstrAssignA( quotew, QUOTE )
		DWstrAssignA( quotequotew, QUOTE )
		DWstrConcatAssignA( quotequotew, QUOTE )
		DWstrAssignA( dollarquotew, "$" )
		DWstrConcatAssignA( dollarquotew, QUOTE )
	end if

	'' Only if not empty ("..." param can be empty)
	if( arg <> NULL ) then
		'' don't escape, preserve the sequences as-is
		DWstrConcatAssign( res, dollarquotew.data )
		DWstrConcatAssign( res, hReplaceW( arg, quotew.data, quotequotew.data, arglen ) )
		DWstrConcatAssign( res, quotew.data )
	else
		'' If it's empty, produce an empty string ("")
		DWstrConcatAssign( res, quotequotew.data )
	end if

	function = res.data

end function

private function hDefUnquoteZ_cb( byval argtb as LEXPP_ARGTB ptr, byref errnum as integer ) as string

	'' __FB_UNQUOTE__( arg )

	var arg = hMacro_getArgZ( argtb, 0 )
	var res = ""
	const DOLLAR_QUOTED_PREFIX_LENGTH = 2
	const ESCAPED_QUOTED_PREFIX_LENGTH = 2
	const QUOTED_STRING_DELIMITER_LENGTH = 2

	'' arg must be of the form [$]"[text]"
	if( arg <> NULL ) then
		var length = len(*arg)

		'' $"[text]"?
		if( (length >= DOLLAR_QUOTED_PREFIX_LENGTH + 1) andalso ((arg[0] = asc( "$" )) and (arg[1] = asc(QUOTE)) and (arg[length-1] = asc(QUOTE))) ) then
			res = hReplace( mid( *arg, DOLLAR_QUOTED_PREFIX_LENGTH + 1, length-DOLLAR_QUOTED_PREFIX_LENGTH-1 ), QUOTE + QUOTE, QUOTE )

		'' !"[escaped text]"?
		elseif( (length >= ESCAPED_QUOTED_PREFIX_LENGTH + 1) andalso ((arg[0] = asc( "!" )) and (arg[1] = asc(QUOTE)) and (arg[length-1] = asc(QUOTE))) ) then
			res = hReplace( mid( *arg, ESCAPED_QUOTED_PREFIX_LENGTH + 1, length-ESCAPED_QUOTED_PREFIX_LENGTH-1 ), QUOTE + QUOTE, QUOTE )
			dim as integer textlen, isunicode
			res = *hUnescape( hReEscape( strptr( res ), textlen, isunicode ) )

		'' "[text]"?
		elseif( (length >= QUOTED_STRING_DELIMITER_LENGTH) andalso ((arg[0] = asc(QUOTE)) and (arg[length-1] = asc(QUOTE))) ) then
			res = hReplace( mid( *arg, QUOTED_STRING_DELIMITER_LENGTH, length-QUOTED_STRING_DELIMITER_LENGTH ), QUOTE + QUOTE, QUOTE )
			if( env.opt.escapestr ) then
				dim as integer textlen, isunicode
				res = *hUnescape( hReEscape( strptr( res ), textlen, isunicode ) )
			end if

		'' anything else, return as-is
		else
			res = *arg
		end if
	end if

	ZstrFree(arg)

	function = res

end function

private function hDefUnquoteW_cb( byval argtb as LEXPP_ARGTB ptr, byref errnum as integer ) as wstring ptr

	'' __FB_UNQUOTE__( arg )

	dim as integer arglen
	var arg = hMacro_getArgW( argtb, 0, arglen )
	static as DWSTRING res, quotew, quotequotew
	const DOLLAR_QUOTED_PREFIX_LENGTH = 2
	const ESCAPED_QUOTED_PREFIX_LENGTH = 2
	const QUOTED_STRING_DELIMITER_LENGTH = 2

	DWstrAssign( res, NULL )
	if( quotew.data = NULL ) then
		DWstrAssignA( quotew, QUOTE )
		DWstrAssignA( quotequotew, QUOTE )
		DWstrConcatAssignA( quotequotew, QUOTE )
	end if

	'' arg must be of the form [$]"[text]"
	if( arg <> NULL ) then
		var length = arglen

		'' $"[text]"?
		if( (length >= DOLLAR_QUOTED_PREFIX_LENGTH + 1) andalso ((arg[0] = asc( "$" )) and (arg[1] = asc(QUOTE)) and (arg[length-1] = asc(QUOTE))) ) then
			DWstrAssign( res, hReplaceW( @arg[DOLLAR_QUOTED_PREFIX_LENGTH], quotequotew.data, quotew.data, _
									 length-DOLLAR_QUOTED_PREFIX_LENGTH-1 ) )

		'' !"[escaped text]"?
		elseif( (length >= ESCAPED_QUOTED_PREFIX_LENGTH + 1) andalso ((arg[0] = asc( "!" )) and (arg[1] = asc(QUOTE)) and (arg[length-1] = asc(QUOTE))) ) then
			DWstrAssign( res, hReplaceW( @arg[ESCAPED_QUOTED_PREFIX_LENGTH], quotequotew.data, quotew.data, _
									 length-ESCAPED_QUOTED_PREFIX_LENGTH-1 ) )
			dim as integer textlen
			DWstrAssign( res, hReEscapeW( res.data, textlen ) )
			DWstrAssign( res, hUnescapeW( res.data ) )

		'' "[text]"?
		elseif( (length >= QUOTED_STRING_DELIMITER_LENGTH) andalso ((arg[0] = asc(QUOTE)) and (arg[length-1] = asc(QUOTE))) ) then
			DWstrAssign( res, hReplaceW( @arg[QUOTED_STRING_DELIMITER_LENGTH-1], quotequotew.data, quotew.data, _
									 length-QUOTED_STRING_DELIMITER_LENGTH ) )
			if( env.opt.escapestr ) then
				dim as integer textlen
				DWstrAssign( res, hReEscapeW( res.data, textlen ) )
				DWstrAssign( res, hUnescapeW( res.data ) )
			end if

		'' anything else, return as-is
		else
			DWstrAssign( res, arg )

		end if
	end if

	function = res.data

end function

private function hDefEvalZ_cb( byval argtb as LEXPP_ARGTB ptr, byref errnum as integer ) as string

	'' __FB_EVAL__( arg )

	'' the expression should have already been handled in hLoadMacro|hLoadMacroW
	'' so, if we do get here, just pass the argument back as-is

	var arg = hMacro_getArgZ( argtb, 0 )
	var res = hMacro_EvalZ( arg, errnum )

	ZstrFree(arg)

	function = res

end function

private function hDefEvalW_cb( byval argtb as LEXPP_ARGTB ptr, byref errnum as integer ) as wstring ptr

	'' __FB_EVAL__( arg )

	'' the expression should have already been handled in hLoadMacro|hLoadMacroW
	'' so, if we do get here, just pass the argument back as-is

	var arg = hMacro_getArgW( argtb, 0 )
	static as DWSTRING res
	DWstrAssign( res, hMacro_EvalW( arg, errnum ) )

	function = res.data

end function

private function hDefIifZ_cb( byval argtb as LEXPP_ARGTB ptr, byref errnum as integer ) as string

	'' __FB_IIF__( CMPEXPR, TEXPR, FEXPR )

	var res = ""
	var cexpr = hMacro_getArgZ( argtb, 0 )  '' comparison
	var texpr = hMacro_getArgZ( argtb, 1 )  '' true-expression
	var fexpr = hMacro_getArgZ( argtb, IIF_FALSE_EXPR )  '' false-expression

	if( (cexpr <> NULL) andalso (texpr <> NULL) andalso (fexpr <> NULL) ) then
		dim as string varstr = hMacro_EvalZ( cexpr, errnum )
		res = iif( cbool( varstr ), *texpr, *fexpr )
	else
		errnum = FB_ERRMSG_ARGCNTMISMATCH
	end if

	ZstrFree(fexpr)
	ZstrFree(texpr)
	ZstrFree(cexpr)

	function =  res

end function

private function hDefIifW_cb( byval argtb as LEXPP_ARGTB ptr, byref errnum as integer ) as wstring ptr

	'' __FB_IIF__( CMPEXPR, TEXPR, FEXPR )

	static res as DWSTRING
	static wvarstr as DWSTRING
	static cexpr as DWSTRING  '' comparison
	static texpr as DWSTRING  '' true-expression
	static fexpr as DWSTRING  '' false-expression

	DWstrAssign( cexpr, hMacro_getArgW( argtb, 0 ) )
	DWstrAssign( texpr, hMacro_getArgW( argtb, 1 ) )
	DWstrAssign( fexpr, hMacro_getArgW( argtb, IIF_FALSE_EXPR ) )

	if( (cexpr.data <> NULL) and (texpr.data <> NULL) and (fexpr.data <> NULL) ) then
		dim as string varstr
		DWstrAssign( wvarstr, hMacro_EvalW( cexpr.data, errnum ) )
		varstr = str( wvarstr.data )
		DWstrAssign( res, iif( cbool( varstr ), *texpr.data, *fexpr.data ) )
	else
		errnum = FB_ERRMSG_ARGCNTMISMATCH
	end if

	function = res.data

end function

'' If FB_QUERY_SYMBOL changes, update inc/fbc-int/symbol.bi FB_QUERY_SYMBOL
''
enum FB_QUERY_SYMBOL explicit

	'' query type
	symbclass  = &h0000     '' return the symbol's class as FB_SYMBCLASS
	datatype   = &h0001     '' return symbol's type as FB_DATATYPE
	dataclass  = &h0002     '' return the symbol's data class as FB_DATACLASS
	typename   = &h0003     '' return the typename as text
	typenameid = &h0004     '' return the typename as text with specical characters replaced with '_'
	mangletype = &h0005     '' return the decorated (mangled) type name (WIP)
	mangleid   = &h0006     '' return the decorated (mangled) type name (WIP)
	exists     = &h0007     '' return if the symbol name / identifier is exists
	querymask  = &h00ff     '' mask for query values

	'' filters
	'' if no filter is given, and filtermask is zero, then the default methods
	'' are used for symbol lookup.  If filtermask is non-zero, then only use
	'' the specified methods for symbol lookup

	identifier = &h0100     '' use identifier & type name symbol lookups
	typeofexpr = &h0200     '' use TYPEOF/expression

	filtermask = &hff00     '' mask for filter values

end enum

private function hDefQuerySymZ_cb( byval argtb as LEXPP_ARGTB ptr, byref errnum as integer ) as string

	'' __FB_QUERY_SYMBOL__( WHAT, SYM )

	var res = ""

	if( hCanPushEvalCtx( ) = FALSE ) then
		errnum = FB_ERRMSG_RECLEVELTOODEEP
		return res
	end if

	var wexpr = hMacro_getArgZ( argtb, 0 )  '' what to look for
	var sexpr = hMacro_getArgZ( argtb, 1 )  '' symbol to look up

	if( (wexpr <> NULL) andalso (sexpr <> NULL) ) then

		dim as string whatstr = hMacro_EvalZ( wexpr, errnum )
		dim as long whatvalue

		if( hStr2long( whatstr, whatvalue ) ) then
			dim as FB_DATATYPE dtype = FB_DATATYPE_INVALID
			dim as integer is_fixlenstr, retry = FALSE
			dim as longint lgt
			dim as FBSYMBOL ptr sym = NULL, subtype = NULL
			dim as long queryvalue = whatvalue and FB_QUERY_SYMBOL.querymask
			dim as long filtervalue = whatvalue and FB_QUERY_SYMBOL.filtermask

			'' create a lightweight context push
			dim as longint semantic_evaluation = fbSemanticModelEvaluationBegin(lex.ctx, "symbol-query", sexpr, len(*sexpr), FALSE)
			lexPushCtx( )
			lexInit( LEX_TKCTX_CONTEXT_EVAL )

			'' prevent cExpression from writing to .pp.bas file
			lex.ctx->reclevel += 1

			hArgInsertArgA( sexpr )
			hArgAppendLFCHAR()
			fbSemanticModelEvaluationBuffer(semantic_evaluation)

			'' if filtervalue is zero then set the default methods to use for
			'' look-up depending on what we are looking for
			if( filtervalue = 0 ) then
				select case queryvalue
				case FB_QUERY_SYMBOL.typename to FB_QUERY_SYMBOL.exists

					filtervalue or= FB_QUERY_SYMBOL.identifier

				'' case FB_QUERY_SYMBOL.symbclass, _
				''      FB_QUERY_SYMBOL.dataclass, _
				''      FB_QUERY_SYMBOL.datatype
				case else
					filtervalue or= FB_QUERY_SYMBOL.identifier or FB_QUERY_SYMBOL.typeofexpr

				end select
			end if

			'' identifier filter?
			if( (filtervalue and FB_QUERY_SYMBOL.identifier) <> 0 ) then

				'' Try a lookup of the symbol and ideally suppress all errors.  These
				'' will never be used as for any access or expression in emitted code
				'' so we should try to be as persmissive as possible.

				select case lexGetClass( )
				case FB_TKCLASS_IDENTIFIER, FB_TKCLASS_KEYWORD, _
				     FB_TKCLASS_QUIRKWD, FB_TKCLASS_OPERATOR

					sym = cIdentifierOrUDTMember( )
					if( sym = NULL ) then
						retry = TRUE
					end if
				end select

				'' for some symbols, we maybe want to reset and try a TYPEOF below
				'' or parse more for the case of UDT type members

				if( sym ) then
					select case symbGetClass( sym )
					case FB_SYMBCLASS_KEYWORD
						dtype = symbGetFullType( sym )
						if( dtype = FB_DATATYPE_INVALID ) then
							select case queryvalue
							case FB_QUERY_SYMBOL.symbclass, _
							     FB_QUERY_SYMBOL.exists
								lexSkipToken( )
							case else
								sym = NULL
								retry = TRUE
							end select
						else
							lexSkipToken( )
						end if
					case FB_SYMBCLASS_STRUCT
						lexSkipToken( )
						dtype = symbGetFullType( sym )
						subtype = sym
						'' '.'?
						if( lexGetToken( ) = CHAR_DOT ) then
							cUdtTypeMember( dtype, subtype, lgt, is_fixlenstr, sym )
						end if
					case else
						lexSkipToken( )
						dtype = symbGetFullType( sym )
						subtype = symbGetSubtype( sym )
					end select
				end if

				'' if we get to here with a symbol, but we still have more text to
				'' parse after what we've got, assume that the user meant to include
				'' more and re-try as TYPEOF(sym) below.  For example, if sym = 'integer ptr'
				'' then, integer we intially get 'integer' returned as a keyword, but
				'' because there is more, try as typeof.

				'' not the end of 'sym'? retry as TYPEOF
				if( not hIsTokenEndOfStream() ) then
					retry = TRUE
				end if

				if( retry ) then
					sym = NULL

					'' reset the current lexer context and refresh the text to parse.
					fbSemanticModelEvaluationEnd(semantic_evaluation, NULL, 0, FALSE, errnum, "replay")
					lexReinitEvalCtx( )
					semantic_evaluation = fbSemanticModelEvaluationBegin(lex.ctx - 1, "symbol-query", sexpr, len(*sexpr), FALSE, semantic_evaluation)

					hArgInsertArgA( sexpr )
					hArgAppendLFCHAR()
					fbSemanticModelEvaluationBuffer(semantic_evaluation)
				end if

			end if

			'' typeof/expression filter?
			if( (filtervalue and FB_QUERY_SYMBOL.typeofexpr) <> 0 ) then

				'' no sym? try TYPEOF( sym ) ...
				if( sym = NULL ) then
					cTypeOf( dtype, subtype, lgt, is_fixlenstr, sym )
				end if

			end if

			'' return results
			select case queryvalue
			case FB_QUERY_SYMBOL.symbclass
				if( sym ) then
					res = str( symbGetClass( sym ) )
				elseif( subtype ) then
					res = str( symbGetClass( subtype ) )
				else
					res = str( 0 )
				end if
			case FB_QUERY_SYMBOL.datatype
				res = str( dtype )
			case FB_QUERY_SYMBOL.dataclass
				res = str( typeGetClass( dtype ) )
			case FB_QUERY_SYMBOL.typename, FB_QUERY_SYMBOL.typenameid
				res = ucase( symbTypeToStr( dtype, subtype, lgt, is_fixlenstr ) )
				if( queryvalue = FB_QUERY_SYMBOL.typenameid ) then
					hReplaceChar( res, asc(" "), asc("_") )
					hReplaceChar( res, asc("."), asc("_") )
					hReplaceChar( res, asc("("), asc("_") )
					hReplaceChar( res, asc(")"), asc("_") )
					hReplaceChar( res, asc("*"), asc("_") )
				end if
			case FB_QUERY_SYMBOL.mangletype
				if( sym ) then
					symbMangleType( res, dtype, sym )
					symbMangleResetAbbrev( )
				elseif( subtype ) then
					symbMangleType( res, dtype, subtype )
					symbMangleResetAbbrev( )
				else
					res = str(0)
				end if
			case FB_QUERY_SYMBOL.mangleid
				if( sym ) then
					res = *symbGetMangledName( sym )
				elseif( subtype ) then
					res = *symbGetMangledName( subtype )
				else
					res = str(0)
				end if
			case FB_QUERY_SYMBOL.exists
				res = str( sym <> NULL )
			case else
				errnum = FB_ERRMSG_SYNTAXERROR
				res = str( -1 )
			end select

			if( errnum <> FB_ERRMSG_OK ) then
				errReport( errnum )
				'' error recovery: skip until next line (in the buffer)
				hSkipUntil( FB_TK_EOL, TRUE )
			end if

			lex.ctx->reclevel -= 1

			fbSemanticModelEvaluationEnd(semantic_evaluation, strptr(res), len(res), FALSE, errnum)
			lexPopCtx( )

		else
			'' NUMARG isn't a number
			errnum = FB_ERRMSG_SYNTAXERROR
		end if

	else
		errnum = FB_ERRMSG_ARGCNTMISMATCH
	end if

	ZstrFree(wexpr)
	ZstrFree(sexpr)

	return res

end function

'' Intrinsic #defines which are always defined
dim shared defTb(0 to ...) as const SYMBDEF => _
{ _
	_ '' name                     constant value  flags                callback (if value isn't constant)
	(@"__CMDLINE__"           , NULL          , FB_DEFINE_FLAGS_STR, @hDefCmdline_cb    ), _
	(@"__FB_ARCH__"           , NULL          , FB_DEFINE_FLAGS_STR, @hDefArch_cb       ), _
	(@"__FB_HAS_USTRING__"    , @"1"             , 0                  , NULL           ), _
	(@"__FB_VERSION__"        , @FB_VERSION       , FB_DEFINE_FLAGS_STR, NULL           ), _
	(@"__FB_BUILD_DATE__"     , @FB_BUILD_DATE    , FB_DEFINE_FLAGS_STR, NULL           ), _
	(@"__FB_BUILD_DATE_ISO__" , @FB_BUILD_DATE_ISO, FB_DEFINE_FLAGS_STR, NULL           ), _
	(@"__FB_VER_MAJOR__"      , @FB_VER_MAJOR     , 0                  , NULL           ), _
	(@"__FB_VER_MINOR__"      , @FB_VER_MINOR     , 0                  , NULL           ), _
	(@"__FB_VER_PATCH__"      , @FB_VER_PATCH     , 0                  , NULL           ), _
	(@"__FB_SIGNATURE__"      , @FB_SIGN          , FB_DEFINE_FLAGS_STR, NULL           ), _
	(@"__FB_BUILD_SHA1__"     , @FB_BUILD_SHA1    , FB_DEFINE_FLAGS_STR, NULL           ), _
	(@"__FB_BUILD_FORK_ID__"  , @FB_BUILD_FORK_ID , FB_DEFINE_FLAGS_STR, NULL           ), _
	(@"__FB_MT__"             , NULL          , 0                  , @hDefMultithread_cb), _
	(@"__FB_ENTRY__"          , NULL          , FB_DEFINE_FLAGS_STR, @hDefEntry_cb      ), _
	(@"__FILE__"              , NULL          , FB_DEFINE_FLAGS_STR, @hDefFile_cb       ), _
	(@"__FILE_NQ__"           , NULL          , 0                  , @hDefFile_cb       ), _
	(@"__FUNCTION__"          , NULL          , FB_DEFINE_FLAGS_STR, @hDefFunction_cb   ), _
	(@"__FUNCTION_NQ__"       , NULL          , 0                  , @hDefFunction_cb   ), _
	(@"__LINE__"              , NULL          , 0                  , @hDefLine_cb       ), _
	(@"__DATE__"              , NULL          , FB_DEFINE_FLAGS_STR, @hDefDate_cb       ), _
	(@"__DATE_ISO__"          , NULL          , FB_DEFINE_FLAGS_STR, @hDefDateISO_cb    ), _
	(@"__TIME__"              , NULL          , FB_DEFINE_FLAGS_STR, @hDefTime_cb       ), _
	(@"__PATH__"              , NULL          , FB_DEFINE_FLAGS_STR, @hDefPath_cb       ), _
	(@"__FB_OPTION_BYVAL__"   , NULL          , 0                  , @hDefOptByval_cb   ), _
	(@"__FB_OPTION_DYNAMIC__" , NULL          , 0                  , @hDefOptDynamic_cb ), _
	(@"__FB_OPTION_ESCAPE__"  , NULL          , 0                  , @hDefOptEscape_cb  ), _
	(@"__FB_OPTION_EXPLICIT__", NULL          , 0                  , @hDefOptExplicit_cb), _
	(@"__FB_OPTION_PRIVATE__" , NULL          , 0                  , @hDefOptPrivate_cb ), _
	(@"__FB_OPTION_GOSUB__"   , NULL          , 0                  , @hDefOptGosub_cb   ), _
	(@"__FB_OPTION_PROFILE__" , NULL          , 0                  , @hDefOptProfile_cb ), _
	(@"__FB_OUT_EXE__"        , NULL          , 0                  , @hDefOutExe_cb     ), _
	(@"__FB_OUT_LIB__"        , NULL          , 0                  , @hDefOutLib_cb     ), _
	(@"__FB_OUT_DLL__"        , NULL          , 0                  , @hDefOutDll_cb     ), _
	(@"__FB_OUT_OBJ__"        , NULL          , 0                  , @hDefOutObj_cb     ), _
	(@"__FB_EXPORT__"         , NULL          , 0                  , @hDefExport_cb     ), _
	(@"__FB_PIC__"            , NULL          , 0                  , @hDefPic_cb        ), _
	(@"__FB_DEBUG__"          , NULL          , 0                  , @hDefDebug_cb      ), _
	(@"__FB_VERBOSE__"        , NULL          , 0                  , @hDefVerbose_cb    ), _
	(@"__FB_GOSUB_SETJMP__"   , NULL          , 0                  , @hDefGosubSetjmp_cb), _
	(@"__FB_VALIST_AS_PTR__"  , NULL          , 0                  , @hDefVaListAsPtr_cb), _
	(@"__FB_NO_THISCALL__"    , NULL          , 0                  , @hDefNoThiscall_cb ), _
	(@"__FB_NO_FASTCALL__"    , NULL          , 0                  , @hDefNoFastcall_cb ), _
	(@"__FB_RETURN_IN_FLTS__" , NULL          , 0                  , @hDefReturnInFlts_cb), _
	(@"__FB_NOBUILTINS__"     , NULL          , 0                  , @hDefNoBuiltins_cb ), _
	(@"__FB_NOCMDLINE__"      , NULL          , 0                  , @hDefNoCmdline_cb  ), _
	(@"__FB_OPTABSTRACT__"    , NULL          , 0                  , @hDefOptAbstract_cb), _
	(@"__FB_ERR__"            , NULL          , 0                  , @hDefErr_cb        ), _
	(@"__FB_LANG__"           , NULL          , FB_DEFINE_FLAGS_STR, @hDefLang_cb       ), _
	(@"__FB_BACKEND__"        , NULL          , FB_DEFINE_FLAGS_STR, @hDefBackend_cb    ), _
	(@"__FB_FPU__"            , NULL          , FB_DEFINE_FLAGS_STR, @hDefFpu_cb        ), _
	(@"__FB_FPMODE__"         , NULL          , FB_DEFINE_FLAGS_STR, @hDefFpmode_cb     ), _
	(@"__FB_GCC__"            , NULL          , 0                  , @hDefGcc_cb        ), _
	(@"__FB_GUI__"            , NULL          , 0                  , @hDefGui_cb        ), _
	(@"__FB_OPTIMIZE__"       , NULL          , 0                  , @hDefOptimize_cb   ),  _
	(@"__FB_PROFILE__"        , NULL          , 0                  , @hDefProfile_cb    )  _
}

'' Intrinsic callbacks currently take up to three formal arguments.
'' A variadic tail occupies one slot regardless of the number of items.
const MAX_INTRINSIC_PARAMS = 3

type SYMBMACRO
	name            as const zstring ptr
	flags           as FB_DEFINE_FLAGS
	procz           as FBS_MACRO_PROCZ
	procw           as FBS_MACRO_PROCW
	nparams         as integer
	params(0 to MAX_INTRINSIC_PARAMS - 1) as const zstring ptr
end type

'' Intrinsic #macros which are always defined
dim shared macroTb(0 to ...) as const SYMBMACRO => _
{ _
	(@"__FB_UNIQUEID_PUSH__"  , 0                       , @hDefUniqueIdPush_cb, NULL                 , 1, { (@"ID") } ),  _
	(@"__FB_UNIQUEID__"       , 0                       , @hDefUniqueId_cb    , NULL                 , 1, { (@"ID") } ), _
	(@"__FB_UNIQUEID_POP__"   , 0                       , @hDefUniqueIdPop_cb , NULL                 , 1, { (@"ID") } ), _
	(@"__FB_ARG_COUNT__"      , FB_DEFINE_FLAGS_VARIADIC, @hDefArgCount_cb    , NULL                 , 1, { (@"ARGS") } ), _
	(@"__FB_ARG_EXTRACT__"    , FB_DEFINE_FLAGS_VARIADIC, @hDefArgExtract_cb  , NULL                 , 2, { (@"ARGNUM"), (@"ARGS") } ), _
	(@"__FB_ARG_LEFTOF__"     , FB_DEFINE_FLAGS_VARIADIC, @hDefArgLeft_cb     , NULL                 , 3, { (@"ARG"), (@"SEP"), (@"RET") } ), _
	(@"__FB_ARG_RIGHTOF__"    , FB_DEFINE_FLAGS_VARIADIC, @hDefArgRight_cb    , NULL                 , 3, { (@"ARG"), (@"SEP"), (@"RET") } ), _
	(@"__FB_JOIN__"           , 0                       , @hDefJoinZ_cb       , @hDefJoinW_cb        , 2, { (@"L"), (@"R") } ), _
	(@"__FB_QUOTE__"          , 0                       , @hDefQuoteZ_cb      , @hDefQuoteW_cb       , 1, { (@"ARG") } ), _
	(@"__FB_UNQUOTE__"        , 0                       , @hDefUnquoteZ_cb    , @hDefUnquoteW_cb     , 1, { (@"ARG") } ), _
	(@"__FB_EVAL__"           , 0                       , @hDefEvalZ_cb       , @hDefEvalW_cb        , 1, { (@"ARG") } ), _
	(@"__FB_IIF__"            , 0                       , @hDefIifZ_cb        , @hDefIifW_cb         , 3, { (@"CMPEXPR"), (@"TEXPR"), (@"FEXPR") } ), _
	(@"__FB_QUERY_SYMBOL__"   , 0                       , @hDefQuerySymZ_cb   , NULL                 , 2, { (@"WHAT"), (@"SYM") } ), _
	(@"__FB_ARG_LISTEXPAND__" , FB_DEFINE_FLAGS_VARIADIC, @hDefArgListExpandZ_cb, @hDefArgListExpandW_cb , 3, { (@"MACRONAME"), (@"MACROARGCOUNT"), (@"ARGS") } ) _
}

sub symbDefineInit _
	( _
		byval ismain as integer _
	)

	dim as string value

	listInit( @symb.def.paramlist, FB_INITDEFARGNODES, len( FB_DEFPARAM ), LIST_FLAGS_NOCLEAR )
	listInit( @symb.def.toklist, FB_INITDEFTOKNODES, len( FB_DEFTOK ), LIST_FLAGS_NOCLEAR )
	'' Most modules need only a few named __FB_UNIQUEID__ stacks.
	const UNIQUE_ID_BUCKETS = 16
	hashInit( @symb.def.uniqueid.dict, UNIQUE_ID_BUCKETS, true )

	'' add the pre-defines
	for i as integer = 0 to ubound( defTb )
		'' Callback and marker definitions can have no replacement text.
		if( defTb(i).value = NULL ) then
			value = ""
		else
			value = *defTb(i).value
			if( defTb(i).flags and FB_DEFINE_FLAGS_STR ) then
				value = QUOTE + value + QUOTE
			end if
		end if

		symbAddDefine( *defTb(i).name, value, _
		               FALSE, defTb(i).proc, defTb(i).flags )
	next

	'' Add __FB_<target>__ define
	symbAddDefine( "__FB_" + ucase( *env.target.id ) + "__", NULL )
	if( env.clopt.target = FB_COMPTARGET_WINCE ) then
		'' Windows-family headers still need their shared data model branch,
		'' while __FB_WINCE__ remains available for CE-only API decisions.
		symbAddDefine( "__FB_WIN32__", NULL )
	end if
	if( env.clopt.target = FB_COMPTARGET_ILLUMOS ) then
		symbAddDefine( "__FB_SOLARIS__", NULL )
	end if
	if( env.clopt.target = FB_COMPTARGET_JS ) then
		symbAddDefine( "__FB_LINUX__", NULL )
	end if
	#ifdef ENABLE_MUSL_DYNAMIC_LINKER
		'' C ABI headers may need libc-specific layouts for the selected target.
		symbAddDefine( "__FB_MUSL__", NULL )
	#endif

	'' add __FB_UNIX__ / __FB_PCOS__ defines, as necessary
	if( env.target.options and FB_TARGETOPT_UNIX ) then
		symbAddDefine( "__FB_UNIX__", NULL )
	else
		symbAddDefine( "__FB_PCOS__", NULL )
	end if

	if( fbIs64bit( ) ) then
		symbAddDefine( "__FB_64BIT__", NULL )
	end if

	select case( fbGetCpuFamily( ) )
	case FB_CPUFAMILY_ARM, FB_CPUFAMILY_AARCH64
		symbAddDefine( "__FB_ARM__", NULL )
	case FB_CPUFAMILY_X86, FB_CPUFAMILY_X86_64
		symbAddDefine( "__FB_X86__", NULL )
		symbAddDefine( "__FB_ASM__", NULL, FALSE, @hDefAsm_cb, FB_DEFINE_FLAGS_STR )
	case FB_CPUFAMILY_PPC to FB_CPUFAMILY_PPC64LE
		symbAddDefine( "__FB_PPC__", NULL )
	case FB_CPUFAMILY_RISCV32
		symbAddDefine( "__FB_RISCV32__", NULL )
	case FB_CPUFAMILY_RISCV64
		symbAddDefine( "__FB_RISCV64__", NULL )
	case FB_CPUFAMILY_S390X
		symbAddDefine( "__FB_S390X__", NULL )
	case FB_CPUFAMILY_LOONGARCH64
		symbAddDefine( "__FB_LOONGARCH64__", NULL )
	case FB_CPUFAMILY_M68K
		symbAddDefine( "__FB_M68K__", NULL )
	case FB_CPUFAMILY_MIPS32, FB_CPUFAMILY_MIPS32EL
		symbAddDefine( "__FB_MIPS__", NULL )
		symbAddDefine( "__FB_MIPS32__", NULL )
	case FB_CPUFAMILY_MIPS64, FB_CPUFAMILY_MIPS64EL
		symbAddDefine( "__FB_MIPS__", NULL )
		symbAddDefine( "__FB_MIPS64__", NULL )
	end select

	if( fbIsHostBigEndian( ) ) then
		symbAddDefine( "__FB_BIGENDIAN__", NULL )
	end if

	'' add "main" define
	if( ismain ) then
		symbAddDefine( "__FB_MAIN__", NULL )
	end if

	'' add SSE define
	if( env.clopt.fputype >= FB_FPUTYPE_SSE ) then
		symbAddDefine( "__FB_SSE__", NULL )
	end if

	'' add vectorization define
	value = str( env.clopt.vectorize )
	symbAddDefine( "__FB_VECTORIZE__", value )

	'' macro params
	symb.def.param = 0

	hashInit( @symb.def.paramhash, FB_MAXDEFINEARGS )

	'' add the macros
	for i as integer = 0 to ubound( macroTb )

		assert( (macroTb(i).nparams > 0) and (macroTb(i).nparams <= MAX_INTRINSIC_PARAMS) )
		var firstparam = symbAddDefineParam( NULL, macroTb(i).params(0) )

		var lastparam = firstparam
		for j as integer = 1 to macroTb(i).nparams-1
			lastparam = symbAddDefineParam( lastparam, macroTb(i).params(j) )
		next

		'' All current entries need parentheses. Store this flag in macroTb
		'' if a parameterless intrinsic macro is added.
		var sym = symbAddDefineMacro( macroTb(i).name, NULL, macroTb(i).nparams, firstparam, macroTb(i).flags or FB_DEFINE_FLAGS_NEEDPARENS )
		sym->def.mprocz = macroTb(i).procz
		sym->def.mprocw = macroTb(i).procw
	next

end sub

'':::::
sub symbDefineEnd( )

	'' macro params
	hashEnd( @symb.def.paramhash )

	symb.def.param = 0

	hashEnd( @symb.def.uniqueid.dict )
	listEnd( @symb.def.paramlist )
	listEnd( @symb.def.toklist )

end sub

'':::::
'' Ordinary text definitions and built-in callbacks share one symbol
'' layout. Keep the empty replacement string for callbacks that supply
'' their expansion only when the identifier is read.
private function hNewTextDefine _
	( _
		byref symbol as const zstring, _
		byval dtype as FB_DATATYPE, _
		byval isargless as boolean, _
		byval proc as FBS_DEFINE_PROCZ, _
		byval flags as FB_DEFINE_FLAGS _
	) as FBSYMBOL ptr

	'' A define must be visible to the lexer before namespace lookup.
	var sym = symbNewSymbol( FB_SYMBOPT_DOHASH, NULL, NULL, @symbGetGlobalHashTb( ), _
	                         FB_SYMBCLASS_DEFINE, @symbol, NULL, dtype, NULL, _
	                         FB_SYMBATTRIB_NONE, FB_PROCATTRIB_NONE )
	if( sym = NULL ) then return NULL

	sym->def.params = 0
	sym->def.semantic_numeric_head = 0
	sym->def.paramhead = NULL
	sym->def.isargless = isargless
	sym->def.dprocz = proc
	sym->def.flags = flags
	return sym
end function

function symbAddDefine _
	( _
		byref symbol as const zstring, _
		byval text as const zstring ptr, _
		byval isargless as boolean, _
		byval proc as FBS_DEFINE_PROCZ, _
		byval flags as FB_DEFINE_FLAGS _
	) as FBSYMBOL ptr

	var sym = hNewTextDefine( symbol, FB_DATATYPE_CHAR, isargless, proc, flags )
	if( sym = NULL ) then return NULL

	dim as integer lgt = 0
	if( text <> NULL ) then lgt = len( *text )
	sym->def.text = ZstrAllocate( lgt )
	if( lgt > 0 ) then
		*sym->def.text = *text
	else
		sym->def.text[0] = 0
	end if
	sym->lgt = lgt
	return sym
end function

'':::::
function symbAddDefineW _
	( _
		byref symbol as const zstring, _
		byval text as const wstring ptr, _
		byval isargless as boolean, _
		byval proc as FBS_DEFINE_PROCZ, _
		byval flags as FB_DEFINE_FLAGS _
	) as FBSYMBOL ptr

	var sym = hNewTextDefine( symbol, FB_DATATYPE_WCHAR, isargless, proc, flags )
	if( sym = NULL ) then return NULL

	dim as integer lgt = 0
	if( text <> NULL ) then lgt = len( *text )
	sym->def.textw = WstrAllocate( lgt )
	if( lgt > 0 ) then
		*sym->def.textw = *text
	else
		sym->def.textw[0] = 0
	end if
	sym->lgt = lgt
	return sym
end function

'':::::
function symbAddDefineMacro _
	( _
		byval symbol as const zstring ptr, _
		byval tokhead as FB_DEFTOK ptr, _
		byval params as integer, _
		byval paramhead as FB_DEFPARAM ptr, _
		byval flags as FB_DEFINE_FLAGS _
	) as FBSYMBOL ptr

	dim as FBSYMBOL ptr sym = any

	function = NULL

	'' allocate new node (always on global hash, ns' won't work in lexer)
	sym = symbNewSymbol( FB_SYMBOPT_DOHASH, _
	                     NULL, _
	                     NULL, @symbGetGlobalHashTb( ), _
	                     FB_SYMBCLASS_DEFINE, _
	                     symbol, NULL, _
	                     FB_DATATYPE_INVALID, NULL, FB_SYMBATTRIB_NONE, FB_PROCATTRIB_NONE )
	if( sym = NULL ) then
		exit function
	end if

	sym->def.tokhead = tokhead
	sym->def.params = params
	sym->def.semantic_numeric_head = 0
	sym->def.paramhead = paramhead
	sym->def.isargless = FALSE
	sym->def.mprocz = NULL
	sym->def.mprocw = NULL
	sym->def.flags = flags

	function = sym

end function

'':::::
private sub hResetDefHash( )
	dim as integer i

	for i = 0 to symb.def.param-1
		hashDel( @symb.def.paramhash, symb.def.hash(i).item, symb.def.hash(i).index )
	next

	symb.def.param = 0

end sub

'':::::
function symbAddDefineParam _
	( _
		byval lastparam as FB_DEFPARAM ptr, _
		byval id as const zstring ptr _
	) as FB_DEFPARAM ptr

	dim as FB_DEFPARAM ptr param
	dim as uinteger index

	if( lastparam = NULL ) then
		if( symb.def.param > 0 ) then hResetDefHash( )
	end if
	if( (id = NULL) orelse (symb.def.param >= FB_MAXDEFINEARGS) ) then return NULL

	param = listNewNode( @symb.def.paramlist )
	param->name = ZstrAllocate( len( *id ) )
	hUcase( *id, *param->name )

	'' add to hash, for fast lookup
	index = hashHash( param->name )

	'' Duplicate parameter names are ambiguous in every macro, including
	'' definitions imported from system headers.
	if( hashLookupEx( @symb.def.paramhash, param->name, index ) <> NULL ) then
		ZstrFree( param->name )
		listDelNode( @symb.def.paramlist, param )
		return NULL
	end if

	symb.def.hash(symb.def.param).item = _
		hashAdd( @symb.def.paramhash, param->name, param, index )

	symb.def.hash(symb.def.param).index = index

	''
	param->num = symb.def.param
	param->next = NULL

	'' Commit the link only after accepting the name. A duplicate returns
	'' its node to the pool, and the caller still owns the previous tail.
	if( lastparam <> NULL ) then lastparam->next = param

	symb.def.param += 1

	return param

end function

'':::::
function symbAddDefineTok _
	( _
		byval lasttok as FB_DEFTOK ptr, _
		byval dtype as FB_DEFTOK_TYPE _
	) as FB_DEFTOK ptr

	dim t as FB_DEFTOK ptr

	t = listNewNode( @symb.def.toklist )

	if( lasttok <> NULL ) then
		lasttok->next = t
	end if

	t->prev = lasttok
	t->next = NULL

	''
	t->type = dtype
	t->semantic_paste_before = FALSE
	t->semantic_numeric_head = 0
	select case as const dtype
	case FB_DEFTOK_TYPE_TEX
		t->text = NULL
	case FB_DEFTOK_TYPE_TEXW
		t->textw = NULL
	case else
		'' The pool does not clear recycled parameter tokens.
		assert( (dtype = FB_DEFTOK_TYPE_PARAM) or (dtype = FB_DEFTOK_TYPE_PARAMSTR) )
		t->paramnum = INVALID
	end select

	function = t

end function

'':::::
function symbDelDefineTok _
	( _
		byval tok as FB_DEFTOK ptr _
	) as FB_DEFTOK ptr

	if( tok = NULL ) then return NULL

	'' Callers trim the tail, so removing a token never splits the list.
	assert( tok->next = NULL )
	var prev = tok->prev
	if( prev <> NULL ) then prev->next = NULL

	'' Only text tokens own storage. Parameter tokens hold an index
	'' in the same union and must never be passed to the allocator.
	if( tok->type = FB_DEFTOK_TYPE_TEX ) then
		ZstrFree( tok->text )
	elseif( tok->type = FB_DEFTOK_TYPE_TEXW ) then
		WstrFree( tok->textw )
	end if

	listDelNode( @symb.def.toklist, tok )
	return prev
end function

'':::::
private sub hDelDefineParamList( byval paramhead as FB_DEFPARAM ptr )
	dim as FB_DEFPARAM ptr param, nxt

	param = paramhead
	do while( param <> NULL )
		nxt = param->next
		ZstrFree( param->name )

		listDelNode( @symb.def.paramlist, param )

		param = nxt
	loop

end sub

'':::::
private sub hDelDefineTokenList( byval tokhead as FB_DEFTOK ptr )
	dim as FB_DEFTOK ptr tok

	'' symbDelDefineTok() unlinks a token from the tail.  Find that tail first
	'' so no surviving token retains a prev pointer to a released node.
	tok = tokhead
	if( tok = NULL ) then
		exit sub
	end if

	do while( tok->next <> NULL )
		tok = tok->next
	loop

	do while( tok <> NULL )
		tok = symbDelDefineTok( tok )
	loop
end sub

'':::::
sub symbDelDefineMacroData _
	( _
		byval tokhead as FB_DEFTOK ptr, _
		byval paramhead as FB_DEFPARAM ptr _
	)

	'' These are the parameters most recently parsed by ppDefine(), so their
	'' temporary lookup entries must be removed before the nodes are released.
	if( symb.def.param > 0 ) then
		hResetDefHash( )
	end if

	hDelDefineTokenList( tokhead )
	hDelDefineParamList( paramhead )
end sub

'':::::
function symbDelDefine _
	( _
		byval s as FBSYMBOL ptr _
	) as integer

	function = FALSE

	if( s = NULL ) then
		exit function
	end if
	'' An active #UNDEF can release a definition before module inventory.
	'' Preserve its replacement and parameters while their storage is live.
	fbSemanticModelExportSymbolDetails(s)

	''
	if( symbGetDefineParams( s ) = 0 ) then
		if( symbGetType( s ) <> FB_DATATYPE_WCHAR ) then
			ZstrFree( s->def.text )
		else
			WstrFree( s->def.textw )
		end if
	else
		hDelDefineTokenList( s->def.tokhead )
	end if

	''
	hDelDefineParamList( s->def.paramhead )

	'' del the define node
	symbFreeSymbol( s )

	''
	function = TRUE

end function

'' end of symbols/symb-define.bas
