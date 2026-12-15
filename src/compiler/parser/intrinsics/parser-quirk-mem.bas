'' Project: FreeBASIC compiler - BASIC intrinsic syntax
'' -----------------------------------------
''
'' File: parser/intrinsics/parser-quirk-mem.bas
''
'' Purpose:
''
''     Parse memory operations.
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

'' memory operations
''
'' chng: nov/2006 written [v1ctor]


#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "parser/parser.bi"
#include once "ast/ast.bi"
#include once "tooling/semantic-hooks.bi"
#include once "tooling/semantic-expressions.bi"
#include once "tooling/semantic-recovery.bi"

declare sub fbSemanticModelExportImplicitCall _
	( _
		byval owner as FBSYMBOL ptr, _
		byval target as FBSYMBOL ptr, _
		byval call_kind as string, _
		byref source as LEX_LOCATION _
	)

'':::::
''cOperatorNew =     NEW DataType|Constructor()
''             |     NEW DataType[Expr] .
''
function cOperatorNew( ) as ASTNODE ptr
	dim as integer dtype = any
	dim as FBSYMBOL ptr subtype = any, tmp = any
	dim as integer has_ctor = any, has_defctor = any, do_clear = any
	dim as ASTNODE ptr initexpr = any, elementsexpr = any, placementexpr = any
	dim as ASTNODE ptr expr = any
	dim as AST_OP op = any
	dim as LEX_LOCATION semantic_site
	dim as LEX_LOCATION semantic_operation_site
	dim as ASTNODE ptr semantic_operator = NULL

	do_clear = TRUE
	op = AST_OP_NEW
	elementsexpr = NULL
	initexpr = NULL
	placementexpr = NULL

	'' NEW
	semantic_operation_site = lexGetCurrentLocation( )
	lexSkipToken( LEXCHECK_POST_SUFFIX )

	'' '('?
	if( hMatch( CHAR_LPRNT ) ) then
		'' placement new
		placementexpr = cExpression( )
		if( placementexpr = NULL ) then
			errReport( FB_ERRMSG_EXPECTEDEXPRESSION, TRUE )
		end if

		'' ')'
		if( hMatch( CHAR_RPRNT ) = FALSE ) then
			errReport( FB_ERRMSG_EXPECTEDRPRNT )
		end if
	end if

	'' DataType
	semantic_site = lexGetCurrentLocation( )
	hSymbolType( dtype, subtype, 0 )

	select case( typeGetDtAndPtrOnly( dtype ) )
	case FB_DATATYPE_FIXSTR, FB_DATATYPE_CHAR, FB_DATATYPE_WCHAR
		errReport( FB_ERRMSG_NEWCANTBEUSEDWITHFIXLENSTRINGS, TRUE )
		dtype = FB_DATATYPE_STRING
	end select

	'' Disallow creating objects of abstract classes
	hComplainIfAbstractClass( dtype, subtype )

	has_ctor = typeHasCtor( dtype, subtype )
	has_defctor = typeHasDefCtor( dtype, subtype )

	'' '['?
	if( lexGetToken( ) = CHAR_LBRACKET ) then
		lexSkipToken( )

		elementsexpr = cExpression(  )
		if( elementsexpr = NULL ) then
			errReport( FB_ERRMSG_EXPECTEDEXPRESSION )
		else
			op = AST_OP_NEW_VEC
		end if

		'' ']'
		if( lexGetToken( ) <> CHAR_RBRACKET ) then
			errReport( FB_ERRMSG_EXPECTEDRBRACKET )
			hSkipUntil( CHAR_RBRACKET )
		else
			lexSkipToken( )
		end if

		'' '{'?
		if( lexGetToken( ) = CHAR_LBRACE ) then
			lexSkipToken( )

			'' ANY?
			if( lexGetToken( ) = FB_TK_ANY ) then
				if( has_defctor ) then
					errReportWarn( FB_WARNINGMSG_ANYINITHASNOEFFECT )
				end if

				'' Disallow ANY for STRING, like cVarDecl()
				if( typeIsDynamicString( typeGetDtAndPtrOnly( dtype ) ) ) then
					errReport( FB_ERRMSG_INVALIDDATATYPES )
				else
					do_clear = FALSE
				end if

				lexSkipToken( LEXCHECK_POST_SUFFIX )
			else
				errReport( FB_ERRMSG_VECTORCANTBEINITIALIZED )
			end if

			'' '}'
			if( lexGetToken( ) <> CHAR_RBRACE ) then
				errReport( FB_ERRMSG_EXPECTEDRBRACE )
				'' error recovery: skip until next '}'
				hSkipUntil( CHAR_RBRACE, TRUE )
			else
				lexSkipToken( )
			end if
		end if
	end if

	'' not a vector?
	if( elementsexpr = NULL ) then
		elementsexpr = astNewCONSTi( 1, FB_DATATYPE_UINT )
	else
		'' Constant?
		if( astIsCONST( elementsexpr ) ) then
			'' check at compile time
			elementsexpr = astNewCONSTi( cConstIntExprRanged( elementsexpr, FB_DATATYPE_UINT ), FB_DATATYPE_UINT )
		else
			'' make sure it's a uinteger, otherwise it may crash later, fixes bug #2533376 (counting_pine)
			elementsexpr = astNewCONV( FB_DATATYPE_UINT, NULL, elementsexpr, AST_CONVOPT_SIGNCONV )
		end if
		if( elementsexpr = NULL ) then
			errReport( FB_ERRMSG_TYPEMISMATCH, TRUE )
			elementsexpr = fbSemanticModelRecoveryNode( _
				astNewCONSTi( 1, FB_DATATYPE_UINT ), "replacement-constant", __FUNCTION__, _
				"parser/intrinsics/parser-quirk-mem.bas", __LINE__)
		end if
	end if

	'' temp pointer
	tmp = symbAddTempVar( typeAddrOf( dtype ), subtype )

	'' Constructor?
	if( has_ctor ) then
		'' '('?
		if( lexGetToken( ) = CHAR_LPRNT ) then
			'' ctor + vector? not allowed..
			if( op = AST_OP_NEW_VEC ) then
				errReport( FB_ERRMSG_EXPLICITCTORCALLINVECTOR, TRUE )
			else
				initexpr = cCtorCall( subtype )
				if( (initexpr <> NULL) andalso astIsCALLCTOR(initexpr) ) then
					fbSemanticModelExportImplicitCall(subtype, astGetSymbol(initexpr->l), _
						"new-constructor", semantic_site)
				end if
			end if
		else
			dim as FBSYMBOL ptr ctor = symbGetCompDefCtor( subtype )
			'' no default ctor?
			if( ctor = NULL ) then
				errReport( FB_ERRMSG_NODEFAULTCTORDEFINED )
			else
				'' only if not a vector
				if( op <> AST_OP_NEW_VEC ) then
					initexpr = cCtorCall( subtype )
					if( (initexpr <> NULL) andalso astIsCALLCTOR(initexpr) ) then
						fbSemanticModelExportImplicitCall(subtype, astGetSymbol(initexpr->l), _
							"new-constructor", semantic_site)
					end if
				else
					'' Check visibility of the default constructor
					if( symbCheckAccess( ctor ) = FALSE ) then
						errReport( FB_ERRMSG_NOACCESSTODEFAULTCTOR )
					end if
					fbSemanticModelExportImplicitCall(subtype, ctor, _
						"new-constructor", semantic_site)
				end if
			end if
		end if
	else
		'' '('?
		if( lexGetToken( ) = CHAR_LPRNT ) then
			'' vector? not allowed..
			if( op = AST_OP_NEW_VEC ) then
				errReport( FB_ERRMSG_VECTORCANTBEINITIALIZED, TRUE )
			end if

			'' ANY?
			if( lexGetLookAhead( 1 ) = FB_TK_ANY ) then
				'' '('
				lexSkipToken( )

				'' Disallow ANY for STRING, like cVarDecl()
				if( typeIsDynamicString( typeGetDtAndPtrOnly( dtype ) ) ) then
					errReport( FB_ERRMSG_INVALIDDATATYPES )
				else
					do_clear = FALSE
				end if

				'' ANY
				lexSkipToken( LEXCHECK_POST_SUFFIX )

				'' ')'
				if( lexGetToken( ) <> CHAR_RPRNT ) then
					errReport( FB_ERRMSG_EXPECTEDRPRNT )
					'' error recovery: skip until next ')'
					hSkipUntil( CHAR_RPRNT, TRUE )
				else
					lexSkipToken( )
				end if
			else
				initexpr = cInitializer( tmp, FB_INIOPT_ISINI, dtype, subtype )
				if( initexpr = NULL ) then
					errReport( FB_ERRMSG_EXPECTEDEXPRESSION )
				end if
			end if
		end if
	end if

	'' NEW consumes its element count and placement expression during lowering.
	'' The temporary's canonical identity preserves the selected storage family.
	fbSemanticModelNewStorage(tmp, dtype, subtype, elementsexpr, do_clear, _
		op = AST_OP_NEW_VEC, placementexpr)
	expr = astBuildNewOp( op, tmp, elementsexpr, initexpr, _
	                      dtype, subtype, do_clear, placementexpr, semantic_operator )

	if( expr = NULL ) then
		errReport( FB_ERRMSG_INVALIDDATATYPES )
	elseif( semantic_operator <> NULL ) then
		fbSemanticModelSourceMemoryApplication(semantic_operator, op, semantic_operation_site)
	end if

	'' return the pointer
	function = astNewLINK( expr, astNewVAR( tmp ), AST_LINK_RETURN_RIGHT )
end function

'' DELETE ['[]'] expr
sub cOperatorDelete( )
	dim as ASTNODE ptr ptrexpr = any, semantic_operator = NULL, delete_expr = any
	dim as integer dtype = any, op = any
	dim as FBSYMBOL ptr subtype = any, dtor = any
	dim as LEX_LOCATION semantic_site = lexGetCurrentLocation( )

	'' DELETE
	lexSkipToken( LEXCHECK_POST_SUFFIX )

	op = AST_OP_DEL

	'' '[' ']'?
	if( lexGetToken( ) = CHAR_LBRACKET ) then
		lexSkipToken( )
		op = AST_OP_DEL_VEC
		if( lexGetToken( ) <> CHAR_RBRACKET ) then
			errReport( FB_ERRMSG_EXPECTEDRBRACKET )
			hSkipUntil( CHAR_RBRACKET )
			return
		end if
		lexSkipToken( )
	end if

	ptrexpr = cVarOrDeref( FB_VAREXPROPT_ISEXPR )
	if( ptrexpr = NULL ) then
		errReport( FB_ERRMSG_EXPECTEDIDENTIFIER )
		hSkipStmt( )
		return
	end if

	dtype = astGetFullType( ptrexpr )
	subtype = astGetSubType( ptrexpr )

	'' not a ptr?
	if( typeIsPtr( dtype ) = FALSE ) then
		errReport( FB_ERRMSG_EXPECTEDPOINTER )
		return
	end if

	select case( typeGetDtAndPtrOnly( dtype ) )
	case typeAddrOf( FB_DATATYPE_VOID )
		'' Warn about ANY PTR
		errReportWarn( FB_WARNINGMSG_DELETEANYPTR )
	case typeAddrOf( FB_DATATYPE_FWDREF )
		'' Disallow DELETE on forward reference ptrs
		'' (don't know whether the real type will have a dtor or not)
		errReport( FB_ERRMSG_INCOMPLETETYPE, TRUE )
	end select

	'' Check visibility
	if( typeHasDtor( typeDeref( dtype ), subtype ) ) then
		'' Check visibility of the destructor
		dtor = symbGetCompDtor1( subtype )
		if( symbCheckAccess( dtor ) = FALSE ) then
			errReport( FB_ERRMSG_NOACCESSTODTOR )
		elseif( (subtype <> NULL) andalso symbIsStruct( subtype ) ) then
			fbSemanticModelExportImplicitCall(subtype, dtor, "delete-destructor", semantic_site)
		end if
	end if

	fbSemanticModelDeleteStorage(ptrexpr, op = AST_OP_DEL_VEC)
	delete_expr = astBuildDeleteOp( op, ptrexpr, semantic_operator )
	if( semantic_operator <> NULL ) then
		fbSemanticModelSourceMemoryApplication(semantic_operator, op, semantic_site)
	end if
	astAdd( delete_expr )
end sub

'' end of parser/intrinsics/parser-quirk-mem.bas
