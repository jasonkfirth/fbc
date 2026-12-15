'' Project: FreeBASIC compiler - BASIC expression grammar
'' -----------------------------------------
''
'' File: parser/expressions/parser-expr-atom.bas
''
'' Purpose:
''
''     Parse atomic and parentheses expression parsing.
''
'' Responsibilities:
''
''     - parse expressions at the required precedence level
''     - resolve symbols and construct typed AST expressions
''
'' This file intentionally does NOT contain:
''
''     - token buffer allocation or machine instruction encoding
''

'' atomic and parentheses expression parsing
''
'' chng: sep/2004 written [v1ctor]


#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "parser/parser.bi"
#include once "ast/ast.bi"
#include once "tooling/semantic-expressions.bi"
#include once "tooling/semantic-hooks.bi"
#include once "tooling/semantic-recovery.bi"

declare sub fbSemanticModelExportBinding _
	( _
		byval sym as FBSYMBOL ptr, _
		byref source as LEX_LOCATION, _
		byval is_declaration as integer _
	)

declare function hBaseMemberAccess _
	( _
		_
	) as ASTNODE ptr


'':::::
function cEqInParensOnlyExpr _
	( _
		_
	) as ASTNODE ptr

	dim as ASTNODE ptr expr = any

	dim as integer eqinparensonly = fbGetEqInParensOnly( )
	fbSetEqInParensOnly( TRUE )

	expr = cExpression( )

	fbSetEqInParensOnly( eqinparensonly )

	return expr

end function

'':::::
function cGtInParensOnlyExpr _
	( _
		_
	) as ASTNODE ptr

	dim as ASTNODE ptr expr = any

	dim as integer gtinparensonly = fbGetGtInParensOnly( )
	fbSetGtInParensOnly( TRUE )

	expr = cExpression( )

	fbSetGtInParensOnly( gtinparensonly )

	return expr

end function

'':::::
''ParentExpression=   '(' Expression ')' .
''
function cParentExpression _
	( _
		_
	) as ASTNODE ptr

	dim as ASTNODE ptr parexpr = any
	dim as integer eqinparensonly = any, gtinparensonly = any
	dim as integer idxinparensonly = any

	'' '('
	if( lexGetToken( ) <> CHAR_LPRNT ) then
		return NULL
	end if
	dim as LEX_LOCATION semantic_site = lexGetCurrentLocation( )

	lexSkipToken( )

	'' ++parent cnt
	parser.prntcnt += 1

	dim as integer is_opt = fbGetPrntOptional( )
	fbSetPrntOptional( FALSE )

	eqinparensonly = fbGetEqInParensOnly( )
	gtinparensonly = fbGetGtInParensOnly( )
	idxinparensonly = fbGetIdxInParensOnly( )
	fbSetEqInParensOnly( FALSE )
	fbSetGtInParensOnly( FALSE )
	fbSetIdxInParensOnly( FALSE )

	'' A call argument modifier can be inside leading parentheses. Stop
	'' looking once the argument expression itself starts.
	if( parser.arg_group_mode <> NULL ) then
		if( lexGetToken( ) <> CHAR_LPRNT ) then
			if( hMatch( FB_TK_BYVAL, LEXCHECK_POST_SUFFIX ) ) then
				*parser.arg_group_mode = FB_PARAMMODE_BYVAL
			end if
			parser.arg_group_mode = NULL
		end if
	end if
	parexpr = cExpression(  )
	parser.arg_group_mode = NULL

	fbSetEqInParensOnly( eqinparensonly )
	fbSetGtInParensOnly( gtinparensonly )
	fbSetIdxInParensOnly( idxinparensonly )

	if( parexpr = NULL ) then
		'' calling a SUB? it could be a BYVAL or nothing due the optional ()'s
		if( is_opt ) then
			return NULL
		end if

		errReport( FB_ERRMSG_EXPECTEDEXPRESSION )
		'' error recovery: skip until next ')', fake an expr
		hSkipUntil( CHAR_RPRNT, TRUE )
		return fbSemanticModelRecoveryNode( _
			astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
			"parser/expressions/parser-expr-atom.bas", __LINE__)
	end if

	'' ')'
	if( lexGetToken( ) = CHAR_RPRNT ) then
		'' These saved outer-parser constraints explain why some otherwise
		'' value-neutral parentheses are required by this grammar context.
		dim as integer group_context = 0
		if( eqinparensonly ) then group_context or= FB_SEM_GROUP_EQ
		if( gtinparensonly ) then group_context or= FB_SEM_GROUP_GT
		if( idxinparensonly ) then group_context or= FB_SEM_GROUP_INDEX
		if( is_opt ) then group_context or= FB_SEM_GROUP_OPTIONAL
		dim as longint operands = fbSemanticModelCaptureOperands(parexpr, NULL, "group", group_context, semantic_site)
		lexSkipToken( )
		fbSemanticModelAttachOperands(parexpr, operands)
		'' --parent cnt
		parser.prntcnt -= 1

	else
		'' not calling a SUB or parent cnt = 0?
		if( (is_opt = FALSE) or (parser.prntcnt = 0) ) then
			errReport( FB_ERRMSG_EXPECTEDRPRNT )
			'' error recovery: skip until next ')'
			hSkipUntil( CHAR_RPRNT, TRUE )
		end if
	end if

	return parexpr

end function

'':::::
private function hFindId_QB _
	( _
		byval base_parent as FBSYMBOL ptr, _
		byval chain_ as FBSYMCHAIN ptr _
	) as ASTNODE ptr

	dim as zstring ptr id = lexGetText( )
	dim as integer suffix = lexGetType( )
	dim as integer defdtype = symbGetDefType( id )

	do while( chain_ <> NULL )
		dim as FBSYMBOL ptr sym = chain_->sym
		dim as FBSYMBOL ptr var_sym = NULL

		'' no suffix?
		if( suffix = FB_DATATYPE_INVALID ) then

			do while( sym <> NULL )
				dim as integer is_match = TRUE
				'' is the original symbol suffixed?
				if( symbIsSuffixed( sym ) ) then
					'' if it's a VAR, lookup the default type (last DEF###) in
					'' the case symbol could not be found..
					if( symbGetClass( sym ) = FB_SYMBCLASS_VAR ) then
						if( defdtype = FB_DATATYPE_STRING ) then
							select case as const symbGetType( sym )
							case FB_DATATYPE_STRING, FB_DATATYPE_USTRING, FB_DATATYPE_FIXSTR, FB_DATATYPE_CHAR
								exit select

							case else
								is_match = FALSE
							end select
						else
							is_match = (symbGetType( sym ) = defdtype)
						end if
					end if
				end if

				if( is_match ) then
					select case as const symbGetClass( sym )
					case FB_SYMBCLASS_CONST
						return cConstant( sym )

					case FB_SYMBCLASS_PROC
						'' if it's a RTL func, the suffix is obligatory
						if( symbGetIsRTL( sym ) ) then
							is_match = (symbIsSuffixed( sym ) = FALSE)
						end if

						if( is_match ) then
							return cFunctionEx( base_parent, sym )
						end if

					case FB_SYMBCLASS_VAR
						if( var_sym = NULL ) then
							if( symbVarCheckAccess( sym ) ) then
								var_sym = sym
							end if
						end if

					case FB_SYMBCLASS_KEYWORD
						'' only if not suffixed
						if( symbIsSuffixed( sym ) = FALSE ) then
							return cQuirkFunction( sym )
						end if

					end select
				end if

				sym = sym->hash.next
			loop

		'' suffix..
		else
			do while( sym <> NULL )
				dim as integer is_match = any
				if( suffix = FB_DATATYPE_STRING ) then
					select case as const symbGetType( sym )
					case FB_DATATYPE_STRING, FB_DATATYPE_USTRING, FB_DATATYPE_FIXSTR, FB_DATATYPE_CHAR
						is_match = TRUE
					case else
						is_match = FALSE
					end select

				else
					is_match = (symbGetType( sym ) = suffix)

				end if

				if( is_match ) then
					select case as const symbGetClass( sym )
					case FB_SYMBCLASS_CONST
						return cConstant( sym )

					case FB_SYMBCLASS_PROC
						return cFunctionEx( base_parent, sym )

					case FB_SYMBCLASS_VAR
						if( var_sym = NULL ) then
							if( symbVarCheckAccess( sym ) ) then
								var_sym = sym
							end if
						end if

					case FB_SYMBCLASS_KEYWORD
						return cQuirkFunction( sym )

					end select

				else

					'' Special case for INPUT$()
					if( symbGetClass( sym ) = FB_SYMBCLASS_KEYWORD ) then
						if( sym->key.id = FB_TK_INPUT ) then

							if( suffix = FB_DATATYPE_STRING ) then
								return cQuirkFunction( sym )
							end if

						end if

					end if

				end if

				sym = sym->hash.next
			loop
		end if

		'' vars have the less priority than keywords and rtl procs
		if( var_sym <> NULL ) then
			return cVariableEx( var_sym, fbGetCheckArray( ) )
		end if

		chain_ = symbChainGetNext( chain_ )
	loop

	return NULL

end function

'':::::
private function hFindId _
	( _
		byval base_parent as FBSYMBOL ptr, _
		byval chain_ as FBSYMCHAIN ptr, _
		byval options as FB_PARSEROPT = 0 _
	) as ASTNODE ptr

	'' QB mode?
	if( env.clopt.lang = FB_LANG_QB ) then
		return hFindId_QB( base_parent, chain_ )
	end if

	do while( chain_ <> NULL )
		dim as FBSYMBOL ptr sym = chain_->sym
		do while( sym <> NULL )
			select case as const symbGetClass( sym )
			case FB_SYMBCLASS_CONST
				return cConstant( sym )

			case FB_SYMBCLASS_PROC
				return cFunctionEx( base_parent, sym, options )

			case FB_SYMBCLASS_VAR
				return cVariableEx( chain_, fbGetCheckArray( ) )

			case FB_SYMBCLASS_FIELD
				return cImplicitDataMember( base_parent, chain_, fbGetCheckArray( ), options )

			'' quirk-keyword?
			case FB_SYMBCLASS_KEYWORD
				'' BASE?
				if( lexGetToken() = FB_TK_BASE ) then
					return hBaseMemberAccess( )
				else
					return cQuirkFunction( sym )
				end if

			case FB_SYMBCLASS_STRUCT, FB_SYMBCLASS_CLASS
				if( symbGetCompCtorHead( sym ) ) then
					'' Disallow creating objects of abstract classes
					hComplainIfAbstractClass( FB_DATATYPE_STRUCT, sym )

					'' The written type is the renameable name in TYPE() construction.
					dim as LEX_LOCATION semantic_site = lexGetCurrentLocation( )
					fbSemanticModelExportBinding(sym, semantic_site, FALSE)

					'' skip ID, ctorCall() is also used by type<>(...)
					lexSkipToken( LEXCHECK_POST_SUFFIX )

					return cStrIdxOrMemberDeref( cCtorCall( sym, @semantic_site ) )
				end if

			case FB_SYMBCLASS_TYPEDEF
				'' typedef of a TYPE/CLASS?
				if( symbHasCtor( sym ) ) then
					'' Disallow creating objects of abstract classes
					hComplainIfAbstractClass( FB_DATATYPE_STRUCT, symbGetSubtype( sym ) )

					'' Bind the alias that was written, not only its underlying UDT.
					dim as LEX_LOCATION semantic_site = lexGetCurrentLocation( )
					fbSemanticModelExportBinding(sym, semantic_site, FALSE)

					'' skip ID, ctorCall() is also used by type<>(...)
					lexSkipToken( LEXCHECK_POST_SUFFIX )

					return cStrIdxOrMemberDeref( cCtorCall( symbGetSubtype( sym ), @semantic_site ) )
				end if

			case FB_SYMBCLASS_RESERVED
				errReport( FB_ERRMSG_ILLEGALUSEOFRESERVEDSYMBOL )

			end select

			sym = sym->hash.next
		loop

		chain_ = symbChainGetNext( chain_ )
	loop

	return NULL

end function

'':::::
'' BaseMemberAccess = (BASE '.')+ ID
''
''
private function hBaseMemberAccess _
	( _
		_
	) as ASTNODE ptr

	'' hFindId has already matched BASE.  Consume it only after checking the method.

	var proc = parser.currproc

	'' not inside a method?
	if( symbIsMethod( proc ) = FALSE ) then
		errReport( FB_ERRMSG_ILLEGALOUTSIDEAMETHOD )
		'' error recovery: skip stmt, return
		hSkipStmt( )
		return fbSemanticModelRecoveryNode( _
			astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
			"parser/expressions/parser-expr-atom.bas", __LINE__)
	end if

	var parent = symbGetNamespace( proc )

	'' is class derived?
	var base_ = parent->udt.base

	do
		if( base_ = NULL ) then
			errReport( FB_ERRMSG_CLASSNOTDERIVED )
			'' error recovery: skip stmt, return
			hSkipStmt( )
			return fbSemanticModelRecoveryNode( _
				astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
				"parser/expressions/parser-expr-atom.bas", __LINE__)
		end if

		'' BASE
		lexSkipToken( LEXCHECK_NOPERIOD or LEXCHECK_POST_SUFFIX )

		'' '.'
		if( hMatch( CHAR_DOT ) = FALSE ) then
			errReport( FB_ERRMSG_EXPECTEDPERIOD )
			hSkipStmt( )
			return fbSemanticModelRecoveryNode( _
				astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
				"parser/expressions/parser-expr-atom.bas", __LINE__)
		end if

		'' (BASE '.')?
		if( lexGetToken() <> FB_TK_BASE ) then
			exit do
		end if

		base_ = symbGetSubtype( base_ )->udt.base
	loop

	dim as FBSYMCHAIN chain_ = (base_, NULL, FALSE)
	return hFindId( symbGetSubtype( base_ ), @chain_, FB_PARSEROPT_EXPLICITBASE )
end function

private function hCheckId _
	( _
		byval base_parent as FBSYMBOL ptr, _
		byval chain_ as FBSYMCHAIN ptr _
	) as ASTNODE ptr

	dim as ASTNODE ptr expr = any

	'' declared id?
	if( chain_ <> NULL ) then
		expr = hFindId( base_parent, chain_ )
		if( expr ) then
			return expr
		end if
	end if

	'' If there's a namespace prefix, cIdentifier() should have parsed it
	'' and the id, and verified that the id exists in that namespace. And
	'' then hFindId() should have succeeded. Otherwise the namespace would
	'' be lost here.
	assert( (base_parent = NULL) or (errGetCount( ) > 0) )

	'' Undeclared identifiers in PP expressions are upper-cased and then
	'' turned into string literals, allowing them to be compared
	if( fbGetIsPP( ) ) then
		dim as LEX_LOCATION semantic_site = lexGetCurrentLocation( )
		dim as longint semantic_nonphysical = lexGetNonphysicalTokenCount( )
		dim as string semantic_spelling = *lexGetText( )
		expr = astNewCONSTstr( ucase( *lexGetText( ) ) )
		lexSkipToken( )
		fbSemanticModelPPIdentifier(expr, NULL, semantic_spelling, semantic_site, semantic_nonphysical)
		return expr
	end if

	'' try to alloc an implicit variable..
	if( env.clopt.lang <> FB_LANG_QB ) then
		if( lexGetClass( ) <> FB_TKCLASS_IDENTIFIER ) then
			return NULL
		end if
	end if

	if( fbLangOptIsSet( FB_LANG_OPT_IMPLICIT ) = FALSE ) then
		errReportNotAllowed( FB_LANG_OPT_IMPLICIT, _
							 FB_ERRMSG_IMPLICITVARSONLYVALIDINLANG )
		return NULL
	end if

	return cVariableEx( cast( FBSYMCHAIN ptr, NULL ), fbGetCheckArray( ) )
end function

'' Atom  =  Constant | Function | QuirkFunction | Variable | Literal .
function cAtom _
	( _
		byval base_parent as FBSYMBOL ptr, _
		byval chain_ as FBSYMCHAIN ptr _
	) as ASTNODE ptr

	dim as integer tk_class = any

	if( chain_ = NULL ) then
		tk_class = lexGetClass( )
	else
		tk_class = FB_TKCLASS_IDENTIFIER
	end if

	select case as const tk_class
	case FB_TKCLASS_IDENTIFIER, FB_TKCLASS_QUIRKWD, FB_TKCLASS_KEYWORD
		if( chain_ = NULL ) then
			chain_ = cIdentifier( base_parent, FB_IDOPT_DEFAULT or FB_IDOPT_ALLOWSTRUCT )
		end if

		return hCheckId( base_parent, chain_ )

	case FB_TKCLASS_OPERATOR
		'' QB quirks..
		if( env.clopt.lang = FB_LANG_QB ) then
			return hCheckId( base_parent, lexGetSymChain( ) )
		end if

	case FB_TKCLASS_NUMLITERAL
		return cNumLiteral( )

	case FB_TKCLASS_STRLITERAL
		return cStrLiteral( )

	case FB_TKCLASS_DELIMITER
		'' '.'?
		if( lexGetToken( ) <> CHAR_DOT ) then
			return FALSE
		end if

		'' inside a WITH block?
		if( parser.stmt.with ) then
			'' not '..'?
			if( lexGetLookAhead( 1, LEXCHECK_NOPERIOD ) <> CHAR_DOT ) then
				return cWithVariable( fbGetCheckArray( ) )
			end if
		end if

		'' global namespace access..
		chain_ = cIdentifier( base_parent, FB_IDOPT_DEFAULT or FB_IDOPT_ALLOWSTRUCT )
		if( chain_ <> NULL ) then
			return hFindId( base_parent, chain_ )
		end if

	end select

	return NULL
end function

'' end of parser/expressions/parser-expr-atom.bas
