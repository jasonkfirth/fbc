'' Project: FreeBASIC compiler - BASIC declaration grammar
'' -----------------------------------------
''
'' File: parser/declarations/parser-decl-proc-params.bas
''
'' Purpose:
''
''     Parse proc parameters list declarations (called "arg" by mistake).
''
'' Responsibilities:
''
''     - parse the declaration family described below
''     - resolve types and symbols and build typed initializers
''
'' This file intentionally does NOT contain:
''
''     - symbol table allocation or target instruction selection
''

'' proc parameters list declarations (called "arg" by mistake)
''
'' chng: sep/2004 written [v1ctor]

#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "tooling/semantic-type-shapes.bi"
#include once "parser/parser.bi"

declare function fbSemanticModelSourceSignatureBegin(byval proc as FBSYMBOL ptr) as longint
declare sub fbSemanticModelSourceSignatureInput(byval identity as longint, byval proc as FBSYMBOL ptr, _
    byval ordinal as integer, byval param as FBSYMBOL ptr)
declare sub fbSemanticModelSourceSignatureEnd(byval identity as longint, byval proc as FBSYMBOL ptr, byval count as integer)
declare function parserGetLastTypeAlias( ) as FBSYMBOL ptr
declare sub fbSemanticModelTypeAliasDeclaration(byval subject as FBSYMBOL ptr, byval alias_symbol as FBSYMBOL ptr)

#include once "tooling/semantic-hooks.bi"
#include once "ast/ast.bi"
#include once "tooling/semantic-expressions.bi"
#include once "tooling/semantic-recovery.bi"

declare sub fbSemanticModelParameterType(byval param as FBSYMBOL ptr, byref written_type as const string)

declare sub fbSemanticModelExportBinding _
	( _
		byval sym as FBSYMBOL ptr, _
		byref source as LEX_LOCATION, _
		byval is_declaration as integer _
	)

declare sub fbSemanticModelExportImplicitCall _
	( _
		byval owner as FBSYMBOL ptr, _
		byval target as FBSYMBOL ptr, _
		byval call_kind as string, _
		byref source as LEX_LOCATION _
	)

declare function hParamDecl _
	( _
		byref proc as FBSYMBOL, _
		byval proc_mode as FB_FUNCMODE, _
		byval isproto as boolean, _
		byref formal_first as LEX_LOCATION, _
		byref declaration_occurrence as longint _
	) as FBSYMBOL ptr

declare sub fbSemanticModelParameterModes(byval param as FBSYMBOL ptr, byval occurrence as longint, _
	byval accepted_mode as integer, byval written_mode as integer, byval isproto as integer, byval expansion as longint)

'':::::
''Parameters=   '(' ParamDecl (',' ParamDecl)* ')' .
''
sub cParameters _
	( _
		byval parent as FBSYMBOL ptr, _
		byval proc as FBSYMBOL ptr, _
		byval procmode as integer, _
		byval isproto as integer _
	)

	if( proc = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if
	dim as longint length = 0
	dim as longint semantic_signature = fbSemanticModelSourceSignatureBegin(proc)
	dim as integer semantic_count

	'' method? add the instance pointer (must be done here
	'' to check for dups)
	if( symbIsMethod( proc ) ) then
		symbAddProcInstanceParam( parent, proc )
		length += env.pointersize
	end if

	'' '('?
	if( lexGetToken( ) <> CHAR_LPRNT ) then
		fbSemanticModelSourceSignatureEnd(semantic_signature, proc, semantic_count)
		return
	end if

	lexSkipToken( )

	'' ')'?
	if( lexGetToken( ) = CHAR_RPRNT ) then
		lexSkipToken( )
		fbSemanticModelSourceSignatureEnd(semantic_signature, proc, semantic_count)
		return
	end if

	do
		'' Bracket the actual parameter grammar, not the complete list. Default
		'' expressions and nested callback types can consume their own commas.
		'' The implicit instance parameter above has no written formal span.
		dim as LEX_LOCATION formal_first = lexGetCurrentLocation( )
		dim as longint formal_nonphysical = lexGetNonphysicalTokenCount( )
		dim as longint declaration_occurrence = 0
		dim as FBSYMBOL ptr param = hParamDecl(*proc, procmode, isproto, formal_first, declaration_occurrence)
		if( param = NULL ) then
			exit do
		end if
		dim as LEX_LOCATION formal_last = lexGetLastLocation( )
		dim as integer formal_physical = formal_first.is_physical and formal_last.is_physical and _
			(formal_first.source_context = formal_last.source_context) and _
			(formal_nonphysical = lexGetNonphysicalTokenCount( ))
		fbSemanticModelExportParameterRange(param, declaration_occurrence, formal_first, formal_last, formal_physical)
		semantic_count += 1
		fbSemanticModelSourceSignatureInput(semantic_signature, proc, semantic_count, param)

		length += symbGetSizeOf( param )

		'' vararg?
		if( param->param.mode = FB_PARAMMODE_VARARG ) then
			exit do
		end if

		'' ','
		if( lexGetToken( ) <> CHAR_COMMA ) then
			exit do
		end if

		lexSkipToken( )
	loop

	'' ')'?
	if( lexGetToken( ) <> CHAR_RPRNT ) then
		errReport( FB_ERRMSG_EXPECTEDRPRNT )
		'' error recovery: skip until ')'
		hSkipUntil( CHAR_RPRNT, TRUE )
	else
		lexSkipToken( )
	end if

	'' This stack-size advisory is independent of the symbol count limit.
	const WARN_PARAM_WORDS = 64
	if( length > (env.pointersize * WARN_PARAM_WORDS) ) then
		errReportWarn( FB_WARNINGMSG_PARAMLISTSIZETOOBIG, symbGetName( proc ) )
	end if
	fbSemanticModelSourceSignatureEnd(semantic_signature, proc, semantic_count)

end sub

'':::::
private sub hParamError _
	( _
		byref proc as FBSYMBOL, _
		byval pid as const zstring ptr, _
		byval msgnum as FB_ERRMSG = FB_ERRMSG_ILLEGALPARAMSPECAT, _
		byval delta as integer = 1 _
	)

	'' (This can be called before or after adding the parameter, so "delta"
	'' should be used to ensure we report the proper parameter index)

	errReportParam( @proc, symbGetProcParams( @proc ) + delta, pid, msgnum )

end sub

'':::::
private sub hParamWarning _
	( _
		byref proc as FBSYMBOL, _
		byval pid as zstring ptr, _
		byval msgnum as FB_ERRMSG, _
		byval delta as integer = 1 _
	)

	'' (ditto)

	errReportParamWarn( @proc, symbGetProcParams( @proc ) + delta, pid, msgnum )

end sub

private function hOptionalExpr _
	( _
		byref proc as FBSYMBOL, _
		byval pid as zstring ptr, _
		byref param as FBSYMBOL, _
		byref semantic_site as LEX_LOCATION, _
		byref semantic_expression as longint _
	) as ASTNODE ptr

	dim as ASTNODE ptr expr = any

	if( (param.param.mode <> FB_PARAMMODE_BYVAL) andalso _
	    (param.param.mode <> FB_PARAMMODE_BYREF) ) then return NULL

	'' Complain if it's a forward reference or ANY (possible with BYREF),
	'' since the type is unknown, we cannot parse an initializer for it.
	select case( symbGetType( @param ) )
	case FB_DATATYPE_VOID, FB_DATATYPE_FWDREF
		errReport( FB_ERRMSG_INCOMPLETETYPE )
		hSkipUntil( CHAR_RPRNT, FALSE, , TRUE )
		return fbSemanticModelRecoveryNode( _
			astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
			"parser/declarations/parser-decl-proc-params.bas", __LINE__)
	end select

	expr = cInitializer( @param, FB_INIOPT_ISINI, _
		FB_DATATYPE_INVALID, NULL, @semantic_site, @semantic_expression )
	if( expr = NULL ) then
		return NULL
	end if

	'' No temp dtors should be left registered after the TYPEINI build-up
	assert( astDtorListIsEmpty( ) )

	'' Remove bitfields from the AST's bitfield counter - the parameter
	'' initializer will never be astAdd()ed itself, only cloned.
	astForgetBitfields( expr )

	'' Disallow references to local vars, except for temp vars/descriptors
	if( astTypeIniUsesLocals( expr, FB_SYMBATTRIB_TEMP or FB_SYMBATTRIB_DESCRIPTOR ) ) then
		hParamError( proc, pid, FB_ERRMSG_INVALIDREFERENCETOLOCAL, 0 )
		'' no error recovery, caller will take care
		astTypeIniDelete( expr )
		return NULL
	end if

	return expr
end function

private function hMockParam _
	( _
		byref proc as FBSYMBOL, _
		byval pmode as integer = INVALID _
	) as FBSYMBOL ptr

	dim as integer dtype = any

	if( pmode = INVALID ) then
		pmode = env.opt.parammode
	end if

	if( pmode = FB_PARAMMODE_VARARG ) then
		dtype = FB_DATATYPE_INVALID
	else
		dtype = FB_DATATYPE_INTEGER
	end if

	function = fbSemanticModelRecoverySymbol( _
		symbAddProcParam( @proc, NULL, dtype, NULL, iif( pmode = FB_PARAMMODE_BYDESC, -1, 0 ), pmode, 0, 0 ), _
		__FUNCTION__, "parser/declarations/parser-decl-proc-params.bas", __LINE__)
end function

private function hParseParamMode( ) as integer
	select case lexGetToken( )
	case FB_TK_BYVAL
		lexSkipToken( LEXCHECK_POST_SUFFIX )
		return FB_PARAMMODE_BYVAL
	case FB_TK_BYREF
		lexSkipToken( LEXCHECK_POST_SUFFIX )
		return FB_PARAMMODE_BYREF
	end select

	return INVALID
end function

private function hVarargParam _
	( _
		byref proc as FBSYMBOL, _
		byval proc_mode as FB_FUNCMODE, _
		byval isproto as boolean, _
		byref formal_first as LEX_LOCATION, _
		byref declaration_occurrence as longint _
	) as FBSYMBOL ptr

	'' A malformed ellipsis occupies one recovery slot. Falling through
	'' would also declare a real vararg and change the prototype's arity.
	const ELLIPSIS_LENGTH = len( "..." )
	for dot as integer = 1 to ELLIPSIS_LENGTH
		if( hMatch( CHAR_DOT ) = FALSE ) then
			hParamError( proc, "..." )
			hSkipUntil( CHAR_RPRNT )
			return hMockParam( proc, FB_PARAMMODE_VARARG )
		end if
	next

	if( symbGetProcParams( @proc ) = 0 ) then
		hParamError( proc, "...", FB_ERRMSG_VARARGNOTALLOWEDASFIRSTPARAM )
		return hMockParam( proc, FB_PARAMMODE_VARARG )
	end if
	if( proc_mode <> FB_FUNCMODE_CDECL ) then
		hParamError( proc, "...", FB_ERRMSG_VARARGONLYALLOWEDINCDECL )
		return hMockParam( proc, FB_PARAMMODE_VARARG )
	end if

	var param = symbAddProcParam( @proc, NULL, FB_DATATYPE_INVALID, NULL, 0, FB_PARAMMODE_VARARG, 0, 0 )
	if( param = NULL ) then return NULL
	declaration_occurrence = fbSemanticModelExportParameterDeclaration(param, formal_first, formal_first, _
		iif(isproto, "parameter-prototype", "parameter-definition"), "")
	fbSemanticModelParameterModes(param, declaration_occurrence, FB_PARAMMODE_VARARG, 0, isproto, formal_first.macro_identity)
	fbSemanticModelParameterType(param, "vararg")
	return param
end function

'' Only the rank belongs to an array parameter. Parse explicit bounds
'' for recovery and release them here, including incomplete pairs.
private function hParamDimensions( byref proc as FBSYMBOL, byval id as zstring ptr ) as integer
	dim as ASTNODE ptr exprTB(0 to FB_MAXARRAYDIMS-1, 0 to 1)
	dim as integer dimensions, have_bounds
	cArrayDecl( dimensions, have_bounds, exprTB() )
	if( have_bounds ) then
		hParamError( proc, id )
		for i as integer = 0 to dimensions - 1
			astDelTree( exprTB(i, 0) )
			astDelTree( exprTB(i, 1) )
		next
	end if
	return dimensions
end function

'' Fixed strings always require indirection. ZSTRING and WSTRING can
'' be passed by reference, as can ANY in a prototype. A BYVAL array has
'' descriptor mode too, but its elements still have to be copied.
private function hNeedsPointerRecovery _
	( _
		byval dtype as integer, _
		byval mode as FB_PARAMMODE, _
		byval attrib as FB_SYMBATTRIB, _
		byval isproto as boolean _
	) as boolean

	var copies_value = (mode = FB_PARAMMODE_BYVAL) orelse ((attrib and FB_SYMBATTRIB_BYVALARRAY) <> 0)
	select case as const typeGet( dtype )
	case FB_DATATYPE_FIXSTR
		return TRUE
	case FB_DATATYPE_VOID
		return (isproto = FALSE) orelse copies_value
	case FB_DATATYPE_CHAR, FB_DATATYPE_WCHAR
		return copies_value
	case else
		return FALSE
	end select
end function

'' A descriptor accepts only the special = ANY form. Ordinary defaults
'' have an expression and own its source-memory context until parsing ends.
private sub hParamDefault _
	( _
		byref proc as FBSYMBOL, _
		byval id as zstring ptr, _
		byref param as FBSYMBOL, _
		byref semantic_site as LEX_LOCATION _
	)

	if( param.param.mode = FB_PARAMMODE_BYDESC ) then
		if( (lexGetToken( ) = FB_TK_ANY) andalso (symbIsByvalArray( @param ) = FALSE) ) then
			lexSkipToken( LEXCHECK_POST_SUFFIX )
			symbSetDontInit( @param )
			exit sub
		end if
	else
		dim as longint semantic_default = 0
		var semantic_memory_context = fbSemanticModelBeginSourceMemoryContext(@param, "formal-default")
		var optexpr = hOptionalExpr( proc, id, param, semantic_site, semantic_default )
		fbSemanticModelEndSourceMemoryContext(semantic_memory_context)
		if( optexpr <> NULL ) then
			symbMakeParamOptional( @param, optexpr )
			fbSemanticModelParameterDefault(@param, semantic_default)
			exit sub
		end if
	end if

	hParamError( proc, id, , 0 )
	hSkipUntil( CHAR_COMMA )
end sub

'':::::
'' ParamDecl      =   (BYVAL|BYREF)? ID (('(' ')')? (AS SymbolType)?)? ('=" (NUM_LIT|STR_LIT))? .
''
'' Parameter grammar and symbol construction share error-recovery state here.
''
private function hParamDecl _
	( _
		byref proc as FBSYMBOL, _
		byval proc_mode as FB_FUNCMODE, _
		byval isproto as boolean, _
		byref formal_first as LEX_LOCATION, _
		byref declaration_occurrence as longint _
	) as FBSYMBOL ptr

	'' A bound or default expression can itself parse a nested signature.
	'' Its identifier must not overwrite this parameter's spelling.
	dim as zstring * (FB_MAXNAMELEN + 1) id_buffer
	static as integer reclevel = 0

	dim as zstring ptr id = any
	dim as integer dtype = any, mode = any, attrib = any, dimensions = any
	dim as integer readid = any, dotpos = any, doskip = any
	dim as integer use_default = any
	dim as integer written_mode = 0
	dim as FBSYMBOL ptr subtype = any, param = any
	'' Unnamed prototype parameters never capture a name token. Their origin
	'' must remain zero instead of publishing uninitialized macro identities.
	dim as LEX_LOCATION semantic_site

	declaration_occurrence = 0

	attrib = 0
	semantic_site.start_line = 0

	if( lexGetToken( ) = CHAR_DOT ) then
		return hVarargParam( proc, proc_mode, isproto, formal_first, declaration_occurrence )
	end if

	'' (BYVAL|BYREF)?
	mode = hParseParamMode( )
	'' Keep the written choice before type-dependent defaults or descriptors
	'' replace it. This local also survives recursive callback-type parsing.
	written_mode = iif(mode = INVALID, 0, mode)

	'' Check whether a param ID was given or not
	'' In prototypes they can be omitted, and in fact we even allow
	'' keywords there and use them as parameter ID, probably to make
	'' translating C headers easier, except for AS of course because that
	'' indicates the parameter type.
	select case( lexGetClass( ) )
	case FB_TKCLASS_IDENTIFIER
		'' ID (most common case)
		readid = TRUE

	case FB_TKCLASS_KEYWORD, FB_TKCLASS_QUIRKWD
		'' Keyword

		'' Only allow keywords in prototypes, but not in bodies
		if( isproto = FALSE ) then
			hParamError( proc, lexGetText( ) )
			'' error recovery: skip until next ',' or ')' and return a mock param
			hSkipUntil( CHAR_COMMA )
			return hMockParam( proc, mode )
		end if

		'' AS? (the only keyword that cannot be ignored/treated as ID here)
		readid = (lexGetToken( ) <> FB_TK_AS)

	case else
		'' It's no ID and no keyword; the only other thing that's
		'' allowed here is an '(' as in '()' array parameter without id,
		'' in prototypes only of course (only there can param IDs be omitted).
		if( (lexGetToken( ) <> CHAR_LPRNT) orelse (isproto = FALSE) ) then
			hParamError( proc, lexGetText( ) )
			'' error recovery: skip until next ',' or ')' and return a mock param
			hSkipUntil( CHAR_COMMA )
			return hMockParam( proc, mode )
		end if

		readid = FALSE

	end select

	''
	if( reclevel >= FB_MAXARGRECLEVEL ) then
		errReport( FB_ERRMSG_RECLEVELTOODEEP )
		'' error recovery: skip until next ',' or ')' and return a mock param
		hSkipUntil( CHAR_COMMA )
		return hMockParam( proc, mode )
	end if

	id = @id_buffer

	'' ID (or keyword used as ID)
	if( readid ) then
		semantic_site = lexGetCurrentLocation( )
		*id = *lexGetText( )
		dotpos = lexGetPeriodPos( )

		lexCheckToken( LEXCHECK_POST_LANG_SUFFIX )
		dtype = lexGetType( )
		lexSkipToken( )

	else
		'' An unnamed parameter has no period-qualified identifier.
		dotpos = 0
		dtype  = FB_DATATYPE_INVALID
	end if

	dim as FBSYMBOL ptr semantic_type_alias = NULL
	dim as string semantic_written_type = iif(dtype = FB_DATATYPE_INVALID, "implicit", "suffix")
	dimensions = 0

	'' '()' array parentheses, '('?
	if( lexGetToken( ) = CHAR_LPRNT ) then
		lexSkipToken( )

		'' Both array forms receive a descriptor. BYVAL gives the body
		'' its own array, initialized from that descriptor on entry.
		if( mode = FB_PARAMMODE_BYVAL ) then
			attrib or= FB_SYMBATTRIB_BYVALARRAY
		end if
		mode = FB_PARAMMODE_BYDESC

		'' '()'?
		if( lexGetToken( ) = CHAR_RPRNT ) then
			dimensions = -1
		else
			dimensions = hParamDimensions( proc, id )
		end if

		'' ')'
		if( hMatch( CHAR_RPRNT ) = FALSE ) then
			errReport( FB_ERRMSG_EXPECTEDRPRNT )
		end if
	end if

	use_default = FALSE
	if( mode = INVALID ) then
		mode = env.opt.parammode
		use_default = TRUE
		if( fbPdCheckIsSet( FB_PDCHECK_PARAMMODE ) ) then
			hParamWarning( proc, id, FB_WARNINGMSG_NOEXPLICITPARAMMODE )
		end if
	end if

	'' (AS SymbolType)?
	doskip = FALSE
	if( lexGetToken( ) = FB_TK_AS ) then
		semantic_written_type = "as"
		lexSkipToken( LEXCHECK_POST_SUFFIX )
		if( dtype <> FB_DATATYPE_INVALID ) then
			hParamError( proc, id )
			return NULL
		end if

		reclevel += 1

		'' if it's a proto, allow forward types in byref params
		dim as integer options = FB_SYMBTYPEOPT_DEFAULT

		if( mode = FB_PARAMMODE_BYREF ) then
			if( isproto ) then
				options or= FB_SYMBTYPEOPT_ALLOWFORWARD
			end if
			options and= not FB_SYMBTYPEOPT_CHECKSTRPTR
			options or= FB_SYMBTYPEOPT_ISBYREF
		end if

		fbSemanticModelTypeShapeDeclaration(dimensions <> 0)
		if( cSymbolType( dtype, subtype, , , options ) = FALSE ) then
			hParamError( proc, id )
			'' error recovery: fake type
			dtype = fbSemanticModelRecoveryType( _
				FB_DATATYPE_INTEGER, "replacement", __FUNCTION__, _
				"parser/declarations/parser-decl-proc-params.bas", __LINE__)
			subtype = NULL
			doskip = TRUE
		end if

		semantic_type_alias = parserGetLastTypeAlias( )

		if( mode = FB_PARAMMODE_BYVAL orelse (attrib and FB_SYMBATTRIB_BYVALARRAY) ) then
			'' Disallow BYVAL passing of objects of abstract classes
			hComplainIfAbstractClass( dtype, subtype )
		end if

		reclevel -= 1
	else
		if( fbLangOptIsSet( FB_LANG_OPT_DEFTYPE ) = FALSE ) then
			errReportNotAllowed( FB_LANG_OPT_DEFTYPE, FB_ERRMSG_DEFTYPEONLYVALIDINLANG )
			doskip = TRUE
		else
			if( readid = FALSE ) then
				hParamError( proc, NULL )
				doskip = TRUE
			end if
		end if

		subtype = NULL
		attrib or= FB_SYMBATTRIB_SUFFIXED
	end if

	'' in lang FB,
	if( fbLangIsSet( FB_LANG_FB ) ) then
		'' we have to delay the true default until now, since
		'' byval/byref depends on the symbol type
		if( use_default ) then
			mode = symbGetDefaultParamMode( dtype, subtype )
		end if
	end if

	'' QB def-by-letter hax
	if( dtype = FB_DATATYPE_INVALID ) then
		dtype = symbGetDefType( id )
	end if

	if( doskip ) then
		hSkipUntil( CHAR_COMMA )
	end if

	if( hNeedsPointerRecovery( dtype, mode, attrib, isproto ) ) then
		hParamError( proc, id )
		dtype = fbSemanticModelRecoveryType( _
			typeAddrOf( dtype ), "pointer", __FUNCTION__, _
			"parser/declarations/parser-decl-proc-params.bas", __LINE__)
	elseif( (typeGet( dtype ) = FB_DATATYPE_STRUCT) andalso (isproto = FALSE) andalso (dotpos > 0) ) then
		hParamError( proc, id )
	end if

	'' Add new param
	param = symbAddProcParam( @proc, iif( isproto, cptr( zstring ptr, NULL ), id ), _
	                          dtype, subtype, dimensions, mode, attrib, FB_PROCATTRIB_NONE )
	if( param = NULL ) then
		return NULL
	end if
	fbSemanticModelExportBinding(param, semantic_site, TRUE)
	fbSemanticModelSetDeclarationName(param, id)
	'' Keep name publication before optional initializers, as before. The
	'' caller adds a separate complete span to this exact occurrence afterwards.
	declaration_occurrence = fbSemanticModelExportParameterDeclaration(param, semantic_site, formal_first, _
		iif(isproto, "parameter-prototype", "parameter-definition"), *id)
	fbSemanticModelParameterModes(param, declaration_occurrence, mode, written_mode, isproto, semantic_site.macro_identity)
	fbSemanticModelParameterType(param, semantic_written_type)
	fbSemanticModelTypeAliasDeclaration(param, semantic_type_alias)

	'' The per-parameter advisory measures four target pointer widths.
	const WARN_SINGLE_PARAM_WORDS = 4
	if( (isproto = FALSE) andalso fbPdCheckIsSet( FB_PDCHECK_PARAMSIZE ) andalso _
	    (symbGetSizeOf( param ) > (env.pointersize * WARN_SINGLE_PARAM_WORDS)) ) then
		hParamWarning( proc, id, FB_WARNINGMSG_PARAMSIZETOOBIG, 0 )
	end if

	if( cAssignToken( ) ) then hParamDefault( proc, id, *param, semantic_site )
	return param
end function

'' end of parser/declarations/parser-decl-proc-params.bas
