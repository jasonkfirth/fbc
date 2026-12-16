'' Project: FreeBASIC compiler - BASIC procedure and call grammar
'' -----------------------------------------
''
'' File: parser/procedures/parser-proccall-args.bas
''
'' Purpose:
''
''     Parse function call's arguments list (called "param" by mistake).
''
'' Responsibilities:
''
''     - parse procedure signatures, bodies, and argument syntax
''     - resolve overloads and build typed calls and result assignments
''
'' This file intentionally does NOT contain:
''
''     - calling convention instruction encoding or runtime implementation
''

'' function call's arguments list (called "param" by mistake)
''
'' chng: sep/2004 written [v1ctor]


#include once "core/fb.bi"

#include once "core/fbint.bi"
#include once "support/containers/list.bi"
#include once "parser/parser.bi"
#include once "ast/ast.bi"
#include once "tooling/semantic-hooks.bi"
#include once "tooling/semantic-collection-empty.bi"
#include once "tooling/semantic-compare-contracts.bi"
#include once "tooling/semantic-recovery.bi"
#include once "tooling/semantic-resolution.bi"

declare sub fbSemanticModelRetainCallReceiverType(byval reference as longint, byval dtype as integer)

declare sub fbSemanticModelExportBinding _
	( _
		byval sym as FBSYMBOL ptr, _
		byref source as LEX_LOCATION, _
		byval is_declaration as integer _
	)

'':::::
sub parserProcCallInit( )

	'' One list pool serves all nested calls during argument parsing.
	const ARG_POOL_SIZE = 128
	listInit( @parser.ovlarglist, ARG_POOL_SIZE, len( FB_CALL_ARG ), LIST_FLAGS_NOCLEAR )

end sub

sub parserProcCallEnd( )

	listEnd( @parser.ovlarglist )

end sub

'':::::
'' Start with the caller's unspecified mode. An explicit BYVAL or a
'' parenthesized argument can then select the written passing mode.
private function hArgExpression _
	( _
		byref mode as FB_PARAMMODE, _
		byref semantic_range as AST_SEMANTIC_SOURCE_RANGE _
	) as ASTNODE ptr

	dim as FB_PARAMMODE ptr old_group_mode = parser.arg_group_mode
	parser.arg_group_mode = NULL

	if( hMatch( FB_TK_BYVAL, LEXCHECK_POST_SUFFIX ) ) then
		mode = FB_PARAMMODE_BYVAL
	elseif( lexGetToken( ) = CHAR_LPRNT ) then
		parser.arg_group_mode = @mode
	end if

	function = cExpression( @semantic_range )
	parser.arg_group_mode = old_group_mode
	fbSetPrntOptional( FALSE )
end function

private sub hArrayArgMode( byref expr as ASTNODE, byref mode as FB_PARAMMODE )
	if( lexGetToken( ) = CHAR_LPRNT andalso lexGetLookAhead( 1 ) = CHAR_RPRNT ) then
		lexSkipToken( )
		lexSkipToken( )
	elseif( astIsNIDXARRAY( @expr ) = FALSE ) then
		exit sub
	end if

	if( mode = FB_PARAMMODE_BYVAL ) then
		mode = FB_PARAMMODE_BYVALARRAY
	else
		mode = FB_PARAMMODE_BYDESC
	end if
end sub

private function hProcArg _
	( _
		byref param as FBSYMBOL, _
		byref expr as ASTNODE ptr, _
		byref amode as FB_PARAMMODE, _
		byref have_eq_outside_parens as integer, _
		byref semantic_range as AST_SEMANTIC_SOURCE_RANGE _
	) as integer

	dim as integer pmode = symbGetParamMode( @param )
	dim as integer old_dtype = parser.ctx_dtype
	dim as FBSYMBOL ptr oldsym = parser.ctxsym

	parser.ctxsym    = symbGetSubType( @param )
	parser.ctx_dtype = symbGetType( @param )
	parser.have_eq_outside_parens = FALSE

	expr = hArgExpression( amode, semantic_range )
	have_eq_outside_parens or= parser.have_eq_outside_parens

	parser.ctxsym    = oldsym
	parser.ctx_dtype = old_dtype

	if( expr = NULL ) then
		if( symbParamIsOptional( @param ) = FALSE ) then
			if( pmode = FB_PARAMMODE_VARARG ) then
				return FALSE
			end if
			errReport( FB_ERRMSG_ARGCNTMISMATCH )
			expr = fbSemanticModelRecoveryNode( _
				astNewCONSTz( symbGetType( @param ), symbGetSubType( @param ) ), "replacement-zero", __FUNCTION__, _
				"parser/procedures/parser-proccall-args.bas", __LINE__)
		end if
	elseif( (pmode = FB_PARAMMODE_BYDESC) orelse (amode = FB_PARAMMODE_BYVAL) ) then
		hArrayArgMode( *expr, amode )
	end if

	return TRUE
end function

private function hOvlProcArg _
	( _
		byref arg_list as FB_CALL_ARG_LIST, _
		byref have_eq_outside_parens as integer _
	) as integer

	dim as FBSYMBOL ptr oldsym = parser.ctxsym
	dim as integer old_dtype = parser.ctx_dtype
	dim as AST_SEMANTIC_SOURCE_RANGE semantic_range

	parser.ctxsym    = NULL
	parser.ctx_dtype = FB_DATATYPE_INVALID
	parser.have_eq_outside_parens = FALSE

	dim as FB_PARAMMODE mode = INVALID
	dim as ASTNODE ptr expr = hArgExpression( mode, semantic_range )

	parser.ctxsym    = oldsym
	parser.ctx_dtype = old_dtype
	have_eq_outside_parens or= parser.have_eq_outside_parens

	'' A comma can stand for an omitted optional argument. A closing
	'' parenthesis alone does not need a pending list node.
	if( (expr = NULL) andalso (lexGetToken( ) <> CHAR_COMMA) ) then return FALSE

	var arg = symbAllocOvlCallArg( @parser.ovlarglist, @arg_list, FALSE )
	arg->expr = expr
	arg->mode = mode
	if( expr <> NULL ) then
		fbSemanticModelCaptureArgumentSource( arg, semantic_range )
		hArrayArgMode( *expr, arg->mode )
	end if
	return TRUE
end function

private sub hMaybeWarnAboutEqOutsideParens _
	( _
		byval args as integer, _
		byval have_eq_outside_parens as boolean, _
		byval proc as FBSYMBOL ptr _
	)

	if( (args <> 1) orelse (have_eq_outside_parens = FALSE) ) then exit sub

	'' If there was just one argument, with '=' outside parentheses, in a
	'' call to a BYREF function like <f (1) = 2>, show a warning -- it could
	'' easily be misinterpreted as assignment to the BYREF function result.
	''
	'' Also, the warning about this syntax problem should be shown in calls
	'' to overloaded functions, if any of the overloads is a BYREF function,
	'' because the exact overload used depends more on semantics than on
	'' syntax.
	''    f( a ) = b    i.e.    f( (a) = b )
	'' might be a call to BYVAL or BYREF function depending on 'a'
	'' could resolve to a different overload than
	''    (f( a )) = b

	if( proc = NULL ) then exit sub
	var overloaded = symbGetProcIsOverloaded( proc )
	while( proc <> NULL )
		if( symbIsReturnByRef( proc ) ) then
			errReportWarn( FB_WARNINGMSG_BYREFEQAFTERPARENS )
			exit sub
		end if
		if( overloaded = FALSE ) then exit while
		proc = symbGetProcOvlNext( proc )
	wend
end sub

private function hGetVtableLookupIfNeeded _
	( _
		byref proc as FBSYMBOL, _
		byref thisexpr as ASTNODE ptr, _
		byval options as FB_PARSEROPT _
	) as ASTNODE ptr

	function = NULL

	'' Explicit BASE.* access?
	if( options and FB_PARSEROPT_EXPLICITBASE ) then
		'' Disallow calling ABSTRACTs directly this way
		if( symbIsAbstract( @proc ) ) then
			errReport( FB_ERRMSG_CALLTOABSTRACT )
		end if
	else
		'' Do vtable lookup (function pointer access to be used
		'' by the CALL) if it's a VIRTUAL.
		function = astBuildVtableLookup( @proc, thisexpr )
	end if

end function

'':::::
''ProcArgList     =    ProcArg (DECL_SEPARATOR ProcArg)* .
''
declare sub fbSemanticModelExportMemberBinding _
	( byval sym as FBSYMBOL ptr, byval receiver as FBSYMBOL ptr, _
	  byref source as LEX_LOCATION, byval is_type as integer )

'' Overload selection and implicit THIS construction precede this observation.
'' Each call has its own list even when nested macro tokens share an anchor.
'' Reuse the selected callee binding rather than emitting the overload head.
private function hExportCalleeBinding _
	( byref proc as FBSYMBOL, byval base_parent as FBSYMBOL ptr, _
	  byref arg_list as FB_CALL_ARG_LIST, byval source as LEX_LOCATION ptr ) as longint
	if( source = NULL ) then return 0
	dim as longint reference
	if( arg_list.semantic_receiver <> NULL ) then
		reference = fbSemanticModelExportCallBinding(@proc, arg_list.semantic_receiver, *source, FALSE)
	elseif( (base_parent <> NULL) andalso symbIsStruct(base_parent) ) then
		reference = fbSemanticModelExportCallBinding(@proc, base_parent, *source, TRUE)
	else
		reference = fbSemanticModelExportCallBinding(@proc, NULL, *source, FALSE)
	end if
	'' Retain the receiver before astNewARG applies the getter's THIS type.
	'' This distinguishes a mutable object using a CONST getter from an
	'' object made CONST by its declaration or an explicit source cast.
	if( symbIsMethod(@proc) andalso (arg_list.head <> NULL) ) then
		if( arg_list.head->expr <> NULL ) then
			fbSemanticModelRetainCallReceiverType(reference, astGetFullType(arg_list.head->expr))
		end if
	end if
	return reference
end function

'' -------------------------------------------------------------------------
'' Arguments owned by the parser until the CALL accepts them
'' -------------------------------------------------------------------------

private sub hDropFirstArg( byref arg_list as FB_CALL_ARG_LIST )
	var arg = arg_list.head
	if( arg = NULL ) then exit sub

	arg_list.head = arg->next
	if( arg_list.head = NULL ) then arg_list.tail = NULL
	arg_list.args -= 1
	if( arg->expr <> NULL ) then astDelTree( arg->expr )
	symbFreeOvlCallArg( @parser.ovlarglist, arg )
end sub

private sub hDiscardArgs( byref arg_list as FB_CALL_ARG_LIST )
	while( arg_list.head <> NULL )
		hDropFirstArg( arg_list )
	wend
end sub

private sub hSkipArgs( byval options as FB_PARSEROPT )
	if( options and FB_PARSEROPT_ISFUNC ) then
		hSkipUntil( CHAR_RPRNT )
	else
		hSkipStmt( )
	end if
end sub

private function hResolveOvlCall _
	( _
		byref proc as FBSYMBOL, _
		byref arg_list as FB_CALL_ARG_LIST, _
		byval options as FB_PARSEROPT, _
		byval semantic_site as LEX_LOCATION ptr, _
		byref semantic_resolution as longint _
	) as FBSYMBOL ptr

	'' Exclude the receiver until we know whether the selected overload
	'' needs it. Keep it in the list so recovery can release it too.
	var args = arg_list.args
	if( options and FB_PARSEROPT_HASINSTPTR ) then args -= 1
	dim as integer have_eq_outside_parens = FALSE
	if( (options and FB_PARSEROPT_OPTONLY) = 0 ) then
		do
			if( args > symGetProcOvlMaxParams( @proc ) ) then
				errReport( FB_ERRMSG_ARGCNTMISMATCH )
				hSkipArgs( options )
				return NULL
			end if
			if( hOvlProcArg( arg_list, have_eq_outside_parens ) = FALSE ) then exit do
			args += 1
		loop while( hMatch( CHAR_COMMA ) )
	end if

	hMaybeWarnAboutEqOutsideParens( args, have_eq_outside_parens, @proc )
	dim as FB_SYMBFINDOPT find_options = FB_SYMBFINDOPT_NONE
	if( symbIsProperty( @proc ) andalso (options and FB_PARSEROPT_ISPROPGET) ) then
		find_options = FB_SYMBFINDOPT_PROPGET
	end if

	var first = arg_list.head
	if( options and FB_PARSEROPT_HASINSTPTR ) then
		if( first = NULL ) then
			errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
			return NULL
		end if
		first = first->next
	end if

	dim as FB_ERRMSG err_num = FB_ERRMSG_OK
	var selected = symbFindClosestOvlProc( @proc, args, first, @err_num, find_options )
	semantic_resolution = fbSemanticModelLastResolution( )
	fbSemanticModelResolutionUse( semantic_resolution, semantic_site )
	if( selected = NULL ) then
		if( err_num = FB_ERRMSG_OK ) then err_num = FB_ERRMSG_NOMATCHINGPROC
		errReportParam( @proc, 0, NULL, err_num )
	end if
	return selected
end function

'' -------------------------------------------------------------------------
'' The selected procedure determines receiver and argument conversions
'' -------------------------------------------------------------------------

type CALLARGCTX
	compare         as FB_SEMANTIC_COMPARE_PROBE
	collection      as FB_SEMANTIC_COLLECTION_EMPTY
end type

private function hPrepareReceiver _
	( _
		byref proc as FBSYMBOL, _
		byval base_parent as FBSYMBOL ptr, _
		byref arg_list as FB_CALL_ARG_LIST, _
		byval options as FB_PARSEROPT, _
		byref ptrexpr as ASTNODE ptr, _
		byref ctx as CALLARGCTX _
	) as integer

	if( symbCheckAccess( @proc ) = FALSE ) then
		errReportEx( iif( symbIsConstructor( @proc ), FB_ERRMSG_NOACCESSTOCTOR, _
		                  FB_ERRMSG_ILLEGALMEMBERACCESS ), symbGetFullProcName( @proc ) )
		return FALSE
	end if

	if( symbIsMethod( @proc ) = FALSE ) then
		'' Keep semantic_receiver for a static member selected through an object.
		if( options and FB_PARSEROPT_HASINSTPTR ) then hDropFirstArg( arg_list )
		return TRUE
	end if

	if( (options and FB_PARSEROPT_HASINSTPTR) = 0 ) then
		'' An unqualified call from another method can borrow its THIS.
		if( (base_parent <> NULL) orelse (parser.currproc = NULL) orelse _
		    (symbIsMethod( parser.currproc ) = FALSE) ) then
			errReport( FB_ERRMSG_MEMBERISNTSTATIC, TRUE )
			return FALSE
		end if
		var instance = symbGetProcHeadParam( parser.currproc )
		if( (instance = NULL) orelse (symbGetParamVar( instance ) = NULL) ) then
			errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
			return FALSE
		end if
		var arg = symbAllocOvlCallArg( @parser.ovlarglist, @arg_list, TRUE )
		arg->expr = astBuildVarField( symbGetParamVar( instance ) )
		arg->mode = INVALID
		if( arg->expr = NULL ) then return FALSE
		arg_list.semantic_receiver = astGetSubtype( arg->expr )
	end if

	'' A method must have one receiver and cannot also use a second
	'' function pointer as the target of its virtual dispatch.
	var receiver = arg_list.head
	if( (receiver = NULL) orelse (receiver->expr = NULL) orelse (ptrexpr <> NULL) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return FALSE
	end if
	fbSemanticModelCompareBegin( ctx.compare, @proc, receiver->expr, arg_list.semantic_receiver )
	fbSemanticModelCollectionEmptyBegin( ctx.collection, @proc, receiver->expr, arg_list.semantic_receiver )
	ptrexpr = hGetVtableLookupIfNeeded( proc, receiver->expr, options )
	return TRUE
end function

private function hAttachArg _
	( _
		byref callnode as ASTNODE, _
		byref param as FBSYMBOL ptr, _
		byval expr as ASTNODE ptr, _
		byval mode as FB_PARAMMODE, _
		byval source_range as AST_SEMANTIC_SOURCE_RANGE ptr, _
		byref ctx as CALLARGCTX _
	) as integer

	if( param = NULL ) then
		errReport( FB_ERRMSG_ARGCNTMISMATCH )
		astDelTree( expr )
		return FALSE
	end if

	fbSemanticModelCompareArgument( ctx.compare, param, expr, mode )
	if( astAddOwnedArg( @callnode, expr, , mode, source_range ) = FALSE ) then return FALSE

	'' The last marker describes every variadic argument.
	if( symbGetParamMode( param ) <> FB_PARAMMODE_VARARG ) then param = symbGetParamNext( param )
	return TRUE
end function

private function hParseDirectArgs _
	( _
		byref callnode as ASTNODE, _
		byref param as FBSYMBOL ptr, _
		byval options as FB_PARSEROPT, _
		byref ctx as CALLARGCTX _
	) as integer

	if( param = NULL ) then
		'' Optional parentheses after a no-argument SUB.
		if( ((options and FB_PARSEROPT_ISFUNC) = 0) andalso hMatch( CHAR_LPRNT ) ) then
			if( hMatch( CHAR_RPRNT ) = FALSE ) then
				errReport( FB_ERRMSG_EXPECTEDRPRNT )
				hSkipUntil( CHAR_RPRNT, TRUE )
			end if
		end if
		return TRUE
	end if

	if( options and FB_PARSEROPT_OPTONLY ) then return TRUE
	dim as integer args = 0, have_eq_outside_parens = FALSE
	do
		if( param = NULL ) then
			errReport( FB_ERRMSG_ARGCNTMISMATCH )
			hSkipArgs( options )
			exit do
		end if
		dim as AST_SEMANTIC_SOURCE_RANGE semantic_range
		dim as ASTNODE ptr expr = NULL
		dim as FB_PARAMMODE mode = INVALID
		if( hProcArg( *param, expr, mode, have_eq_outside_parens, semantic_range ) = FALSE ) then exit do
		if( hAttachArg( callnode, param, expr, mode, @semantic_range, ctx ) = FALSE ) then
			hSkipArgs( options )
			return FALSE
		end if
		args += 1
	loop while( hMatch( CHAR_COMMA ) )

	hMaybeWarnAboutEqOutsideParens( args, have_eq_outside_parens, callnode.sym )
	return TRUE
end function

private function hAttachArgs _
	( _
		byref callnode as ASTNODE, _
		byref proc as FBSYMBOL, _
		byref arg_list as FB_CALL_ARG_LIST, _
		byval overloaded as integer, _
		byval options as FB_PARSEROPT, _
		byref ctx as CALLARGCTX _
	) as integer

	var param = symbGetProcHeadParam( @proc )
	do
		var arg = arg_list.head
		if( arg = NULL ) then exit do
		'' hAttachArg consumes the expression in both success and failure
		'' cases. Keep its source range alive until conversion finishes.
		var ok = hAttachArg( callnode, param, arg->expr, arg->mode, arg->semantic_source, ctx )
		arg->expr = NULL
		hDropFirstArg( arg_list )
		if( ok = FALSE ) then
			if( overloaded ) then errReport( FB_ERRMSG_PARAMTYPEMISMATCH )
			return FALSE
		end if
	loop

	'' Overload resolution already collected all written arguments.
	if( overloaded = FALSE ) then
		if( hParseDirectArgs( callnode, param, options, ctx ) = FALSE ) then return FALSE
	end if

	'' Fill any remaining fixed slots with their declared defaults.
	while( param <> NULL )
		if( symbGetParamMode( param ) = FB_PARAMMODE_VARARG ) then exit while
		if( symbParamIsOptional( param ) = FALSE ) then
			errReport( FB_ERRMSG_ARGCNTMISMATCH )
			return FALSE
		end if
		if( hAttachArg( callnode, param, NULL, INVALID, NULL, ctx ) = FALSE ) then return FALSE
	wend
	return TRUE
end function

'':::::
''ProcArgList     =    ProcArg (DECL_SEPARATOR ProcArg)* .
''
'' This function always returns a CALL, even for error recovery - so callers
'' don't have to check before passing it to astNewCALLCTOR() etc.
''
function cProcArgList _
	( _
		byval base_parent as FBSYMBOL ptr, _
		byval proc as FBSYMBOL ptr, _
		byval ptrexpr as ASTNODE ptr, _
		byval arg_list as FB_CALL_ARG_LIST ptr, _
		byval options as FB_PARSEROPT, _
		byval semantic_site as LEX_LOCATION ptr _
	) as ASTNODE ptr

	'' Keep the receiver in the parser list until we know the exact callee.
	if( (proc = NULL) orelse (arg_list = NULL) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return NULL
	end if
	if( (options and FB_PARSEROPT_HASINSTPTR) andalso (arg_list->head = NULL) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return NULL
	end if
	if( ptrexpr <> NULL ) then semantic_site = NULL

	dim as longint semantic_resolution = 0
	var overloaded = symbGetProcIsOverloaded( proc ) andalso (symbGetProcOvlNext( proc ) <> NULL)
	if( overloaded ) then
		var selected = hResolveOvlCall( *proc, *arg_list, options, semantic_site, semantic_resolution )
		if( selected = NULL ) then
			hDiscardArgs( *arg_list )
			astDelTree( ptrexpr )
			return astBuildFakeCall( proc )
		end if
		proc = selected
	end if

	dim as CALLARGCTX ctx
	if( hPrepareReceiver( *proc, base_parent, *arg_list, options, ptrexpr, ctx ) = FALSE ) then
		hDiscardArgs( *arg_list )
		astDelTree( ptrexpr )
		return astBuildFakeCall( proc )
	end if

	var binding = hExportCalleeBinding( *proc, base_parent, *arg_list, semantic_site )
	if( overloaded ) then fbSemanticModelResolutionBoundUse( semantic_resolution, binding )
	var procexpr = astNewCALL( proc, ptrexpr )
	if( procexpr = NULL ) then
		hDiscardArgs( *arg_list )
		astDelTree( ptrexpr )
		return astNewNOP( )
	end if
	procexpr->semantic_binding = binding
	fbSemanticModelSetAccess( procexpr, "callee" )

	if( hAttachArgs( *procexpr, *proc, *arg_list, overloaded, options, ctx ) = FALSE ) then
		'' An argument mode such as AS ANY cannot be recovered by replacing
		'' just one argument. Discard the partial CALL and its pending input.
		astDelTree( procexpr )
		hDiscardArgs( *arg_list )
		return astBuildFakeCall( proc )
	end if

	fbSemanticModelCompareFinish( ctx.compare, binding )
	fbSemanticModelCollectionEmptyFinish( ctx.collection, binding )
	return procexpr
end function

'' end of parser/procedures/parser-proccall-args.bas
