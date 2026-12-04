'' Project: FreeBASIC compiler - BASIC declaration grammar
'' -----------------------------------------
''
'' File: parser/declarations/parser-decl-var.bas
''
'' Purpose:
''
''     Parse variable declarations (DIM, REDIM, COMMON, EXTERN or STATIC).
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

'' variable declarations (DIM, REDIM, COMMON, EXTERN or STATIC)
''
'' chng: sep/2004 written [v1ctor]


#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "tooling/semantic-type-shapes.bi"
#include once "tooling/semantic-startup.bi"
#include once "parser/parser.bi"

declare function fbSemanticModelNativeListBegin(byval owner as FBSYMBOL ptr, _
    byref kind as const string, byref source as LEX_LOCATION) as longint
declare sub fbSemanticModelNativeListInput(byval identity as longint, byval owner as FBSYMBOL ptr, _
    byval ordinal as integer, byval sym as FBSYMBOL ptr, byref written_type as const string, _
    byval is_declaration as integer, byref source as LEX_LOCATION)
declare sub fbSemanticModelNativeListEnd(byval identity as longint, byval owner as FBSYMBOL ptr, byval count as integer)
declare function parserGetLastTypeAlias( ) as FBSYMBOL ptr
declare sub fbSemanticModelTypeAliasDeclaration(byval subject as FBSYMBOL ptr, byval alias_symbol as FBSYMBOL ptr)

#include once "runtime/rtl.bi"
#include once "ast/ast.bi"
#include once "tooling/semantic-diagnostics.bi"
#include once "tooling/semantic-expressions.bi"
#include once "tooling/semantic-variable-names.bi"
#include once "tooling/semantic-array-mutations.bi"
#include once "tooling/semantic-recovery.bi"

declare function fbSemanticModelFullEnabled( ) as integer
declare function fbSemanticModelBindingCount( ) as longint

declare sub fbSemanticModelArrayDimensionInput _
	( byval upper as ASTNODE ptr, byref route as const string, byval dimension as integer, _
	  byref source as LEX_LOCATION, byval nonphysical_start as longint )

declare function fbSemanticModelDeclarationGroup(byval token as integer, byref owner as longint) as longint
declare sub fbSemanticModelScalarStringDeclaration(byval sym as FBSYMBOL ptr, byval tree as ASTNODE ptr, _
	byval token as integer, byref source as LEX_LOCATION)
declare sub fbSemanticModelDeclarationType(byval groupid as longint, byval owner as longint, _
	byval ordinal as integer, byval sym as FBSYMBOL ptr, byref written_type as const string, _
	byval initializer_kind as integer, byref source as LEX_LOCATION)
declare sub fbSemanticModelDeclarationGroupEnd(byval groupid as longint, byval owner as longint, byval count as integer)
declare sub fbSemanticModelDeclarationRepeat(byval sym as FBSYMBOL ptr, byref kind as const string, _
	byval repeated as integer, byref source as LEX_LOCATION)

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

declare sub cAutoVarDecl( byval baseattrib as FB_SYMBATTRIB )

''
'' VariableDecl =
''    DIM|REDIM|COMMON|STATIC [SHARED] Symbol
''  | EXTERN Symbol [ALIAS StringLiteral]
''  | [STATIC] VAR AutoVarDecl
''
'' RedimStmt =
''    REDIM [PRESERVE] Symbol|Expression
''
function cVariableDecl( byval attrib as FB_SYMBATTRIB ) as integer
	dim as integer dopreserve = any, tk = any

#macro hCheckPrivPubAttrib( attrib )
	if( (attrib and (FB_SYMBATTRIB_PUBLIC or FB_SYMBATTRIB_PRIVATE)) <> 0 ) then
		errReport( FB_ERRMSG_PRIVORPUBTTRIBNOTALLOWED )
		attrib and= not FB_SYMBATTRIB_PUBLIC or FB_SYMBATTRIB_PRIVATE
	end if
#endmacro

	dopreserve = FALSE

	tk = lexGetToken( )

	select case as const tk
	'' THREAD LOCAL
	case FB_TK_THREAD
		'' Outside the modifier form, THREAD is an identifier name.
		if( lexGetLookAhead( 1 ) <> FB_TK_LOCAL ) then
			exit select
		end if

		if( cCompStmtIsAllowed( FB_CMPSTMT_MASK_DECL or FB_CMPSTMT_MASK_CODE ) = FALSE ) then
			hSkipStmt( )
			return TRUE
		end if

		lexSkipToken( LEXCHECK_POST_SUFFIX )
		if( hMatch( FB_TK_LOCAL, LEXCHECK_POST_SUFFIX ) = FALSE ) then
			errReport( FB_ERRMSG_SYNTAXERROR )
			hSkipStmt( )
			return TRUE
		end if

		attrib or= FB_SYMBATTRIB_THREADLOCAL or FB_SYMBATTRIB_STATIC
		function = cVariableDecl( attrib )
		exit function

	'' REDIM
	case FB_TK_REDIM
		'' REDIM generates code, check if allowed
		if( cCompStmtIsAllowed( FB_CMPSTMT_MASK_CODE ) = FALSE ) then
			hSkipStmt( )
			return TRUE
		end if

		hCheckPrivPubAttrib( attrib )

		lexSkipToken( LEXCHECK_POST_SUFFIX )
		attrib or= FB_SYMBATTRIB_DYNAMIC

		'' PRESERVE?
		dopreserve = hMatch( FB_TK_PRESERVE, LEXCHECK_POST_SUFFIX )

	'' COMMON
	case FB_TK_COMMON
		attrib or= FB_SYMBATTRIB_COMMON or FB_SYMBATTRIB_STATIC

		'' this will be removed, if it's not a array
		attrib or= FB_SYMBATTRIB_DYNAMIC

		'' can't use COMMON inside a proc or inside a scope block
		if( hCheckScope( ) = FALSE ) then
			'' error recovery: don't make it COMMON
			attrib and= not FB_SYMBATTRIB_COMMON
		end if

		hCheckPrivPubAttrib( attrib )

		lexSkipToken( LEXCHECK_POST_SUFFIX )

	'' EXTERN
	case FB_TK_EXTERN
		if( ((attrib and FB_SYMBATTRIB_THREADLOCAL) <> 0) andalso _
		    (parser.mangling = FB_MANGLING_CDECL) andalso _
		    ((env.clopt.backend = FB_BACKEND_GAS) or _
		     (env.clopt.backend = FB_BACKEND_GAS64) or _
		     (env.clopt.target = FB_COMPTARGET_DOS)) andalso _
		    ((env.clopt.target <> FB_COMPTARGET_LINUX) or _
		     (fbGetOption( FB_COMPOPT_OUTTYPE ) = FB_OUTTYPE_DYNAMICLIB)) ) then
			errReport( FB_ERRMSG_THREADLOCALUNSUPPORTED )
			hSkipStmt( )
			return TRUE
		end if

		if( attrib = FB_SYMBATTRIB_NONE ) then
			'' Disambiguate from <EXTERN "..." : ... : END EXTERN> blocks
			if( lexGetLookAheadClass( 1 ) = FB_TKCLASS_STRLITERAL ) then
				return FALSE
			end if
		end if

		attrib or= FB_SYMBATTRIB_EXTERN
		attrib or= FB_SYMBATTRIB_SHARED or FB_SYMBATTRIB_STATIC
		if( ((attrib and FB_SYMBATTRIB_THREADLOCAL) <> 0) andalso _
		    (parser.mangling = FB_MANGLING_CDECL) ) then
			attrib or= FB_SYMBATTRIB_THREADLOCALC
		end if

		'' can't use EXTERN inside a proc
		if( hCheckScope( ) = FALSE ) then
			'' error recovery: don't make it extern/shared
			attrib and= not (FB_SYMBATTRIB_EXTERN or FB_SYMBATTRIB_SHARED)
		end if

		hCheckPrivPubAttrib( attrib )

		lexSkipToken( LEXCHECK_POST_SUFFIX )

	'' STATIC
	case FB_TK_STATIC
		if( cCompStmtIsAllowed( FB_CMPSTMT_MASK_DECL or FB_CMPSTMT_MASK_CODE ) = FALSE ) then
			hSkipStmt( )
			return TRUE
		end if

		lexSkipToken( LEXCHECK_POST_SUFFIX )

		attrib or= FB_SYMBATTRIB_STATIC

		'' VAR?
		if( lexGetToken( ) = FB_TK_VAR ) then
			cAutoVarDecl( attrib )
			return TRUE
		end if

	'' VAR
	case FB_TK_VAR
		cAutoVarDecl( attrib )
		return TRUE

	case else
		if( cCompStmtIsAllowed( FB_CMPSTMT_MASK_DECL or FB_CMPSTMT_MASK_CODE ) = FALSE ) then
			hSkipStmt( )
			return TRUE
		end if

		'' DIM
		lexSkipToken( LEXCHECK_POST_LANG_SUFFIX )

	end select

	'' OPTION DYNAMIC enabled?
	if( env.opt.dynamic ) then
		attrib or= FB_SYMBATTRIB_DYNAMIC
	end if

	if( (attrib and FB_SYMBATTRIB_EXTERN) = 0 ) then
		'' SHARED?
		if( lexGetToken( ) = FB_TK_SHARED ) then
			'' can't use SHARED inside a proc
			if( hCheckScope( ) = FALSE ) then
				'' error recovery: don't make it shared
				attrib or= FB_SYMBATTRIB_STATIC
			else
				attrib or= FB_SYMBATTRIB_SHARED or _
				           FB_SYMBATTRIB_STATIC
			end if
			lexSkipToken( LEXCHECK_POST_SUFFIX )
		end if
	else
		'' IMPORT?
		if( lexGetToken( ) = FB_TK_IMPORT ) then
			lexSkipToken( LEXCHECK_POST_SUFFIX )

			'' only if target is Windows
			select case env.clopt.target
			case FB_COMPTARGET_WIN32, FB_COMPTARGET_CYGWIN
				attrib or= FB_SYMBATTRIB_IMPORT
			end select
		end if
	end if

	if( symbGetProcStaticLocals( parser.currproc ) ) then
		attrib or= FB_SYMBATTRIB_STATIC
	end if

	cVarDecl( attrib, dopreserve, tk, FALSE )
	function = TRUE
end function

private function hCheckExternVar _
	( _
		byval sym as FBSYMBOL ptr, _
		byval id as zstring ptr, _
		byval dtype as integer, _
		byval subtype as FBSYMBOL ptr, _
		byval lgt as longint, _
		byval attrib as FB_SYMBATTRIB, _
		byval dimensions as integer, _
		dTB() as FBARRAYDIM _
	) as integer

	'' Check data type
	if( (dtype <> symbGetFullType( sym )) or _
	    (subtype <> symbGetSubType( sym )) ) then
		errReportEx( FB_ERRMSG_TYPEMISMATCH, *id )
		exit function
	end if

	'' Byref?
	if( symbIsRef( sym ) <> ((attrib and FB_SYMBATTRIB_REF) <> 0) ) then
		errReportEx( FB_ERRMSG_TYPEMISMATCH, *id )
		exit function
	end if

	'' Check fix-len string length
	select case( typeGetDtAndPtrOnly( dtype ) )
	case FB_DATATYPE_FIXSTR, FB_DATATYPE_CHAR, FB_DATATYPE_WCHAR
		if( lgt <> sym->lgt ) then
			errReportEx( FB_ERRMSG_TYPEMISMATCH, *id )
			exit function
		end if
	end select

	'' One is dynamic, but the other isn't? (can't just rely on dimensions
	'' check below, because we may have seen dimensions <> -1 in a dynamic
	'' array declaration, e.g. with a REDIM)
	if( (attrib and FB_SYMBATTRIB_DYNAMIC) <> (sym->attrib and FB_SYMBATTRIB_DYNAMIC) ) then
		errReportEx( FB_ERRMSG_EXPECTEDDYNAMICARRAY, *id )
		exit function
	end if

	'' One of them has unknown dimensions? Then the other must be an array too,
	'' but there's no need to do further checks.
	if( (dimensions = -1) or (symbGetArrayDimensions( sym ) = -1) ) then
		if( (dimensions <> 0) <> (symbGetArrayDimensions( sym ) <> 0) ) then
			errReportEx( FB_ERRMSG_WRONGDIMENSIONS, *id )
			exit function
		end if
		return TRUE
	end if

	'' Mismatching array dimensions?
	if( dimensions <> symbGetArrayDimensions( sym ) ) then
		errReportEx( FB_ERRMSG_WRONGDIMENSIONS, *id )
		exit function
	end if

	'' Check bounds of fixed-size arrays
	if( (attrib and FB_SYMBATTRIB_DYNAMIC) = 0 ) then
		'' Same lbound/ubound for each dimension?
		for i as integer = 0 to dimensions - 1
			if( (symbArrayLbound( sym, i ) <> dTB(i).lower) or _
			    ((symbArrayUbound( sym, i ) <> dTB(i).upper) and _
			     (dTB(i).upper <> FB_ARRAYDIM_UNKNOWN)) ) then
				errReportEx( FB_ERRMSG_BOUNDSDIFFERFROMEXTERN, *id )
			end if
		next
	end if

	function = TRUE
end function

private sub hCheckExternVarAndRecover _
	( _
		byval sym as FBSYMBOL ptr, _
		byval id as zstring ptr, _
		byref dtype as integer, _
		byref subtype as FBSYMBOL ptr, _
		byref lgt as longint, _
		byval attrib as FB_SYMBATTRIB, _
		byref dimensions as integer, _
		byref have_bounds as integer, _
		dTB() as FBARRAYDIM _
	)

	if( hCheckExternVar( sym, id, dtype, subtype, lgt, attrib, dimensions, dTB() ) = FALSE ) then
		'' Error recovery: make definition match the EXTERN declaration
		dtype = symbGetFullType( sym )
		subtype = symbGetSubType( sym )
		lgt = symbGetSizeOf( sym )
		const AttribsToCopy = FB_SYMBATTRIB_DYNAMIC or FB_SYMBATTRIB_REF
		attrib = (attrib and (not AttribsToCopy)) or (sym->attrib and AttribsToCopy)
		dimensions = symbGetArrayDimensions( sym )
		if( attrib and FB_SYMBATTRIB_DYNAMIC ) then
			have_bounds = FALSE
		elseif( dimensions > 0 ) then
			have_bounds = TRUE
			for i as integer = 0 to dimensions - 1
				dTB(i).lower = symbArrayLbound( sym, i )
				dTB(i).upper = symbArrayUbound( sym, i )
			next
		end if
	end if

end sub

private function hAddVar _
	( _
		byval sym as FBSYMBOL ptr, _
		byval parent as FBSYMBOL ptr, _
		byval id as zstring ptr, _
		byval idalias as zstring ptr, _
		byref dtype as integer, _
		byref subtype as FBSYMBOL ptr, _
		byref lgt as longint, _
		byval addsuffix as integer, _
		byval attrib as FB_SYMBATTRIB, _
		byref dimensions as integer, _
		byref have_bounds as integer, _
		dTB() as FBARRAYDIM, _
		byval chain_ as FBSYMCHAIN ptr, _
		byval token as integer, _
		byref diagnostic_site as LEX_LOCATION _
	) as FBSYMBOL ptr

	dim as integer is_declared = any
	dim as FBSYMBOL ptr redefinition = NULL
	fbSemanticDiagnosticsVariableAttempt( )

	'' Have an existing variable with this name?
	if( sym ) then
		'' Allocating an EXTERN? Only if this is not a duplicate EXTERN,
		'' and only if at toplevel scope.
		if( symbIsExtern( sym ) and _
		    ((attrib and FB_SYMBATTRIB_EXTERN) = 0) and _
		    (parser.scope = FB_MAINSCOPE) ) then

			'' Verify that the new variable declaration is compatible with the previous EXTERN
			hCheckExternVarAndRecover( sym, id, dtype, subtype, lgt, attrib, dimensions, have_bounds, dTB() )

			'' Then allocate the EXTERN:

			'' Remove EXTERN (or it won't be emitted), add PUBLIC (and SHARED
			'' for safety), and preserve the rest (e.g. visibility).
			sym->attrib and= not FB_SYMBATTRIB_EXTERN
			sym->attrib or= FB_SYMBATTRIB_PUBLIC or FB_SYMBATTRIB_SHARED

			'' array? update the descriptor attributes too
			if( dimensions <> 0 ) then
				dim as FBSYMBOL ptr desc = symbGetArrayDescriptor( sym )

				desc->attrib and= not FB_SYMBATTRIB_EXTERN
				desc->attrib or= FB_SYMBATTRIB_SHARED

				'' not dynamic? descriptor can't be public
				if( symbIsDynamic( sym ) = FALSE ) then
					desc->attrib and= not FB_SYMBATTRIB_PUBLIC
				else
					desc->attrib or= FB_SYMBATTRIB_PUBLIC
				end if

				'' Add an initializer to the descriptor, now that we know this
				'' EXTERN will be allocated in this module, and the EXTERN
				'' attribute was removed
				symbSetTypeIniTree( desc, astBuildArrayDescIniTree( desc, sym, NULL ) )
			end if

			is_declared = TRUE

		'' Duplicate EXTERN?
		elseif( symbIsExtern( sym ) and _
		        ((attrib and FB_SYMBATTRIB_EXTERN) <> 0) ) then

			'' Only verify that the EXTERN declaration is compatible with the previous one
			hCheckExternVarAndRecover( sym, id, dtype, subtype, lgt, attrib, dimensions, have_bounds, dTB() )
			is_declared = TRUE

		'' REDIM'ing an existing array (dynamic array var/field, BYDESC param)?
		'' Note: If the existing array is a COMMON, then not only REDIM is allowed,
		'' but also DIM etc.
		elseif( ((attrib and FB_SYMBATTRIB_DYNAMIC) <> 0) and _
		        have_bounds and _
		        symbGetIsDynamic( sym ) and _
		        ((token = FB_TK_REDIM) or symbIsCommon( sym )) ) then

			'' nothing to do here (besides not declaring a new variable),
			'' rtlArrayRedim() will be called below
			is_declared = TRUE

		'' Have an existing variable, but it's none of the above cases?
		'' Then this is the declaration of a new variable, and it will
		'' a) trigger a duplicate definition error (if the symbAddVar()
		''    fails because the symbol already exists in this scope)
		'' b) shadow the existing one (if the existing symbol is from
		''    another scope).
		else
			is_declared = FALSE
		end if
	else
		'' No existing variable yet, just do symbAddVar() which
		'' adds it the current scope.
		is_declared = FALSE
	end if

	if( is_declared ) then
		if( symbIsDynamic( sym ) ) then
			'' Update dynamic array dimensions - set them if they were unknown and are now known.
			''
			'' This enables compile-time dimension count tracking for dynamic arrays that were
			'' declared as () (unknown dimensions) but then REDIM'ed to certain dimension count.
			''
			'' Of course this isn't 100% reliable, because:
			''  - it will only enable checking after the REDIM was seen, so it won't affect array
			''    accesses parsed before that,
			''  - it doesn't work across modules
			''  - it doesn't handle multiple code paths
			if( (dimensions <> -1) and (symbGetArrayDimensions( sym ) = -1) ) then
				sym->var_.array.dimensions = dimensions
			end if
		end if

		if( symbGetIsDynamic( sym ) ) then
			symbCheckDynamicArrayDimensions( sym, dimensions )
		end if
	else
		'' As long as the new variable declaration has no namespace prefix,
		'' we can try to add it as new var. If it has a namespace prefix
		'' though, then we have to show an error. We can't add a variable
		'' into the namespace this way (they can only be added from inside),
		'' but we can't just ignore the namespace prefix either.
		''
		'' Normally hLookupVarAndCheckParent() should already catch all such cases,
		'' but since our "redim vs. declaration" detection may not have been
		'' accurate at the point of hLookupVarAndCheckParent(), it's probably
		'' good to have this check here too.
		if( parent ) then
			errReportEx( FB_ERRMSG_DUPDEFINITION, id )
		end if

		if( addsuffix ) then
			attrib or= FB_SYMBATTRIB_SUFFIXED
		end if

		sym = symbAddVar( id, idalias, dtype, subtype, lgt, dimensions, dTB(), attrib, _
		                  iif( fbLangOptIsSet( FB_LANG_OPT_SCOPE ), 0, FB_SYMBOPT_UNSCOPE ) )

		if( sym ) then
			var is_global = (symbGetAttrib( sym ) and _
			                (FB_SYMBATTRIB_COMMON or FB_SYMBATTRIB_PUBLIC or _
			                FB_SYMBATTRIB_EXTERN or FB_SYMBATTRIB_SHARED )) <> 0

			'' only warn if the symbol is global and in the global namespace
			if( is_global ) then
				if( (id <> NULL) and (symbGetNamespace( sym ) = @symbGetGlobalNamespc( )) ) then
					if( parserIsGlobalAsmKeyword( lcase(*id) ) ) then
						errReportWarnEx( FB_WARNINGMSG_RESERVEDGLOBALSYMBOL, id , lexLineNum( ) )
					end if
				end if
			end if
		end if
	end if

	if( sym = NULL ) then
		if( chain_ <> NULL ) then
			redefinition = chain_->sym
		end if
		if( fbSemanticDiagnosticsVariableCollision( ) ) then
			fbSemanticDiagnosticsAt("variable-case-collision", diagnostic_site)
		end if
		errReportEx( symbGetIllegalRedefErr( redefinition ), id )
		fbSemanticDiagnosticsContext("")
	end if

	function = sym
end function

private function hCheckForIdToken( byval parent as FBSYMBOL ptr ) as integer
	function = FB_ERRMSG_OK

	select case as const( lexGetClass( ) )
	case FB_TKCLASS_IDENTIFIER
		if( fbLangOptIsSet( FB_LANG_OPT_PERIODS ) ) then
			'' if inside a namespace, symbols can't contain periods (.)'s
			if( symbIsGlobalNamespc( ) = FALSE ) then
				if( lexGetPeriodPos( ) > 0 ) then
					function = FB_ERRMSG_CANTINCLUDEPERIODS
				end if
			end if
		end if

	case FB_TKCLASS_QUIRKWD
		'' THREAD is contextual: outside THREAD LOCAL it can still be an identifier.
		if( lexGetToken( ) = FB_TK_THREAD ) then
			exit select
		end if

		'' Ok in -lang qb, but otherwise, need additional checks
		if( env.clopt.lang <> FB_LANG_QB ) then
			'' only if inside a ns and if not local
			if( (parent = NULL) or (parser.scope > FB_MAINSCOPE) ) then
				function = symbKeywordGetIllegalRedefErr( lexGetToken( ) )
			end if
		end if

	case FB_TKCLASS_KEYWORD, FB_TKCLASS_OPERATOR
		if( env.clopt.lang <> FB_LANG_QB ) then
			function = symbKeywordGetIllegalRedefErr( lexGetToken( ) )
		else
			'' Ok in -lang qb if it has a suffix
			if( lexGetType( ) = FB_DATATYPE_INVALID ) then
				function = symbKeywordGetIllegalRedefErr( lexGetToken( ) )
			end if
		end if

	case else
		function = FB_ERRMSG_EXPECTEDIDENTIFIER
	end select
end function

private function hGetId _
	( _
		byval parent as FBSYMBOL ptr, _
		byval id as zstring ptr, _
		byref suffix as integer, _
		byval is_redim as integer _
	) as FBSYMCHAIN ptr

	dim as integer errmsg = any

	errmsg = hCheckForIdToken( parent )
	if( errmsg = FB_ERRMSG_OK ) then
		*id = *lexGetText( )
		lexCheckToken( LEXCHECK_POST_LANG_SUFFIX )
		suffix = lexGetType( )

		'' no parent? read as-is
		if( parent = NULL ) then
			function = lexGetSymChain( )
		else
			function = symbLookupAt( parent, lexGetText( ), FALSE, is_redim )
		end if

		lexSkipToken( )

	else
		errReport( errmsg )
		'' error recovery: fake an id
		*id = *symbUniqueLabel( )
		fbSemanticModelRecoveryName(*id, __FUNCTION__, _
			"parser/declarations/parser-decl-var.bas", __LINE__)
		suffix = FB_DATATYPE_INVALID
		function = NULL
		'' don't report on suffix, already have an error
		lexSkipToken( )
	end if

end function

private function hLookupVar _
	( _
		byval chain_ as FBSYMCHAIN ptr, _
		byval dtype as integer, _
		byval is_typeless as integer, _
		byval has_suffix as integer _
	) as FBSYMBOL ptr

	dim as FBSYMBOL ptr sym = any

	function = NULL

	if( chain_ = NULL ) then
		exit function
	end if

	if( is_typeless ) then
		if( fbLangOptIsSet( FB_LANG_OPT_DEFTYPE ) ) then
			sym = symbFindVarByDefType( chain_, dtype )
		else
			sym = symbFindByClass( chain_, FB_SYMBCLASS_VAR )
			if( sym = NULL ) then
				sym = symbFindByClass( chain_, FB_SYMBCLASS_FIELD )
			end if
		end if
	elseif( has_suffix ) then
		sym = symbFindVarBySuffix( chain_, dtype )
	else
		sym = symbFindByClassAndType( chain_, FB_SYMBCLASS_VAR, dtype )
		if( sym = NULL ) then
			sym = symbFindByClassAndType( chain_, FB_SYMBCLASS_FIELD, dtype )
		end if
	end if

	function = sym
end function

private function hLookupVarAndCheckParent _
	( _
		byval parent as FBSYMBOL ptr, _
		byval chain_ as FBSYMCHAIN ptr, _
		byval dtype as integer, _
		byval is_typeless as integer, _
		byval has_suffix as integer, _
		byval is_redim as integer _
	) as FBSYMBOL ptr

	dim as FBSYMBOL ptr sym = any

	sym = hLookupVar( chain_, dtype, is_typeless, has_suffix )

	'' Namespace prefix explicitly given? And is not global
	if( (parent <> NULL) and (parent <> @symbGetGlobalNamespc()) ) then
		if( sym ) then
			'' "DIM Parent.foo" is only allowed if there was an
			'' "EXTERN foo" in the Parent namespace, or if it's a
			'' "REDIM Parent.foo" redimming an array declared in
			'' the Parent namespace.
			'' No EXTERN, or different parent, and not REDIM?
			if( ((symbIsExtern( sym ) = FALSE) or _
			     (symbGetNamespace( sym ) <> parent)) and _
			     (not is_redim) ) then
				errReport( FB_ERRMSG_DECLOUTSIDECLASS )
			end if
		else
			'' Symbol not found in the specified parent namespace
			errReport( FB_ERRMSG_DECLOUTSIDENAMESPC, TRUE )
		end if
	else
		'' The looked up symbol may be an existing var. If it's from
		'' another namespace, then we ignore it, so that this new
		'' declaration declares a new var in the current namespace,
		'' i.e. a duplicate. However if it's from the current namespace
		'' already, then we cannot allow declaring a second variable
		'' with that name. Unless this is a REDIM, of course.
		if( sym ) then
			if( (symbGetNamespace( sym ) <> symbGetCurrentNamespc( )) and _
			    (not is_redim) ) then
				sym = NULL
			end if
		end if
	end if

	function = sym
end function

'':::::
private function hVarInitDefault _
	( _
		byval sym as FBSYMBOL ptr, _
		byval is_declared as integer, _
		byval has_defctor as integer, _
		byref semantic_site as LEX_LOCATION _
	) as ASTNODE ptr

	function = NULL

	if( sym = NULL ) then
		exit function
	end if

	if( symbIsThreadLocal( sym ) andalso _
	    (symbIsDynamic( sym ) or typeIsDynamicString( symbGetType( sym ) ) or _
	     symbHasCtor( sym ) or symbHasDtor( sym )) ) then
		errReport( FB_ERRMSG_THREADLOCALUNSUPPORTED )
		exit function
	end if

	'' No default initialization for EXTERNs
	'' (they're initialized when defined by corresponding DIM)
	if( symbIsExtern( sym ) ) then
		exit function
	end if

	'' If it's marked as CONST we require it to have an initializer,
	'' because that's the only way for the coder to set the value.
	if( typeIsConst( symbGetFullType( sym ) ) ) then
		errReport( FB_ERRMSG_AUTONEEDSINITIALIZER )
		exit function
	end if

	'' Has default constructor?
	if( has_defctor ) then
		'' not already declared nor dynamic array?
		if( (not is_declared) and ((symbGetAttrib( sym ) and (FB_SYMBATTRIB_DYNAMIC or FB_SYMBATTRIB_COMMON)) = 0) ) then
			dim as FBSYMBOL ptr ctor = symbGetCompDefCtor( symbGetSubtype( sym ) )
			'' Check visibility to the default constructor
			if( symbCheckAccess( ctor ) = FALSE ) then
				errReport( FB_ERRMSG_NOACCESSTODEFAULTCTOR )
			end if
			fbSemanticModelExportImplicitCall(sym, ctor, "default-constructor", semantic_site)
			function = astBuildTypeIniCtorList( sym )
		end if
	else
		'' Complain about lack of default ctor if there are others
		if( symbHasCtor( sym ) ) then
			errReport( FB_ERRMSG_NODEFAULTCTORDEFINED )
		end if
	end if

end function

'' Ensure the initializer doesn't reference any vars it mustn't
private sub hCheckVarsUsedInGlobalInit( byval sym as FBSYMBOL ptr, byref initree as ASTNODE ptr )
	'' Allow temp vars and temp array descriptors
	var ignoreattribs = FB_SYMBATTRIB_TEMP or FB_SYMBATTRIB_DESCRIPTOR

	'' Allow only non-SHARED STATICs to reference STATICs
	if( symbIsShared( sym ) = FALSE ) then
		ignoreattribs or= FB_SYMBATTRIB_STATIC
	end if

	if( astTypeIniUsesLocals( initree, ignoreattribs ) ) then
		errReport( FB_ERRMSG_INVALIDREFERENCETOLOCAL )
		astDelTree( initree )
		initree = NULL
	end if
end sub

''
'' Check whether global var initiaizer is valid.
''
'' In general, STATIC/SHARED var initializers must be constants or OFFSETs
'' (address of other global symbols), because they're emitted into .data/.bss
'' sections, and there is no code to be executed to do the initialization.
''
'' However, for vars with constructors we have to execute code to do the
'' initialization, so the initializer may just aswell be more complex (e.g.
'' function calls as arguments to the constructor call). Temp vars are ok here,
'' because they will be duplicated to the ctor call scope as needed by the
'' TYPEINI scope handling. Local non-static vars cannot be allowed, since
'' they're from a different scope
''
'' SHARED var initializers must not reference local STATICs, because those
'' symbols will be deleted by the time the global is emitted. This can only
'' happen with STATICs from the implicit main() because those from inside
'' procedures aren't visible to SHARED declarations at the toplevel. The other
'' way round (STATIC non-SHARED initializer using a non-STATIC SHARED) is ok
'' though; it will be "forward referenced" in the .asm output, because STATICs
'' are emitted before globals, but it works.
''
private sub hValidateGlobalVarInit( byval sym as FBSYMBOL ptr, byref initree as ASTNODE ptr )
	'' Not a global?
	if( (symbGetAttrib( sym ) and (FB_SYMBATTRIB_STATIC or FB_SYMBATTRIB_SHARED)) = 0 ) then
		return
	end if

	if( symbIsThreadLocal( sym ) ) then
		if( symbIsDynamic( sym ) or typeIsDynamicString( symbGetType( sym ) ) or _
		    symbHasCtor( sym ) or symbHasDtor( sym ) ) then
			errReport( FB_ERRMSG_THREADLOCALUNSUPPORTED )
			astDelTree( initree )
			initree = NULL
			return
		end if
		if( (initree <> NULL) andalso (astTypeIniIsConst( initree ) = FALSE) ) then
			errReport( FB_ERRMSG_THREADLOCALUNSUPPORTED )
			astDelTree( initree )
			initree = NULL
			return
		end if
	end if

	'' Disallow initialization of global dynamic strings
	'' FB-LINTER: DISABLE-NEXT-LINE FBL006 REASON: global dynamic strings need generated startup initialization
	'' TODO: Support global dynamic-string initialization through generated
	'' startup code. It cannot be represented by the static initializer alone.
	if( (typeIsDynamicString( symbGetType( sym ) )) and (not symbIsRef( sym )) ) then
		errReport( FB_ERRMSG_CANTINITDYNAMICSTRINGS, TRUE )
		astDelTree( initree )
		initree = NULL
		return
	end if

	'' Check for constant initializer?
	'' (doing this check first, it results in a nicer error message)
	if( (not symbHasCtor( sym )) or symbIsRef( sym ) ) then
		if( astTypeIniIsConst( initree ) = FALSE ) then
			errReport( FB_ERRMSG_EXPECTEDCONST )
			astDelTree( initree )
			initree = NULL
			return
		end if
	end if

	'' Check var references
	hCheckVarsUsedInGlobalInit( sym, initree )
end sub

'' Build a NULL ptr deref with the given dtype:
''    *cptr(dtype ptr, 0)
private function hBuildFakeByrefInitExpr( byval dtype as integer, byval subtype as FBSYMBOL ptr ) as ASTNODE ptr
	var expr = astNewCONSTi( 0 )
	expr = astNewCONV( typeAddrOf( dtype ), subtype, expr, AST_CONVOPT_DONTCHKPTR )
	function = fbSemanticModelRecoveryNode( _
		astNewDEREF( expr ), "replacement-expression", __FUNCTION__, _
		"parser/declarations/parser-decl-var.bas", __LINE__)
end function

'' resolve reference to a reference
private function hResolveRefToRefInitializer( byval dtype as integer, byval expr as ASTNODE ptr ) as ASTNODE ptr

	dim tree as ASTNODE ptr = any
	dim n as ASTNODE ptr = any

	'' if initializer expr is a REF VAR, then crawl the INITREE of the var
	'' it references for a VAR initializer.  If none found just return the
	'' original expr.

	if( expr andalso astIsDEREF( expr ) ) then
		if( expr->l andalso astIsVAR( expr->l ) ) then
			if( expr->l->sym andalso symbIsRef( expr->l->sym ) andalso symbIsVar( expr->l->sym ) ) then
				tree = expr->l->sym->var_.initree
				if( tree andalso astIsTYPEINI( tree ) ) then
					if( tree->l andalso tree->l->class = AST_NODECLASS_TYPEINI_ASSIGN ) then
						n = tree->l->l
						if( n ) then

							select case astGetClass( n )
							case AST_NODECLASS_OFFSET
								n = n->l
								if( n andalso astIsVAR( n ) ) then
									'' compatible types?
									if( astGetFullType( n ) = dtype ) then
										astDelTree( expr )
										expr = astCloneTree( n )
									end if
								end if
							end select

						end if
					end if
				end if

			end if
		end if
	end if

	function = expr

end function

private function hCheckAndBuildByrefInitializer( byval sym as FBSYMBOL ptr, byref expr as ASTNODE ptr ) as ASTNODE ptr
	'' Check data types, CONSTness, etc.
	var ok = astCheckByrefAssign( sym->typ, sym->subtype, expr )

	'' Disallow AST nodes refering to temp vars (i.e. where addrof is
	'' permitted) that aren't already disallowed in cVarOrDeref()
	ok and= (not astIsCALL( expr ))

	'' Disallow AST nodes that can't take address of
	ok and= astCanTakeAddrOf( expr )

	if( ok = FALSE ) then
		errReport( FB_ERRMSG_INVALIDDATATYPES )
		astDelTree( expr )
		expr = hBuildFakeByrefInitExpr( sym->typ, sym->subtype )
	else
		'' A reference declaration aliases the original pointer slot, just as
		'' a BYREF argument does. Check before resolving reference chains.
		if( sym->subtype = astGetSubtype(expr) andalso _
		    symbHasUnsafeConstAddition(sym->typ, astGetFullType(expr), FB_PARAMMODE_BYREF) ) then
			errReportWarn( FB_WARNINGMSG_UNSAFECONSTADDITION )
		end if
		expr = hResolveRefToRefInitializer( sym->typ, expr )
	end if

	'' Build the TYPEINI for initializing the reference/pointer
	'' Do the implicit ADDROF due to BYREF
	var ptrdtype = typeAddrOf( sym->typ )
	var ptrsubtype = sym->subtype
	var initree = astTypeIniBegin( ptrdtype, ptrsubtype, FALSE, 0 )
	assert( astCanTakeAddrOf( expr ) )
	astTypeIniAddAssign( initree, astNewADDROF( expr ), sym, ptrdtype, ptrsubtype )
	astTypeIniEnd( initree, TRUE )

	hValidateGlobalVarInit( sym, initree )

	function = initree
end function

'':::::
private function hVarInit _
	( _
		byval sym as FBSYMBOL ptr, _
		byval isdecl as integer, _
		byref semantic_site as LEX_LOCATION, _
		byref semantic_initializer_kind as integer _
	) as ASTNODE ptr

	dim as integer attrib = any

	function = NULL

	if( sym <> NULL ) then
		attrib = symbGetAttrib( sym )
	else
		attrib = 0
	end if

	'' already declared, extern or common?
	if( isdecl or _
	    ((attrib and (FB_SYMBATTRIB_EXTERN or FB_SYMBATTRIB_COMMON)) <> 0) ) then
		errReport( FB_ERRMSG_CANNOTINITEXTERNORCOMMON )
		'' error recovery: skip
		hSkipUntil( FB_TK_EOL )
		exit function
	end if

	if( fbLangOptIsSet( FB_LANG_OPT_INITIALIZER ) = FALSE ) then
		errReportNotAllowed( FB_LANG_OPT_INITIALIZER )
		'' error recovery: skip
		hSkipUntil( FB_TK_EOL )
		exit function
	end if

	'' '=' | '=>'
	lexSkipToken( )

	if( sym = NULL ) then
		'' error recovery: skip until next ','
		hSkipUntil( CHAR_COMMA )
		exit function
	end if

	'' Reference? Must be initialized with a var/deref, not an arbitrary initializer
	if( symbIsRef( sym ) ) then
		assert( symbIsRef( sym ) )
		'' Keep the original reference expression and its parser observations before
		'' ByRef lowering replaces the AST with an address-based initializer.
		dim as longint semantic_first_expression = fbSemanticModelExpressionCheckpoint( )
		dim as longint semantic_first_binding = fbSemanticModelBindingCount( )
		dim as longint semantic_first_detail = fbSemanticModelInitializerDetailCheckpoint( )

		var expr = cVarOrDeref( FB_VAREXPROPT_ISEXPR )
		if( expr = NULL ) then
			'' For Dim Byref, the initializer isn't optional as for normal Dim
			errReport( FB_ERRMSG_EXPECTEDIDENTIFIER )
			hSkipStmt( )
			exit function
		end if
		dim as longint semantic_last_expression = fbSemanticModelExpressionCheckpoint( )
		dim as longint semantic_last_binding = fbSemanticModelBindingCount( )
		dim as longint semantic_last_detail = fbSemanticModelInitializerDetailCheckpoint( )
		dim as string semantic_initializer_mode = "reference"
		fbSemanticModelDeclarationInitializer(sym, semantic_initializer_mode, _
			semantic_first_expression, semantic_last_expression, expr->semantic_expression, _
			semantic_first_binding, semantic_last_binding, semantic_first_detail, semantic_last_detail)

		return hCheckAndBuildByrefInitializer( sym, expr )
	end if

	'' ANY?
	if( lexGetToken( ) = FB_TK_ANY ) then
		semantic_initializer_kind = 1

		'' don't allow arrays with ellipsis denoting unknown size at this time
		if( symbArrayHasUnknownBounds( sym ) ) then
			errReport( FB_ERRMSG_CANTUSEANYINITELLIPSIS )
			exit function
		end if

		'' don't allow var-len strings
		if( typeIsDynamicString( symbGetType( sym ) ) ) then
			errReport( FB_ERRMSG_INVALIDDATATYPES )
		else
			symbSetDontInit( sym )
		end if

		'' ...or const-qualified vars
		if( typeIsConst( symbGetFullType( sym ) ) ) then
			errReport( FB_ERRMSG_AUTONEEDSINITIALIZER )
			return NULL
		end if

		lexSkipToken( LEXCHECK_POST_SUFFIX )
		exit function
	end if

	dim as integer semantic_literal_scope
	if( (symbIsLocal(sym) = FALSE) or symbIsStatic(sym) ) then _
		semantic_literal_scope = fbSemanticModelBeginLiteralInitializer(FB_SEM_LITERAL_STATIC)
	var initree = cInitializer( sym, FB_INIOPT_ISINI, FB_DATATYPE_INVALID, NULL, @semantic_site )
	fbSemanticModelEndLiteralInitializer(semantic_literal_scope, sym)
	if( initree = NULL ) then
		return NULL
	end if

	hValidateGlobalVarInit( sym, initree )

	function = initree
end function

'':::::
private function hFlushDecl _
	( _
		byval var_decl as ASTNODE ptr _
	) as ASTNODE ptr

	'' respect scopes?
	if( fbLangOptIsSet( FB_LANG_OPT_SCOPE ) ) then
		function = var_decl

	'' move to function scope..
	else
		'' note: addUnscoped() won't flush the dtor list
		astAddUnscoped( var_decl )
		function = NULL
	end if

end function

private function hWrapInStaticFlag( byval code as ASTNODE ptr, byval semantic_instance as longint ) as ASTNODE ptr
	dim as ASTNODE ptr t = any
	dim as FBARRAYDIM dTB(0) = any
	dim as FBSYMBOL ptr flag = any, label = any

	'' static flag as integer
	flag = symbAddVar( symbUniqueLabel( ), NULL, FB_DATATYPE_INTEGER, NULL, 0, _
	                   0, dTB(), FB_SYMBATTRIB_STATIC )
	symbSetIsImplicit( flag )
	t = astNewDECL( flag, TRUE )

	'' Since this will wrap the initialization code in an If block, we have
	'' to take special care of temp vars from the initialization
	'' expression(s). Their dtors should no longer be called at the end of
	'' the whole vardecl statement, but only on the initialization code
	'' path.
	''
	'' Expressions parsed by cVarDecl():
	''    * var initializers
	''    * array bounds (exprTB) for Redim
	''
	'' These can all have temp vars, but luckily they all belong to the
	'' initialization step, which means that we don't have to use dtor list
	'' scopes/cookies for precise control, but can safely assume that the
	'' *whole* dtor list represents these and only these expressions.
	''
	'' This is somewhat similar to astNewIIF()'s handling of true/false code
	'' paths, except that here the expression(s) aren't split up into
	'' multiple code paths, but rather "moved" into another code path as a
	'' whole. (that's another reason why it shouldn't be necessary to use
	'' dtor list scopes/cookies here)

	'' if flag = 0 then
	'' Building this branch without calling temp var dtors, because those
	'' belong to the <code>, not to this branch condition. Luckily this
	'' condition expression is trivial and won't have temp vars itself.
	label = symbAddLabel( NULL )
	fbSemanticModelStaticGuard(semantic_instance, flag, label)
	t = astNewLINK( t, _
	        astBuildBranch( _
	        astNewBOP( AST_OP_EQ, astNewVAR( flag ), astNewCONSTi( 0 ) ), _
	        label, FALSE, TRUE ), AST_LINK_RETURN_NONE )

	'' flag = 1
	t = astNewLINK( t, astBuildVarAssign( flag, 1 ), AST_LINK_RETURN_NONE )

	'' <code>
	t = astNewLINK( t, code, AST_LINK_RETURN_NONE )

	'' Destroy currently registered temp vars (should be only those from the
	'' <code>) on this code path only
	t = astNewLINK( t, astDtorListFlush( ), AST_LINK_RETURN_NONE )

	'' end if
	function = astNewLINK( t, astNewLABEL( label ), AST_LINK_RETURN_NONE )
end function

private function hCallStaticCtor _
	( _
		byval sym as FBSYMBOL ptr, _
		byval var_decl as ASTNODE ptr, _
		byval initree as ASTNODE ptr, _
		byval has_dtor as integer _
	) as ASTNODE ptr

	dim as ASTNODE ptr t = any, initcode = any
	dim as FBSYMBOL ptr proc = NULL
	dim as integer semantic_initialized = (initree <> NULL), semantic_registered = FALSE

	assert( symbIsRef( sym ) = FALSE )

	t = hFlushDecl( var_decl )
	initcode = NULL

	if( initree ) then
		'' static var's initializer
		initcode = astTypeIniFlush( sym, initree, FALSE, AST_OPOPT_ISINI )
	end if

	if( has_dtor ) then
		'' Register an atexit() handler to call the static var's dtor
		'' at program exit.
		'' atexit( @static_proc )
		proc = astProcAddStaticInstance( sym )
		dim as ASTNODE ptr cleanup_registration = rtlAtExit( astBuildProcAddrof( proc ) )
		semantic_registered = (cleanup_registration <> NULL)
		initcode = astNewLINK( initcode, cleanup_registration, AST_LINK_RETURN_NONE )
	end if

	'' Any initialization code for a static var must be wrapped with a
	'' static flag, to ensure it'll be only executed once, not everytime the
	'' parent procedure is called.
	dim as longint semantic_instance = fbSemanticModelStaticInstance(sym, parser.currproc, proc, _
		semantic_initialized, has_dtor, semantic_registered, "initialization")
	if( initcode ) then
		t = astNewLINK( t, hWrapInStaticFlag( initcode, semantic_instance ), AST_LINK_RETURN_NONE )
	end if

	function = t
end function

'':::::
private function hCallGlobalCtor _
	( _
		byval sym as FBSYMBOL ptr, _
		byval var_decl as ASTNODE ptr, _
		byval initree as ASTNODE ptr, _
		byval has_dtor as integer _
	) as ASTNODE ptr

	assert( symbIsRef( sym ) = FALSE )

	var_decl = hFlushDecl( var_decl )

	if( (initree <> NULL) or has_dtor ) then
		astProcAddGlobalInstance( sym, initree, has_dtor )
	end if

	'' No temp dtors should be left registered after the TYPEINI build-up
	assert( astDtorListIsEmpty( ) )

	'' cannot call astAdd() before deleting the dtor list or it
	'' would be flushed
	function = var_decl

end function

'':::::
private function hFlushInitializer _
	( _
		byval sym as FBSYMBOL ptr, _
		byval var_decl as ASTNODE ptr, _
		byval initree as ASTNODE ptr, _
		byval has_dtor as integer _
	) as ASTNODE ptr

	'' object?
	if( has_dtor and (not symbIsRef( sym )) ) then
		'' Check visibility of the destructor
		if( symbCheckAccess( symbGetCompDtor1( symbGetSubtype( sym ) ) ) = FALSE ) then
			errReport( FB_ERRMSG_NOACCESSTODTOR )
		end if
	end if

	'' no initializer?
	if( initree = NULL ) then
		'' static or shared?
		if( (symbGetAttrib( sym ) and (FB_SYMBATTRIB_STATIC or _
		                               FB_SYMBATTRIB_SHARED or _
		                               FB_SYMBATTRIB_COMMON)) <> 0 ) then
			'' object?
			if( has_dtor ) then
				'' local?
				if( symbIsLocal( sym ) ) then
					var_decl = hCallStaticCtor( sym, var_decl, NULL, TRUE )

				'' global..
				else
					var_decl = hCallGlobalCtor( sym, var_decl, NULL, TRUE )
				end if
			end if
		end if

		return var_decl
	end if

	'' not static or shared?
	if( (symbGetAttrib( sym ) and (FB_SYMBATTRIB_STATIC or _
	                               FB_SYMBATTRIB_SHARED or _
	                               FB_SYMBATTRIB_COMMON)) = 0 ) then

		var_decl = hFlushDecl( var_decl )

		return astNewLINK( var_decl, astTypeIniFlush( sym, initree, FALSE, AST_OPOPT_ISINI ), AST_LINK_RETURN_NONE )
	end if

	'' not an object?
	if( symbIsRef( sym ) or (not symbHasCtor( sym )) ) then
		'' No constructor call needed
		'' let emit flush it..
		symbSetTypeIniTree( sym, initree )

		'' no dtor?
		if( symbIsRef( sym ) or (not has_dtor) ) then
			return hFlushDecl( var_decl )
		end if

		'' must be added to the dtor list..
		initree = NULL
	end if

	'' Need to call constructor and/or destructor

	'' local?
	if( symbIsLocal( sym ) ) then
		'' the only possibility is static, SHARED can't be
		'' used in -lang fb..
		function = hCallStaticCtor( sym, var_decl, initree, has_dtor )

	'' global.. add to the list, to be emitted later
	else
		function = hCallGlobalCtor( sym, var_decl, initree, has_dtor )
	end if

end function

private function hIdxInParensOnlyExpr( ) as ASTNODE ptr
	dim as integer old_idxinparensonly = any

	old_idxinparensonly = fbGetIdxInParensOnly( )
	fbSetIdxInParensOnly( TRUE )

	function = cExpressionWithNIDXARRAY( TRUE )

	fbSetIdxInParensOnly( old_idxinparensonly )
end function

private function hRedimExpressionHasFieldSuffix( ) as integer
	dim as LEX_PROBE_CTX probe
	dim as integer depth = 0

	function = FALSE

	lexProbeBegin( probe )

	'' The first identifier is the ambiguous part of REDIM.  Walk the tokens
	'' directly so the normal three-token lexer cache is not changed.  A
	'' matching ')' followed by '.' proves that the parentheses belong to an
	'' expression such as 'array(0, 0).field', rather than to REDIM bounds.
	lexSkipToken( )
	do
		select case lexGetToken( )
		case CHAR_LPRNT
			depth += 1

		case CHAR_RPRNT
			if( depth = 0 ) then
				exit do
			end if
			depth -= 1
			if( depth = 0 ) then
				lexSkipToken( )
				if( lexGetToken( LEXCHECK_NOPERIOD ) = CHAR_DOT ) then
					function = TRUE
				end if
				exit do
			end if

		case FB_TK_EOL, FB_TK_EOF
			exit do
		end select
		lexSkipToken( )
	loop

	'' This was only a probe.  The actual REDIM expression parser must see
	'' the original current token and source position.
	lexProbeEnd( probe )
end function

private function hCheckDynamicArrayExpr( byval varexpr as ASTNODE ptr ) as ASTNODE ptr
	if( varexpr andalso astIsNIDXARRAY( varexpr ) ) then
		if( astIsVAR( varexpr->l ) or astIsFIELD( varexpr->l ) ) then
			if( symbIsVar( varexpr->l->sym ) or symbIsField( varexpr->l->sym ) ) then
				if( symbGetIsDynamic( varexpr->l->sym ) ) then
					return varexpr
				end if
			end if
		end if
	end if

	errReport( FB_ERRMSG_EXPECTEDDYNAMICARRAY, TRUE )
	astDelTree( varexpr )
	function = NULL
end function

private sub hErrorDefTypeNotAllowed _
	( _
		byref dtype as integer, _
		byref subtype as FBSYMBOL ptr, _
		byref lgt as longint _
	)

	errReportNotAllowed( FB_LANG_OPT_DEFTYPE, FB_ERRMSG_DEFTYPEONLYVALIDINLANG )

	'' error recovery: fake a type
	dtype = fbSemanticModelRecoveryType( _
		FB_DATATYPE_INTEGER, "replacement", __FUNCTION__, _
		"parser/declarations/parser-decl-var.bas", __LINE__)
	subtype = NULL
	lgt = symbCalcLen( dtype, subtype )

end sub

private function hMaybeBuildFieldAccess _
	( _
		byval fld as FBSYMBOL ptr, _
		byval is_redim as integer _
	) as ASTNODE ptr

	dim as FBSYMBOL ptr thisparam = any

	function = NULL

	if( is_redim = FALSE ) then
		exit function
	end if

	if( symbIsMethod( parser.currproc ) = FALSE ) then
		exit function
	end if

	thisparam = symbGetProcHeadParam( parser.currproc )
	if( thisparam = NULL ) then
		exit function
	end if

	function = astBuildVarField( symbGetParamVar( thisparam ), fld )
end function

private function hSimpleScalarInitializer(byval sym as FBSYMBOL ptr, byval tree as ASTNODE ptr) as integer
	if( (sym = NULL) or (tree = NULL) ) then return FALSE
	if( symbGetArrayDimensions(sym) <> 0 ) then return FALSE
	if( astIsTYPEINI(tree) = FALSE ) then return FALSE
	if( tree->l = NULL ) then return FALSE
	if( (tree->l->r <> NULL) or (tree->l->class <> AST_NODECLASS_TYPEINI_ASSIGN) ) then return FALSE
	'' A one-field record still has aggregate semantics. Its first field's
	'' scalar value cannot stand in for the declared object's initializer.
	if( (astGetFullType(tree) <> astGetFullType(tree->l)) or (tree->subtype <> tree->l->subtype) ) then return FALSE
	dim as ASTNODE ptr expr = tree->l->l
	if( expr = NULL ) then return FALSE
	if( astIsCONST(expr) = FALSE ) then return FALSE
	'' This style exception is based on the selected scalar value, including
	'' folded named constants and casts. Strings, aggregate lists and calls do
	'' not become simple initializers merely because their source contains 0.
	select case astGetDataClass(expr)
	case FB_DATACLASS_INTEGER
		dim as longint value = astConstGetAsInt64(expr)
		if( (value = 0) or (value = 1) ) then return TRUE
		'' The AST payload stores raw bits in a signed 64-bit slot. Unsigned
		'' maxima and all-ones addresses must not become the signed value -1.
		if( typeIsPtr(astGetFullType(expr)) ) then return FALSE
		return (value = -1) and (typeIsSigned(astGetFullType(expr)) or (astGetDataType(expr) = FB_DATATYPE_BOOLEAN))
	case FB_DATACLASS_FPOINT
		dim as double value = astConstGetAsDouble(expr)
		return (value = 0.0) or (value = 1.0) or (value = -1.0)
	end select
	return FALSE
end function

private function hEmitVarDecl _
	( _
		byval sym as FBSYMBOL ptr, _
		byval token as integer, _
		byval is_fordecl as integer, _
		byval attrib as FB_SYMBATTRIB, _
		byval dimensions as integer, _
		byval have_bounds as integer, _
		byref varexpr as ASTNODE ptr, _
		exprTB() as ASTNODE ptr, _
		byval dopreserve as integer, _
		byref semantic_site as LEX_LOCATION, _
		byref semantic_initializer_kind as integer _
	) as integer

	dim as ASTNODE ptr initree = any, assign_initree = any
	dim as ASTNODE ptr redimcall = any
	dim as integer is_declared = FALSE
	dim as integer has_defctor = FALSE, has_dtor = FALSE

	function = FALSE

	if( sym <> NULL ) then
		'' Dynamic array fields already have storage owned by their parent UDT.
		is_declared = iif( symbIsField( sym ), TRUE, symbGetIsDeclared( sym ) )
		has_defctor = symbHasDefCtor( sym )
		has_dtor = symbHasDtor( sym )
	end if

	if( is_fordecl = FALSE ) then
		assign_initree = NULL

		if( hIsAssignToken( lexGetToken( ) ) ) then
			'' Array bounds and sibling declarations were parsed before this point;
			'' capture only the selected initializer's expression and binding range.
			dim as longint semantic_first_expression = fbSemanticModelExpressionCheckpoint( )
			dim as longint semantic_first_binding = fbSemanticModelBindingCount( )
			dim as longint semantic_first_detail = fbSemanticModelInitializerDetailCheckpoint( )
			semantic_initializer_kind = 2
			initree = hVarInit( sym, is_declared, semantic_site, semantic_initializer_kind )
			if( (sym <> NULL) and (semantic_initializer_kind >= 2) and (symbIsRef(sym) = FALSE) ) then
				dim as longint semantic_last_expression = fbSemanticModelExpressionCheckpoint( )
				dim as longint semantic_last_binding = fbSemanticModelBindingCount( )
				dim as longint semantic_last_detail = fbSemanticModelInitializerDetailCheckpoint( )
				dim as string semantic_initializer_mode = "copy"
				fbSemanticModelDeclarationInitializer(sym, semantic_initializer_mode, _
					semantic_first_expression, semantic_last_expression, 0, _
					semantic_first_binding, semantic_last_binding, semantic_first_detail, semantic_last_detail)
			end if
			if( hSimpleScalarInitializer(sym, initree) ) then semantic_initializer_kind = 3
			fbSemanticModelScalarStringDeclaration(sym, initree, token, semantic_site)

			if( (initree <> NULL) and _
			    (fbLangOptIsSet( FB_LANG_OPT_SCOPE ) = FALSE) ) then
				if( (symbGetAttrib( sym ) and _
				    (FB_SYMBATTRIB_STATIC or FB_SYMBATTRIB_SHARED or _
				     FB_SYMBATTRIB_COMMON)) = 0 ) then
					''
					'' Unscoped locals need a default initializer at procedure
					'' level and the explicit assignment at the declaration.
					''
					assign_initree = initree
					initree = hVarInitDefault( sym, is_declared, has_defctor, semantic_site )
				end if
			end if
		else
			if( sym ) then
				if( (not symbIsExtern( sym )) and symbIsRef( sym ) ) then
					errReport( FB_ERRMSG_MISSINGREFINIT )
					hSkipStmt( )
					exit function
				end if

				if( symbArrayHasUnknownBounds( sym ) ) then
					errReport( FB_ERRMSG_MUSTHAVEINITWITHELLIPSIS )
					hSkipStmt( )
					exit function
				end if
			end if

			initree = hVarInitDefault( sym, is_declared, has_defctor, semantic_site )
			fbSemanticModelScalarStringDeclaration(sym, NULL, token, semantic_site)
		end if
	else
		initree = NULL
		assign_initree = NULL
	end if

	'' EXTERN declarations do not emit storage or initialization nodes.
	if( (sym = NULL) or (token = FB_TK_EXTERN) ) then
		return TRUE
	end if

	'' Cleanup is selected from the declared UDT even though its destructor
	'' call is emitted later by scope or static-instance lowering.
	if( (not is_fordecl) and (not is_declared) and _
		(symbGetType(sym) = FB_DATATYPE_STRUCT) ) then
		dim as FBSYMBOL ptr dtor = symbGetCompDtor1(symbGetSubtype(sym))
		if( dtor <> NULL ) then
			fbSemanticModelExportImplicitCall(sym, dtor, "destructor-call", semantic_site)
		end if
	end if

	dim as ASTNODE ptr tree

	if( is_declared = FALSE ) then
		dim as FBSYMBOL ptr desc = NULL

		''
		'' COMMON and SHARED storage is allocated by the backend's global
		'' pass. A DECL node only owns local storage.
		''
		if( (symbGetAttrib( sym ) and _
		    (FB_SYMBATTRIB_COMMON or FB_SYMBATTRIB_SHARED)) = 0 ) then
			tree = astNewDECL( sym, ((initree = NULL) and (not is_fordecl)) )
		end if

		desc = symbGetArrayDescriptor( sym )
		if( desc <> NULL ) then
			if( (symbGetAttrib( desc ) and _
			    (FB_SYMBATTRIB_COMMON or FB_SYMBATTRIB_SHARED)) = 0 ) then
				tree = astNewLINK( tree, _
					astNewDECL( desc, (symbGetTypeIniTree( desc ) = NULL) ), _
					AST_LINK_RETURN_NONE )
			end if
		end if

		if( ((attrib and FB_SYMBATTRIB_DYNAMIC) <> 0) or _
		    (dimensions > 0) ) then
			if( (symbGetAttrib( sym ) and _
			    (FB_SYMBATTRIB_STATIC or FB_SYMBATTRIB_SHARED or _
			     FB_SYMBATTRIB_COMMON)) = 0 ) then
				tree = hFlushDecl( tree )

				if( desc <> NULL ) then
					tree = astNewLINK( tree, _
						astTypeIniFlush( desc, symbGetTypeIniTree( desc ), _
							FALSE, AST_OPOPT_ISINI ), AST_LINK_RETURN_NONE )
					symbSetTypeIniTree( desc, NULL )
				end if
			end if
		end if

		symbSetIsDeclared( sym )

		if( fbLangOptIsSet( FB_LANG_OPT_SCOPE ) ) then
			tree = hFlushInitializer( sym, tree, initree, has_dtor )
		else
			astAddUnscoped( _
				hFlushInitializer( sym, tree, initree, has_dtor ) )
			tree = NULL

			if( assign_initree ) then
				if( symbGetVarHasDtor( sym ) ) then
					tree = astNewLINK( tree, _
						astBuildVarDtorCall( sym, TRUE ), _
						AST_LINK_RETURN_NONE )
				end if

				tree = astNewLINK( tree, _
					astTypeIniFlush( sym, assign_initree, FALSE, _
						AST_OPOPT_ISINI ), AST_LINK_RETURN_NONE )
			end if
		end if
	end if

	if( ((attrib and FB_SYMBATTRIB_DYNAMIC) <> 0) and have_bounds ) then
		if( varexpr = NULL ) then
			varexpr = astNewNIDXARRAY( astNewVAR( sym ) )
		end if

		if( token = FB_TK_REDIM ) then
			fbSemanticModelArrayMutations(varexpr, sym, iif(dopreserve, "redim-preserve", "redim"), _
				semantic_site, semantic_site, semantic_site.macro_identity <> 0)
		end if

		dim as FBSYMBOL ptr selected_ctor = NULL
		redimcall = rtlArrayRedim( varexpr, dimensions, exprTB(), _
		                           dopreserve, (not symbGetDontInit( sym )), @selected_ctor )

		''
		'' A local STATIC array declaration allocates once. Typeless REDIMs
		'' reach this helper with an already-declared symbol and remain
		'' executable on every statement visit.
		''
		if( symbIsStatic( sym ) and symbIsLocal( sym ) and _
		    ((symbGetAttrib( sym ) and _
		    (FB_SYMBATTRIB_SHARED or FB_SYMBATTRIB_COMMON)) = 0) and _
		    (not is_declared) ) then
			dim as longint semantic_instance = fbSemanticModelStaticInstance(sym, parser.currproc, NULL, _
				redimcall <> NULL, FALSE, FALSE, "array-allocation")
			redimcall = hWrapInStaticFlag( redimcall, semantic_instance )
		end if

		'' The runtime receives this exact callback even when bounds are empty
		'' or allocation is conditional. Record selection, not execution count.
		if( (redimcall <> NULL) and (selected_ctor <> NULL) ) then
			fbSemanticModelExportImplicitCall(sym, selected_ctor, "redim-constructor", semantic_site)
		end if

		tree = astNewLINK( tree, redimcall, AST_LINK_RETURN_NONE )
	end if

	astAdd( tree )
	function = TRUE
end function

private sub hParseVarDimensions _
	( _
		byref attrib as FB_SYMBATTRIB, _
		byval token as integer, _
		byval is_fordecl as integer, _
		byval id as zstring ptr, _
		byref is_redim as integer, _
		byref dimensions as integer, _
		byref have_bounds as integer, _
		exprTB() as ASTNODE ptr _
	)

	dimensions = 0
	have_bounds = FALSE

	if( (lexGetToken( ) = CHAR_LPRNT) and (is_fordecl = FALSE) ) then
		if( attrib and FB_SYMBATTRIB_REF ) then
			errReport( FB_ERRMSG_ARRAYOFREFS )
			attrib and= not FB_SYMBATTRIB_REF
		end if
		lexSkipToken( )

		if( lexGetToken( ) = CHAR_RPRNT ) then
			''
			'' A bare () declares a dynamic array whose dimension count is
			'' established by its first indexed use or REDIM.
			''
			dimensions = -1
			attrib or= FB_SYMBATTRIB_DYNAMIC
		else
			cArrayDecl( dimensions, have_bounds, exprTB() )
			if( have_bounds ) then
				if( ((attrib and FB_SYMBATTRIB_COMMON) <> 0) or _
				    (((attrib and FB_SYMBATTRIB_EXTERN) <> 0) and _
				    ((attrib and FB_SYMBATTRIB_DYNAMIC) <> 0)) ) then
					errReport( FB_ERRMSG_DYNAMICEXTERNCANTHAVEBOUNDS )
					dimensions = -1
					have_bounds = FALSE
				end if
			else
				attrib or= FB_SYMBATTRIB_DYNAMIC
			end if
		end if

		if( lexGetToken( ) <> CHAR_RPRNT ) then
			errReport( FB_ERRMSG_EXPECTEDRPRNT )
		else
			lexSkipToken( )
		end if
	elseif( token = FB_TK_REDIM ) then
		errReportEx( FB_ERRMSG_EXPECTEDARRAY, id )
		dimensions = -1
	else
		'' OPTION DYNAMIC does not apply to scalar declarations.
		attrib and= not FB_SYMBATTRIB_DYNAMIC
	end if

	''
	'' A REDIM is only actionable when explicit bounds were parsed. A bare
	'' declaration or dimensions without bounds remains a declaration.
	''
	is_redim and= have_bounds
end sub

private sub hParseLeadingVarType _
	( _
		byref baseattrib as FB_SYMBATTRIB, _
		byref has_byref as integer, _
		byref is_multdecl as integer, _
		byref dtype as integer, _
		byref subtype as FBSYMBOL ptr, _
		byref lgt as longint, _
		byref addsuffix as integer _
	)

	is_multdecl = FALSE
	if( lexGetToken( ) <> FB_TK_AS ) then
		exit sub
	end if

	lexSkipToken( LEXCHECK_POST_SUFFIX )
	fbSemanticModelTypeShapeDeclaration( )
	hSymbolType( dtype, subtype, lgt, has_byref, FALSE, _
	             (baseattrib and FB_SYMBATTRIB_EXTERN) <> 0 )

	if( has_byref = FALSE ) then
		hComplainIfAbstractClass( dtype, subtype )
	end if

	hMaybeComplainTypeUsage( dtype, subtype, lgt )

	addsuffix = FALSE
	is_multdecl = TRUE
	if( has_byref ) then
		has_byref = FALSE
		baseattrib or= FB_SYMBATTRIB_REF
	end if
end sub

''
'' VarDecl =
''     SingleVarDecl (',' SingleVarDecl)*
''   | [BYREF] AS DataType MultVarDecl (',' MultVarDecl)*
''
'' SingleVarDecl = [BYREF] Identifier ['(' ArrayDimensions ')'] [AS SymbolType] ['=' VarInitializer]
''
'' MultVarDecl = Identifier ['(' ArrayDimensions ')'] ['=' VarInitializer]
''
'' Variable declaration parsing keeps grammar recovery and symbol creation aligned.
''
function cVarDecl _
	( _
		byval baseattrib as FB_SYMBATTRIB, _
		byval dopreserve as integer, _
		byval token as integer, _
		byval is_fordecl as integer _
	) as FBSYMBOL ptr

	static as zstring * FB_MAXNAMELEN+1 id
	static as ASTNODE ptr exprTB(0 to FB_MAXARRAYDIMS-1, 0 to 1)
	static as FBARRAYDIM dTB(0 to FB_MAXARRAYDIMS-1)
	dim as FBSYMCHAIN ptr chain_ = any
	dim as FBSYMBOL ptr sym = any, subtype = any, parent = any
	dim as ASTNODE ptr varexpr = any
	dim as integer addsuffix = any, is_multdecl = any, have_bounds = any
	dim as integer is_typeless = any, is_redim = any
	dim as integer dtype = any, maybe_expr = any
	dim as longint lgt = any
	dim as integer dimensions = any, suffix = any
	dim as zstring ptr palias = any
	dim as LEX_LOCATION semantic_site, diagnostic_site

	dim as longint semantic_group, semantic_owner
	dim as integer semantic_ordinal
	if( is_fordecl = FALSE ) then semantic_group = fbSemanticModelDeclarationGroup(token, semantic_owner)
	dim as longint semantic_native_list
	dim as integer semantic_native_ordinal
	if( is_fordecl = FALSE ) then
		dim as LEX_LOCATION list_anchor = lexGetCurrentLocation( )
		semantic_native_list = fbSemanticModelNativeListBegin(parser.currproc, iif(token = FB_TK_REDIM, "redim", "storage"), list_anchor)
	end if

	function = NULL

	'' inside a namespace but outside a proc?
	if( symbIsGlobalNamespc( ) = FALSE ) then
		if( fbIsModLevel( ) ) then
			'' variables will be always shared..
			baseattrib or= FB_SYMBATTRIB_SHARED or FB_SYMBATTRIB_STATIC
		end if
	end if

	'' BYREF?
	var has_byref_at_start = hMatch( FB_TK_BYREF, LEXCHECK_POST_SUFFIX )

	hParseLeadingVarType( baseattrib, has_byref_at_start, is_multdecl, _
		dtype, subtype, lgt, addsuffix )
	dim as FBSYMBOL ptr semantic_leading_alias = NULL
	if( is_multdecl ) then semantic_leading_alias = parserGetLastTypeAlias( )

	do
		dim as FBSYMBOL ptr semantic_type_alias = semantic_leading_alias
		dim as integer attrib = baseattrib
		dim as string semantic_written_type = iif(is_multdecl, "as", "implicit")

		if( is_multdecl = FALSE ) then
			'' 1st SingleVarDecl has BYREF?
			if( has_byref_at_start ) then
				has_byref_at_start = FALSE
				attrib or= FB_SYMBATTRIB_REF
			'' additional SingleVarDecl has BYREF?
			elseif( hMatch( FB_TK_BYREF, LEXCHECK_POST_SUFFIX ) ) then
				attrib or= FB_SYMBATTRIB_REF
			end if
		end if

		'' Some code below needs to differentiate between "new variable declaration" and "redim";
		'' however this isn't always accurate. For example, a REDIM statement can act as a variable
		'' declaration, but we won't know until the array dimensions have been parsed. Before that,
		'' is_redim will be inaccurate.
		is_redim = (token = FB_TK_REDIM) and ((attrib and FB_SYMBATTRIB_SHARED) = 0)

		parent = cParentId( FB_IDOPT_DEFAULT or FB_IDOPT_ALLOWSTRUCT or FB_IDOPT_ISVAR or _
		                    iif( is_redim, 0, FB_IDOPT_ISDECL ) or _
		                    FB_IDOPT_ISDEFN )

		''
		'' Ambiguity: If this is a REDIM, it can either redim an existing
		'' array or declare a new one. It can be given just an identifier
		'' (potentially with a parent namespace prefix), or a whole
		'' expression, in case of redim'ing a dynamic array field.
		''
		'' Identifiers:
		''    REDIM array(0 to 1)
		''    REDIM namespace1.namespace2.array(0 to 1)
		''    REDIM MyClass.staticarray(0 to 1)
		'' Expressions:
		''    REDIM this.array(0 to 1)
		''    REDIM udtvar.array(0 to 1)
		''    REDIM udtptr->array(0 to 1)
		''    REDIM (udtptr[10].array)(0 to 1)
		'' (and more complex expressions are possible too)
		''
		'' How to know whether to parse an identifier or an expression?
		'' Must use look-ahead and make a guess.
		''

		'' REDIM? No parent namespace prefix?
		varexpr = NULL
		if( is_redim and (parent = NULL) ) then
			'' Looks like an expression?
			'' '(foo' instead of 'foo' must be an expression.
			'' 'foo(' indicates 'foo(1 to 2)', but 'foo' followed by
			'' anything else indicates an expression too, e.g.
			'' 'foo.bar' or 'foo->bar' or 'foo[bar]'. Unless it's
			'' an AS or EOL that's following.
			'' Note: namespace prefix was parsed above already.

			maybe_expr = FALSE
			if( lexGetToken( ) = CHAR_LPRNT ) then
				maybe_expr = TRUE
			else
				select case( lexGetLookAhead( 1 ) )
				case CHAR_LPRNT
					maybe_expr = hRedimExpressionHasFieldSuffix( )
				case CHAR_COMMA, FB_TK_AS, FB_TK_STMTSEP, FB_TK_EOL, FB_TK_EOF
					exit select

				case else
					maybe_expr = TRUE
				end select
			end if

			if( maybe_expr ) then
				varexpr = hCheckDynamicArrayExpr( hIdxInParensOnlyExpr( ) )
			end if
		end if

		'' Parse symbol identifier, or retrieve it from the expression parsed above
		if( varexpr ) then
			chain_ = NULL
			id = *symbGetName( varexpr->sym )
			suffix = FB_DATATYPE_INVALID
		else
			semantic_site = lexGetCurrentLocation( )
			diagnostic_site = semantic_site
			'' A written token preceding a generated name can supply a diagnostic
			'' point. The binding exporter retains the actual generated name site.
			if( diagnostic_site.is_physical = FALSE ) then
				dim as LEX_LOCATION preceding_site = lexGetLastLocation( )
				if( preceding_site.is_physical ) then diagnostic_site = preceding_site
			end if
			chain_ = hGetId( parent, @id, suffix, is_redim )
		end if

		is_typeless = FALSE

		if( is_multdecl = FALSE ) then
			dtype = suffix
			subtype = NULL
			lgt = symbCalcLen( dtype, subtype )
			addsuffix = (suffix <> FB_DATATYPE_INVALID)
			if( addsuffix ) then semantic_written_type = "suffix"
		else
			'' the user did 'DIM AS _____', and then
			'' specified a suffix on a symbol, e.g.
			''
			'' DIM AS INTEGER x, y$
			if( suffix <> FB_DATATYPE_INVALID ) then
				fbSemanticDiagnosticsAt("declaration-suffix-as-conflict", diagnostic_site)
				errReportEx( FB_ERRMSG_SYNTAXERROR, @id )
				fbSemanticDiagnosticsContext("")
				'' error recovery: the symbol gets the
				'' type specified 'AS'
				suffix = FB_DATATYPE_INVALID
			end if
		end if

		hParseVarDimensions( attrib, token, is_fordecl, @id, is_redim, _
			dimensions, have_bounds, exprTB() )

		palias = NULL
		if( (attrib and (FB_SYMBATTRIB_PUBLIC or FB_SYMBATTRIB_EXTERN)) <> 0 or _
		    ((attrib and FB_SYMBATTRIB_SHARED) <> 0 and _
		     (attrib and FB_SYMBATTRIB_PRIVATE) = 0) ) then
			'' [ALIAS "id"]
			'' Shared module data can use a C linker name independent of its
			'' FreeBASIC identifier, just like a public procedure definition.
			palias = cAliasAttribute()
			if( palias <> NULL and _
			    (attrib and (FB_SYMBATTRIB_SHARED or FB_SYMBATTRIB_PRIVATE or _
			                 FB_SYMBATTRIB_EXTERN)) = _
			    FB_SYMBATTRIB_SHARED ) then
				attrib or= FB_SYMBATTRIB_PUBLIC
			end if
		end if

		'' Data type
		if( is_multdecl = FALSE ) then
			'' (AS SymbolType)?
			if( lexGetToken( ) = FB_TK_AS ) then
				'' Suffix? Cannot have both suffix and 'AS DataType'
				if( dtype <> FB_DATATYPE_INVALID ) then
					fbSemanticDiagnosticsAt("declaration-suffix-as-conflict", diagnostic_site)
					errReport( FB_ERRMSG_SYNTAXERROR )
					fbSemanticDiagnosticsContext("")
					dtype = FB_DATATYPE_INVALID
				end if

				semantic_written_type = "as"
				lexSkipToken( LEXCHECK_POST_SUFFIX )

				var is_ref = ((attrib and FB_SYMBATTRIB_REF) <> 0)

				'' parse the symbol type (INTEGER, STRING, etc...)
				fbSemanticModelTypeShapeDeclaration( )
				hSymbolType( dtype, subtype, lgt, is_ref, FALSE, _
				             (attrib and FB_SYMBATTRIB_EXTERN) <> 0 )
				semantic_type_alias = parserGetLastTypeAlias( )

				if( is_ref = FALSE ) then
					'' Disallow creating objects of abstract classes
					hComplainIfAbstractClass( dtype, subtype )
				end if

				hMaybeComplainTypeUsage( dtype, subtype, lgt )

				addsuffix = FALSE

			'' No explicit 'AS DataType', and no suffix?
			elseif( dtype = FB_DATATYPE_INVALID ) then
				'' Only allowed if DEF* is allowed, or if it's a
				'' redim because then it can use the dtype of
				'' the existing array.

				'' Try DEF*
				if( fbLangOptIsSet( FB_LANG_OPT_DEFTYPE ) ) then
					dtype = symbGetDefType( id )
					subtype = NULL
					lgt = symbCalcLen( dtype, subtype )
					addsuffix = TRUE
				end if

				'' Potential redim, not just a variable declaration?
				if( is_redim ) then
					'' Typeless REDIM, don't know until after lookup
					is_typeless = TRUE
				else
					'' Must have some dtype before lookup
					if( dtype = FB_DATATYPE_INVALID ) then
						hErrorDefTypeNotAllowed( dtype, subtype, lgt )
					end if
				end if
			end if
		end if

		if( semantic_written_type = "as" ) then fbSemanticModelTypeShapeArray(dimensions)

		if( varexpr ) then
			sym = varexpr->sym
		else
			sym = hLookupVarAndCheckParent( parent, chain_, dtype, is_typeless, _
			                                (suffix <> FB_DATATYPE_INVALID), _
			                                is_redim )

			if( sym ) then
				'' If it's an existing field, then we must be inside a method,
				'' and the field was accessed via implicit THIS.
				if( symbIsField( sym ) ) then
					'' Build an expression that can be used for REDIM
					varexpr = hMaybeBuildFieldAccess( sym, is_redim )
					if( varexpr ) then
						'' But ensure to only allow this with dynamic array fields
						varexpr = hCheckDynamicArrayExpr( astNewNIDXARRAY( varexpr ) )
					else
						'' Forget the field if it can't be accessed
						sym = NULL
					end if
				end if
			end if
		end if

		'' typeless REDIM?
		if( is_typeless ) then
			if( sym ) then
				if( symbIsArray( sym ) ) then
					'' REDIM'ing existing symbol, uses the same dtype
					dtype = symbGetType( sym )
					subtype = symbGetSubtype( sym )
					lgt = symbGetSizeOf( sym )
					if( symbIsDynamic( sym ) = FALSE ) then
						'' if it's a parameter, we won't know if it's dynamic or not until run-time
						if( symbIsParamVarByDesc( sym ) = FALSE ) then
							errReportEx( FB_ERRMSG_EXPECTEDDYNAMICARRAY, @id )
						end if
					end if
				else
					'' -lang fb: typeless REDIM without pre-existing array not allowed
					hErrorDefTypeNotAllowed( dtype, subtype, lgt )
				end if
			elseif( fbLangOptIsSet( FB_LANG_OPT_DEFTYPE ) ) then
				'' DEF* is allowed, so typeless REDIM defaults to the default type
				'' (can just keep using the deftype set above)
				assert( dtype = symbGetDefType( id ) )
				assert( subtype = NULL )
				assert( lgt = symbCalcLen( dtype, subtype ) )
			else
				'' -lang fb: typeless REDIM without pre-existing array not allowed
				hErrorDefTypeNotAllowed( dtype, subtype, lgt )
			end if
		end if

		'' An incomplete object may be declared extern only as a scalar. An
		'' array would need the element size even though no storage is emitted.
		if( ((attrib and FB_SYMBATTRIB_EXTERN) <> 0) and _
		    (dimensions <> 0) and astTypeIsIncompleteValue( dtype ) ) then
			errReport( FB_ERRMSG_INCOMPLETETYPE, TRUE )
			dtype = FB_DATATYPE_INTEGER
			subtype = NULL
			lgt = typeGetSize( dtype )
		end if

		if( have_bounds ) then
			'' QB quirk: when the symbol was defined already by a preceeding COMMON
			'' statement, then a DIM will work the same way as a REDIM
			if( token = FB_TK_DIM ) then
				if( (attrib and FB_SYMBATTRIB_DYNAMIC) = 0 ) then
					if( sym <> NULL ) then
						if( symbIsCommon( sym ) ) then
							if( symbGetArrayDimensions( sym ) <> 0 ) then
								attrib or= FB_SYMBATTRIB_DYNAMIC
								is_redim = TRUE
							end if
						end if
					end if
				end if
			end if

			hMaybeConvertExprTb2DimTb( attrib, dimensions, exprTB(), dTB() )

			if( attrib and FB_SYMBATTRIB_DYNAMIC ) then
				hComplainAboutEllipsis( dimensions, exprTB(), FB_ERRMSG_DYNAMICARRAYWITHELLIPSIS )
			else
				'' "array too big/huge array on stack" check
				if( symbCheckArraySize( dimensions, @dTB(0), lgt, _
				    ((attrib and (FB_SYMBATTRIB_SHARED or FB_SYMBATTRIB_STATIC)) = 0) ) = FALSE ) then
					errReport( FB_ERRMSG_ARRAYTOOBIG )
					'' error recovery: use small array
					dimensions = 1
					dTB(0).lower = 0
					dTB(0).upper = 0
				end if
			end if
		elseif( dimensions = 0 ) then
			'' "huge variable on stack" check
			if( ((attrib and (FB_SYMBATTRIB_SHARED or FB_SYMBATTRIB_STATIC)) = 0) and _
			    (lgt > env.clopt.stacksize) ) then
				errReportWarn( FB_WARNINGMSG_HUGEVARONSTACK )
			end if
		end if

		'' don't allow COMMON object instances
		if( attrib and FB_SYMBATTRIB_COMMON ) then
			if( typeHasCtor( dtype, subtype ) or typeHasDtor( dtype, subtype ) ) then
				errReport( FB_ERRMSG_COMMONCANTBEOBJINST, TRUE )
			end if
		end if

		if( attrib and FB_SYMBATTRIB_DYNAMIC ) then
			'' DIM'ing dynamic arrays requires a REDIM, check whether code is allowed
			'' (for REDIM's this check was already done by cVariableDecl())
			if( have_bounds and (token <> FB_TK_REDIM) ) then
				if( cCompStmtIsAllowed( FB_CMPSTMT_MASK_CODE ) = FALSE ) then
					hSkipStmt( )
					exit function
				end if
			end if

			if( sym ) then
				hComplainAboutConstDynamicArray( sym )
			end if
		end if

		''
		'' Declare the new variable or complain about duplicate
		'' definition, etc.
		''
		dim as integer semantic_new_symbol = (sym = NULL)
		dim as integer semantic_repeated_extern = FALSE
		if( (token = FB_TK_EXTERN) and (sym <> NULL) ) then
			if( symbIsExtern(sym) ) then
				'' Compatibility alone permits an unknown rank or upper bound.
				'' Such a declaration can change the contract and is not redundant.
				semantic_repeated_extern = (dimensions = symbGetArrayDimensions(sym))
				if( semantic_repeated_extern and ((attrib and FB_SYMBATTRIB_DYNAMIC) = 0) ) then
					for dimension as integer = 0 to dimensions - 1
						if( (symbArrayLbound(sym, dimension) <> dTB(dimension).lower) or _
						    (symbArrayUbound(sym, dimension) <> dTB(dimension).upper) ) then
							semantic_repeated_extern = FALSE
							exit for
						end if
					next
				end if
			end if
		end if
		sym = hAddVar( sym, parent, id, palias, dtype, subtype, lgt, addsuffix, _
		               attrib, dimensions, have_bounds, dTB(), chain_, token, diagnostic_site )
		if( sym <> NULL andalso semantic_type_alias <> NULL andalso _
		    typeGetPtrCnt(semantic_type_alias->typ) = typeGetPtrCnt(dtype) ) then _
			sym->var_.align = semantic_type_alias->typealign
		if( token = FB_TK_EXTERN ) then
			fbSemanticModelDeclarationRepeat(sym, "extern", semantic_repeated_extern, semantic_site)
		end if
		if( varexpr = NULL ) then
			if( token = FB_TK_REDIM ) then
				fbSemanticModelExportBinding(sym, semantic_site, semantic_new_symbol)
				if( semantic_new_symbol ) then fbSemanticModelVariableDeclarationSpelling(sym, @id, "declared", semantic_site)
			else
				fbSemanticModelExportBinding(sym, semantic_site, TRUE)
				fbSemanticModelVariableDeclarationSpelling(sym, @id, "declared", semantic_site)
			end if
		end if

		fbSemanticModelTypeAliasDeclaration(sym, semantic_type_alias)

		dim as integer semantic_initializer
		if( hEmitVarDecl( sym, token, is_fordecl, attrib, dimensions, _
		    have_bounds, varexpr, exprTB(), dopreserve, semantic_site, semantic_initializer ) = FALSE ) then
			exit function
		end if
		if( (semantic_native_list <> 0) and (sym <> NULL) ) then
			semantic_native_ordinal += 1
			fbSemanticModelNativeListInput(semantic_native_list, parser.currproc, semantic_native_ordinal, _
				sym, semantic_written_type, iif(token = FB_TK_REDIM, semantic_new_symbol, is_redim = FALSE), semantic_site)
		end if
		'' Rejected declarations have no symbol. Count only accepted inputs,
		'' as the VAR path does, so diagnostics do not invalidate the sidecar.
		if( (semantic_group <> 0) and (sym <> NULL) ) then
			semantic_ordinal += 1
			fbSemanticModelDeclarationType(semantic_group, semantic_owner, semantic_ordinal, sym, _
				semantic_written_type, semantic_initializer, semantic_site)
		end if

		if( is_fordecl ) then
			return sym
		end if

		'' (',' SymbolDef)*
		if( lexGetToken( ) <> CHAR_COMMA ) then
			exit do
		end if

		lexSkipToken( )
	loop

	fbSemanticModelNativeListEnd(semantic_native_list, parser.currproc, semantic_native_ordinal)
	fbSemanticModelDeclarationGroupEnd(semantic_group, semantic_owner, semantic_ordinal)

	'' result unused, except by FOR loops, but that's RETURN'ed above
end function

'' look for ... followed by ')', ',' or TO
private function hMatchEllipsis( ) as integer
	const ELLIPSIS_TOKEN_COUNT = 3
	function = FALSE

	if( lexGetToken( ) = CHAR_DOT ) then
		if( lexGetLookAhead( 1 ) = CHAR_DOT ) then
			if( lexGetLookAhead( 2 ) = CHAR_DOT ) then
				select case lexGetLookAhead( ELLIPSIS_TOKEN_COUNT )
					case CHAR_COMMA, CHAR_RPRNT, FB_TK_TO
						function = TRUE
						' Skip the dots
					for i as integer = 1 to ELLIPSIS_TOKEN_COUNT
						lexSkipToken( )
					next
				end select
			end if
		end if
	end if
end function

private function hIntExpr( byval defaultexpr as ASTNODE ptr ) as ASTNODE ptr
	dim as ASTNODE ptr expr = any, intexpr = any

	expr = cExpression( )

	if( expr ) then
		'' expression must be integral (no strings, etc.)
		intexpr = astNewCONV( FB_DATATYPE_INTEGER, NULL, expr )
		if( intexpr ) then
			expr = intexpr
		else
			errReport( FB_ERRMSG_INVALIDDATATYPES, TRUE )
			astDelTree( expr )
			expr = NULL
		end if
	else
		errReport( FB_ERRMSG_EXPECTEDEXPRESSION )
		'' error recovery: fake an expr
		if( lexGetToken( ) <> FB_TK_TO ) then
			hSkipUntil( CHAR_COMMA )
		end if
	end if

	if( expr = NULL ) then
		if( defaultexpr ) then
			expr = astCloneTree( defaultexpr )
		else
			expr = astNewCONSTi( env.opt.base )
		end if
	end if

	function = expr
end function

''
'' ArrayDimension =
''    Expression [TO Expression]
''
private sub cArrayDimension( byref dimensions as integer, exprTB() as ASTNODE ptr )
	dim as LEX_LOCATION semantic_source = lexGetCurrentLocation( )
	dim as longint semantic_nonphysical = lexGetNonphysicalTokenCount( )
	dim as string semantic_route = "explicit"
	'' 1st expression: lbound or ubound
	'' (depends on whether there's a TO and a 2nd expression following)
	if( hMatchEllipsis( ) ) then
		exprTB(dimensions,0) = NULL
	else
		'' Expression
		exprTB(dimensions,0) = hIntExpr( NULL )
	end if

	'' TO
	if( lexGetToken( ) = FB_TK_TO ) then
		lexSkipToken( LEXCHECK_POST_SUFFIX )

		'' lbound can't be unknown
		if( exprTB(dimensions,0) = NULL ) then
			errReport( FB_ERRMSG_CANTUSEELLIPSISASLOWERBOUND )
			exprTB(dimensions,0) = fbSemanticModelRecoveryNode( _
				astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
				"parser/declarations/parser-decl-var.bas", __LINE__)
		end if

		'' ubound
		if( hMatchEllipsis( ) ) then
			exprTB(dimensions,1) = NULL
		else
			'' Expression
			exprTB(dimensions,1) = hIntExpr( exprTB(dimensions,0) )
		end if
	else
		'' 1st expression was ubound, not lbound
		semantic_route = "implicit"
		exprTB(dimensions,1) = exprTB(dimensions,0)
		exprTB(dimensions,0) = astNewCONSTi( env.opt.base )
	end if
	fbSemanticModelArrayDimensionInput(exprTB(dimensions,1), semantic_route, dimensions, semantic_source, semantic_nonphysical)
end sub

''
'' PlaceHolder =
''    ANY
''
'' ArrayDecl =
''    '(' ArrayDimension (',' ArrayDimension)* ')'
''  | '(' PlaceHolder (',' PlaceHolder)* ')'
''
''
'' Examples:
''    (0 to 0)            => dimensions = 1, have_bounds = TRUE
''    (0 to 0, 0 to 0)    => dimensions = 2, have_bounds = TRUE
''    (ANY)               => dimensions = 1, have_bounds = FALSE
''    (ANY, ANY)          => dimensions = 2, have_bounds = FALSE
''
sub cArrayDecl _
	( _
		byref dimensions as integer, _
		byref have_bounds as integer, _
		exprTB() as ASTNODE ptr _
	)

	dimensions = 0
	have_bounds = TRUE

	do
		if( dimensions >= FB_MAXARRAYDIMS ) then
			errReport( FB_ERRMSG_TOOMANYDIMENSIONS )
			'' error recovery: skip to next ')'
			hSkipUntil( CHAR_RPRNT )
			exit do
		end if

		'' 'ANY'? (only if no ArrayDimension seen yet, or had others
		'' previously)
		if( (lexGetToken( ) = FB_TK_ANY) and _
		    ((dimensions = 0) or (have_bounds = FALSE)) ) then
			dim as LEX_LOCATION semantic_source = lexGetCurrentLocation( )
			dim as longint semantic_nonphysical = lexGetNonphysicalTokenCount( )
			have_bounds = FALSE
			lexSkipToken( LEXCHECK_POST_SUFFIX )
			fbSemanticModelArrayDimensionInput(NULL, "placeholder", dimensions, semantic_source, semantic_nonphysical)
		elseif( have_bounds = FALSE ) then
			errReport( FB_ERRMSG_EXPECTEDANY )
		else
			cArrayDimension( dimensions, exprTB() )
		end if

		dimensions += 1

		'' ','?
	loop while( hMatch( CHAR_COMMA ) )
end sub

private function hBuildAutoVarInitializer _
	( byval sym as FBSYMBOL ptr, byval expr as ASTNODE ptr, _
	  byref semantic_site as LEX_LOCATION ) as ASTNODE ptr
	'' build a ini-tree
	var initree = astTypeIniBegin( sym->typ, sym->subtype, symbIsLocal( sym ) )

	'' not an object?
	if( symbHasCtor( sym ) = FALSE ) then
		dim as string semantic_inputs
		dim as LEX_LOCATION semantic_destination = fbSemanticModelStatementSite( )
		'' VAR uses an inferred type but still copies the original value.
		'' A reference declaration instead binds storage and has no copy fact.
		if( fbSemanticModelFullEnabled( ) and (symbIsRef(sym) = FALSE) ) then
			dim as integer scalar_copy = (typeGetPtrCnt(sym->typ) <> 0)
			select case typeGetDtOnly(sym->typ)
			case FB_DATATYPE_BOOLEAN, FB_DATATYPE_BYTE, FB_DATATYPE_UBYTE, _
				FB_DATATYPE_SHORT, FB_DATATYPE_USHORT, FB_DATATYPE_INTEGER, FB_DATATYPE_UINT, _
				FB_DATATYPE_LONG, FB_DATATYPE_ULONG, FB_DATATYPE_LONGINT, FB_DATATYPE_ULONGINT, _
				FB_DATATYPE_INTEGER128, FB_DATATYPE_UINTEGER128, _
				FB_DATATYPE_SINGLE, FB_DATATYPE_DOUBLE, FB_DATATYPE_STRING, FB_DATATYPE_FIXSTR, _
				FB_DATATYPE_ENUM, FB_DATATYPE_STRUCT
				scalar_copy = TRUE
			end select
			'' This branch has already excluded constructors. Enum and plain
			'' record values are accepted builtin copies too, not field-list guesses.
			if( scalar_copy ) then
				dim as ASTNODE ptr semantic_left = astNewVAR(sym)
				semantic_inputs = fbSemanticModelCaptureAssignmentInputs(semantic_left, expr, semantic_destination)
				astDelTree(semantic_left)
			end if
		end if
		var semantic_initializer = astTypeIniAddAssign( initree, expr, sym )
		if( (semantic_initializer <> NULL) and (len(semantic_inputs) > 0) ) then
			fbSemanticModelRecordAssignmentInputs(semantic_inputs, "initializer", "assign", "builtin", 0, _
				semantic_destination, @semantic_destination)
		end if
	'' handle constructors..
	else
		dim as integer is_ctorcall = any
		expr = astBuildImplicitCtorCallEx( sym, expr, astBydescArrayArg( expr ), is_ctorcall )

		if( expr <> NULL ) then
			if( is_ctorcall ) then
				'' Capture the selected constructor before TYPEINI lowering loses
				'' the relationship between this inferred variable and its call.
				if( astIsCALL( expr ) ) then
					fbSemanticModelExportImplicitCall(sym, astGetSymbol(expr), "initializer-constructor", semantic_site)
				end if
				astTypeIniAddCtorCall( initree, sym, expr )
			else
				'' no proper ctor, try an assign
				astTypeIniAddAssign( initree, expr, sym )
			end if
		end if
	end if

	astTypeIniEnd( initree, TRUE )
	function = initree
end function

private function hCheckAndBuildAutoVarInitializer _
	( byval sym as FBSYMBOL ptr, byval expr as ASTNODE ptr, _
	  byref semantic_site as LEX_LOCATION ) as ASTNODE ptr
	var initree = hBuildAutoVarInitializer( sym, expr, semantic_site )
	hValidateGlobalVarInit( sym, initree )
	return initree
end function

''
'' AutoVar =
''    SymbolDef '=' Initializer
''
'' AutoVarDecl =
''    VAR [SHARED] AutoVar (',' AutoVar)*
''
private sub cAutoVarDecl( byval baseattrib as FB_SYMBATTRIB )
	static as FBARRAYDIM dTB(0 to FB_MAXARRAYDIMS-1)
	static as zstring * FB_MAXNAMELEN+1 id
	dim as FBSYMBOL ptr parent = any, sym = any

	'' allowed?
	if( fbLangOptIsSet( FB_LANG_OPT_AUTOVAR ) = FALSE ) then
		errReportNotAllowed( FB_LANG_OPT_AUTOVAR, FB_ERRMSG_AUTOVARONLYVALIDINLANG )
		'' error recovery: skip stmt
		hSkipStmt( )
		return
	end if

	if( cCompStmtIsAllowed( FB_CMPSTMT_MASK_DECL or FB_CMPSTMT_MASK_CODE ) = FALSE ) then
		hSkipStmt( )
		exit sub
	end if

	'' Inference is an original grammar choice, not legacy implicit typing.
	'' Reserve the group before parsing an initializer can enter other scopes.
	dim as longint semantic_owner, semantic_group
	dim as integer semantic_ordinal
	semantic_group = fbSemanticModelDeclarationGroup(FB_TK_VAR, semantic_owner)

	'' VAR
	lexSkipToken( LEXCHECK_POST_SUFFIX )

	'' SHARED?
	if( lexGetToken( ) = FB_TK_SHARED ) then
		'' can't use SHARED inside a proc
		if( hCheckScope( ) = FALSE ) then
			'' error recovery: don't make it shared
			baseattrib or= FB_SYMBATTRIB_STATIC
		else
			baseattrib or= FB_SYMBATTRIB_SHARED or FB_SYMBATTRIB_STATIC
		end if
		lexSkipToken( LEXCHECK_POST_SUFFIX )
	end if

	'' this proc static?
	if( symbGetProcStaticLocals( parser.currproc ) ) then
		baseattrib or= FB_SYMBATTRIB_STATIC
	end if

	'' inside a namespace but outside a proc?
	if( symbIsGlobalNamespc( ) = FALSE ) then
		if( fbIsModLevel( ) ) then
			'' variables will be always shared..
			baseattrib or= FB_SYMBATTRIB_SHARED or FB_SYMBATTRIB_STATIC
		end if
	end if

	do
		var attrib = baseattrib

		'' BYREF?
		if( hMatch( FB_TK_BYREF, LEXCHECK_POST_SUFFIX ) ) then
			attrib or= FB_SYMBATTRIB_REF
		end if

		'' id.id? if not, NULL
		parent = cParentId( FB_IDOPT_DEFAULT or FB_IDOPT_ISDECL or _
		                    FB_IDOPT_ALLOWSTRUCT or FB_IDOPT_ISVAR or _
		                    FB_IDOPT_ISDEFN)

		'' get id
		dim as integer suffix = any
		dim as LEX_LOCATION semantic_site = lexGetCurrentLocation( )
		dim as LEX_LOCATION diagnostic_site = semantic_site
		if( diagnostic_site.is_physical = FALSE ) then
			dim as LEX_LOCATION preceding_site = lexGetLastLocation( )
			if( preceding_site.is_physical ) then diagnostic_site = preceding_site
		end if
		dim as FBSYMCHAIN ptr chain_ = hGetId( parent, @id, suffix, FALSE )

		if( suffix <> FB_DATATYPE_INVALID ) then
			errReportEx( FB_ERRMSG_SYNTAXERROR, @id )
		end if

		'' array? rejected.
		if( lexGetToken( ) = CHAR_LPRNT ) then
			errReport( FB_ERRMSG_TYPEMISMATCH )
			'' error recovery: skip until next ')'
			hSkipUntil( CHAR_RPRNT, TRUE )
		end if

		sym = hLookupVarAndCheckParent( parent, chain_, FB_DATATYPE_INVALID, _
		                                TRUE, FALSE, FALSE )

		'' '=' | '=>' ?
		if( cAssignToken( ) = FALSE ) then
			errReport( FB_ERRMSG_EXPECTEDEQ )
		end if

		'' Parse initializer expression
		'' (before adding the symbol, so that it can't be used in the initializer)
		dim expr as ASTNODE ptr
		dim as integer semantic_literal_scope
		semantic_literal_scope = fbSemanticModelBeginLiteralInitializer(FB_SEM_LITERAL_VARIABLE)
		'' The new symbol and its declaration binding are emitted after parsing;
		'' keep them outside this one initializer's source-reference interval.
		dim as longint semantic_first_expression = fbSemanticModelExpressionCheckpoint( )
		dim as longint semantic_first_binding = fbSemanticModelBindingCount( )
		dim as longint semantic_first_detail = fbSemanticModelInitializerDetailCheckpoint( )
		var is_byref = (attrib and FB_SYMBATTRIB_REF) orelse (sym andalso symbIsRef( sym ))
		if( is_byref ) then
			'' Reference; must be initialized with a var/deref, not an arbitrary expression
			expr = cVarOrDeref( FB_VAREXPROPT_ISEXPR )
		else
			expr = cExpression( )
		end if
		if( expr = NULL ) then
			errReport( FB_ERRMSG_AUTONEEDSINITIALIZER )
			hSkipStmt( )
			'' error recovery: build an expression with a simple dtype
			if( is_byref ) then
				expr = hBuildFakeByrefInitExpr( FB_DATATYPE_INTEGER, NULL )
			else
				expr = fbSemanticModelRecoveryNode( _
					astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
					"parser/declarations/parser-decl-var.bas", __LINE__)
			end if
		end if
		dim as longint semantic_last_expression = fbSemanticModelExpressionCheckpoint( )
		dim as longint semantic_last_binding = fbSemanticModelBindingCount( )
		dim as longint semantic_last_detail = fbSemanticModelInitializerDetailCheckpoint( )
		dim as longint semantic_root_expression = expr->semantic_expression

		'' Determine var's dtype based on the initializer expression
		var dtype = expr->dtype
		var subtype = expr->subtype
		dim as longint lgt = 0

		if( is_byref = FALSE ) then
			select case( typeGetDtAndPtrOnly( dtype ) )
			case FB_DATATYPE_WCHAR
				'' There is no dynamic WSTRING type.  A literal still has a
				'' compile-time size, so it can be represented by a fixed
				'' WSTRING variable of exactly that size.
				dim as FBSYMBOL ptr litsym = astGetStrLitSymbol( expr )
				if( litsym <> NULL ) then
					lgt = symbGetSizeOf( litsym )
				else
					errReport( FB_ERRMSG_INVALIDDATATYPES, TRUE )
					'' error recovery: create a fake expression
					astDelTree( expr )
					expr = fbSemanticModelRecoveryNode( _
						astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
						"parser/declarations/parser-decl-var.bas", __LINE__)
					dtype = FB_DATATYPE_INTEGER
					subtype = NULL
				end if

			case FB_DATATYPE_CHAR, FB_DATATYPE_FIXSTR
				'' zstring: create a dynamic string variable to hold the zstring data
				dtype = FB_DATATYPE_STRING

			end select
		end if

		if( lgt = 0 ) then
			lgt = symbCalcLen( dtype, subtype )
		end if

		'' For function pointers, the expression's subtype should be one of the special PROCs created by
		'' symbAddProcPtr(), not a normal procedure symbol (e.g. in a case like "VAR foo = @myproc"), to
		'' ensure the new function pointer var uses the same procptr subtype symbol as any other compatible
		'' procptrs in the scope, allowing them to be seen as compatible. astNewVAR() should have done the
		'' symbAddProcPtrFromFunction() if it was needed already.
		assert( iif( typeGetDtOnly( dtype ) = FB_DATATYPE_FUNCTION, symbGetIsFuncPtr( subtype ), TRUE ) )

		'' add var after parsing the expression, or the the var itself could be used
		sym = hAddVar( sym, parent, id, NULL, dtype, subtype, _
		               lgt, FALSE, attrib, 0, FALSE, dTB(), chain_, FB_TK_VAR, diagnostic_site )
		fbSemanticModelEndLiteralInitializer(semantic_literal_scope, sym)

		if( sym <> NULL ) then
			dim as string semantic_initializer_mode = iif(is_byref, "reference", "copy")
			fbSemanticModelDeclarationInitializer(sym, semantic_initializer_mode, _
				semantic_first_expression, semantic_last_expression, semantic_root_expression, _
				semantic_first_binding, semantic_last_binding, semantic_first_detail, semantic_last_detail)
			if( is_byref = FALSE ) then _
				fbSemanticModelAssignmentTarget(semantic_root_expression, sym, dtype, subtype, "initializer")
			'' Keep the actual name site, including nonphysical macro origins.
			'' Diagnostic fallback coordinates must not become binding ranges.
			fbSemanticModelExportBinding(sym, semantic_site, TRUE)
			semantic_ordinal += 1
			fbSemanticModelVariableDeclarationSpelling(sym, @id, "inferred", semantic_site)
			fbSemanticModelDeclarationType(semantic_group, semantic_owner, semantic_ordinal, sym, "inferred", 2, semantic_site)
			if( symbIsRef( sym ) ) then
				expr = hCheckAndBuildByrefInitializer( sym, expr )
			else
				expr = hCheckAndBuildAutoVarInitializer( sym, expr, semantic_site )
			end if

			'' add to AST
			dim as ASTNODE ptr var_decl = astNewDECL( sym, FALSE )

			'' set as declared
			symbSetIsDeclared( sym )

			'' flush the init tree (must be done after adding the decl node)
			astAdd( hFlushInitializer( sym, var_decl, expr, symbHasDtor( sym ) ) )
		end if

		'' (',' SymbolDef)*
		if( lexGetToken( ) <> CHAR_COMMA ) then
			exit do
		end if

		lexSkipToken( )
	loop
	fbSemanticModelDeclarationGroupEnd(semantic_group, semantic_owner, semantic_ordinal)
end sub

'' end of parser/declarations/parser-decl-var.bas
