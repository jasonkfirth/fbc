'' Project: FreeBASIC compiler - BASIC intrinsic syntax
'' -----------------------------------------
''
'' File: parser/intrinsics/parser-quirk-math.bas
''
'' Purpose:
''
''     Parse quirk math functions (ABS, SGN, FIX, LEN, ...) parsing.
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

'' quirk math functions (ABS, SGN, FIX, LEN, ...) parsing
''
'' chng: sep/2004 written [v1ctor]


#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "parser/parser.bi"
#include once "runtime/rtl.bi"
#include once "support/utf16.bi"
#include once "ast/ast.bi"
#include once "tooling/semantic-hooks.bi"
#include once "tooling/semantic-expressions.bi"
#include once "tooling/semantic-recovery.bi"


declare sub fbSemanticModelExportParserExpression _
	( _
		byval expr as ASTNODE ptr, _
		byref source_start as LEX_LOCATION, _
		byref source_end as LEX_LOCATION, _
		byval nonphysical_tokens_at_start as longint, _
		byval nonphysical_tokens_at_end as longint, _
		byval semantic_operator_override as integer, _
		byval force_nonphysical_range as integer = FALSE _
	)

private function hMathOp(byval op as AST_OP) as ASTNODE ptr
	dim as ASTNODE ptr expr = any
	dim as integer semantic_model_enabled = fbSemanticModelEnabled( )
	dim as integer has_closing_parenthesis = FALSE
	dim as integer is_overloaded_operator = FALSE
	dim as LEX_LOCATION source_start, source_end
	dim as longint nonphysical_tokens_at_start = 0
	dim as longint nonphysical_tokens_at_end = 0
	if( semantic_model_enabled ) then
		lexGetToken( )
		source_start = lexGetCurrentLocation( )
		nonphysical_tokens_at_start = lexGetNonphysicalTokenCount( )
	end if

	'' ABS|SGN|FIX|FRAC|INT|SIN|ASIN|COS|ACOS|TAN|ATN|SQR|LOG|EXP
	lexSkipToken( LEXCHECK_POST_SUFFIX )
	hMatchLPRNT( )
	expr = hMatchExpr( FB_DATATYPE_INTEGER )
	if( expr = NULL ) then return NULL
	has_closing_parenthesis = (lexGetToken( ) = CHAR_RPRNT)
	hMatchRPRNT( )

	dim as longint operands = fbSemanticModelCaptureOperands(expr, NULL, "intrinsic-unary", op, source_start)
	expr = astNewUOP( op, expr )
	fbSemanticModelAttachOperands(expr, operands)
	if( expr = NULL ) then
		errReport( FB_ERRMSG_INVALIDDATATYPES )
		expr = fbSemanticModelRecoveryNode( _
			astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
			"parser/intrinsics/parser-quirk-math.bas", __LINE__)
	else
		if( semantic_model_enabled andalso has_closing_parenthesis ) then
			fbSemanticModelExportOperation(expr, op, source_start)
			'' Integer FIX/INT/FRAC results may be lowered to ordinary arithmetic
			'' nodes. Preserve the source operation while the parser still knows it.
			if( (expr->class = AST_NODECLASS_CALL) or _
				(expr->class = AST_NODECLASS_CALLCTOR) ) then
				if( (expr->sym <> NULL) andalso symbIsOperator(expr->sym) ) then
					is_overloaded_operator = TRUE
				end if
			end if
			dim as integer semantic_operator_override = op
			if( is_overloaded_operator ) then semantic_operator_override = -1
			source_end = lexGetLastLocation( )
			nonphysical_tokens_at_end = lexGetNonphysicalTokenCount( )
			fbSemanticModelExportParserExpression(expr, source_start, source_end, _
				nonphysical_tokens_at_start, nonphysical_tokens_at_end, _
				semantic_operator_override)
		end if
	end if

	return expr
end function

private function hAtan2() as ASTNODE ptr
	dim as ASTNODE ptr expr = any, expr2 = any
	dim as integer semantic_model_enabled = fbSemanticModelEnabled( )
	dim as integer has_closing_parenthesis = FALSE
	dim as integer is_overloaded_operator = FALSE
	dim as LEX_LOCATION source_start, source_end
	dim as longint nonphysical_tokens_at_start = 0
	dim as longint nonphysical_tokens_at_end = 0
	if( semantic_model_enabled ) then
		lexGetToken( )
		source_start = lexGetCurrentLocation( )
		nonphysical_tokens_at_start = lexGetNonphysicalTokenCount( )
	end if

	'' ATAN2( Expression ',' Expression )
	lexSkipToken( LEXCHECK_POST_SUFFIX )
	hMatchLPRNT( )
	expr = hMatchExpr( FB_DATATYPE_INTEGER )
	if( expr = NULL ) then return NULL
	hMatchCOMMA( )
	expr2 = hMatchExpr( FB_DATATYPE_INTEGER )
	if( expr2 = NULL ) then
		astDelTree( expr )
		return NULL
	end if
	has_closing_parenthesis = (lexGetToken( ) = CHAR_RPRNT)
	hMatchRPRNT( )

	dim as longint operands = fbSemanticModelCaptureOperands(expr, expr2, "intrinsic-binary", AST_OP_ATAN2, source_start)
	expr = astNewBOP( AST_OP_ATAN2, expr, expr2 )
	fbSemanticModelAttachOperands(expr, operands)
	if( expr = NULL ) then
		errReport( FB_ERRMSG_INVALIDDATATYPES )
		expr = fbSemanticModelRecoveryNode( _
			astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
			"parser/intrinsics/parser-quirk-math.bas", __LINE__)
	elseif( semantic_model_enabled andalso has_closing_parenthesis ) then
		fbSemanticModelExportOperation(expr, AST_OP_ATAN2, source_start)
		if( (expr->class = AST_NODECLASS_CALL) or _
			(expr->class = AST_NODECLASS_CALLCTOR) ) then
			if( (expr->sym <> NULL) andalso symbIsOperator(expr->sym) ) then
				is_overloaded_operator = TRUE
			end if
		end if
		dim as integer semantic_operator_override = AST_OP_ATAN2
		if( is_overloaded_operator ) then semantic_operator_override = -1
		source_end = lexGetLastLocation( )
		nonphysical_tokens_at_end = lexGetNonphysicalTokenCount( )
		fbSemanticModelExportParserExpression(expr, source_start, source_end, _
			nonphysical_tokens_at_start, nonphysical_tokens_at_end, _
			semantic_operator_override)
	end if

	return expr
end function

'' LEN stops at the first zero WCHAR. Decoding into a host WSTRING
'' would count the wrong units when cross-compiling between UTF-16 and UTF-32.
private function hWideLiteralLen( byval text as wstring ptr ) as longint
	if( text = NULL ) then return 0
	var limit = text + len( *text )
	var unit_bytes = fbGetTargetWcharSize( )
	dim as longint count = 0
	while( text < limit )
		dim as uinteger first_unit, second_unit
		var ch = hReadWstrChar( text, limit )
		var units = hTargetWstrUnits( ch, unit_bytes, first_unit, second_unit )
		if( first_unit = 0 ) then exit while
		count += units
	wend
	return count
end function

private function hLen( byval expr as ASTNODE ptr ) as ASTNODE ptr
	if( expr = NULL ) then return NULL
	dim as longint lgt = any
	dim as FBSYMBOL ptr litsym = any
	dim as ASTNODE ptr lenexpr = any

	select case( astGetDataType( expr ) )
	case FB_DATATYPE_STRING, FB_DATATYPE_USTRING
		return rtlStrLen( expr )

	case FB_DATATYPE_CHAR
		litsym = astGetStrLitSymbol( expr )
		if( litsym = NULL ) then
			return rtlStrLen( expr )
		end if

		'' String literal, evaluate at compile-time
		lgt = symbGetStrLength( litsym )

	case FB_DATATYPE_WCHAR
		litsym = astGetStrLitSymbol( expr )
		if( litsym = NULL ) then
			return rtlWstrLen( expr )
		end if

		lgt = hWideLiteralLen( symbGetVarLitTextW( litsym ) )

	case FB_DATATYPE_FIXSTR
		'' len( fixstr ) returns the N from STRING * N, i.e. it works like sizeof()
		'' length of the stored data should always be same as the size
		'' where the data is padded with spaces and there is no null terminator
		lgt = astSizeOf( expr )
		assert( lgt >= 0 )

	case FB_DATATYPE_STRUCT
		'' Check whether there is a matching len() UOP overload
		lenexpr = astNewUOP( AST_OP_LEN, expr )
		if( lenexpr <> NULL ) then
			return lenexpr
		end if

		lgt = astSizeOf( expr )

	case else
		'' For anything else, len() means sizeof()
		lgt = astSizeOf( expr )

	end select

	astDelTree( expr )
	return astNewCONSTi( lgt )
end function

private function hLenSizeof( byval tk as FB_TOKEN, byval isasm as integer ) as ASTNODE ptr
	dim as ASTNODE ptr expr = any
	dim as integer dtype = any
	dim as longint lgt = any
	dim as FBSYMBOL ptr subtype = any
	dim as integer semantic_enabled = fbSemanticModelEnabled( ) and (isasm = FALSE)
	dim as LEX_LOCATION semantic_start, semantic_end
	dim as longint semantic_nonphysical_start = 0, semantic_nonphysical_end = 0
	dim as integer semantic_dtype = 0, semantic_has_close = FALSE
	dim as FBSYMBOL ptr semantic_subtype = NULL
	dim as longint semantic_operand = 0
	dim as string semantic_input = "type"
	dim as string semantic_kind = iif(tk = FB_TK_LEN, "len", "sizeof")
	if( semantic_enabled ) then
		semantic_start = lexGetCurrentLocation( )
		semantic_nonphysical_start = lexGetNonphysicalTokenCount( )
	end if

	'' LEN | SIZEOF
	lexSkipToken( LEXCHECK_POST_SUFFIX )

	'' '('
	hMatchLPRNT( )

	'' Type or an Expression
	expr = cTypeOrExpression( tk, dtype, subtype, lgt )

	'' Was it an expression?
	if( expr ) then
		'' Array without index makes this a SIZEOF()
		if( astIsNIDXARRAY( expr ) ) then
			tk = FB_TK_SIZEOF
		end if

	else
		dim is_fixlenstr as integer
		cUdtTypeMember( dtype, subtype, lgt, is_fixlenstr )

		if( (tk = FB_TK_LEN) andalso is_fixlenstr ) then
			'' A fixed string occupies whole code units including its terminator.
			'' Keep large byte counts exact when converting to character counts.
			select case typeGetDtAndPtrOnly( dtype )
			case FB_DATATYPE_CHAR, FB_DATATYPE_STRING, FB_DATATYPE_USTRING, FB_DATATYPE_FIXSTR
				lgt -= typeGetSize( FB_DATATYPE_CHAR )
				lgt \= typeGetSize( FB_DATATYPE_CHAR )
			case FB_DATATYPE_WCHAR
				lgt -= typeGetSize( env.target.wchar )
				lgt \= typeGetSize( env.target.wchar )
			end select
		end if
	end if

	if( semantic_enabled ) then
		if( expr <> NULL ) then
			semantic_dtype = astGetFullType(expr)
			semantic_subtype = astGetSubtype(expr)
			semantic_operand = expr->semantic_expression
			semantic_input = iif(astIsNIDXARRAY(expr), "array", "expression")
		else
			semantic_dtype = dtype
			semantic_subtype = subtype
		end if
		semantic_has_close = (lexGetToken( ) = CHAR_RPRNT)
	end if

	'' ')'
	if( lexGetToken( ) <> CHAR_RPRNT ) then
		errReport( FB_ERRMSG_EXPECTEDRPRNT )
		hSkipUntil( CHAR_RPRNT, TRUE )
	else
		if( isasm = FALSE ) then
			lexSkipToken( )
		end if
	end if

	if( expr = NULL ) then
		expr = astNewCONSTi( lgt )
	elseif( tk = FB_TK_LEN ) then
		expr = hLen( expr )
	else
		lgt = astSizeOf( expr )
		astDelTree( expr )
		expr = astNewCONSTi( lgt )
	end if

	if( semantic_enabled andalso semantic_has_close andalso (expr <> NULL) ) then
		semantic_end = lexGetLastLocation( )
		semantic_nonphysical_end = lexGetNonphysicalTokenCount( )
		fbSemanticModelExportParserExpression(expr, semantic_start, semantic_end, _
			semantic_nonphysical_start, semantic_nonphysical_end, -1)
		fbSemanticModelSizeQuery(expr->semantic_expression, semantic_dtype, semantic_subtype, _
			semantic_operand, semantic_kind, semantic_input)
	end if

	function = expr
end function

'':::::
'' cMathFunct   =   ABS( Expression )
''              |   SGN( Expression )
''              |   FIX( Expression )
''              |   INT( Expression )
''              |   LEN( data type | Expression ) .
''
function cMathFunct _
	( _
		byval tk as FB_TOKEN, _
		byval isasm as integer _
	) as ASTNODE ptr

	select case as const tk
	'' ABS( Expression )
	case FB_TK_ABS
		return hMathOp(AST_OP_ABS)

	'' SGN( Expression )
	case FB_TK_SGN
		return hMathOp(AST_OP_SGN)

	'' FIX( Expression )
	case FB_TK_FIX
		return hMathOp(AST_OP_FIX)

	'' FRAC( Expression )
	case FB_TK_FRAC
		return hMathOp(AST_OP_FRAC)

	'' INT( Expression )
	case FB_TK_INT
		return hMathOp(AST_OP_FLOOR)

	'' SIN/COS/...( Expression )
	case FB_TK_SIN
		return hMathOp(AST_OP_SIN)

	case FB_TK_ASIN
		return hMathOp(AST_OP_ASIN)

	case FB_TK_COS
		return hMathOp(AST_OP_COS)

	case FB_TK_ACOS
		return hMathOp(AST_OP_ACOS)

	case FB_TK_TAN
		return hMathOp(AST_OP_TAN)

	case FB_TK_ATN
		return hMathOp(AST_OP_ATAN)

	case FB_TK_SQR
		return hMathOp(AST_OP_SQRT)

	case FB_TK_LOG
		return hMathOp(AST_OP_LOG)

	case FB_TK_EXP
		return hMathOp(AST_OP_EXP)

	'' ATAN2( Expression ',' Expression )
	case FB_TK_ATAN2
		return hAtan2()

	'' LEN|SIZEOF( data type | Expression{idx-less arrays too} )
	case FB_TK_LEN, FB_TK_SIZEOF
		return hLenSizeof( tk, isasm )

	case else
		return NULL
	end select
end function

'' end of parser/intrinsics/parser-quirk-math.bas
