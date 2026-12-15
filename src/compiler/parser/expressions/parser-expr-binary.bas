'' Project: FreeBASIC compiler - BASIC expression grammar
'' -----------------------------------------
''
'' File: parser/expressions/parser-expr-binary.bas
'' The module owns the inactive location record. Callers can release ordinary
'' locations but must leave the shared sentinel intact.
'' Ownership: The expression parser releases its source locations on success and recovery.
''
'' Purpose:
''
''     Parse binary operator precedence and preserve typed expression source
''     facts.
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

'' Project: FreeBASIC Compiler
'' -------------------------
''
'' File: parser-expr-binary.bas
''
'' Purpose:
''
''     Parse relational and binary expressions using the compiler's
''     precedence rules and produce their resolved AST forms.
''
'' Responsibilities:
''
''     - parse the binary operator precedence levels
''     - construct compiler AST nodes for relational and binary operations
''     - retain parser-known source ranges for semantic expression records
''
'' This file intentionally does NOT contain:
''
''     - semantic sidecar serialization or schema validation
''     - compiler command-line option handling
''     - source-level editor refactoring rules
''
'' binary operators (+, \, MOD, ...) parsing
''
'' chng: sep/2004 written [v1ctor]


#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "parser/parser.bi"
#include once "ast/ast.bi"
#include once "runtime/rtl.bi"
#include once "tooling/semantic-hooks.bi"
#include once "tooling/semantic-expressions.bi"
#include once "tooling/semantic-recovery.bi"
#include once "parser/expressions/source-comparison-warnings.bi"

private type EXPRESSION_SOURCE_LOCATIONS
	source_start as LEX_LOCATION
	source_end as LEX_LOCATION
	operation_site as LEX_LOCATION
end type

'' Source locations include a complete filename. Keeping three of them in
'' every recursive precedence frame exhausts the host stack for nested casts.
'' Only semantic export needs distinct records. Each invocation releases its
'' allocation before returning, including error recovery. Output-form lexer
'' calls also keep aggregate return buffers out of recursive parser frames.
'' The inactive record is shared read-only by the single-threaded parser.
dim shared as EXPRESSION_SOURCE_LOCATIONS inactive_expression_sources

private function hNewExpressionSources( ) as EXPRESSION_SOURCE_LOCATIONS ptr
	if( fbSemanticModelEnabled( ) ) then
		return xcallocate( len( EXPRESSION_SOURCE_LOCATIONS ) )
	end if
	return @inactive_expression_sources
end function

private sub hFreeExpressionSources( byval sites as EXPRESSION_SOURCE_LOCATIONS ptr )
	if( sites <> @inactive_expression_sources ) then
		deallocate( sites )
	end if
end sub

'' Capture typed operands before astNewBOP folds, promotes, or consumes them.
'' The parser still owns the actual operation and its source token; tooling
'' observes these inputs without rebuilding or resolving the operation again.
private function hSourceBinaryOperation _
	( byval op as integer, byval left_expr as ASTNODE ptr, byval right_expr as ASTNODE ptr, _
	  byref source as LEX_LOCATION, byval extra as FBSYMBOL ptr = NULL, _
	  byval options as AST_OPOPT = AST_OPOPT_DEFAULT ) as ASTNODE ptr
	var comparison_fixed = hSourceComparisonFixed(op, left_expr, right_expr)
	dim as longint operands = fbSemanticModelCaptureOperands(left_expr, right_expr, "binary", op, source)
	dim as ASTNODE ptr result = astNewBOPWithOperands(op, left_expr, right_expr, extra, options, operands)
	if( comparison_fixed and (result <> NULL) ) then errReportWarn(FB_WARNINGMSG_COMPARISONRANGE)
	fbSemanticModelAttachOperands(result, operands)
	return result
end function

declare function fbSemanticModelExpressionsOnlyEnabled( ) as integer
declare sub fbSemanticModelAssociateTemporaryDestructors _
	( _
		byval generation as ulongint, _
		byref source_start as LEX_LOCATION, _
		byref source_end as LEX_LOCATION, _
		byval nonphysical_tokens_at_start as longint, _
		byval nonphysical_tokens_at_end as longint, _
		byval expression as ASTNODE ptr _
	)
declare sub fbSemanticModelSetExpressionOperatorOverride _
	( _
		byref source_start as LEX_LOCATION, _
		byref source_end as LEX_LOCATION, _
		byval operator_override as integer _
	)
declare sub fbSemanticModelExportParserExpression _
	( _
		byval expr as ASTNODE ptr, _
		byref source_start as LEX_LOCATION, _
		byref source_end as LEX_LOCATION, _
		byval nonphysical_tokens_at_start as longint, _
		byval nonphysical_tokens_at_end as longint, _
		byval semantic_operator_override as integer = -1, _
		byval force_nonphysical_range as integer = FALSE _
	)

'' A later operator in the same loop can fold the current AST. Export the
'' completed prefix first so the source range keeps its compiler-selected type.
private sub hSemanticModelExportCurrentExpression _
	( _
		byval expr as ASTNODE ptr, _
		byref source_start as LEX_LOCATION, _
		byval nonphysical_tokens_at_start as longint, _
		byval semantic_operator_override as integer = -1 _
	)
	if( expr = NULL ) then exit sub
	dim as LEX_LOCATION source_end = lexGetLastLocation( )
	fbSemanticModelExportParserExpression(expr, source_start, source_end, _
		nonphysical_tokens_at_start, lexGetNonphysicalTokenCount( ), _
		semantic_operator_override)
end sub

'' Some built-in operators are normalized to a different BOP by astNewBOP().
'' Preserve the parser-selected operation only when the resulting AST still
'' has an operator node whose opcode no longer represents that source operator.
private function hSemanticModelLoweredBinaryOperator _
	( _
		byval expr as ASTNODE ptr, _
		byval source_operator as integer _
	) as integer
	if( (expr = NULL) orelse (expr->class = AST_NODECLASS_CONST) ) then return -1
	if( expr->class = AST_NODECLASS_BOP ) then
		if( expr->op.op = source_operator ) then return -1
	elseif( expr->class = AST_NODECLASS_CALL ) then
		if( (expr->sym <> NULL) andalso symbIsOperator(expr->sym) ) then return -1
	end if
	return source_operator
end function

declare function cLogOrExpression _
	( _
		_
	) as ASTNODE ptr

declare function cLogAndExpression _
	( _
		_
	) as ASTNODE ptr

declare function cIsExpression _
	( _
		byval semantic_operator as integer ptr _
	) as ASTNODE ptr

'':::::
''Expression      =   LogExpression .
''
function cExpression _
	( _
		byval semantic_source_range as AST_SEMANTIC_SOURCE_RANGE ptr _
	) as ASTNODE ptr

	dim as integer last_isexpr = fbGetIsExpression( )
	dim as ASTNODE ptr expr
	dim as EXPRESSION_SOURCE_LOCATIONS ptr source_locations = hNewExpressionSources( )
	dim byref as LEX_LOCATION source_start = source_locations->source_start
	dim byref as LEX_LOCATION source_end = source_locations->source_end
	dim as longint nonphysical_tokens_at_start, nonphysical_tokens_at_end
	dim as integer export_semantics = fbSemanticModelEnabled( )
	dim as integer capture_source_range = export_semantics
	dim as ulongint semantic_dtor_generation = ast.dtorlistgeneration

	if( semantic_source_range <> NULL ) then
		semantic_source_range->source_file = ""
		semantic_source_range->start_line = 0
		semantic_source_range->start_column = 0
		semantic_source_range->end_line = 0
		semantic_source_range->end_column = 0
		semantic_source_range->start_is_physical = FALSE
		semantic_source_range->end_is_physical = FALSE
		semantic_source_range->nonphysical_at_start = 0
		semantic_source_range->nonphysical_at_end = 0
	end if

	if( capture_source_range ) then
		lexGetToken( )
		lexCopyCurrentLocation( source_start )
		nonphysical_tokens_at_start = lexGetNonphysicalTokenCount( )
	end if

	fbSetIsExpression( TRUE )

	'' LogExpression
	expr = cBoolExpression( )
	if( capture_source_range andalso (expr <> NULL) ) then
		lexCopyLastLocation( source_end )
		nonphysical_tokens_at_end = lexGetNonphysicalTokenCount( )
		if( semantic_source_range <> NULL ) then
			semantic_source_range->source_file = source_start.source_file
			semantic_source_range->start_line = source_start.start_line
			semantic_source_range->start_column = source_start.start_column
			semantic_source_range->end_line = source_end.end_line
			semantic_source_range->end_column = source_end.end_column
			semantic_source_range->start_is_physical = source_start.is_physical
			semantic_source_range->end_is_physical = source_end.is_physical
			semantic_source_range->nonphysical_at_start = nonphysical_tokens_at_start
			semantic_source_range->nonphysical_at_end = nonphysical_tokens_at_end
		end if
		if( export_semantics ) then
			if( fbSemanticModelExpressionsOnlyEnabled( ) = FALSE ) then
				fbSemanticModelAssociateTemporaryDestructors( _
					semantic_dtor_generation, source_start, source_end, _
					nonphysical_tokens_at_start, nonphysical_tokens_at_end, expr )
			end if
			fbSemanticModelExportParserExpression(expr, source_start, source_end, _
				nonphysical_tokens_at_start, nonphysical_tokens_at_end)
		end if
	end if

	fbSetIsExpression( last_isexpr )
	function = expr

	hFreeExpressionSources( source_locations )
end function

function cExpressionWithNIDXARRAY( byval allow_nidxarray as integer ) as ASTNODE ptr
	dim as integer previous_check_array = any
	previous_check_array = fbGetCheckArray( )
	fbSetCheckArray( not allow_nidxarray )
	function = cExpression( )
	fbSetCheckArray( previous_check_array )
end function

'':::::
''BoolExpression      =   LogExpression ( (ANDALSO | ORELSE ) LogExpression )* .
''
function cBoolExpression( ) as ASTNODE ptr
	dim as integer op = any, dtorlistcookie = any, hideconsterrors = any
	dim as ASTNODE ptr expr = any, logexpr = any
	dim as integer export_semantics = fbSemanticModelEnabled( )
	dim as integer semantic_operator_count = 0
	dim as integer semantic_operator_override = -1
	dim as EXPRESSION_SOURCE_LOCATIONS ptr source_locations = hNewExpressionSources( )
	dim byref as LEX_LOCATION source_start = source_locations->source_start
	dim byref as LEX_LOCATION source_end = source_locations->source_end
	dim byref as LEX_LOCATION semantic_operation_site = source_locations->operation_site
	dim as longint nonphysical_tokens_at_start
	if( export_semantics ) then
		lexGetToken( )
		lexCopyCurrentLocation( source_start )
		nonphysical_tokens_at_start = lexGetNonphysicalTokenCount( )
	end if

	'' LogExpression
	'' The first operand expression will always be executed
	logexpr = cLogExpression( )
	if( logexpr = NULL ) then
		hFreeExpressionSources( source_locations )
		return NULL
	end if

	'' ( ... )*
	do
		'' Logical operator
		select case as const lexGetToken( )
		case FB_TK_ANDALSO
			op = AST_OP_ANDALSO
		case FB_TK_ORELSE
			op = AST_OP_ORELSE
		case else
			exit do
		end select
		'' Self-assignment? Then don't parse a BOP
		if( hIsAssignToken( lexGetLookAhead( 1 ) ) ) then
			exit do
		end if
		if( export_semantics and (semantic_operator_count > 0) ) then
			hSemanticModelExportCurrentExpression(logexpr, source_start, _
				nonphysical_tokens_at_start, semantic_operator_override)
		end if

		if( export_semantics ) then lexCopyCurrentLocation( semantic_operation_site )
		lexSkipToken( LEXCHECK_POST_SUFFIX )

		'' LogExpression
		'' The second operand expression however only conditionally
		hideconsterrors = FALSE
		if( astIsCONST( logexpr ) ) then
			if( op = AST_OP_ANDALSO ) then
				hideconsterrors = astConstEqZero( logexpr )
			else
				hideconsterrors = not astConstEqZero( logexpr )
			end if
		end if

		if( hideconsterrors ) then
			astBeginHideConstErrors( )
		end if

		astDtorListScopeBegin( )
		expr = cLogExpression( )
		dtorlistcookie = astDtorListScopeEnd( )

		if( hideconsterrors ) then
			astEndHideConstErrors( )
		end if

		if( expr = NULL ) then
			errReport( FB_ERRMSG_EXPECTEDEXPRESSION )
			logexpr = fbSemanticModelRecoveryNode( _
				logexpr, "retained-prefix", __FUNCTION__, _
				"parser/expressions/parser-expr-binary.bas", __LINE__)
			exit do
		end if

		'' Short-circuit operations lower to IIF nodes, so retain their source operator.
		logexpr = hSourceBinaryOperation( op, logexpr, expr, semantic_operation_site, cptr( any ptr, dtorlistcookie ) )
		if( export_semantics ) then fbSemanticModelExportOperation(logexpr, op, semantic_operation_site)
		if( logexpr <> NULL ) then semantic_operator_override = op
		if( logexpr = NULL ) then
			errReport( FB_ERRMSG_TYPEMISMATCH )
			'' error recovery: fake a node
			logexpr = fbSemanticModelRecoveryNode( _
				astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
				"parser/expressions/parser-expr-binary.bas", __LINE__)
		end if
		if( export_semantics ) then semantic_operator_count += 1
	loop

	if( export_semantics andalso (logexpr <> NULL) ) then
		lexCopyLastLocation( source_end )
		fbSemanticModelExportParserExpression(logexpr, source_start, source_end, _
			nonphysical_tokens_at_start, lexGetNonphysicalTokenCount( ), _
			semantic_operator_override)
	end if
	hFreeExpressionSources( source_locations )
	return logexpr
end function

'':::::
''LogExpression      =   LogOrExpression ( (XOR | EQV | IMP) LogOrExpression )* .
''
function cLogExpression _
	( _
		_
	) as ASTNODE ptr

	dim as integer op = any
	dim as ASTNODE ptr expr = any, logexpr = any
	dim as integer export_semantics = fbSemanticModelEnabled( )
	dim as integer semantic_operator_count = 0
	dim as EXPRESSION_SOURCE_LOCATIONS ptr source_locations = hNewExpressionSources( )
	dim byref as LEX_LOCATION source_start = source_locations->source_start
	dim byref as LEX_LOCATION source_end = source_locations->source_end
	dim byref as LEX_LOCATION semantic_operation_site = source_locations->operation_site
	dim as longint nonphysical_tokens_at_start
	if( export_semantics ) then
		lexGetToken( )
		lexCopyCurrentLocation( source_start )
		nonphysical_tokens_at_start = lexGetNonphysicalTokenCount( )
	end if

	'' LogOrExpression
	logexpr = cLogOrExpression( )
	if( logexpr = NULL ) then
		hFreeExpressionSources( source_locations )
		return NULL
	end if

	'' ( ... )*
	do
		'' Logical operator
		select case as const lexGetToken( )
		case FB_TK_XOR
			op = AST_OP_XOR
		case FB_TK_EQV
			op = AST_OP_EQV
		case FB_TK_IMP
			op = AST_OP_IMP
		case else
			exit do
		end select

		'' Self-assignment? Then don't parse a BOP
		if( hIsAssignToken( lexGetLookAhead( 1 ) ) ) then
			exit do
		end if
		if( export_semantics and (semantic_operator_count > 0) ) then
			hSemanticModelExportCurrentExpression(logexpr, source_start, _
				nonphysical_tokens_at_start)
		end if

		if( export_semantics ) then lexCopyCurrentLocation( semantic_operation_site )
		lexSkipToken( LEXCHECK_POST_SUFFIX )

		'' LogOrExpression
		expr = cLogOrExpression( )
		if( expr = NULL ) then
			errReport( FB_ERRMSG_EXPECTEDEXPRESSION )
			logexpr = fbSemanticModelRecoveryNode( _
				logexpr, "retained-prefix", __FUNCTION__, _
				"parser/expressions/parser-expr-binary.bas", __LINE__)
			exit do
		end if

		'' do operation
		logexpr = hSourceBinaryOperation( op, logexpr, expr, semantic_operation_site )
		if( export_semantics ) then fbSemanticModelExportOperation(logexpr, op, semantic_operation_site)

		if( logexpr = NULL ) then
			errReport( FB_ERRMSG_TYPEMISMATCH )
			'' error recovery: fake a node
			logexpr = fbSemanticModelRecoveryNode( _
				astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
				"parser/expressions/parser-expr-binary.bas", __LINE__)
		end if
		if( export_semantics ) then semantic_operator_count += 1

	loop

	if( export_semantics andalso (logexpr <> NULL) ) then
		lexCopyLastLocation( source_end )
		fbSemanticModelExportParserExpression(logexpr, source_start, source_end, _
			nonphysical_tokens_at_start, lexGetNonphysicalTokenCount( ))
	end if

	hFreeExpressionSources( source_locations )
	return logexpr
end function

'':::::
''LogOrExpression    =   LogAndExpression ( OR LogAndExpression )* .
''
function cLogOrExpression _
	( _
		_
	) as ASTNODE ptr

	dim as ASTNODE ptr expr = any, logexpr = any
	dim as integer export_semantics = fbSemanticModelEnabled( )
	dim as integer semantic_operator_count = 0
	dim as EXPRESSION_SOURCE_LOCATIONS ptr source_locations = hNewExpressionSources( )
	dim byref as LEX_LOCATION source_start = source_locations->source_start
	dim byref as LEX_LOCATION source_end = source_locations->source_end
	dim byref as LEX_LOCATION semantic_operation_site = source_locations->operation_site
	dim as longint nonphysical_tokens_at_start
	if( export_semantics ) then
		lexGetToken( )
		lexCopyCurrentLocation( source_start )
		nonphysical_tokens_at_start = lexGetNonphysicalTokenCount( )
	end if

	'' LogAndExpression
	logexpr = cLogAndExpression( )
	if( logexpr = NULL ) then
		hFreeExpressionSources( source_locations )
		return NULL
	end if

	'' ( ... )*
	do
		'' OR?
		if( lexGetToken( ) <> FB_TK_OR ) then
			exit do
		end if

		'' Self-assignment? Then don't parse a BOP
		if( hIsAssignToken( lexGetLookAhead( 1 ) ) ) then
			exit do
		end if
		if( export_semantics and (semantic_operator_count > 0) ) then
			hSemanticModelExportCurrentExpression(logexpr, source_start, _
				nonphysical_tokens_at_start)
		end if

		if( export_semantics ) then lexCopyCurrentLocation( semantic_operation_site )
		lexSkipToken( LEXCHECK_POST_SUFFIX )

		'' LogAndExpression
		expr = cLogAndExpression(  )
		if( expr = NULL ) then
			errReport( FB_ERRMSG_EXPECTEDEXPRESSION )
			logexpr = fbSemanticModelRecoveryNode( _
				logexpr, "retained-prefix", __FUNCTION__, _
				"parser/expressions/parser-expr-binary.bas", __LINE__)
			exit do
		end if

		'' do operation
		logexpr = hSourceBinaryOperation( AST_OP_OR, logexpr, expr, semantic_operation_site )
		if( export_semantics ) then fbSemanticModelExportOperation(logexpr, AST_OP_OR, semantic_operation_site)

		if( logexpr = NULL ) then
			errReport( FB_ERRMSG_TYPEMISMATCH )
			'' error recovery: fake a node
			logexpr = fbSemanticModelRecoveryNode( _
				astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
				"parser/expressions/parser-expr-binary.bas", __LINE__)
		end if
		if( export_semantics ) then semantic_operator_count += 1

	loop

	if( export_semantics andalso (logexpr <> NULL) ) then
		lexCopyLastLocation( source_end )
		fbSemanticModelExportParserExpression(logexpr, source_start, source_end, _
			nonphysical_tokens_at_start, lexGetNonphysicalTokenCount( ))
	end if

	hFreeExpressionSources( source_locations )
	return logexpr
end function

'':::::
''LogAndExpression   =   RelExpression ( AND RelExpression )* .
''
function cLogAndExpression _
	( _
		_
	) as ASTNODE ptr

	dim as ASTNODE ptr expr = any, logexpr = any
	dim as integer export_semantics = fbSemanticModelEnabled( )
	dim as integer semantic_operator_count = 0
	dim as EXPRESSION_SOURCE_LOCATIONS ptr source_locations = hNewExpressionSources( )
	dim byref as LEX_LOCATION source_start = source_locations->source_start
	dim byref as LEX_LOCATION source_end = source_locations->source_end
	dim byref as LEX_LOCATION semantic_operation_site = source_locations->operation_site
	dim as longint nonphysical_tokens_at_start
	if( export_semantics ) then
		lexGetToken( )
		lexCopyCurrentLocation( source_start )
		nonphysical_tokens_at_start = lexGetNonphysicalTokenCount( )
	end if

	'' RelExpression
	logexpr = cRelExpression( )
	if( logexpr = NULL ) then
		hFreeExpressionSources( source_locations )
		return NULL
	end if

	'' ( ... )*
	do
		'' AND?
		if( lexGetToken( ) <> FB_TK_AND ) then
			exit do
		end if

		'' Self-assignment? Then don't parse a BOP
		if( hIsAssignToken( lexGetLookAhead( 1 ) ) ) then
			exit do
		end if
		if( export_semantics and (semantic_operator_count > 0) ) then
			hSemanticModelExportCurrentExpression(logexpr, source_start, _
				nonphysical_tokens_at_start)
		end if

		if( export_semantics ) then lexCopyCurrentLocation( semantic_operation_site )
		lexSkipToken( LEXCHECK_POST_SUFFIX )

		'' RelExpression
		expr = cRelExpression( )
		if( expr = NULL ) then
			errReport( FB_ERRMSG_EXPECTEDEXPRESSION )
			logexpr = fbSemanticModelRecoveryNode( _
				logexpr, "retained-prefix", __FUNCTION__, _
				"parser/expressions/parser-expr-binary.bas", __LINE__)
			exit do
		end if

		'' do operation
		logexpr = hSourceBinaryOperation( AST_OP_AND, logexpr, expr, semantic_operation_site )
		if( export_semantics ) then fbSemanticModelExportOperation(logexpr, AST_OP_AND, semantic_operation_site)

		if( logexpr = NULL ) then
			errReport( FB_ERRMSG_TYPEMISMATCH )
			'' error recovery: fake a node
			logexpr = fbSemanticModelRecoveryNode( _
				astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
				"parser/expressions/parser-expr-binary.bas", __LINE__)
		end if
		if( export_semantics ) then semantic_operator_count += 1

	loop

	if( export_semantics andalso (logexpr <> NULL) ) then
		lexCopyLastLocation( source_end )
		fbSemanticModelExportParserExpression(logexpr, source_start, source_end, _
			nonphysical_tokens_at_start, lexGetNonphysicalTokenCount( ))
	end if

	hFreeExpressionSources( source_locations )
	return logexpr
end function

'':::::
''RelExpression   =   IsExpression ( (EQ | GT | LT | NE | LE | GE) IsExpression )* .
''
function cRelExpression _
	( _
		_
	) as ASTNODE ptr

	dim as integer op = any
	dim as ASTNODE ptr expr = any, relexpr = any
	dim as integer export_semantics = fbSemanticModelEnabled( )
	dim as integer semantic_model_enabled = fbSemanticModelEnabled( )
	dim as integer semantic_operator_count = 0
	dim as integer semantic_operator_override = -1
	dim as EXPRESSION_SOURCE_LOCATIONS ptr source_locations = hNewExpressionSources( )
	dim byref as LEX_LOCATION source_start = source_locations->source_start
	dim byref as LEX_LOCATION source_end = source_locations->source_end
	dim byref as LEX_LOCATION semantic_operation_site = source_locations->operation_site
	dim as longint nonphysical_tokens_at_start
	if( semantic_model_enabled ) then
		lexGetToken( )
		lexCopyCurrentLocation( source_start )
		nonphysical_tokens_at_start = lexGetNonphysicalTokenCount( )
	end if

	'' IsExpression
	relexpr = cIsExpression( @semantic_operator_override )
	if( relexpr = NULL ) then
		hFreeExpressionSources( source_locations )
		return NULL
	end if

	'' ( ... )*
	do
		'' Relational operator
		select case as const lexGetToken( )
		case FB_TK_EQ
			parser.have_eq_outside_parens = (parser.prntcnt = 0)

			'' outside parentheses? (cParentExpression() would have
			'' unset this flag otherwise)
			if( fbGetEqInParensOnly( ) ) then
				exit do
			end if
			op = AST_OP_EQ
		case FB_TK_GT
			if( fbGetGtInParensOnly( ) ) then
				exit do
			end if
			op = AST_OP_GT
		case FB_TK_LT
			op = AST_OP_LT
		case FB_TK_NE
			op = AST_OP_NE
		case FB_TK_LE
			op = AST_OP_LE
		case FB_TK_GE
			op = AST_OP_GE
			assert( fbGetGtInParensOnly( ) = FALSE )
		case else
			exit do
		end select
		if( export_semantics and (semantic_operator_count > 0) ) then
			hSemanticModelExportCurrentExpression(relexpr, source_start, _
				nonphysical_tokens_at_start, semantic_operator_override)
		end if

		if( export_semantics ) then lexCopyCurrentLocation( semantic_operation_site )
		lexSkipToken( )

		'' IsExpression
		semantic_operator_override = -1
		expr = cIsExpression( @semantic_operator_override )
		if( expr = NULL ) then
			errReport( FB_ERRMSG_EXPECTEDEXPRESSION )
			relexpr = fbSemanticModelRecoveryNode( _
				relexpr, "retained-prefix", __FUNCTION__, _
				"parser/expressions/parser-expr-binary.bas", __LINE__)
			exit do
		end if

		'' do operation
		relexpr = hSourceBinaryOperation( op, relexpr, expr, semantic_operation_site )
		if( export_semantics ) then fbSemanticModelExportOperation(relexpr, op, semantic_operation_site)
		semantic_operator_override = -1

		if( relexpr = NULL ) Then
			errReport( FB_ERRMSG_TYPEMISMATCH )
			'' error recovery: fake a node
			relexpr = fbSemanticModelRecoveryNode( _
				astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
				"parser/expressions/parser-expr-binary.bas", __LINE__)
		end if
		if( export_semantics ) then semantic_operator_count += 1
	loop

	if( export_semantics andalso (relexpr <> NULL) ) then
		lexCopyLastLocation( source_end )
		fbSemanticModelExportParserExpression(relexpr, source_start, source_end, _
			nonphysical_tokens_at_start, lexGetNonphysicalTokenCount( ), _
			semantic_operator_override)
	elseif( semantic_model_enabled andalso (relexpr <> NULL) andalso _
		(semantic_operator_override >= 0) ) then
		lexCopyLastLocation( source_end )
		fbSemanticModelSetExpressionOperatorOverride(source_start, source_end, _
			semantic_operator_override)
	end if

	hFreeExpressionSources( source_locations )
	return relexpr
end function

'':::::
''IsExpression   =   CatExpression IS SymbolType .
''
function cIsExpression _
	( _
		byval semantic_operator as integer ptr _
	) as ASTNODE ptr

	'' CatExpression
	dim as ASTNODE ptr isexpr = cCatExpression(  )
	if( isexpr = NULL ) then
		return NULL
	end if
	if( semantic_operator <> NULL ) then *semantic_operator = -1

	'' IS?
	if( lexGetToken( ) <> FB_TK_IS ) then
		return isexpr
	end if

	'' must be a struct with RTTI info
	if( astGetDataType( isexpr ) = FB_DATATYPE_STRUCT ) then
		if( symbGetHasRTTI( astGetSubtype( isexpr ) ) = FALSE ) then
			errReport( FB_ERRMSG_TYPEHASNORTTI )
			'' error recovery: fake a node
			isexpr = fbSemanticModelRecoveryNode( _
				astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
				"parser/expressions/parser-expr-binary.bas", __LINE__)
		end if
	else
		errReport( FB_ERRMSG_TYPEMUSTBEAUDT )
		'' error recovery: fake a node
		isexpr = fbSemanticModelRecoveryNode( _
			astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
			"parser/expressions/parser-expr-binary.bas", __LINE__)
	end if

	'' IS
	dim as LEX_LOCATION semantic_operation_site = lexGetCurrentLocation( )
	lexSkipToken( LEXCHECK_POST_SUFFIX )

	'' SymbolType
	dim as integer dtype = any
	dim as FBSYMBOL ptr subtype = any
	if( cSymbolType( dtype, subtype ) = FALSE ) then
		return NULL
	end if

	'' must be a struct type with RTTI info
	if( typeGetDtAndPtrOnly( dtype ) = FB_DATATYPE_STRUCT ) then
		if( symbGetHasRTTI( subtype ) = FALSE ) then
			errReport( FB_ERRMSG_TYPEHASNORTTI )
			'' error recovery: fake a node
			return fbSemanticModelRecoveryNode( _
				astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
				"parser/expressions/parser-expr-binary.bas", __LINE__)

		elseif( symbGetUDTBaseLevel( subtype, astGetSubtype( isexpr ) ) = 0 ) then
			errReport( FB_ERRMSG_TYPESARENOTRELATED )
			'' error recovery: fake a node
			return fbSemanticModelRecoveryNode( _
				astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
				"parser/expressions/parser-expr-binary.bas", __LINE__)
		end if
	else
		errReport( FB_ERRMSG_TYPEMUSTBEAUDT )
		'' error recovery: fake a node
		return fbSemanticModelRecoveryNode( _
			astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
			"parser/expressions/parser-expr-binary.bas", __LINE__)
	end if

	'' point to the RTTI table
	var expr = astNewVAR( subtype->udt.ext->rtti )

	'' do operation
	isexpr = hSourceBinaryOperation( AST_OP_IS, isexpr, expr, semantic_operation_site )

	if( isexpr = NULL ) Then
		errReport( FB_ERRMSG_TYPEMISMATCH )
		'' error recovery: fake a node
		isexpr = fbSemanticModelRecoveryNode( _
			astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
			"parser/expressions/parser-expr-binary.bas", __LINE__)
	elseif( semantic_operator <> NULL ) then
		*semantic_operator = AST_OP_IS
	end if

	return isexpr

end function

'':::::
''CatExpression   =   AddExpression ( & AddExpression )* .
''
function cCatExpression _
	( _
		_
	) as ASTNODE ptr

	dim as ASTNODE ptr expr = any, catexpr = any
	dim as integer export_semantics = fbSemanticModelEnabled( )
	dim as integer semantic_model_enabled = fbSemanticModelEnabled( )
	dim as integer semantic_operator_count = 0
	dim as integer semantic_operator_override = -1
	dim as EXPRESSION_SOURCE_LOCATIONS ptr source_locations = hNewExpressionSources( )
	dim byref as LEX_LOCATION source_start = source_locations->source_start
	dim byref as LEX_LOCATION source_end = source_locations->source_end
	dim byref as LEX_LOCATION semantic_operation_site = source_locations->operation_site
	dim as longint nonphysical_tokens_at_start
	if( semantic_model_enabled ) then
		lexGetToken( )
		lexCopyCurrentLocation( source_start )
		nonphysical_tokens_at_start = lexGetNonphysicalTokenCount( )
	end if

	'' AddExpression
	catexpr = cAddExpression(  )
	if( catexpr = NULL ) then
		hFreeExpressionSources( source_locations )
		return NULL
	end if

	'' ( ... )*
	do
		'' &
		if( lexGetToken( ) <> CHAR_AMP ) then
			exit do
		end if

		'' Self-assignment? Then don't parse a BOP
		if( hIsAssignToken( lexGetLookAhead( 1 ) ) ) then
			exit do
		end if
		if( export_semantics and (semantic_operator_count > 0) ) then
			hSemanticModelExportCurrentExpression(catexpr, source_start, _
				nonphysical_tokens_at_start, semantic_operator_override)
		end if

		if( export_semantics ) then lexCopyCurrentLocation( semantic_operation_site )
		lexSkipToken( )

		'' AddExpression
		expr = cAddExpression(  )
		if( expr = NULL ) then
			errReport( FB_ERRMSG_EXPECTEDEXPRESSION )
			catexpr = fbSemanticModelRecoveryNode( _
				catexpr, "retained-prefix", __FUNCTION__, _
				"parser/expressions/parser-expr-binary.bas", __LINE__)
			exit do
		end if

		'' concatenate
		catexpr = hSourceBinaryOperation( AST_OP_CONCAT, catexpr, expr, semantic_operation_site )
		if( export_semantics ) then fbSemanticModelExportOperation(catexpr, AST_OP_CONCAT, semantic_operation_site)

		if( catexpr = NULL ) then
			errReport( FB_ERRMSG_TYPEMISMATCH )
			'' error recovery: fake a new node
			catexpr = fbSemanticModelRecoveryNode( _
				astNewCONSTstr( NULL ), "replacement-expression", __FUNCTION__, _
				"parser/expressions/parser-expr-binary.bas", __LINE__)
		end if
		semantic_operator_override = hSemanticModelLoweredBinaryOperator(catexpr, AST_OP_CONCAT)
		if( export_semantics ) then semantic_operator_count += 1

	loop

	if( export_semantics andalso (catexpr <> NULL) ) then
		lexCopyLastLocation( source_end )
		fbSemanticModelExportParserExpression(catexpr, source_start, source_end, _
			nonphysical_tokens_at_start, lexGetNonphysicalTokenCount( ), _
			semantic_operator_override)
	elseif( semantic_model_enabled andalso (catexpr <> NULL) andalso _
		(semantic_operator_override >= 0) ) then
		lexCopyLastLocation( source_end )
		fbSemanticModelSetExpressionOperatorOverride(source_start, source_end, _
			semantic_operator_override)
	end if

	hFreeExpressionSources( source_locations )
	return catexpr
end function

'':::::
''AddExpression   =   ShiftExpression ( ('+' | '-') ShiftExpression )* .
''
function cAddExpression _
	( _
		_
	) as ASTNODE ptr

	dim as integer op = any
	dim as ASTNODE ptr expr = any, addexpr = any
	dim as integer export_semantics = fbSemanticModelEnabled( )
	dim as integer semantic_model_enabled = fbSemanticModelEnabled( )
	dim as integer semantic_operator_count = 0
	dim as integer semantic_operator_override = -1
	dim as EXPRESSION_SOURCE_LOCATIONS ptr source_locations = hNewExpressionSources( )
	dim byref as LEX_LOCATION source_start = source_locations->source_start
	dim byref as LEX_LOCATION source_end = source_locations->source_end
	dim byref as LEX_LOCATION semantic_operation_site = source_locations->operation_site
	dim as longint nonphysical_tokens_at_start
	if( semantic_model_enabled ) then
		lexGetToken( )
		lexCopyCurrentLocation( source_start )
		nonphysical_tokens_at_start = lexGetNonphysicalTokenCount( )
	end if

	'' ShiftExpression
	addexpr = cShiftExpression(  )
	if( addexpr = NULL ) then
		hFreeExpressionSources( source_locations )
		return NULL
	end if

	'' ( ... )*
	do
		'' Add operator
		select case lexGetToken( )
		case CHAR_PLUS
			op = AST_OP_ADD
		case CHAR_MINUS
			op = AST_OP_SUB
		case else
			exit do
		end select

		'' Self-assignment? Then don't parse a BOP
		if( hIsAssignToken( lexGetLookAhead( 1 ) ) ) then
			exit do
		end if
		if( export_semantics and (semantic_operator_count > 0) ) then
			hSemanticModelExportCurrentExpression(addexpr, source_start, _
				nonphysical_tokens_at_start, semantic_operator_override)
		end if

		if( export_semantics ) then lexCopyCurrentLocation( semantic_operation_site )
		lexSkipToken( )

		'' ShiftExpression
		expr = cShiftExpression( )
		if( expr = NULL ) then
			errReport( FB_ERRMSG_EXPECTEDEXPRESSION )
			addexpr = fbSemanticModelRecoveryNode( _
				addexpr, "retained-prefix", __FUNCTION__, _
				"parser/expressions/parser-expr-binary.bas", __LINE__)
			exit do
		end if

		addexpr = hSourceBinaryOperation( op, _
		                     addexpr, _
		                     expr, _
		                     semantic_operation_site, _
		                     NULL, _
		                     AST_OPOPT_DEFAULT or AST_OPOPT_DOPTRARITH )
		if( export_semantics ) then fbSemanticModelExportOperation(addexpr, op, semantic_operation_site)

		if( addexpr = NULL ) Then
			errReport( FB_ERRMSG_TYPEMISMATCH )
			'' error recovery: fake a node
			addexpr = fbSemanticModelRecoveryNode( _
				astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
				"parser/expressions/parser-expr-binary.bas", __LINE__)
		end if
		semantic_operator_override = hSemanticModelLoweredBinaryOperator(addexpr, op)
		if( export_semantics ) then semantic_operator_count += 1
	loop

	if( export_semantics andalso (addexpr <> NULL) ) then
		lexCopyLastLocation( source_end )
		fbSemanticModelExportParserExpression(addexpr, source_start, source_end, _
			nonphysical_tokens_at_start, lexGetNonphysicalTokenCount( ), _
			semantic_operator_override)
	elseif( semantic_model_enabled andalso (addexpr <> NULL) andalso _
		(semantic_operator_override >= 0) ) then
		lexCopyLastLocation( source_end )
		fbSemanticModelSetExpressionOperatorOverride(source_start, source_end, _
			semantic_operator_override)
	end if

	hFreeExpressionSources( source_locations )
	return addexpr
end function

'':::::
''ShiftExpression  =   ModExpression ( (SHL | SHR) ModExpression )* .
''
function cShiftExpression _
	( _
		_
	) as ASTNODE ptr

	dim as integer op = any
	dim as ASTNODE ptr expr = any, shiftexpr = any
	dim as integer export_semantics = fbSemanticModelEnabled( )
	dim as integer semantic_operator_count = 0
	dim as EXPRESSION_SOURCE_LOCATIONS ptr source_locations = hNewExpressionSources( )
	dim byref as LEX_LOCATION source_start = source_locations->source_start
	dim byref as LEX_LOCATION source_end = source_locations->source_end
	dim byref as LEX_LOCATION semantic_operation_site = source_locations->operation_site
	dim as longint nonphysical_tokens_at_start
	if( export_semantics ) then
		lexGetToken( )
		lexCopyCurrentLocation( source_start )
		nonphysical_tokens_at_start = lexGetNonphysicalTokenCount( )
	end if

	'' ModExpression
	shiftexpr = cModExpression(  )
	if( shiftexpr = NULL ) then
		hFreeExpressionSources( source_locations )
		return NULL
	end if

	'' ( ... )*
	do
		'' Shift operator
		select case lexGetToken( )
		case FB_TK_SHL
			op = AST_OP_SHL
		case FB_TK_SHR
			op = AST_OP_SHR
		case else
			exit do
		end select

		'' Self-assignment? Then don't parse a BOP
		if( hIsAssignToken( lexGetLookAhead( 1 ) ) ) then
			exit do
		end if
		if( export_semantics and (semantic_operator_count > 0) ) then
			hSemanticModelExportCurrentExpression(shiftexpr, source_start, _
				nonphysical_tokens_at_start)
		end if

		if( export_semantics ) then lexCopyCurrentLocation( semantic_operation_site )
		lexSkipToken( LEXCHECK_POST_SUFFIX )

		'' ModExpression
		expr = cModExpression(  )
		if( expr = NULL ) then
			errReport( FB_ERRMSG_EXPECTEDEXPRESSION )
			shiftexpr = fbSemanticModelRecoveryNode( _
				shiftexpr, "retained-prefix", __FUNCTION__, _
				"parser/expressions/parser-expr-binary.bas", __LINE__)
			exit do
		end if

		'' do operation
		shiftexpr = hSourceBinaryOperation( op, shiftexpr, expr, semantic_operation_site )
		if( export_semantics ) then fbSemanticModelExportOperation(shiftexpr, op, semantic_operation_site)

		if( shiftexpr = NULL ) Then
			errReport( FB_ERRMSG_TYPEMISMATCH )
			'' error recovery: fake a node
			shiftexpr = fbSemanticModelRecoveryNode( _
				astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
				"parser/expressions/parser-expr-binary.bas", __LINE__)
		end if
		if( export_semantics ) then semantic_operator_count += 1
	loop

	if( export_semantics andalso (shiftexpr <> NULL) ) then
		lexCopyLastLocation( source_end )
		fbSemanticModelExportParserExpression(shiftexpr, source_start, source_end, _
			nonphysical_tokens_at_start, lexGetNonphysicalTokenCount( ))
	end if

	hFreeExpressionSources( source_locations )
	return shiftexpr
end function

'':::::
''ModExpression   =   IntDivExpression ( MOD IntDivExpression )* .
''
function cModExpression _
	( _
		_
	) as ASTNODE ptr

	dim as ASTNODE ptr expr = any, modexpr = any
	dim as integer export_semantics = fbSemanticModelEnabled( )
	dim as integer semantic_operator_count = 0
	dim as EXPRESSION_SOURCE_LOCATIONS ptr source_locations = hNewExpressionSources( )
	dim byref as LEX_LOCATION source_start = source_locations->source_start
	dim byref as LEX_LOCATION source_end = source_locations->source_end
	dim byref as LEX_LOCATION semantic_operation_site = source_locations->operation_site
	dim as longint nonphysical_tokens_at_start
	if( export_semantics ) then
		lexGetToken( )
		lexCopyCurrentLocation( source_start )
		nonphysical_tokens_at_start = lexGetNonphysicalTokenCount( )
	end if

	'' IntDivExpression
	modexpr = cIntDivExpression( )
	if( modexpr = NULL ) then
		hFreeExpressionSources( source_locations )
		return NULL
	end if

	'' ( ... )*
	do
		'' MOD
		if( lexGetToken( ) <> FB_TK_MOD ) then
			exit do
		end if

		'' Self-assignment? Then don't parse a BOP
		if( hIsAssignToken( lexGetLookAhead( 1 ) ) ) then
			exit do
		end if
		if( export_semantics and (semantic_operator_count > 0) ) then
			hSemanticModelExportCurrentExpression(modexpr, source_start, _
				nonphysical_tokens_at_start)
		end if

		if( export_semantics ) then lexCopyCurrentLocation( semantic_operation_site )
		lexSkipToken( LEXCHECK_POST_SUFFIX )

		'' IntDivExpression
		expr = cIntDivExpression( )
		if( expr = NULL ) then
			errReport( FB_ERRMSG_EXPECTEDEXPRESSION )
			modexpr = fbSemanticModelRecoveryNode( _
				modexpr, "retained-prefix", __FUNCTION__, _
				"parser/expressions/parser-expr-binary.bas", __LINE__)
			exit do
		end if

		'' do operation
		modexpr = hSourceBinaryOperation( AST_OP_MOD, modexpr, expr, semantic_operation_site )
		if( export_semantics ) then fbSemanticModelExportOperation(modexpr, AST_OP_MOD, semantic_operation_site)

		if( modexpr = NULL ) Then
			errReport( FB_ERRMSG_TYPEMISMATCH )
			'' error recovery: fake a node
			modexpr = fbSemanticModelRecoveryNode( _
				astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
				"parser/expressions/parser-expr-binary.bas", __LINE__)
		end if
		if( export_semantics ) then semantic_operator_count += 1
	loop

	if( export_semantics andalso (modexpr <> NULL) ) then
		lexCopyLastLocation( source_end )
		fbSemanticModelExportParserExpression(modexpr, source_start, source_end, _
			nonphysical_tokens_at_start, lexGetNonphysicalTokenCount( ))
	end if

	hFreeExpressionSources( source_locations )
	return modexpr
end function

'':::::
''IntDivExpression=   MultExpression ( '\' MultExpression )* .
''
function cIntDivExpression _
	( _
		_
	) as ASTNODE ptr

	dim as ASTNODE ptr expr = any, idivexpr = any
	dim as integer export_semantics = fbSemanticModelEnabled( )
	dim as integer semantic_operator_count = 0
	dim as EXPRESSION_SOURCE_LOCATIONS ptr source_locations = hNewExpressionSources( )
	dim byref as LEX_LOCATION source_start = source_locations->source_start
	dim byref as LEX_LOCATION source_end = source_locations->source_end
	dim byref as LEX_LOCATION semantic_operation_site = source_locations->operation_site
	dim as longint nonphysical_tokens_at_start
	if( export_semantics ) then
		lexGetToken( )
		lexCopyCurrentLocation( source_start )
		nonphysical_tokens_at_start = lexGetNonphysicalTokenCount( )
	end if

	'' MultExpression
	idivexpr = cMultExpression( )
	if( idivexpr = NULL ) then
		hFreeExpressionSources( source_locations )
		return NULL
	end if

	'' ( ... )*
	do
		'' '\'
		if( lexGetToken( ) <> CHAR_RSLASH ) then
			exit do
		end if

		'' Self-assignment? Then don't parse a BOP
		if( hIsAssignToken( lexGetLookAhead( 1 ) ) ) then
			exit do
		end if
		if( export_semantics and (semantic_operator_count > 0) ) then
			hSemanticModelExportCurrentExpression(idivexpr, source_start, _
				nonphysical_tokens_at_start)
		end if

		if( export_semantics ) then lexCopyCurrentLocation( semantic_operation_site )
		lexSkipToken( )

		'' MultExpression
		expr = cMultExpression( )
		if( expr = NULL ) then
			errReport( FB_ERRMSG_EXPECTEDEXPRESSION )
			idivexpr = fbSemanticModelRecoveryNode( _
				idivexpr, "retained-prefix", __FUNCTION__, _
				"parser/expressions/parser-expr-binary.bas", __LINE__)
			exit do
		end if

		'' do operation
		idivexpr = hSourceBinaryOperation( AST_OP_INTDIV, idivexpr, expr, semantic_operation_site )
		if( export_semantics ) then fbSemanticModelExportOperation(idivexpr, AST_OP_INTDIV, semantic_operation_site)

		if( idivexpr = NULL ) Then
			errReport( FB_ERRMSG_TYPEMISMATCH )
			'' error recovery: fake a node
			idivexpr = fbSemanticModelRecoveryNode( _
				astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
				"parser/expressions/parser-expr-binary.bas", __LINE__)
		end if
		if( export_semantics ) then semantic_operator_count += 1
	loop

	if( export_semantics andalso (idivexpr <> NULL) ) then
		lexCopyLastLocation( source_end )
		fbSemanticModelExportParserExpression(idivexpr, source_start, source_end, _
			nonphysical_tokens_at_start, lexGetNonphysicalTokenCount( ))
	end if

	hFreeExpressionSources( source_locations )
	return idivexpr
end function

'':::::
''MultExpression  =   ExpExpression ( ('*' | '/') ExpExpression )* .
''
function cMultExpression _
	( _
		_
	) as ASTNODE ptr

	dim as integer op = any
	dim as ASTNODE ptr expr = any, mulexpr = any
	dim as integer export_semantics = fbSemanticModelEnabled( )
	dim as integer semantic_operator_count = 0
	dim as EXPRESSION_SOURCE_LOCATIONS ptr source_locations = hNewExpressionSources( )
	dim byref as LEX_LOCATION source_start = source_locations->source_start
	dim byref as LEX_LOCATION source_end = source_locations->source_end
	dim byref as LEX_LOCATION semantic_operation_site = source_locations->operation_site
	dim as longint nonphysical_tokens_at_start
	if( export_semantics ) then
		lexGetToken( )
		lexCopyCurrentLocation( source_start )
		nonphysical_tokens_at_start = lexGetNonphysicalTokenCount( )
	end if

	'' ExpExpression
	mulexpr = cExpExpression( )
	if( mulexpr = NULL ) then
		hFreeExpressionSources( source_locations )
		return NULL
	end if

	'' ( ... )*
	do
		'' Mult operator
		select case lexGetToken( )
		case CHAR_TIMES
			op = AST_OP_MUL
		case CHAR_SLASH
			op = AST_OP_DIV
		case else
			exit do
		end select

		'' Self-assignment? Then don't parse a BOP
		if( hIsAssignToken( lexGetLookAhead( 1 ) ) ) then
			exit do
		end if
		if( export_semantics and (semantic_operator_count > 0) ) then
			hSemanticModelExportCurrentExpression(mulexpr, source_start, _
				nonphysical_tokens_at_start)
		end if

		if( export_semantics ) then lexCopyCurrentLocation( semantic_operation_site )
		lexSkipToken( )

		'' ExpExpression
		expr = cExpExpression(  )
		if( expr = NULL ) then
			errReport( FB_ERRMSG_EXPECTEDEXPRESSION )
			mulexpr = fbSemanticModelRecoveryNode( _
				mulexpr, "retained-prefix", __FUNCTION__, _
				"parser/expressions/parser-expr-binary.bas", __LINE__)
			exit do
		end if

		'' do operation
		mulexpr = hSourceBinaryOperation( op, mulexpr, expr, semantic_operation_site )
		if( export_semantics ) then fbSemanticModelExportOperation(mulexpr, op, semantic_operation_site)

		if( mulexpr = NULL ) Then
			errReport( FB_ERRMSG_TYPEMISMATCH )
			'' error recovery: fake a node
			mulexpr = fbSemanticModelRecoveryNode( _
				astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
				"parser/expressions/parser-expr-binary.bas", __LINE__)
		end if
		if( export_semantics ) then semantic_operator_count += 1
	loop

	if( export_semantics andalso (mulexpr <> NULL) ) then
		lexCopyLastLocation( source_end )
		fbSemanticModelExportParserExpression(mulexpr, source_start, source_end, _
			nonphysical_tokens_at_start, lexGetNonphysicalTokenCount( ))
	end if

	hFreeExpressionSources( source_locations )
	return mulexpr
end function

'':::::
''ExpExpression   =   NegNotExpression ( '^' NegNotExpression )* .
''
function cExpExpression _
	( _
		_
	) as ASTNODE ptr

	dim as ASTNODE ptr expr = any, expexpr = any
	dim as integer export_semantics = fbSemanticModelEnabled( )
	dim as integer semantic_model_enabled = fbSemanticModelEnabled( )
	dim as integer semantic_operator_count = 0
	dim as integer semantic_operator_override = -1
	dim as EXPRESSION_SOURCE_LOCATIONS ptr source_locations = hNewExpressionSources( )
	dim byref as LEX_LOCATION source_start = source_locations->source_start
	dim byref as LEX_LOCATION source_end = source_locations->source_end
	dim byref as LEX_LOCATION semantic_operation_site = source_locations->operation_site
	dim as longint nonphysical_tokens_at_start
	if( semantic_model_enabled ) then
		lexGetToken( )
		lexCopyCurrentLocation( source_start )
		nonphysical_tokens_at_start = lexGetNonphysicalTokenCount( )
	end if

	'' NegNotExpression
	expexpr = cNegNotExpression( )
	if( expexpr = NULL ) then
		hFreeExpressionSources( source_locations )
		return NULL
	end if

	'' ( '^' NegNotExpression )*
	do
		if( lexGetToken( ) <> CHAR_CART ) then
			exit do
		end if

		'' Self-assignment? Then don't parse a BOP
		if( hIsAssignToken( lexGetLookAhead( 1 ) ) ) then
			exit do
		end if
		if( export_semantics and (semantic_operator_count > 0) ) then
			hSemanticModelExportCurrentExpression(expexpr, source_start, _
				nonphysical_tokens_at_start, semantic_operator_override)
		end if

		if( export_semantics ) then lexCopyCurrentLocation( semantic_operation_site )
		lexSkipToken( )

		'' NegNotExpression
		expr = cNegNotExpression(  )
		if( expr = NULL ) then
			errReport( FB_ERRMSG_EXPECTEDEXPRESSION )
			expexpr = fbSemanticModelRecoveryNode( _
				expexpr, "retained-prefix", __FUNCTION__, _
				"parser/expressions/parser-expr-binary.bas", __LINE__)
			exit do
		end if

		'' do operation
		expexpr = hSourceBinaryOperation( AST_OP_POW, expexpr, expr, semantic_operation_site )
		if( export_semantics ) then fbSemanticModelExportOperation(expexpr, AST_OP_POW, semantic_operation_site)

		if( expexpr = NULL ) Then
			errReport( FB_ERRMSG_TYPEMISMATCH )
			'' error recovery: fake a node
			expexpr = fbSemanticModelRecoveryNode( _
				astNewCONSTf( 0, FB_DATATYPE_DOUBLE ), "replacement-constant", __FUNCTION__, _
				"parser/expressions/parser-expr-binary.bas", __LINE__)
		end if
		semantic_operator_override = hSemanticModelLoweredBinaryOperator(expexpr, AST_OP_POW)
		if( export_semantics ) then semantic_operator_count += 1
	loop

	if( export_semantics andalso (expexpr <> NULL) ) then
		lexCopyLastLocation( source_end )
		fbSemanticModelExportParserExpression(expexpr, source_start, source_end, _
			nonphysical_tokens_at_start, lexGetNonphysicalTokenCount( ), _
			semantic_operator_override)
	elseif( semantic_model_enabled andalso (expexpr <> NULL) andalso _
		(semantic_operator_override >= 0) ) then
		lexCopyLastLocation( source_end )
		fbSemanticModelSetExpressionOperatorOverride(source_start, source_end, _
			semantic_operator_override)
	end if

	hFreeExpressionSources( source_locations )
	return expexpr
end function

'' end of parser/expressions/parser-expr-binary.bas
