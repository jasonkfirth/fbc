'' Project: FreeBASIC compiler - BASIC declaration grammar
'' -----------------------------------------
''
'' File: parser/declarations/parser-decl-const.bas
''
'' Purpose:
''
''     Parse constant (CONST) declarations.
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

'' constant (CONST) declarations
''
'' chng: sep/2004 written [v1ctor]
'' chng: jul/2021 don't allow CONST between SELECT and CASE [jeffm]

#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "tooling/semantic-type-shapes.bi"
#include once "parser/parser.bi"

declare function parserGetLastTypeAlias( ) as FBSYMBOL ptr
declare sub fbSemanticModelTypeAliasDeclaration(byval subject as FBSYMBOL ptr, byval alias_symbol as FBSYMBOL ptr)

#include once "ast/ast.bi"
#include once "tooling/semantic-expressions.bi"
#include once "tooling/semantic-recovery.bi"

declare function fbSemanticModelDeclarationGroup(byval token as integer, byref owner as longint) as longint
declare sub fbSemanticModelDeclarationType(byval groupid as longint, byval owner as longint, _
	byval ordinal as integer, byval sym as FBSYMBOL ptr, byref written_type as const string, _
	byval initializer_kind as integer, byref source as LEX_LOCATION)
declare sub fbSemanticModelDeclarationGroupEnd(byval groupid as longint, byval owner as longint, byval count as integer)

declare sub fbSemanticModelMemberDeclarationSpelling(byval sym as FBSYMBOL ptr, _
	byval spelling as const zstring ptr, byref source as LEX_LOCATION)

declare sub fbSemanticModelExportBinding _
	( _
		byval sym as FBSYMBOL ptr, _
		byref source as LEX_LOCATION, _
		byval is_declaration as integer _
	)

private sub hGetType( byref dtype as integer, byref subtype as FBSYMBOL ptr )
	'' (AS SymbolType)?
	if( lexGetToken( ) = FB_TK_AS ) then
		lexSkipToken( LEXCHECK_POST_SUFFIX )

		fbSemanticModelTypeShapeDeclaration()
		if( cSymbolType( dtype, subtype ) = FALSE ) then
			errReport( FB_ERRMSG_EXPECTEDIDENTIFIER )
			dtype = fbSemanticModelRecoveryType(FB_DATATYPE_INTEGER, "replacement", __FUNCTION__, _
				"parser/declarations/parser-decl-const.bas", __LINE__)
			subtype = NULL
		end if

		'' Check for invalid (ANY, forward references) and unsupported
		'' types (UDTs except enums, fixed-length strings)
		select case( typeGetDtAndPtrOnly( dtype ) )
		case FB_DATATYPE_VOID, FB_DATATYPE_FIXSTR, _
		     FB_DATATYPE_CHAR, FB_DATATYPE_WCHAR, _
		     FB_DATATYPE_STRUCT, FB_DATATYPE_FWDREF
			errReport( FB_ERRMSG_INVALIDDATATYPES, TRUE )
			'' error recovery: discard type
			dtype = fbSemanticModelRecoveryType( _
				FB_DATATYPE_INVALID, "discarded", __FUNCTION__, _
				"parser/declarations/parser-decl-const.bas", __LINE__)
			subtype = NULL
		end select
	else
		dtype = FB_DATATYPE_INVALID
		subtype = NULL
	end if
end sub

'' ConstAssign  =  ID (AS SymbolType)? '=' ConstExpression .
private sub cConstAssign _
	( _
		byval dtype as integer, _
		byval subtype as FBSYMBOL ptr, _
		byval attrib as FB_SYMBATTRIB, _
		byval semantic_group as longint, byval semantic_owner as longint, byval semantic_ordinal as integer, _
		byval semantic_type_alias as FBSYMBOL ptr _
	)

	static as zstring * FB_MAXNAMELEN+1 id
	dim as integer doskip = any, suffix = any
	dim as ASTNODE ptr expr = any
	dim as FBSYMBOL ptr litsym = any
	dim as FBSYMBOL ptr redefinition = NULL
	dim as FBSYMBOL ptr symbol = NULL
	dim as FBVALUE value = any
	dim as LEX_LOCATION semantic_site

	'' Namespace identifier if it matches the current namespace
	cCurrentParentId()

	'' ID
	select case as const lexGetClass( )
	case FB_TKCLASS_IDENTIFIER
		if( fbLangOptIsSet( FB_LANG_OPT_PERIODS ) ) then
			'' if inside a namespace, symbols can't contain periods (.)'s
			if( symbIsGlobalNamespc( ) = FALSE ) then
				if( lexGetPeriodPos( ) > 0 ) then
					errReport( FB_ERRMSG_CANTINCLUDEPERIODS )
				end if
			end if
		end if

	case FB_TKCLASS_QUIRKWD
		if( env.clopt.lang <> FB_LANG_QB ) then
			'' only if inside a ns and if not local
			if( (symbIsGlobalNamespc( )) or (parser.scope > FB_MAINSCOPE) ) then
				errReport( symbKeywordGetIllegalRedefErr( lexGetToken( ) ) )
				'' error recovery: skip until next stmt or const decl
				hSkipUntil( FB_TK_DECLSEPCHAR )
				exit sub
			end if
		end if

	case FB_TKCLASS_KEYWORD, FB_TKCLASS_OPERATOR
		if( env.clopt.lang <> FB_LANG_QB ) then
			errReport( symbKeywordGetIllegalRedefErr( lexGetToken( ) ) )
			'' error recovery: skip until next stmt or const decl
			hSkipUntil( FB_TK_DECLSEPCHAR )
			exit sub
		end if

	case else
		errReport( FB_ERRMSG_EXPECTEDIDENTIFIER )
		'' error recovery: skip until next stmt or const decl
		hSkipUntil( FB_TK_DECLSEPCHAR )
		exit sub
	end select

	id = *lexGetText( )
	semantic_site = lexGetCurrentLocation( )

	'' Keep the original symbol so duplicate diagnostics can identify
	'' compiler-registered intrinsics that are not keyword tokens.
	dim as FB_TOKEN lookup_tk = any
	dim as FB_TKCLASS lookup_class = any
	dim as FBSYMCHAIN ptr chain_ = fbSemanticModelNamespaceLookupApplied( _
		symbLookup( @id, lookup_tk, lookup_class ), "constant-name" )
	if( chain_ <> NULL ) then
		redefinition = chain_->sym
	end if

	'' ID
	lexCheckToken( LEXCHECK_POST_LANG_SUFFIX )
	suffix = lexGetType( )
	lexSkipToken( )

	'' not multiple?
	if( dtype = FB_DATATYPE_INVALID ) then
		'' (AS SymbolType)?
		hGetType( dtype, subtype )
		if( dtype <> FB_DATATYPE_INVALID ) then semantic_type_alias = parserGetLastTypeAlias( )
	end if

	'' Save the grammar choice before expression typing overwrites dtype.
	dim as string semantic_written_type = iif(dtype = FB_DATATYPE_INVALID, "inferred", "as")
	if( suffix <> FB_DATATYPE_INVALID ) then semantic_written_type = "suffix"

	'' both suffix and type given?
	if( suffix <> FB_DATATYPE_INVALID ) then
		if( dtype <> FB_DATATYPE_INVALID ) then
			errReportEx( FB_ERRMSG_SYNTAXERROR, id )
		end if

		dtype = suffix
		subtype = NULL

		attrib or= FB_SYMBATTRIB_SUFFIXED
	end if

	'' '='
	doskip = FALSE
	if( cAssignToken( ) = FALSE ) then
		errReport( FB_ERRMSG_EXPECTEDEQ )
		doskip = TRUE
	end if

	'' ConstExpression
	dim as integer semantic_literal_scope = fbSemanticModelBeginLiteralInitializer(FB_SEM_LITERAL_CONSTANT)
	expr = cExpression( )
	if( expr = NULL ) then
		errReportEx( FB_ERRMSG_EXPECTEDCONST, id )
		doskip = TRUE
		'' Error recovery:
		'' 1. If the dtype was supposed to be determined based on the
		''    expression which we just failed to parse, use a default.
		if( dtype = FB_DATATYPE_INVALID ) then
			dtype = FB_DATATYPE_INTEGER
		end if
		'' 2. Create a fake expression
		expr = fbSemanticModelRecoveryNode( _
			astNewCONSTz( dtype, subtype ), "replacement-zero", __FUNCTION__, _
			"parser/declarations/parser-decl-const.bas", __LINE__)
	end if

	'' Keep the observation identity, not an AST pointer that conversion can free.
	dim as longint semantic_initializer = expr->semantic_expression

	'' check if it's an string
	dim as integer exprdtype = astGetDataType( expr )
	litsym = NULL
	select case exprdtype
	case FB_DATATYPE_CHAR, FB_DATATYPE_WCHAR
		litsym = astGetStrLitSymbol( expr )
	end select

	'' string?
	if( litsym <> NULL ) then
		if( dtype <> FB_DATATYPE_INVALID ) then
			'' not a string?
			if( not typeIsDynamicString( typeGetDtAndPtrOnly( dtype ) ) ) then
				errReportEx( FB_ERRMSG_INVALIDDATATYPES, id )
			end if
		end if

		value.s = litsym
		if( typeGetDtAndPtrOnly( dtype ) = FB_DATATYPE_USTRING ) then
			exprdtype = FB_DATATYPE_USTRING
		end if
		symbol = symbReuseOrAddConst( @id, exprdtype, NULL, @value, attrib )
		if( symbol = NULL ) then
			errReportEx( symbGetIllegalRedefErr( redefinition ), id )
		else
			fbSemanticModelExportBinding(symbol, semantic_site, TRUE)
			fbSemanticModelTypeAliasDeclaration(symbol, semantic_type_alias)
			fbSemanticModelMemberDeclarationSpelling(symbol, @id, semantic_site)
			fbSemanticModelDeclarationType(semantic_group, semantic_owner, semantic_ordinal, symbol, _
				semantic_written_type, 2, semantic_site)
		end if
	'' anything else..
	else
		'' not a constant?
		if( astIsCONST( expr ) = FALSE ) then
			errReportEx( FB_ERRMSG_EXPECTEDCONST, id )
			'' error recovery: create a fake node
			astDelTree( expr )
			expr = fbSemanticModelRecoveryNode( _
				astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
				"parser/declarations/parser-decl-const.bas", __LINE__)
			exprdtype = FB_DATATYPE_INTEGER
		end if

		'' Type explicitly specified?
		if( dtype <> FB_DATATYPE_INVALID ) then
			'' Check for type mismatch & warn about suspicious pointer assignments etc.
			if( astCheckASSIGNToType( dtype, subtype, expr, FALSE ) = FALSE ) then
				errReportEx( FB_ERRMSG_TYPEMISMATCH, id )
				'' error recovery: create a fake node
				astDelTree( expr )
				exprdtype = dtype
				subtype = NULL
				expr = fbSemanticModelRecoveryNode( _
					astNewCONSTstr( NULL ), "replacement-expression", __FUNCTION__, _
					"parser/declarations/parser-decl-const.bas", __LINE__)
			end if

			'' Convert expression to given type if needed
			if( (dtype <> exprdtype) or _
				(subtype <> astGetSubtype( expr )) ) then
				expr = astNewCONV( dtype, subtype, expr )
				if( expr = NULL ) then
					errReportEx( FB_ERRMSG_INVALIDDATATYPES, id )
					'' error recovery: create a fake node
					expr = fbSemanticModelRecoveryNode( _
						astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
						"parser/declarations/parser-decl-const.bas", __LINE__)
					dtype = FB_DATATYPE_INTEGER
					subtype = NULL
				elseif( astIsCONST( expr ) = FALSE ) then
					'' Some native conversions lower to a runtime call or CONV
					'' node. Such a node has no compile-time FBVALUE payload.
					'' Reading its union as a constant can silently invent a value.
					errReportEx( FB_ERRMSG_EXPECTEDCONST, id )
					astDelTree( expr )
					expr = fbSemanticModelRecoveryNode( _
						astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
						"parser/declarations/parser-decl-const.bas", __LINE__)
					dtype = FB_DATATYPE_INTEGER
					subtype = NULL
				end if
			end if
		else
			'' Use expression's type
			'' (no need to check for conversion overflow,
			''  since it's the same type)
			dtype = exprdtype
			subtype = astGetSubtype( expr )
		end if

		symbol = symbReuseOrAddConst( @id, dtype, subtype, astConstGetVal( expr ), attrib )
		if( symbol = NULL ) then
			errReportEx( symbGetIllegalRedefErr( redefinition ), id )
		else
			fbSemanticModelExportBinding(symbol, semantic_site, TRUE)
			fbSemanticModelTypeAliasDeclaration(symbol, semantic_type_alias)
			fbSemanticModelMemberDeclarationSpelling(symbol, @id, semantic_site)
			fbSemanticModelDeclarationType(semantic_group, semantic_owner, semantic_ordinal, symbol, _
				semantic_written_type, 2, semantic_site)
		end if
	end if

	'' A constant's selected destination is just as important as a variable's.
	'' Publish only after successful symbol creation, using the original RHS.
	if( (symbol <> NULL) andalso (doskip = FALSE) ) then
		fbSemanticModelAssignmentTarget(semantic_initializer, symbol, symbGetFullType(symbol), _
			symbGetSubtype(symbol), "initializer")
	end if

	fbSemanticModelEndLiteralInitializer(semantic_literal_scope, symbol)
	astDelNode( expr )

	if( doskip ) then
		'' error recovery: skip until next stmt or const decl
		hSkipUntil( FB_TK_DECLSEPCHAR )
	end if
end sub

'' ConstDecl  =  CONST (AS SymbolType)? ConstAssign (DECL_SEPARATOR ConstAssign)* .
sub cConstDecl( byval attrib as FB_SYMBATTRIB )
	dim as longint semantic_owner
	dim as longint semantic_group = fbSemanticModelDeclarationGroup(FB_TK_CONST, semantic_owner)
	dim as integer semantic_ordinal
	dim as integer dtype = any
	dim as FBSYMBOL ptr subtype = any

	'' CONST doesn't generate any code, but should not be allowed between SELECT and CASE
	if( cCompStmtIsAllowed( FB_CMPSTMT_MASK_DECL or FB_CMPSTMT_MASK_CODE ) = FALSE ) then
		hSkipStmt( )
		exit sub
	end if

	'' CONST
	lexSkipToken( LEXCHECK_POST_SUFFIX )

	'' (AS SymbolType)?
	hGetType( dtype, subtype )
	dim as FBSYMBOL ptr semantic_type_alias = NULL
	if( dtype <> FB_DATATYPE_INVALID ) then semantic_type_alias = parserGetLastTypeAlias( )

	do
		'' ConstAssign
		semantic_ordinal += 1
		cConstAssign( dtype, subtype, attrib, semantic_group, semantic_owner, semantic_ordinal, semantic_type_alias )

		'' ','?
		if( lexGetToken( ) <> FB_TK_DECLSEPCHAR ) then
			exit do
		end if

		lexSkipToken( )
	loop
	fbSemanticModelDeclarationGroupEnd(semantic_group, semantic_owner, semantic_ordinal)
end sub

'' end of parser/declarations/parser-decl-const.bas
