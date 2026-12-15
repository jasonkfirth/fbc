'' Project: FreeBASIC compiler - BASIC statement grammar
'' -----------------------------------------
''
'' File: parser/statements/parser-compound-select-const.bas
''
'' Purpose:
''
''     Parse SELECT CASE AS CONST..CASE..END SELECT compound statement parsing.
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

'' SELECT CASE AS CONST..CASE..END SELECT compound statement parsing
''
'' chng: sep/2004 written [v1ctor]

#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "parser/parser.bi"
#include once "ast/ast.bi"
#include once "runtime/rtl.bi"
#include once "tooling/semantic-constructs.bi"
#include once "tooling/semantic-recovery.bi"

type SELECTCTX
	base        as integer
	casevalues(0 to FB_MAXJUMPTBSLOTS-1) as ulongint
	caselabels(0 to FB_MAXJUMPTBSLOTS-1) as FBSYMBOL ptr
end type

'' Module state: SELECT CASE parsing owns this context for the current statement.
dim shared ctx as SELECTCTX

sub parserSelConstStmtInit( )
	ctx.base = 0
end sub

sub parserSelConstStmtEnd( )
end sub

'':::::
''SelConstStmtBegin =   SELECT CASE AS CONST Expression{int} .
''
sub cSelConstStmtBegin()
	dim as ASTNODE ptr expr
	dim as FBSYMBOL ptr sym, el, cl
	dim as FB_CMPSTMTSTK ptr stk
	dim as integer options = any
	dim as integer dtype = any

	''
	'' Open outer scope (perhaps not really needed, but done to match the
	'' normal SELECT CASE, also the scope might help with stack usage)
	''
	'' The scope must be created before parsing the expression given to
	'' SELECT, otherwise any temporaries it uses would be destroyed too
	'' early by astScopeBegin() because that flushes the AST dtor list.
	''
	dim as ASTNODE ptr outerscopenode = astScopeBegin( )

	'' Expression
	expr = cExpression( )
	if( expr = NULL ) then
		errReport( FB_ERRMSG_EXPECTEDEXPRESSION )
		'' error recovery: fake an expr
		expr = fbSemanticModelRecoveryNode( _
			astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
			"parser/statements/parser-compound-select-const.bas", __LINE__)
	end if

	if( astGetDataClass( expr ) <> FB_DATACLASS_INTEGER ) then
		astDelTree( expr )
		expr = NULL

	'' CHAR and WCHAR literals are also from the INTEGER class
	else
		select case astGetDataType( expr )
		case FB_DATATYPE_CHAR, FB_DATATYPE_WCHAR
			'' don't allow, unless it's a deref pointer
			if( astIsDEREF( expr ) = FALSE ) then
				astDelTree( expr )
				expr = NULL
			end if
		end select
	end if

	if( expr = NULL ) then
		errReport( FB_ERRMSG_INVALIDDATATYPES )
		'' error recovery: fake an expr
		expr = fbSemanticModelRecoveryNode( _
			astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
			"parser/statements/parser-compound-select-const.bas", __LINE__)
	end if

	'' keep track of original data type
	dim as longint semantic_expression = expr->semantic_expression
	dtype = astGetDataType( expr )

	if( dtype <> FB_DATATYPE_UINT ) then
		if( typeGetSize( dtype ) <= typeGetSize( FB_DATATYPE_UINT ) ) then
			expr = astNewCONV( FB_DATATYPE_UINT, NULL, expr )
		else
			expr = astNewCONV( FB_DATATYPE_ULONGINT, NULL, expr )
		end if
	end if

	'' remap CHAR and WCHAR to work with cConstIntExpr()
	select case dtype
	case FB_DATATYPE_CHAR, FB_DATATYPE_WCHAR
		dtype = typeGetRemapType( dtype )
	end select

	'' add labels
	el = symbAddLabel( NULL, FB_SYMBOPT_NONE )
	cl = symbAddLabel( NULL, FB_SYMBOPT_NONE )

	options = 0
	if( fbLangOptIsSet( FB_LANG_OPT_SCOPE ) = FALSE ) then
		options or= FB_SYMBOPT_UNSCOPE
	end if

	'' dim temp as uinteger = expr
	sym = symbAddImplicitVar( astGetDataType( expr ), NULL, options )

	'' a) Don't bother clearing the temp var, it's just an integer
	'' b) Silence "branch crossing" warnings, the temp var won't be
	''    accessed anymore once a CASE was entered anyways
	symbSetDontInit( sym )

	if( options and FB_SYMBOPT_UNSCOPE ) then
		astAddUnscoped( astNewDECL( sym, TRUE ) )
		astAdd( astNewASSIGN( astNewVAR( sym ), expr ) )
	else
		astAdd( astNewLINK( _
			astNewDECL( sym, FALSE ), _
			astNewASSIGN( astNewVAR( sym ), expr, AST_OPOPT_ISINI ), AST_LINK_RETURN_NONE ) )
	end if

	'' skip the statements
	astAdd( astNewBRANCH( AST_OP_JMP, cl ) )

	'' push to stmt stack
	stk = cCompStmtPush( FB_TK_SELECT, _
	                     FB_CMPSTMT_MASK_NOTHING )  '' nothing allowed but CASE's
	stk->select.isconst = TRUE
	stk->select.sym = sym
	stk->select.casecnt = 0
	stk->select.const_.base = ctx.base
	stk->select.const_.deflabel = NULL
	stk->select.const_.dtype = dtype
	stk->select.const_.bias = 0
	stk->select.cmplabel = cl
	stk->select.endlabel = el
	fbSemanticModelSelectInput(stk->semantic_identity, semantic_expression, sym, TRUE)
	stk->select.outerscopenode = outerscopenode
end sub

private function hSelConstAddCase _
	( _
		byval swtbase as integer, _
		byval value as ulongint, _
		byval label as FBSYMBOL ptr _
	) as integer

	'' no free slots left?
	if( ctx.base >= FB_MAXJUMPTBSLOTS ) then
		return FALSE
	end if

	'' find the slot using bin-search
	var high = ctx.base - swtbase
	var low  = -1

	do while( high - low > 1 )
		dim as integer probe = low + (high - low) \ 2
		var v = ctx.casevalues(swtbase+probe)
		if( v < value ) then
			low = probe
		elseif( v > value ) then
			high = probe
		else
			return FALSE
		end if
	loop

	'' move up tail items to free a slot at swtbase+high
	for i as integer = ctx.base to swtbase+high+1 step -1
		ctx.casevalues(i) = ctx.casevalues(i-1)
		ctx.caselabels(i) = ctx.caselabels(i-1)
	next

	'' insert new item
	ctx.casevalues(swtbase+high) = value
	ctx.caselabels(swtbase+high) = label
	ctx.base += 1

	return TRUE
end function

'' cSelConstStmtNext  =  CASE (ELSE | (ConstExpression{int} (',' ConstExpression{int})*)) .
sub cSelConstStmtNext( byval stk as FB_CMPSTMTSTK ptr )
	'' CASE
	lexSkipToken( LEXCHECK_POST_SUFFIX )

	if( stk = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	'' end scope
	if( stk->scopenode <> NULL ) then
		astScopeEnd( stk->scopenode )
	end if

	if( stk->select.casecnt > 0 ) then
		'' break from block
		astAdd( astNewBRANCH( AST_OP_JMP, stk->select.endlabel ) )
	end if

	'' ELSE?
	if( lexGetToken( ) = FB_TK_ELSE ) then
		lexSkipToken( LEXCHECK_POST_SUFFIX )

		stk->select.const_.deflabel = symbAddLabel( NULL )
		astAdd( astNewLABEL( stk->select.const_.deflabel ) )

		'' begin scope
		stk->scopenode = astScopeBegin( )

		stk->select.casecnt = -1
		fbSemanticModelSelectClause(stk->semantic_identity, TRUE, 0)

		return
	end if

	'' ConstExpression{int} ((',' | TO) ConstExpression{int})*
	var swtbase = stk->select.const_.base

	'' add label
	var label = symbAddLabel( NULL, FB_SYMBOPT_NONE )
	dim as integer semantic_alternatives = 0

	do
		'' ConstExpression{int}
		dim as ASTNODE ptr first_input = cExpression( )
		dim as longint first_expression = 0, last_expression = 0
		if( first_input <> NULL ) then first_expression = first_input->semantic_expression
		dim as ulongint value = cConstIntExprRanged( first_input, stk->select.const_.dtype )
		dim as ulongint selected_first = value
		dim as ulongint selected_last = value
		dim as string semantic_kind = "value"

		'' first case?
		if( swtbase = ctx.base ) then
			'' we initially set the bias to the first value minus
			'' FB_MAXJUMPTBSLOTS.  This allows us to compare range values
			'' (fromvalue <= tovalue ) and check if ranges are too
			'' large.  Later, in cSelConstStmtEnd() we will adjust the
			'' bias to the lowest valid range value seen.

			'' In terms of values used by the user:
			'' minimum := bias
			'' initial := bias + FB_MAXJUMPTBSLOTS
			'' maximum := bias + FB_MAXJUMPTBSLOTS*2

			stk->select.const_.bias = value - FB_MAXJUMPTBSLOTS
		end if

		'' bias the value
		value -= stk->select.const_.bias

		'' TO?
		dim as ulongint tovalue
		if( lexGetToken( ) = FB_TK_TO ) then
			lexSkipToken( LEXCHECK_POST_SUFFIX )

			'' ConstExpression{int}
			dim as ASTNODE ptr last_input = cExpression( )
			if( last_input <> NULL ) then last_expression = last_input->semantic_expression
			semantic_kind = "range"
			tovalue = cConstIntExprRanged( last_input, stk->select.const_.dtype )
			selected_last = tovalue
			tovalue -= stk->select.const_.bias

			if( tovalue < value ) then
				errReport( FB_ERRMSG_INVALIDCASERANGE )
				tovalue = value
			end if

		else
			tovalue = value
		end if

		semantic_alternatives += 1
		fbSemanticModelSelectAlternative(stk->semantic_identity, semantic_alternatives, semantic_kind, AST_OP_EQ, _
			first_expression, last_expression, lexGetToken( ) <> CHAR_COMMA)
		fbSemanticModelSelectConstant(stk->semantic_identity, semantic_alternatives, stk->select.const_.dtype, _
			selected_first, selected_last, stk->select.const_.bias)

		'' The range includes both endpoints. Compare the distance so even
		'' a full-width range cannot wrap while computing its slot count.
		if( (ctx.base >= FB_MAXJUMPTBSLOTS) orelse _
		    ((tovalue - value) >= culngint( FB_MAXJUMPTBSLOTS - ctx.base )) ) then
			errReport( FB_ERRMSG_RANGETOOLARGE )
			continue do
		end if

		assert( tovalue >= value )

		'' check if emitted jump table would be too large. Even without this check,
		'' emitter can still build a valid jump table, as it will fill in gaps
		'' between ranges, however we limit the size here, as it might end up
		''  unreasonably large.
		if( (value >= FB_MAXJUMPTBSLOTS*2) orelse (tovalue >= FB_MAXJUMPTBSLOTS*2) ) then
			errReport( FB_ERRMSG_RANGETOOLARGE )
			continue do
		end if

		'' Add Case values in range
		do
			if( hSelConstAddCase( swtbase, value, label ) = FALSE ) then
				if( ctx.base >= FB_MAXJUMPTBSLOTS ) then
					errReport( FB_ERRMSG_TOOMANYLABELS )
				else
					errReport( FB_ERRMSG_DUPDEFINITION )
				end if
				exit do
			end if

			'' "Early" exit check to avoid overflow problems
			if( value = tovalue ) then
				exit do
			end if
			value += 1
		loop

	loop while( hMatch( CHAR_COMMA ) )
	fbSemanticModelSelectClause(stk->semantic_identity, FALSE, semantic_alternatives)

	''
	astAdd( astNewLABEL( label ) )

	'' begin scope
	stk->scopenode = astScopeBegin( )

	stk->select.casecnt += 1
end sub

'' SelConstStmtEnd =   END SELECT .
sub cSelConstStmtEnd( byval stk as FB_CMPSTMTSTK ptr )
	dim as FBSYMBOL ptr deflabel = any

	'' END SELECT
	lexSkipToken( LEXCHECK_POST_SUFFIX )
	lexSkipToken( LEXCHECK_POST_SUFFIX )

	if( stk = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	deflabel = stk->select.const_.deflabel
	if( deflabel = NULL ) then
		deflabel = stk->select.endlabel
	end if

	'' end scope
	if( stk->scopenode <> NULL ) then
		astScopeEnd( stk->scopenode )
	end if

	'' break from block
	astAdd( astNewBRANCH( AST_OP_JMP, stk->select.endlabel ) )

	'' emit comp label
	astAdd( astNewLABEL( stk->select.cmplabel ) )

	'' re-bias case values and set max value
	'' An empty inner SELECT can start one past the last slot when its
	'' parent used the entire table.  astNewJMPTB copies only live slots.
	dim as ulongint ptr values = NULL
	dim as FBSYMBOL ptr ptr labels = NULL
	var labelcount = ctx.base - stk->select.const_.base
	dim as ulongint span = 0
	if( labelcount > 0 ) then
		values = @ctx.casevalues(stk->select.const_.base)
		labels = @ctx.caselabels(stk->select.const_.base)
		dim as ulongint adjust_bias = *values
		for i as integer = stk->select.const_.base to ctx.base - 1
			ctx.casevalues(i) -= adjust_bias
			if( ctx.casevalues(i) > span ) then
				span = ctx.casevalues(i)
			end if
		next
		stk->select.const_.bias += adjust_bias
	end if

	'' Jump table too large? We haven't overflowed any internal structures
	'' and the emitter will produce valid code, but to be consistent with
	'' limits and documentation, report an error.
	if( span >= FB_MAXJUMPTBSLOTS ) then
		errReport( FB_ERRMSG_TOOMANYLABELS )
	end if

	fbSemanticModelSelectTable(stk->semantic_identity, stk->select.const_.dtype, stk->select.sym, _
		stk->select.const_.bias, span, labelcount)
	astAdd( astBuildJMPTB( stk->select.sym, _
	                       values, labels, labelcount, _
	                       deflabel, _
	                       stk->select.const_.bias, span ) )

	ctx.base = stk->select.const_.base

	'' emit exit label
	astAdd( astNewLABEL( stk->select.endlabel ) )

	'' Close the outer scope block
	if( stk->select.outerscopenode <> NULL ) then
		astScopeEnd( stk->select.outerscopenode )
	end if

	'' pop from stmt stack
	cCompStmtPop( stk )
end sub

'' end of parser/statements/parser-compound-select-const.bas
