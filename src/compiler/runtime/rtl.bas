'' Project: FreeBASIC compiler - compiler runtime call lowering
'' -----------------------------------------
''
'' File: runtime/rtl.bas
''
'' Purpose:
''
''     Register runtime intrinsics and build shared string length and call
''     operations.
''
'' Responsibilities:
''
''     - declare and select the runtime intrinsic family described below
''     - build typed AST calls and describe required argument conventions
''
'' This file intentionally does NOT contain:
''
''     - the runtime functions implemented under src/rtlib or graphics libraries
''

'' intrinsic runtime lib core routines
''
'' chng: oct/2004 written [v1ctor]


#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "ast/ast.bi"
#include once "runtime/rtl.bi"

declare sub         rtlArrayModInit     ( )
declare sub         rtlConsoleModInit   ( )
declare sub         rtlDataModInit      ( )
declare sub         rtlErrorModInit     ( )
declare sub         rtlFileModInit      ( )
declare sub         rtlGfxModInit       ( )
declare sub         rtlMacroModInit     ( )
declare sub         rtlMathModInit      ( )
declare sub         rtlMemModInit       ( )
declare sub         rtlPrintModInit     ( )
declare sub         rtlProfileModInit   ( )
declare sub         rtlSfxModInit       ( )
declare sub         rtlUstringModInit   ( )
declare sub         rtlStringModInit    ( )
declare sub         rtlSerializationModInit( )
declare sub         rtlSystemModInit    ( )
declare sub         rtlGosubModInit     ( )
declare sub         rtlOOPModInit       ( )

declare sub         rtlArrayModEnd      ( )
declare sub         rtlConsoleModEnd    ( )
declare sub         rtlDataModEnd       ( )
declare sub         rtlErrorModEnd      ( )
declare sub         rtlFileModEnd       ( )
declare sub         rtlGfxModEnd        ( )
declare sub         rtlMacroModEnd      ( )
declare sub         rtlMathModEnd       ( )
declare sub         rtlMemModEnd        ( )
declare sub         rtlPrintModEnd      ( )
declare sub         rtlProfileModEnd    ( )
declare sub         rtlSfxModEnd        ( )
declare sub         rtlStringModEnd     ( )
declare sub         rtlSystemModEnd     ( )
declare sub         rtlGosubModEnd      ( )
declare sub         rtlOOPModEnd        ( )


type RTLCTX
	arglist     as TLIST
end type

''globals
	dim shared ctx as RTLCTX
	dim shared rtlLookupTB(0 to FB_RTL_INDEXES-1) as FBSYMBOL ptr


'':::::
sub rtlInit static

	listInit( @ctx.arglist, 8*4, len( FB_CALL_ARG ), LIST_FLAGS_NOCLEAR )

	rtlArrayModInit( )
	rtlConsoleModInit( )
	rtlDataModInit( )
	rtlErrorModInit( )
	rtlFileModInit( )
	rtlGfxModInit( )
	rtlMacroModInit( )
	rtlMathModInit( )
	rtlMemModInit( )
	rtlPrintModInit( )
	rtlProfileModInit( )
	rtlSfxModInit( )
	rtlStringModInit( )
	rtlSerializationModInit( )
	rtlUstringModInit( )
	rtlSystemModInit( )
	rtlGosubModInit( )
	rtlOOPModInit( )

end sub

'':::::
sub rtlEnd

	rtlOOPModEnd( )
	rtlGosubModEnd( )
	rtlSystemModEnd( )
	rtlStringModEnd( )
	rtlProfileModEnd( )
	rtlPrintModEnd( )
	rtlSfxModEnd( )
	rtlMemModEnd( )
	rtlMathModEnd( )
	rtlMacroModEnd( )
	rtlGfxModEnd( )
	rtlFileModEnd( )
	rtlErrorModEnd( )
	rtlDataModEnd( )
	rtlConsoleModEnd( )
	rtlArrayModEnd( )

	listEnd( @ctx.arglist )

	'' reset the table as the pointers will change if
	'' the compiler is reinitialized
	erase rtlLookupTB

end sub

'' -------------------------------------------------------------------------
'' Intrinsic parameter tables
'' -------------------------------------------------------------------------

private function hIntrinsicDefault( byref arg as const FB_RTL_PARAMDEF ) as ASTNODE ptr
	if( arg.isopt = FALSE ) then return NULL
	select case as const typeGetDtAndPtrOnly( arg.dtype )
	case FB_DATATYPE_STRING, FB_DATATYPE_USTRING
		return astNewCONSTstr( "" )
	case FB_DATATYPE_SINGLE, FB_DATATYPE_DOUBLE
		return astNewCONSTf( cdbl( arg.optval ), arg.dtype )
	case else
		return astNewCONSTi( arg.optval, arg.dtype )
	end select
end function

private sub hDiscardIntrinsic( byval proc as FBSYMBOL ptr )
	'' symbPreAddProc sets the owner for lookups, but the procedure is not
	'' linked into its namespace until symbAddProc. Only unlink its parameters.
	if( proc = NULL ) then exit sub
	while( proc->proc.paramtb.head <> NULL )
		symbFreeSymbol( proc->proc.paramtb.head )
	wend
	symbFreeSymbol_RemOnly( proc )
end sub

private function hIntrinsicCallback _
	( _
		byref def as const FB_RTL_PROCDEF, _
		byref slot as integer _
	) as FBSYMBOL ptr

	'' A callback occupies its own slot, one per argument and one for
	'' the result. The count in optval excludes both ends of this range.
	dim as integer argc = def.paramTb(slot).optval
	if( (argc < 0) orelse (argc >= def.params - slot - 1) ) then return NULL

	dim as FBSYMBOL ptr inner_proc = symbPreAddProc( NULL )
	for i as integer = slot + 1 to slot + argc
		with def.paramTb(i)
			dim as FBSYMBOL ptr param = symbAddProcParam( inner_proc, NULL, .dtype, NULL, _
				iif( .mode = FB_PARAMMODE_BYDESC, -1, 0 ), .mode, 0, 0 )
			if( param = NULL ) then
				hDiscardIntrinsic( inner_proc )
				return NULL
			end if
			symbMakeParamOptional( inner_proc, param, hIntrinsicDefault( def.paramTb(i) ) )
		end with
	next

	'' Thread callbacks retain FBCALL. C error callbacks use CDECL even
	'' when the entry point is stdcall.
	dim as FB_FUNCMODE callbackmode = env.target.fbcall
	if( def.options and FB_RTL_OPT_CDECLCALLBACK ) then callbackmode = FB_FUNCMODE_CDECL
	slot += argc + 1
	return symbAddProcPtr( inner_proc, def.paramTb(slot).dtype, NULL, 0, 0, callbackmode )
end function

private function hIntrinsicParams _
	( _
		byval proc as FBSYMBOL ptr, _
		byref def as const FB_RTL_PROCDEF _
	) as integer

	if( (def.params < 0) orelse (def.params > ubound( def.paramTb ) + 1) ) then return FALSE

	dim as integer slot = 0
	while( slot < def.params )
		'' Capture the outer parameter before advancing over a callback.
		dim as integer dtype = def.paramTb(slot).dtype
		dim as FB_PARAMMODE mode = def.paramTb(slot).mode
		dim as FBSYMBOL ptr subtype = NULL
		dim as ASTNODE ptr optval = NULL
		if( def.paramTb(slot).isopt andalso _
		    (typeGetDtAndPtrOnly( dtype ) = typeAddrOf( FB_DATATYPE_FUNCTION )) ) then
			subtype = hIntrinsicCallback( def, slot )
			if( subtype = NULL ) then return FALSE
		else
			optval = hIntrinsicDefault( def.paramTb(slot) )
		end if

		if( dtype = FB_DATATYPE_INVALID ) then dtype = typeAddrOf( FB_DATATYPE_VOID )
		dim as FBSYMBOL ptr param = symbAddProcParam( proc, NULL, dtype, subtype, _
			iif( mode = FB_PARAMMODE_BYDESC, -1, 0 ), mode, 0, 0 )
		if( param = NULL ) then return FALSE
		symbMakeParamOptional( proc, param, optval )
		slot += 1
	wend
	return TRUE
end function

sub rtlAddIntrinsicProcs _
	( _
		byval procdef as const FB_RTL_PROCDEF ptr, _
		byval is_sfxlib as integer, _
		byval is_gfxlib as integer, _
		byval semantic_domain as FB_RTL_SEMANTIC_DOMAIN _
	)
	dim as integer callconv = any

	'' The last record has no name.  Keep the base of the definition
	'' table fixed while building symbols from each read-only row.
	if( procdef = NULL ) then exit sub
	dim as integer i = 0
	do while( procdef[i].name <> NULL )
		dim byref definition as const FB_RTL_PROCDEF = procdef[i]

		callconv = definition.callconv

		'' Use the default FBCALL?
		if( callconv = FB_FUNCMODE_FBCALL ) then
			callconv = env.target.fbcall
		end if

		dim as integer doadd = TRUE
		if( definition.options and FB_RTL_OPT_MT ) then
			doadd = fbLangOptIsSet( FB_LANG_OPT_MT )
		end if

		if( definition.options and FB_RTL_OPT_X86ONLY ) then
			doadd and= (fbGetCpuFamily( ) = FB_CPUFAMILY_X86)
		end if

		if( doadd ) then
			if( (definition.options and FB_RTL_OPT_QBONLY) <> 0 ) then
				doadd = ( env.clopt.lang = FB_LANG_QB )
			end if
			if( (definition.options and FB_RTL_OPT_FBONLY) <> 0 ) then
				doadd = ( env.clopt.lang = FB_LANG_FB )
			end if
			if( (definition.options and FB_RTL_OPT_NOFB) <> 0 ) then
				doadd = ( env.clopt.lang <> FB_LANG_FB )
			end if
		end if

		if( (definition.options and FB_RTL_OPT_REQUIRED) = 0 ) then
			if( env.clopt.nobuiltins ) then
				doadd = FALSE
			end if
		end if

		if( doadd ) then
			dim as FBSYMBOL ptr proc = symbPreAddProc( NULL )
			if( hIntrinsicParams( proc, definition ) = FALSE ) then
				hDiscardIntrinsic( proc )
				errReportEx( FB_ERRMSG_INTERNAL, *definition.name )
				exit sub
			end if

			dim as FB_SYMBATTRIB attrib = FB_SYMBATTRIB_NONE
			dim as FB_PROCATTRIB pattrib = FB_PROCATTRIB_NONE

			if( (definition.options and FB_RTL_OPT_OVER) <> 0 ) then
				pattrib = FB_PROCATTRIB_OVERLOADED
			end if

			if( (definition.options and FB_RTL_OPT_STRSUFFIX) <> 0 ) then
				attrib or= FB_SYMBATTRIB_SUFFIXED
			end if

			'' Mark library procedures so the matching FB_NO_* define can make
			'' their names available to user declarations without a name list.
			if( is_sfxlib ) then
				pattrib or= FB_PROCATTRIB_SFXLIB
			end if
			if( is_gfxlib ) then
				pattrib or= FB_PROCATTRIB_GFXLIB
			end if

			dim as const zstring ptr pname = definition.name
			dim as const zstring ptr palias = definition.alias

			'' add the '__' prefix if the proc wasn't present in QB and we are in '-lang qb' mode
			if( (definition.options and FB_RTL_OPT_NOQB) <> 0 ) then
				if( fbLangIsSet( FB_LANG_QB ) ) then
					if( palias = NULL ) then
						static as string tmp_alias
						tmp_alias = *pname
						palias = strptr( tmp_alias )
					end if

					static as string tmp_name
					tmp_name = "__" + *pname
					pname = strptr( tmp_name )
				end if
			end if

			if( palias = NULL ) then
				palias = pname
			end if

			dim symb_opts as FB_SYMBOPT = FB_SYMBOPT_NONE
			if( env.clopt.nobuiltins = FALSE ) then
				symb_opts or= FB_SYMBOPT_DECLARING or FB_SYMBOPT_RTL
			end if

			proc = symbAddProc( proc, pname, palias, _
			                    definition.dtype, NULL, attrib, pattrib, callconv, _
			                    symb_opts )

			if( proc <> NULL ) then
				symbSetProcCallback( proc, definition.callback )
				proc->proc.rtl.semantic_domain = semantic_domain
				proc->proc.rtl.semantic_effects = rtlSemanticEffects(semantic_domain, @definition)
				proc->proc.rtl.semantic_options = definition.options
				if( definition.options and FB_RTL_OPT_UTF8ARGS ) then
					proc->stats or= FB_SYMBSTATS_UTF8ARGS
				end if
				if( (definition.options and FB_RTL_OPT_ERROR) <> 0 ) then
					symbSetIsThrowable( proc )
				end if
				if( definition.options and FB_RTL_OPT_CANBECLONED ) then
					proc->stats or= FB_SYMBSTATS_CANBECLONED
				end if
			else
				errReportEx( FB_ERRMSG_DUPDEFINITION, *definition.name )
			end if
		end if

		i += 1
	loop
end sub

'':::::
function rtlProcLookup _
	( _
		byval pname as const zstring ptr, _
		byval pidx as integer _
	) as FBSYMBOL ptr

	if( (pname = NULL) orelse (pidx < lbound( rtlLookupTB )) orelse (pidx > ubound( rtlLookupTB )) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return NULL
	end if

	'' not cached yet? -- this won't work if #undef is used
	'' what is pretty unlikely with internal fb_* procs
	if( rtlLookupTB( pidx ) = NULL ) then
		var chain_ = symbLookupAt( @symbGetGlobalNamespc( ), pname, FALSE, FALSE )
		if( (chain_ = NULL) andalso fbLangIsSet( FB_LANG_QB ) ) then
			'' QB hides some intrinsics under their prefixed names.
			static as string tmp_name
			tmp_name = "__" + *pname
			pname = strptr( tmp_name )
			chain_ = symbLookupAt( @symbGetGlobalNamespc( ), pname, FALSE, FALSE )
		end if
		if( chain_ = NULL ) then
			if( fbLangIsSet( FB_LANG_QB ) ) then
				errReportEx( FB_ERRMSG_UNDEFINEDBUILTINSYMBOL, *pname )
			else
				errReportEx( FB_ERRMSG_UNDEFINEDSYMBOL, *pname )
			end if
			return NULL
		end if
		rtlLookupTB( pidx ) = chain_->sym
	end if

	return rtlLookupTB( pidx )

end function

'':::::
function rtlOvlProcCall _
	( _
		byval sym as FBSYMBOL ptr, _
		byval param1 as ASTNODE ptr, _
		byval param2 as ASTNODE ptr _
	) as ASTNODE ptr

	dim as FB_ERRMSG err_num = any
	dim as integer args = 0
	dim as FB_CALL_ARG_LIST arg_list = ( 0, NULL, NULL )

	var arg = symbAllocOvlCallArg( @ctx.arglist, @arg_list, FALSE )
	arg->expr = param1
	arg->mode = FB_PARAMMODE_BYVAL
	args += 1

	if( param2 <> NULL ) then
		arg = symbAllocOvlCallArg( @ctx.arglist, @arg_list, FALSE )
		arg->expr = param2
		arg->mode = FB_PARAMMODE_BYVAL
		args += 1
	end if

	var proc = symbFindClosestOvlProc( sym, args, arg_list.head, @err_num, FB_SYMBFINDOPT_NONE )

	if( proc = NULL ) then
		symbFreeOvlCallArgs( @ctx.arglist, @arg_list )
		return NULL
	end if

	var procexpr = astNewCALL( proc, NULL )

	'' add to tree
	arg = arg_list.head
	do while( arg <> NULL )
		var nxt = arg->next

		if( astNewARG( procexpr, arg->expr, , arg->mode ) = NULL ) then
			return NULL
		end if

		symbFreeOvlCallArg( @ctx.arglist, arg )

		'' next
		arg = nxt
	loop

	return procexpr

end function

'':::::
'' note: this function must be called *before* astNewARG(e) because the
''       expression 'e' can be changed inside the former (address-of string's etc)
function rtlCalcExprLen( byval expr as ASTNODE ptr ) as longint
	dim as integer dtype = any

	dtype = astGetDataType( expr )
	select case as const dtype
	case FB_DATATYPE_FIXSTR, FB_DATATYPE_CHAR, FB_DATATYPE_WCHAR
		function = rtlCalcStrLen( expr, dtype )

	case else
		function = symbCalcLen( dtype, astGetSubtype( expr ) )
	end select
end function

'':::::
''
'' Return the static size encoding expected by the string runtime.  A zero
'' means that the runtime must scan for a terminator, while -1 identifies a
'' dynamic STRING descriptor.  Positive zstring and wstring sizes include the
'' terminator, and fixed STRING sizes carry FB_STRISFIXED in the high bit.
''
'' This helper must be called before astNewARG(), because argument lowering can
'' replace the expression with an address or a temporary.  Code that can accept
'' a run-time length uses rtlBuildStrLenExpr() below so an overloaded LEN()
'' supplied by a string-like UDT is not discarded.
function rtlCalcStrLen _
	( _
		byval expr as ASTNODE ptr, _
		byval dtype as integer _
	) as longint

	dim as FBSYMBOL ptr s

	select case as const typeGet( dtype )
	case FB_DATATYPE_BYTE, FB_DATATYPE_UBYTE
		function = 0

	case FB_DATATYPE_FIXSTR, FB_DATATYPE_CHAR
		s = astGetSymbol( expr )
		'' pointer?
		if( s = NULL ) then
			function = 0
		else
			if( symbGetType( s ) <> typeGetDtAndPtrOnly( dtype ) ) then
				function = 0
			else
				if( typeGet( dtype ) = FB_DATATYPE_FIXSTR ) then
					if( fbIs64bit() ) then
						function = symbGetStrLength( s ) or &h8000000000000000ull
					else
						function = symbGetStrLength( s ) or &h80000000ul
					end if
				else
					function = symbGetStrLength( s ) + 1
				end if
			end if
		end if

	case FB_DATATYPE_WCHAR
		s = astGetSymbol( expr )
		'' pointer?
		if( s = NULL ) then
			function = 0
		else
			if( symbGetType( s ) <> typeGetDtAndPtrOnly( dtype ) ) then
				function = 0
			else
				function = symbGetWStrLength( s ) + 1
			end if
		end if

	case else
		'' var-len STRING
		function = -1

	end select

end function

private function hFindStringCastCall( byval expr as ASTNODE ptr ) as ASTNODE ptr
	do while( expr <> NULL )
		select case as const astGetClass( expr )
		case AST_NODECLASS_CALL
			if( symbIsOperator( expr->sym ) ) then
				if( symbGetProcOpOvl( expr->sym ) = AST_OP_CAST ) then
					return expr
				end if
			end if
			exit do

		case AST_NODECLASS_CONV, AST_NODECLASS_DEREF
			expr = astGetLeft( expr )

		case else
			exit do
		end select
	loop

	return NULL
end function

private function hBuildOverloadedStrLen _
	( _
		byref expr as ASTNODE ptr, _
		byref prelude as ASTNODE ptr _
	) as ASTNODE ptr

	dim as ASTNODE ptr cast_call = hFindStringCastCall( expr )
	if( cast_call = NULL ) then
		return NULL
	end if

	dim as ASTNODE ptr instance_arg = cast_call->call.argtail
	if( instance_arg = NULL ) then
		return NULL
	end if

	dim as FBSYMBOL ptr subtype = symbGetNamespace( cast_call->sym )
	if( symbIsStruct( subtype ) = FALSE ) then
		return NULL
	end if

	''
	'' The instance argument has already been lowered to a UDT pointer by
	'' astNewARG().  Dereferencing a clone reconstructs the exact object on
	'' which the cast operates, including base-class adjustments.
	''
	dim as ASTNODE ptr instance_expr = astNewDEREF( _
		astCloneTree( instance_arg->l ), FB_DATATYPE_STRUCT, subtype )
	dim as ASTNODE ptr length_expr = astNewUOP( AST_OP_LEN, instance_expr )
	if( length_expr = NULL ) then
		astDelTree( instance_expr )
		return NULL
	end if

	''
	'' An indexed object or a temporary-return expression may have side
	'' effects.  Cache the already-adjusted instance pointer so the cast and
	'' LEN() overload observe the same object without evaluating it twice.
	''
	if( astHasSideFx( instance_arg->l ) ) then
		astDelTree( length_expr )

		dim as ASTNODE ptr save_instance = astRemSideFx( instance_arg->l )
		prelude = astNewLINK( prelude, save_instance, AST_LINK_RETURN_NONE )

		instance_expr = astNewDEREF( _
			astCloneTree( instance_arg->l ), FB_DATATYPE_STRUCT, subtype )
		length_expr = astNewUOP( AST_OP_LEN, instance_expr )
		assert( length_expr <> NULL )
	end if

	''
	'' Evaluate LEN() once and clamp a broken negative overload result to an
	'' empty string.  The runtime size encoding includes the terminator, so
	'' the clamped character count is incremented before it is passed on.
	''
	dim as FBSYMBOL ptr length_temp = symbAddTempVar( FB_DATATYPE_INTEGER )
	dim as ASTNODE ptr save_length = astNewASSIGN( _
		astNewVAR( length_temp ), length_expr, AST_OPOPT_ISINI )
	prelude = astNewLINK( prelude, save_length, AST_LINK_RETURN_NONE )

	dim as ASTNODE ptr is_negative = astNewBOP( _
		AST_OP_LT, astNewVAR( length_temp ), astNewCONSTi( 0 ) )
	dim as ASTNODE ptr clamped_length = astNewIIF( _
		is_negative, astNewCONSTi( 0 ), 0, astNewVAR( length_temp ), 0 )
	assert( clamped_length <> NULL )

	return astNewBOP( _
		AST_OP_ADD, clamped_length, astNewCONSTi( 1 ) )
end function

function rtlBuildStrLenExpr _
	( _
		byref expr as ASTNODE ptr, _
		byval dtype as integer, _
		byref prelude as ASTNODE ptr, _
		byref uses_overloaded_len as integer _
	) as ASTNODE ptr

	uses_overloaded_len = FALSE

	dim as ASTNODE ptr length_expr = hBuildOverloadedStrLen( expr, prelude )
	if( length_expr <> NULL ) then
		uses_overloaded_len = TRUE
		return length_expr
	end if

	''
	'' LSET and RSET operate on the current contents of zstrings and
	'' wstrings, not on the capacity of their backing arrays.  When the
	'' other operand needs an overloaded LEN(), pass zero for ordinary
	'' zero-terminated operands so the explicit-length runtime entry point
	'' scans for the terminator just like the traditional entry points do.
	''
	select case as const typeGet( dtype )
	case FB_DATATYPE_CHAR, FB_DATATYPE_WCHAR
		return astNewCONSTi( 0 )
	case else
		return astNewCONSTi( rtlCalcStrLen( expr, dtype ) )
	end select
end function

'' end of runtime/rtl.bas
