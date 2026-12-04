'' Project: FreeBASIC compiler - BASIC statement grammar
'' -----------------------------------------
''
'' File: parser/statements/parser-compound-with.bas
''
'' Purpose:
''
''     Parse wITH..END WITH compound statement parsing.
''
'' Responsibilities:
''
''     - parse statement syntax and track compound statement nesting
''     - build control flow and preserve source-level diagnostics
''
'' This file intentionally does NOT contain:
''
''     - symbol storage allocation or machine instruction encoding
''

'' WITH..END WITH compound statement parsing
''
'' chng: sep/2004 written [v1ctor]


#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "parser/parser.bi"
#include once "ast/ast.bi"
#include once "tooling/semantic-constructs.bi"

declare function fbSemanticModelEnabled( ) as integer
declare sub fbSemanticModelExportTemporaryDestructorForRange _
	( _
		byval owner as FBSYMBOL ptr, _
		byval target as FBSYMBOL ptr, _
		byval source_range as AST_SEMANTIC_SOURCE_RANGE ptr _
	)

'' Visit all the vars in the given scope, and ...
'' * remove the TEMP flag from all of them (so they'll no longer be
''   treated as living in the current statement only)
'' * remove them from the AST dtor list (so they won't be automatically
''   destroyed at the next astAdd() anymore)
'' * build DECL nodes for them (for the C backend)
private function hExtendTempLifeTime( byval scp as FBSYMBOL ptr ) as ASTNODE ptr
	dim as ASTNODE ptr t = NULL

	assert( symbIsScope( scp ) )
	var sym = symbGetScopeSymbTbHead( scp )
	while( sym )

		if( symbIsVar( sym ) ) then
			assert( symbIsTemp( sym ) )
			assert( sym->stats and FB_SYMBSTATS_IMPLICIT )

			astDtorListDel( sym )

			sym->attrib and= not FB_SYMBATTRIB_TEMP

			t = astNewLINK( t, astNewDECL( sym, FALSE ), AST_LINK_RETURN_RIGHT )
		end if

		sym = sym->next
	wend

	assert( astDtorListIsEmpty( ) )
	function = t
end function

'' WithStmtBegin  =  WITH Variable .
sub cWithStmtBegin( )
	dim as FBSYMBOL ptr sym = any
	dim as ASTNODE ptr expr = any
	dim as integer is_ptr = any, options = any
	dim as FB_CMPSTMTSTK ptr stk = any
	dim as AST_SEMANTIC_SOURCE_RANGE semantic_source_range

	'' WITH
	lexSkipToken( LEXCHECK_POST_SUFFIX )

	''
	'' Open an implicit scope.
	''
	'' It will enclose any temporaries from the WITH expression. We can
	'' easily check the scope to detect them, remove the TEMP flag, and then
	'' the scope will ensure to destroy them at scope breaks/end.
	''
	'' The scope must be created before parsing the expression given to
	'' WITH, otherwise any temporaries it uses would be destroyed too
	'' early by astScopeBegin() because that flushes the AST dtor list.
	''
	var scopenode = astScopeBegin( )
	if( scopenode = NULL ) then
		errReport( FB_ERRMSG_RECLEVELTOODEEP )
	end if

	'' UDT variable/expression. We can accept ...
	''  * plain variable accesses, array elements, DEREF expressions
	''  * even function calls, which (due to returning a UDT) have the
	''    result in a variable anyways, or can be copied to one via
	''    astBuildCallResultUdt())
	''  * and anything else that represents a temp var, e.g. type<UDT>(...)
	''    expressions a.k.a. TYPEINI/CALLCTOR
	'' Since we're only accepting UDTs anyways, we don't even need that many
	'' checks. An UDT expression will always be a var/deref in the end.
	expr = cExpression( @semantic_source_range )
	dim as longint semantic_receiver_expression = 0
	if( expr <> NULL ) then semantic_receiver_expression = expr->semantic_expression
	if( expr = NULL ) then
		errReport( FB_ERRMSG_EXPECTEDIDENTIFIER )
		'' error recovery: fake a var
		expr = astNewVAR( symbAddTempVar( FB_DATATYPE_INTEGER ) )
	else
		'' not an UDT?
		if( typeGetDtAndPtrOnly( astGetFullType( expr ) ) <> FB_DATATYPE_STRUCT ) then
			errReport( FB_ERRMSG_INVALIDDATATYPES )
			expr = astNewVAR( symbAddTempVar( FB_DATATYPE_INTEGER ) )
		else
			if( astIsCALL( expr ) ) then
				expr = astBuildCallResultUdt( expr )
			end if
		end if
	end if

	'' Turn TYPEINI trees into real assignments.  Since TYPEINIs will be assigned
	'' to temporary variables, this must be done before we extend the lifetime
	'' of the temporary variables below.
	expr = astTypeIniUpdate( expr )

	''
	'' Turn the vars in the given scope from TEMPs into normal (but still
	'' implicit) vars, remove them from the AST dtor list, and build a DECL
	'' node for each one. But without calling ctors/doing default
	'' initialization, because the expression has already done that.
	''
	'' This way we "extend the lifetime" of all the temp vars in the WITH
	'' expression.
	''
	'' This must be done before any astAdd()'s, otherwise the AST dtor list
	'' flush would generate dtor calls for the temp vars immediately.
	'' We only want that to happen at scope breaks/end though (and for that,
	'' the vars mustn't have the TEMP flag).
	''
	'' The temporary destructors are now scope-owned, so they no longer pass
	'' through astDtorListFlush(). Preserve the creating WITH expression as
	'' comparison-only provenance before the temp symbols lose their lifetime
	'' marker and are promoted to implicit locals.
	if( fbSemanticModelEnabled( ) ) then
		var temp = symbGetScopeSymbTbHead( scopenode->sym )
		while( temp )
			if( symbIsVar( temp ) and symbHasDtor( temp ) ) then
				var subtype = symbGetSubtype( temp )
				if( (subtype <> NULL) andalso symbIsStruct( subtype ) ) then
					var dtor = symbGetCompDtor1( subtype )
					if( dtor <> NULL ) then
						fbSemanticModelExportTemporaryDestructorForRange( _
							subtype, dtor, @semantic_source_range )
					end if
				end if
			end if
			temp = temp->next
		wend
	end if

	var t = hExtendTempLifeTime( scopenode->sym )

	var effectiveexpr = astGetEffectiveNode( expr )
	if( astIsVAR( effectiveexpr ) ) then
		'' If it's a simple VAR access, we can just access the
		'' corresponding variable from inside the WITH.
		sym = astGetSymbol( effectiveexpr )
		is_ptr = FALSE
		t = astNewLINK( t, astRebuildWithoutEffectivePart( expr ), AST_LINK_RETURN_RIGHT )
	else
		'' Otherwise, take a reference (a pointer that will be deref'ed
		'' for accesses from inside the WITH block)
		''    dim temp as typeof( expr ) ptr = @expr
		assert( astCanTakeAddrOf( expr ) )
		expr = astNewADDROF( expr )

		options = 0
		if( fbLangOptIsSet( FB_LANG_OPT_SCOPE ) = FALSE ) then
			options or= FB_SYMBOPT_UNSCOPE
		end if

		sym = symbAddImplicitVar( astGetFullType( expr ), astGetSubType( expr ), options )

		if( options and FB_SYMBOPT_UNSCOPE ) then
			astAddUnscoped( astNewDECL( sym, TRUE ) )
			t = astNewLINK( t, astNewASSIGN( astNewVAR( sym ), expr ), AST_LINK_RETURN_RIGHT )
		else
			t = astNewLINK( t, astNewDECL( sym, FALSE ), AST_LINK_RETURN_RIGHT )
			t = astNewLINK( t, astNewASSIGN( astNewVAR( sym ), expr, AST_OPOPT_ISINI ), AST_LINK_RETURN_RIGHT )
		end if

		is_ptr = TRUE
	end if

	astAdd( t )

	'' Create new WITH context on the statement stack
	stk = cCompStmtPush( FB_TK_WITH )
	stk->with.sym = sym
	stk->with.is_ptr = is_ptr
	stk->scopenode = scopenode
	if( (stk <> NULL) and (scopenode <> NULL) ) then _
		fbSemanticModelWithReceiverInput(stk->semantic_identity, semantic_receiver_expression, _
			stk->with.sym, stk->with.is_ptr, scopenode->sym)
end sub

'' WithStmtEnd  =  END WITH .
sub cWithStmtEnd( )
	dim as FB_CMPSTMTSTK ptr stk = any

	stk = cCompStmtGetTOS( FB_TK_WITH )
	if( stk = NULL ) then
		hSkipStmt( )
		exit sub
	end if

	'' END WITH
	lexSkipToken( LEXCHECK_POST_SUFFIX )
	lexSkipToken( LEXCHECK_POST_SUFFIX )

	'' Close implicit scope
	if( stk->scopenode <> NULL ) then
		astScopeEnd( stk->scopenode )
	end if

	'' Restore the previous WITH context
	cCompStmtPop( stk )
end sub

'' end of parser/statements/parser-compound-with.bas
