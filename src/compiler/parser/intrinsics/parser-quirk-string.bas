'' Project: FreeBASIC compiler - BASIC intrinsic syntax
'' -----------------------------------------
''
'' File: parser/intrinsics/parser-quirk-string.bas
''
'' Purpose:
''
''     Parse quirk string statements (MID, LSET) and functions (MID, INSTR)
''     parsing.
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

'' quirk string statements (MID, LSET) and functions (MID, INSTR) parsing
''
'' chng: sep/2004 written [v1ctor]


#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "parser/parser.bi"
#include once "runtime/rtl.bi"
#include once "ast/ast.bi"
#include once "tooling/semantic-hooks.bi"
#include once "tooling/semantic-expressions.bi"
#include once "tooling/semantic-recovery.bi"

declare sub fbSemanticModelStringSearch(byval result as ASTNODE ptr, byref kind as const string, _
	byval haystack as longint, byval pattern as longint, byval start_at as longint, _
	byval is_any as integer, byref first as LEX_LOCATION, byval nonphysical_start as longint)

const BITS_PER_BYTE = 8
const CHR_UNICODE = 2

'' Capture each operand before the runtime lowering can replace or coerce its AST.
private function hStringArgument(byref expr as ASTNODE ptr, byval dtype as integer) as longint
	dim as LEX_LOCATION first = lexGetCurrentLocation()
	dim as longint nonphysical_start = lexGetNonphysicalTokenCount()
	hMatchExpressionEx(expr, dtype)
	return fbSemanticModelOriginalExpression(expr, first, nonphysical_start, _
		lexGetLastLocation(), lexGetNonphysicalTokenCount())
end function

declare function fbSemanticModelFullEnabled( ) as integer
declare sub fbSemanticModelNativeByteInput _
	( byval result as ASTNODE ptr, byval operand_id as longint, _
	  byval token_id as integer, byval byte_width as integer, _
	  byref kind as const string, byref source_start as LEX_LOCATION, _
	  byval nonphysical_start as longint )

private function hCVIntConst _
	( _
		byval text as zstring ptr, _
		byval bytes as integer _
	) as longint

	dim as ulongint value = 0

	assert( text <> NULL )
	assert( bytes > 0 )
	assert( bytes <= sizeof(value) )

	''
	'' CV*() interprets the bytes in the string exactly as they would appear
	'' in the target program's memory.  When the compiler is cross-building,
	'' using the host's own CV* helpers here gives the wrong answer for
	'' big-endian targets such as the Wii.
	''
	if( fbIsHostBigEndian( ) ) then
		for i as integer = 0 to bytes - 1
			value = (value shl BITS_PER_BYTE) or culngint( (*text)[i] )
		next
	else
		for i as integer = bytes - 1 to 0 step -1
			value = (value shl BITS_PER_BYTE) or culngint( (*text)[i] )
		next
	end if

	'' Preserve the signed result that the runtime CV* function would return.
	var bits = bytes * BITS_PER_BYTE
	if( bytes < sizeof(value) ) then
		var signbit = 1ull shl (bits - 1)
		if( (value and signbit) <> 0 ) then
			value or= (not 0ull) shl bits
		end if
	end if

	function = cast( longint, value )
end function

'' MidStmt  =  MID '(' Expression{str}, Expression{int} (',' Expression{int}) ')' '=' Expression{str} .
function cMidStmt( ) as integer
	dim as ASTNODE ptr expr1 = any, expr2 = any, expr3 = any, expr4 = any

	function = FALSE

	'' MID
	lexSkipToken( LEXCHECK_POST_STRING_SUFFIX )

	'' '('
	hMatchLPRNT()

	'' Expression{str}
	hMatchExpressionEx( expr1, FB_DATATYPE_STRING )
	if( astIsConstant( expr1 ) ) then
		errReport( FB_ERRMSG_CONSTANTCANTBECHANGED, TRUE )
	end if

	'' ','
	hMatchCOMMA( )

	'' Expression{int}
	hMatchExpressionEx( expr2, FB_DATATYPE_INTEGER )

	'' ','?
	if( hMatch( CHAR_COMMA ) ) then
		'' Expression{int}
		hMatchExpressionEx( expr3, FB_DATATYPE_INTEGER )
	else
		expr3 = astNewCONSTi( -1 )
	end if

	'' ')'
	hMatchRPRNT( )

	'' '='
	if( cAssignToken( ) = FALSE ) then
		errReport( FB_ERRMSG_EXPECTEDEQ )
	end if

	'' Expression{str}
	hMatchExpressionEx( expr4, FB_DATATYPE_STRING )

	'' MID replaces only a substring. The remaining destination contents
	'' are retained; mark the actual variable, not a pointer/member base.
	fbSemanticModelSetAccess( expr1, "read-write" )
	function = rtlStrAssignMid( expr1, expr2, expr3, expr4 ) <> NULL
end function

#define CREATEFAKEID() _
	astNewVAR( symbAddTempVar( FB_DATATYPE_STRING ) )

'':::::
'' LRsetStmt        =   LSET|RSET String|UDT (','|'=') Expression|UDT
function cLRSetStmt(byval tk as FB_TOKEN) as integer
	dim as ASTNODE ptr dstexpr = any, srcexpr = any
	dim as integer dtype1 = any, dtype2 = any
	dim as FBSYMBOL ptr dst = any, src = any
	dim as integer is_rset = any

	'' (LSET|RSET)
	is_rset = (tk = FB_TK_RSET)
	lexSkipToken( LEXCHECK_POST_SUFFIX )

	'' Expression
	dstexpr = cVarOrDeref( )
	if( dstexpr = NULL ) then
		errReport( FB_ERRMSG_EXPECTEDIDENTIFIER )
		'' error recovery: fake a var
		dstexpr = CREATEFAKEID( )
	end if

	astTryOvlStringCONV( dstexpr )

	dtype1 = astGetDataType( dstexpr )
	select case as const dtype1
	case FB_DATATYPE_STRING, FB_DATATYPE_USTRING, FB_DATATYPE_FIXSTR, _
		 FB_DATATYPE_CHAR, FB_DATATYPE_WCHAR, _
		 FB_DATATYPE_STRUCT

		if( is_rset and (dtype1 = FB_DATATYPE_STRUCT) ) then
			errReport( FB_ERRMSG_INVALIDDATATYPES )
			'' error recovery: do lset instead
			is_rset = FALSE
		end if

		dim as FBSYMBOL ptr sym = astGetSymbol( dstexpr )

		if( sym = NULL ) then
			'' deref...
			if (astGetClass( dstexpr ) = AST_NODECLASS_DEREF) then
				sym = iif( astGetLeft( dstexpr ), astGetSymbol( astGetLeft( dstexpr ) ), NULL )
			end if
		end if

		if( sym = NULL ) then
			errReport( FB_ERRMSG_EXPECTEDIDENTIFIER, TRUE )
		else
			if( symbIsConstant( sym ) or typeIsConst( astGetFullType( dstexpr ) ) ) then
				errReport( FB_ERRMSG_CONSTANTCANTBECHANGED, TRUE )
			end if
		end if

	case else
		errReport( FB_ERRMSG_INVALIDDATATYPES )
		'' error recovery: fake a var
		astDelTree( dstexpr )
		dstexpr = CREATEFAKEID( )
	end select

	'' ',' or '='
	if( hMatch( CHAR_COMMA ) = FALSE ) then
		if( cAssignToken( ) = FALSE ) then
			errReport( FB_ERRMSG_EXPECTEDCOMMA )
		end if
	end if

	'' Expression
	hMatchExpressionEx( srcexpr, dtype1 )

	astTryOvlStringCONV( srcexpr )

	dtype2 = astGetDataType( srcexpr )
	select case as const dtype2
	case FB_DATATYPE_STRING, FB_DATATYPE_USTRING, FB_DATATYPE_FIXSTR, _
		 FB_DATATYPE_CHAR, FB_DATATYPE_WCHAR, _
		 FB_DATATYPE_STRUCT

	case else
		errReport( FB_ERRMSG_INVALIDDATATYPES )
		'' error recovery: fake a var
		astDelTree( srcexpr )
		srcexpr = CREATEFAKEID( )
	end select

	'' LSET/RSET use the existing width while changing the destination.
	'' Keep this direct grammar observation before runtime address lowering.
	fbSemanticModelSetAccess( dstexpr, "read-write" )
	if( (dtype1 = FB_DATATYPE_STRUCT) orelse _
		(dtype2 = FB_DATATYPE_STRUCT) ) then

		if( dtype1 <> dtype2 ) then
			errReport( FB_ERRMSG_INVALIDDATATYPES )
			'' no error recovery: stmt already parsed
			astDelTree( srcexpr )
			astDelTree( dstexpr )
			return TRUE
		end if

		dst = astGetSymbol( dstexpr )
		src = astGetSymbol( srcexpr )
		if( (dst = NULL) orelse (src = NULL) ) then
			errReport( FB_ERRMSG_EXPECTEDIDENTIFIER )
			'' no error recovery: stmt already parsed
			astDelTree( srcexpr )
			astDelTree( dstexpr )
			return TRUE
		end if

		assert( symbGetSizeOf( dst->subtype ) > 0 )
		assert( symbGetSizeOf( src->subtype ) > 0 )

		return rtlMemCopyClear( dstexpr, symbGetSizeOf( dst->subtype ), _
		                            srcexpr, symbGetSizeOf( src->subtype ) )
	else
		''
		'' rtlStrLRSet() preserves an overloaded LEN() from a UDT string
		'' conversion and selects the explicit-length runtime entry point.
		''
		return rtlStrLRSet( dstexpr, srcexpr, is_rset )
	end if

end function

private function cStrCHR(byval is_wstr as integer, byref source_start as LEX_LOCATION, byval nonphysical_start as longint) as ASTNODE ptr
	'' Nonprinting arguments need an escape, a length and up to 11
	'' octal digits for a 32-bit code point, plus one final terminator.
	const OCTAL_DIGITS = 11
	const CHR_BUFFER = FB_MAXCHRARGS * (2 + OCTAL_DIGITS) + 1
	static as zstring * (OCTAL_DIGITS + 1) o
	static as zstring * CHR_BUFFER zs
	static as wstring * CHR_BUFFER ws
	dim as integer v = any, i = any, cnt = any, isconst = any
	dim as ASTNODE ptr exprtb(0 to FB_MAXCHRARGS - 1) = any
	dim as longint argument_ids(0 to FB_MAXCHRARGS - 1)
	dim as ASTNODE ptr result = any

	hMatchLPRNT( )

	cnt = 0
	do
		argument_ids(cnt) = hStringArgument(exprtb(cnt), FB_DATATYPE_ULONG)
		if( exprtb(cnt) = NULL ) then return NULL
		cnt += 1
		if( cnt >= FB_MAXCHRARGS ) then
			exit do
		end if
	loop while( hMatch( CHAR_COMMA ) )

	hMatchRPRNT( )

	'' If all arguments are constant do the evaluation at compile-time.
	'' We can do this because we generate internal escape codes which are
	'' independent of compiler or target's sizeof(wstring) or the locale.
	isconst = TRUE
	for i = 0 to cnt-1
		if( astIsCONST( exprtb(i) ) = FALSE ) then
			isconst = FALSE
			exit for
		end if

		'' when the constant value is 0, we must not handle
		'' this as a constant string
		if( astConstEqZero( exprtb(i) ) ) then
			isconst = FALSE
			exit for
		end if
	next

	if( is_wstr = CHR_UNICODE ) then isconst = FALSE
	if( isconst and is_wstr ) then
		if( sizeof( wstring ) <> typeGetSize( env.target.wchar ) ) then
			const UTF16_UNIT_MAX = &hFFFFLL
			for i = 0 to cnt-1
				dim as longint value = astConstGetAsInt64( exprtb(i) )
				if( (value < 0) orelse (value > UTF16_UNIT_MAX) ) then
					isconst = FALSE
					exit for
				end if
			next
		end if
	end if

	if( isconst ) then
		'' A narrow string literal stores one byte per codepoint.
		const ZSTRING_LITERAL_BYTE_MAX = 255
		const CHAR_PRINTABLE_MAX = 127
		if( is_wstr = FALSE ) then
			zs = ""
		else
			ws = ""
		end if

		for i = 0 to cnt-1
			v = astConstFlushToInt( exprtb(i), FB_DATATYPE_ULONG )
			exprtb(i) = NULL

			if( is_wstr = FALSE ) then
				if( culngint( v ) > ZSTRING_LITERAL_BYTE_MAX ) then
					v = ZSTRING_LITERAL_BYTE_MAX
				end if
				if( (v < CHAR_SPACE) orelse (v > CHAR_PRINTABLE_MAX) ) then
					zs += ESCCHAR
					o = oct( v )
					zs += chr( len( o ) )
					zs += o
				else
					zs += chr( v )
				end if
			else
				if( (v < CHAR_SPACE) orelse (v > CHAR_PRINTABLE_MAX) ) then
					ws += ESCCHAR
					o = oct( v )
					ws += wchr( len( o ) )
					ws += o
				else
					ws += wchr( v )
				end if
			end if
		next

		if( is_wstr = FALSE ) then
			result = astNewVAR( symbAllocStrConst( zs, cnt ) )
		else
			result = astNewVAR( symbAllocWstrConst( ws, cnt ) )
		end if
	else
		result = rtlStrChr( cnt, exprtb(), is_wstr )
	end if
	dim as string intrinsic_kind = iif(is_wstr = CHR_UNICODE, "uchr", iif(is_wstr, "wchr", "chr"))
	fbSemanticModelStringIntrinsic(result, intrinsic_kind, cnt, argument_ids(), FALSE, source_start, nonphysical_start)
	return result
end function

private function cStrASC() as ASTNODE ptr
	dim as ASTNODE ptr expr1 = any, posexpr = any
	dim as longint p = any

	hMatchLPRNT( )
	hMatchExpressionEx( expr1, FB_DATATYPE_STRING )

	'' (',' Expression)?
	if( hMatch( CHAR_COMMA ) ) then
		hMatchExpressionEx( posexpr, FB_DATATYPE_INTEGER )
	else
		posexpr = NULL
	end if

	hMatchRPRNT( )

	'' constant? evaluate at compile-time
	dim as FBSYMBOL ptr litsym = NULL
	select case astGetDataType( expr1 )
	case FB_DATATYPE_CHAR, FB_DATATYPE_WCHAR
		litsym = astGetStrLitSymbol( expr1 )
	end select

	if( litsym <> NULL ) then
		'' if wstring, check if compile-time conversion can be done
		if( (astGetDataType( expr1 ) = FB_DATATYPE_WCHAR) and _
			(env.wcharconv = FB_WCHARCONV_NEVER) ) then
			p = -1
		else
			'' pos is an constant too?
			if( posexpr <> NULL ) then
				if( astIsCONST( posexpr ) ) then
					p = astConstFlushToInt( posexpr )
					posexpr = NULL

					if( p < 0 ) then
						p = 0
					end if
				else
					p = -1
				end if
			else
				p = 1
			end if
		end if

		if( p >= 0 ) then

			'' Constant string evaluation stays here because the rtlib ASC()
			'' entry point receives only a terminated pointer. hUnescape[W]()
			'' gives us the literal length, including embedded NUL characters.

			dim textlen as integer
			'' zstring?
			if( astGetDataType( expr1 ) <> FB_DATATYPE_WCHAR ) then
				'' remove internal escape format
				dim as zstring ptr zs = hUnescape( symbGetVarLitText( litsym ), textlen )

				'' use the textlen returned from hUnescape() to check the range on position
				if( (zs = NULL) orelse (textlen = 0) orelse  (p <= 0) orelse (p > textlen) ) then
					function = astNewCONSTi( clngint( 0 ), FB_DATATYPE_UINT )
				else
					function = astNewCONSTi( clngint( (*zs)[p-1] ), FB_DATATYPE_UINT )
				end if
			'' wstring..
			else
				'' remove internal escape format
				dim as wstring ptr ws = hUnescapeW( symbGetVarLitTextW( litsym ), textlen )

				'' use the textlen returned from hUnescapeW() to check the range on position
				if( (ws = NULL) orelse (textlen = 0) orelse  (p <= 0) orelse (p > textlen) ) then
					function = astNewCONSTi( clngint( 0 ), FB_DATATYPE_UINT )
				else
					function = astNewCONSTi( clngint( (*ws)[p-1] ), FB_DATATYPE_UINT )
				end if
			end if
			astDelNode( expr1 )
			expr1 = NULL
		end if
	end if

	if( expr1 <> NULL ) then
		function = rtlStrAsc( expr1, posexpr )
	end if
end function

'' CVI and MKI share the same explicit width syntax. Byte operations
'' use ASC and CHR, and no 128-bit runtime conversion is available.
private function hByteConversionType( ) as FB_DATATYPE
	var bits = cConstIntExpr( cGtInParensOnlyExpr( ) )
	select case bits
	case sizeof(short) * BITS_PER_BYTE, sizeof(long) * BITS_PER_BYTE, sizeof(longint) * BITS_PER_BYTE
	case else
		bits = 0
	end select
	var dtype = hIntegerTypeFromBitSize( bits, FALSE )
	if( hMatch( FB_TK_GT ) = FALSE ) then
		errReport( FB_ERRMSG_EXPECTEDGT )
	end if
	return dtype
end function

'':::::
'' cCVXFunct    =   CVD       '(' Expression{str} ')'
''              |   CVS       '(' Expression{str} ')'
''              |   CVI       '(' Expression{str} ')'
''              |   CVL       '(' Expression{str} ')'
''              |   CVSHORT   '(' Expression{str} ')'
''              |   CVLONGINT '(' Expression{str} ')'
''
function cCVXFunct(byval tk as FB_TOKEN) as ASTNODE ptr
	dim as LEX_LOCATION semantic_start = lexGetCurrentLocation( )
	dim as longint semantic_nonphysical = lexGetNonphysicalTokenCount( )
	'' CVD | CVS | CVI | CVL | CVSHORT | CVLONGINT
	lexSkipToken( LEXCHECK_POST_SUFFIX )

	dim as FB_DATATYPE dtype = FB_DATATYPE_INVALID

	'' ['<' lgt '>']
	if( (tk = FB_TK_CVI) andalso hMatch( FB_TK_LT ) ) then
		dtype = hByteConversionType( )
	end if

	'' '('
	hMatchLPRNT( )

	'' string expression
	dim as ASTNODE ptr expr1 = any
	dim as LEX_LOCATION semantic_operand_start = lexGetCurrentLocation( )
	dim as longint semantic_operand_nonphysical = lexGetNonphysicalTokenCount( )
	hMatchExpressionEx( expr1, FB_DATATYPE_STRING )
	dim as longint semantic_operand
	if( fbSemanticModelFullEnabled( ) ) then
		dim as LEX_LOCATION semantic_operand_end = lexGetLastLocation( )
		semantic_operand = fbSemanticModelOriginalExpression(expr1, semantic_operand_start, _
			semantic_operand_nonphysical, semantic_operand_end, lexGetNonphysicalTokenCount( ))
	end if

	'' ')'
	hMatchRPRNT( )

	'' constant? evaluate at compile-time
	dim as FBSYMBOL ptr litsym = NULL
	dim as integer is_str = FALSE
	select case astGetDataType( expr1 )
	case FB_DATATYPE_CHAR
		litsym = astGetStrLitSymbol( expr1 )
		is_str = TRUE
	case FB_DATATYPE_STRING, FB_DATATYPE_USTRING, FB_DATATYPE_FIXSTR, FB_DATATYPE_WCHAR
		is_str = TRUE
	end select

	dim as integer allowconst = TRUE

	'' determine return type (use this to determine function name)
	dim as FB_DATATYPE functype = any
	select case as const tk
	case FB_TK_CVD
		functype = FB_DATATYPE_DOUBLE
		allowconst = FALSE
	case FB_TK_CVS
		functype = FB_DATATYPE_SINGLE
		allowconst = FALSE
	case FB_TK_CVI
		if( dtype <> FB_DATATYPE_INVALID ) then
			functype = dtype
		else
			functype = env.lang.integerkeyworddtype
		end if

	case FB_TK_CVL
		functype = FB_DATATYPE_LONG
	case FB_TK_CVSHORT
		functype = FB_DATATYPE_SHORT
	case else
		assert(tk = FB_TK_CVLONGINT)
		functype = FB_DATATYPE_LONGINT
	end select

	dim as zstring ptr zs = any
	dim as integer zslen = any
	if( (allowconst <> FALSE) andalso (litsym <> NULL) ) then
		'' remove internal escape format
		zs = hUnescape( symbGetVarLitText( litsym ) )
		zslen = len( *zs )
	else
		zs = NULL
		zslen = 0
	end if

	dim as ASTNODE ptr funcexpr = NULL
	'' string parameter, or CVSHORT/CVI<16> (which can only take strings)
	if( is_str orelse (functype = FB_DATATYPE_SHORT) ) then
		if( zslen >= typeGetSize( functype ) ) then
			select case( functype )
			case FB_DATATYPE_DOUBLE
				funcexpr = astNewCONSTf( cvd( *zs ), FB_DATATYPE_DOUBLE )
			case FB_DATATYPE_SINGLE
				funcexpr = astNewCONSTf( cvs( *zs ), FB_DATATYPE_SINGLE )
			case else
				select case( typeGetSize( functype ) )
				case sizeof(short)
					funcexpr = astNewCONSTi( hCVIntConst( zs, sizeof(short) ), FB_DATATYPE_SHORT )
				case sizeof(long)
					funcexpr = astNewCONSTi( hCVIntConst( zs, sizeof(long) ), functype )
				case else
					funcexpr = astNewCONSTi( hCVIntConst( zs, sizeof(longint) ), functype )
				end select
			end select
			astDelNode( expr1 )
		else
			select case( functype )
			case FB_DATATYPE_DOUBLE
				funcexpr = astNewCALL( PROCLOOKUP( CVD ) )
			case FB_DATATYPE_SINGLE
				funcexpr = astNewCALL( PROCLOOKUP( CVS ) )
			case else
				select case( typeGetSize( functype ) )
				case sizeof(short)
					funcexpr = astNewCALL( PROCLOOKUP( CVSHORT ) )
				case sizeof(long)
					funcexpr = astNewCALL( PROCLOOKUP( CVL ) )
				case else
					funcexpr = astNewCALL( PROCLOOKUP( CVLONGINT ) )
				end select
			end select

			'' byref expr as string
			if( astNewARG( funcexpr, expr1 ) = NULL ) then
				funcexpr = NULL
			end if
		end if
	else
		select case( functype )
		case FB_DATATYPE_DOUBLE
			funcexpr = astNewCALL( PROCLOOKUP( CVDFROMLONGINT ) )
		case FB_DATATYPE_SINGLE
			funcexpr = astNewCALL( PROCLOOKUP( CVSFROML ) )
		case else
			if( typeGetSize( functype ) = sizeof(long) ) then
				funcexpr = astNewCALL( PROCLOOKUP( CVLFROMS ) )
			else
				funcexpr = astNewCALL( PROCLOOKUP( CVLONGINTFROMD ) )
			end if
		end select

		if( funcexpr <> NULL ) then
			'' byref expr as numtype
			if( astNewARG( funcexpr, expr1 ) = NULL ) then
				funcexpr = NULL
			end if
		end if
	end if

	if( funcexpr <> NULL ) then
		funcexpr = astNewCONV( functype, NULL, funcexpr )
	end if

	if( funcexpr = NULL ) then
		'' miscellaneous problem, this message should be roughly appropriate
		errReport( FB_ERRMSG_INVALIDDATATYPES )
	end if

	'' Numeric-only CV overloads reinterpret bits without a byte sequence.
	if( is_str or (functype = FB_DATATYPE_SHORT) ) then
		fbSemanticModelNativeByteInput(funcexpr, semantic_operand, tk, typeGetSize(functype), _
			"unpack", semantic_start, semantic_nonphysical)
	end if
	function = funcexpr
end function

'':::::
'' cMKXFunct    =   MKD       '(' Expression{double}  ')'
''              |   MKS       '(' Expression{float}   ')'
''              |   MKI       '(' Expression{int}     ')'
''              |   MKL       '(' Expression{long}    ')'
''              |   MKSHORT   '(' Expression{short}   ')'
''              |   MKLONGINT '(' Expression{longint} ')'
''
function cMKXFunct(byval tk as FB_TOKEN) as ASTNODE ptr
	dim as LEX_LOCATION semantic_start = lexGetCurrentLocation( )
	dim as longint semantic_nonphysical = lexGetNonphysicalTokenCount( )
	'' MKD | MKS | MKI | MKL | MKSHORT | MKLONGINT
	lexSkipToken( LEXCHECK_POST_STRING_SUFFIX )

	dim as FB_DATATYPE dtype = FB_DATATYPE_INVALID

	'' ['<' lgt '>']
	if( (tk = FB_TK_MKI) andalso hMatch( FB_TK_LT ) ) then
		dtype = hByteConversionType( )
	end if


	hMatchLPRNT( )

	dim as ASTNODE ptr expr1 = any
	dim as LEX_LOCATION semantic_operand_start = lexGetCurrentLocation( )
	dim as longint semantic_operand_nonphysical = lexGetNonphysicalTokenCount( )
	hMatchExpressionEx( expr1, FB_DATATYPE_STRING )
	dim as longint semantic_operand
	if( fbSemanticModelFullEnabled( ) ) then
		dim as LEX_LOCATION semantic_operand_end = lexGetLastLocation( )
		semantic_operand = fbSemanticModelOriginalExpression(expr1, semantic_operand_start, _
			semantic_operand_nonphysical, semantic_operand_end, lexGetNonphysicalTokenCount( ))
	end if

	hMatchRPRNT( )

	dim as ASTNODE ptr funcexpr = NULL
	dim as integer semantic_width

	#macro doMKX( token )
		select case as const astGetDataType( expr1 )
		case FB_DATATYPE_LONGINT, FB_DATATYPE_ULONGINT
			funcexpr = astNewCONSTstr( str( token( astConstGetAsInt64( expr1 ) ) ) )
		case FB_DATATYPE_SINGLE, FB_DATATYPE_DOUBLE
			funcexpr = astNewCONSTstr( str( token( astConstGetAsDouble( expr1 ) ) ) )
		case FB_DATATYPE_LONG, FB_DATATYPE_ULONG
			if( 4 = len( integer ) ) then
				funcexpr = astNewCONSTstr( str( token( astGetValueAsInt( expr1 ) ) ) )
			else
				funcexpr = astNewCONSTstr( str( token( astConstGetAsInt64( expr1 ) ) ) )
			end if
		case else
			funcexpr = astNewCONSTstr( str( token( astGetValueAsInt( expr1 ) ) ) )
		end select
	#endmacro

'   '' I don't know how to do this properly, the NULLs ruin it.
'   '' constant? eval at compile-time
'   if( astIsCONST( expr1 ) ) then
'       select case as const tk
'       case FB_TK_MKD
'           doMKX( mkd )
'       case FB_TK_MKS
'           doMKX( mks )
'       case FB_TK_MKI
'           doMKX( mki )
'       case FB_TK_MKL
'           doMKX( mkl )
'       case FB_TK_MKSHORT
'           doMKX( mkshort )
'       case FB_TK_MKLONGINT
'           doMKX( mklongint )
'       end select
'       astDelNode( expr1 )
'       expr1 = NULL
'   end if

	if( expr1 <> NULL ) then
		select case as const tk
		case FB_TK_MKD
			funcexpr = astNewCALL( PROCLOOKUP( MKD ) )
			semantic_width = sizeof(double)
		case FB_TK_MKS
			funcexpr = astNewCALL( PROCLOOKUP( MKS ) )
			semantic_width = sizeof(single)
		case FB_TK_MKI
			if( dtype = FB_DATATYPE_INVALID ) then
				dtype = env.lang.integerkeyworddtype
			end if

			semantic_width = typeGetSize(dtype)
			if( typeGetDtAndPtrOnly( dtype ) = FB_DATATYPE_INTEGER ) then
				'' fb_MKI() is for INTEGERs, both on 32bit and on 64bit
				funcexpr = astNewCALL( PROCLOOKUP( MKI ) )
			else
				select case( typeGetSizeType( dtype ) )
				case FB_SIZETYPE_INT16
					funcexpr = astNewCALL( PROCLOOKUP( MKSHORT ) )
				case FB_SIZETYPE_INT32
					funcexpr = astNewCALL( PROCLOOKUP( MKL ) )
				case FB_SIZETYPE_INT64
					funcexpr = astNewCALL( PROCLOOKUP( MKLONGINT ) )
				end select
			end if

		case FB_TK_MKL
			funcexpr = astNewCALL( PROCLOOKUP( MKL ) )
			semantic_width = sizeof(long)
		case FB_TK_MKSHORT
			funcexpr = astNewCALL( PROCLOOKUP( MKSHORT ) )
			semantic_width = sizeof(short)
		case else
			assert(tk = FB_TK_MKLONGINT)
			funcexpr = astNewCALL( PROCLOOKUP( MKLONGINT ) )
			semantic_width = sizeof(longint)
		end select

		'' byval expr as {type}
		if( astNewARG( funcexpr, expr1 ) = NULL ) then
			funcexpr = NULL
		end if
	end if

	if( funcexpr = NULL ) then
		'' miscellaneous problem, this message should be roughly appropriate
		errReport( FB_ERRMSG_INVALIDDATATYPES )
	end if

	fbSemanticModelNativeByteInput(funcexpr, semantic_operand, tk, semantic_width, _
		"pack", semantic_start, semantic_nonphysical)
	function = funcexpr
end function


'':::::
'' cStringFunct =   W|STR$ '(' Expression{bool|int|float|double} ')'
''              |   MID$ '(' Expression ',' Expression (',' Expression)? ')'
''              |   W|STRING$ '(' Expression ',' Expression{int|str} ')' .
''              |   INSTR '(' (Expression{int} ',')? Expression{str}, "ANY"? Expression{str} ')'
''              |   INSTRREV '(' Expression{str}, "ANY"? Expression{str} (',' Expression{int})? ')'
''              |   RTRIM$ '(' Expression{str} (, "ANY" Expression{str} )? ')'
''              |   LCASE|UCASE '(' Expression{str} [, Expression{integer}] ')'
''
function cStringFunct(byval tk as FB_TOKEN) as ASTNODE ptr
	dim as ASTNODE ptr expr1 = any, expr2 = any, expr3 = any
	dim as integer is_any = any, is_wstr = any
	dim as LEX_LOCATION intrinsic_start = lexGetCurrentLocation( )
	dim as longint intrinsic_nonphysical_start = lexGetNonphysicalTokenCount( )
	dim as longint trim_arguments(0 to 1)
	dim as integer trim_argument_count
	dim as LEX_LOCATION trim_argument_starts(0 to 1), trim_argument_ends(0 to 1)
	dim as longint trim_argument_nonphysical_starts(0 to 1), trim_argument_nonphysical_ends(0 to 1)
	const MID_REQUIRED = 2
	const MID_MAX_ARGS = MID_REQUIRED + 1
	dim as longint mid_arguments(0 to MID_MAX_ARGS - 1)
	dim as integer mid_argument_count

	function = NULL

	select case tk
	case FB_TK_USTRING
		lexSkipToken( LEXCHECK_POST_SUFFIX )
		hMatchLPRNT( )
		hMatchExpressionEx( expr1, FB_DATATYPE_STRING )
		if( hMatch( CHAR_COMMA ) ) then
			hMatchExpressionEx( expr2, FB_DATATYPE_INTEGER )
			if( astGetDataType( expr2 ) <> FB_DATATYPE_USTRING and _
			    typeGetClass( astGetDataType( expr2 ) ) = FB_DATACLASS_STRING ) then
				expr2 = rtlToUstr( expr2 )
			end if
			if( astGetDataType( expr2 ) = FB_DATATYPE_WCHAR ) then expr2 = rtlToUstr( expr2 )
			expr1 = rtlStrFill( expr1, expr2, TRUE )
		else
			expr1 = rtlToUstr( expr1 )
		end if
		hMatchRPRNT( )
		if( expr1 = NULL ) then errReport( FB_ERRMSG_INVALIDDATATYPES )
		function = expr1

	case FB_TK_UCHR
		lexSkipToken( LEXCHECK_POST_SUFFIX )
		function = cStrCHR( CHR_UNICODE, intrinsic_start, intrinsic_nonphysical_start )

	'' W|STR '(' Expression{bool|int|float|double|wstring} ')'
	case FB_TK_STR, FB_TK_WSTR
		is_wstr = (tk = FB_TK_WSTR)
		lexSkipToken( iif( is_wstr, LEXCHECK_POST_SUFFIX, LEXCHECK_POST_STRING_SUFFIX ) )

		hMatchLPRNT( )
		dim as LEX_LOCATION format_argument_start = lexGetCurrentLocation( )
		dim as longint format_argument_nonphysical_start = lexGetNonphysicalTokenCount( )
		hMatchExpressionEx( expr1, FB_DATATYPE_INTEGER )
		dim as longint format_arguments(0 to 0)
		'' rtlToStr/rtlToWstr may consume this AST while folding a constant.
		'' Keep its immutable parser identity before lowering the formatter.
		format_arguments(0) = fbSemanticModelOriginalExpression _
			(expr1, format_argument_start, format_argument_nonphysical_start, _
			 lexGetLastLocation( ), lexGetNonphysicalTokenCount( ))
		hMatchRPRNT( )

		if( is_wstr = FALSE ) then
			expr1 = rtlToStr( expr1, fbLangIsSet( FB_LANG_QB ) )
		else
			expr1 = rtlToWstr( expr1 )
		end if
		if( expr1 = NULL ) then
			errReport( FB_ERRMSG_INVALIDDATATYPES )
			expr1 = fbSemanticModelRecoveryNode( _
				astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
				"parser/intrinsics/parser-quirk-string.bas", __LINE__)
		end if

		dim as string format_kind = iif(is_wstr, "wstr", iif(fbLangIsSet(FB_LANG_QB), "str-qb", "str"))
		fbSemanticModelStringIntrinsic(expr1, format_kind, 1, format_arguments(), FALSE, intrinsic_start, intrinsic_nonphysical_start)
		function = expr1

	'' MID '(' Expression ',' Expression (',' Expression)? ')'
	case FB_TK_MID
		lexSkipToken( LEXCHECK_POST_STRING_SUFFIX )

		hMatchLPRNT( )
		mid_argument_count = MID_REQUIRED
		mid_arguments(0) = hStringArgument(expr1, FB_DATATYPE_STRING)
		if( expr1 = NULL ) then exit function
		hMatchCOMMA( )
		mid_arguments(1) = hStringArgument(expr2, FB_DATATYPE_INTEGER)
		if( expr2 = NULL ) then exit function
		if( hMatch( CHAR_COMMA ) ) then
			mid_argument_count = MID_MAX_ARGS
			mid_arguments(MID_REQUIRED) = hStringArgument(expr3, FB_DATATYPE_INTEGER)
			if( expr3 = NULL ) then exit function
		else
			expr3 = astNewCONSTi( -1 )
		end if
		hMatchRPRNT( )

		expr1 = rtlStrMid( expr1, expr2, expr3 )
		if( expr1 <> NULL ) then
			fbSemanticModelStringIntrinsic(expr1, "mid", mid_argument_count, _
				mid_arguments(), FALSE, intrinsic_start, intrinsic_nonphysical_start)
		end if
		if( expr1 = NULL ) then
			errReport( FB_ERRMSG_INVALIDDATATYPES )
			expr1 = fbSemanticModelRecoveryNode( _
				astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
				"parser/intrinsics/parser-quirk-string.bas", __LINE__)
		end if

		function = expr1

	'' W|STRING '(' Expression ',' Expression{int|str} ')'
	case FB_TK_STRING, FB_TK_WSTRING
		is_wstr = (tk = FB_TK_WSTRING)
		lexSkipToken( iif( is_wstr, LEXCHECK_POST_SUFFIX, LEXCHECK_POST_STRING_SUFFIX ) )


		hMatchLPRNT( )
		hMatchExpressionEx( expr1, FB_DATATYPE_INTEGER )
		hMatchCOMMA( )
		hMatchExpressionEx( expr2, FB_DATATYPE_INTEGER )
		hMatchRPRNT( )

		if( is_wstr = FALSE ) then
			expr1 = rtlStrFill( expr1, expr2 )
		else
			expr1 = rtlWstrFill( expr1, expr2 )
		end if
		if( expr1 = NULL ) then
			errReport( FB_ERRMSG_INVALIDDATATYPES )
			expr1 = fbSemanticModelRecoveryNode( _
				astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
				"parser/intrinsics/parser-quirk-string.bas", __LINE__)
		end if

		function = expr1

	'' W|CHR '(' Expression (',' Expression )* ')'
	case FB_TK_CHR, FB_TK_WCHR
		is_wstr = (tk = FB_TK_WCHR)
		lexSkipToken( iif( is_wstr, LEXCHECK_POST_SUFFIX, LEXCHECK_POST_STRING_SUFFIX ) )

		function = cStrCHR(is_wstr, intrinsic_start, intrinsic_nonphysical_start)

	'' ASC '(' Expression (',' Expression)? ')'
	case FB_TK_ASC
		lexSkipToken( LEXCHECK_POST_SUFFIX )

		function = cStrASC()

	case FB_TK_INSTR
		lexSkipToken( LEXCHECK_POST_SUFFIX )

		hMatchLPRNT( )
		dim as longint search_first = hStringArgument(expr1, FB_DATATYPE_INTEGER)
		hMatchCOMMA( )
		is_any = hMatch( FB_TK_ANY, LEXCHECK_POST_SUFFIX )
		dim as longint search_second = hStringArgument(expr2, FB_DATATYPE_STRING)
		dim as longint search_third, search_haystack, search_pattern, search_start
		expr3 = NULL
		if( is_any = FALSE ) then
			if( hMatch( CHAR_COMMA ) ) then
				is_any = hMatch( FB_TK_ANY, LEXCHECK_POST_SUFFIX )
				search_third = hStringArgument(expr3, FB_DATATYPE_STRING)
			end if
		end if
		if( expr3 = NULL ) then
			search_haystack = search_first
			search_pattern = search_second
			expr3 = expr2
			expr2 = expr1
			expr1 = astNewCONSTi( 1 )
		else
			search_haystack = search_second
			search_pattern = search_third
			search_start = search_first
		end if
		hMatchRPRNT( )

		expr1 = rtlStrInstr( expr1, expr2, expr3, is_any )
		if( expr1 = NULL ) then
			errReport( FB_ERRMSG_INVALIDDATATYPES )
			expr1 = fbSemanticModelRecoveryNode( _
				astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
				"parser/intrinsics/parser-quirk-string.bas", __LINE__)
		else
			fbSemanticModelStringSearch(expr1, "instr", search_haystack, search_pattern, _
				search_start, is_any, intrinsic_start, intrinsic_nonphysical_start)
		end if

		function = expr1

	case FB_TK_INSTRREV
		lexSkipToken( LEXCHECK_POST_SUFFIX )

		hMatchLPRNT( )
		dim as longint reverse_haystack = hStringArgument(expr1, FB_DATATYPE_STRING)
		hMatchCOMMA( )
		is_any = hMatch( FB_TK_ANY, LEXCHECK_POST_SUFFIX )
		dim as longint reverse_pattern = hStringArgument(expr2, FB_DATATYPE_STRING)
		dim as longint reverse_start
		if( hMatch( CHAR_COMMA ) ) then
			reverse_start = hStringArgument(expr3, FB_DATATYPE_INTEGER)
		else
			expr3 = astNewCONSTi( -1 )
		end if
		hMatchRPRNT( )

		expr1 = rtlStrInstrRev( expr3, expr1, expr2, is_any )
		if( expr1 = NULL ) then
			errReport( FB_ERRMSG_INVALIDDATATYPES )
			expr1 = fbSemanticModelRecoveryNode( _
				astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
				"parser/intrinsics/parser-quirk-string.bas", __LINE__)
		else
			fbSemanticModelStringSearch(expr1, "instrrev", reverse_haystack, reverse_pattern, _
				reverse_start, is_any, intrinsic_start, intrinsic_nonphysical_start)
		end if

		function = expr1

	case FB_TK_TRIM, FB_TK_LTRIM, FB_TK_RTRIM
		lexSkipToken( LEXCHECK_POST_STRING_SUFFIX )

		hMatchLPRNT( )
		trim_argument_starts(0) = lexGetCurrentLocation( )
		trim_argument_nonphysical_starts(0) = lexGetNonphysicalTokenCount( )
		hMatchExpressionEx( expr1, FB_DATATYPE_STRING )
		trim_argument_ends(0) = lexGetLastLocation( )
		trim_argument_nonphysical_ends(0) = lexGetNonphysicalTokenCount( )
		if( hMatch( CHAR_COMMA ) ) then
			is_any = hMatch( FB_TK_ANY, LEXCHECK_POST_SUFFIX )
			trim_argument_starts(1) = lexGetCurrentLocation( )
			trim_argument_nonphysical_starts(1) = lexGetNonphysicalTokenCount( )
			hMatchExpressionEx( expr2, FB_DATATYPE_STRING )
			trim_argument_ends(1) = lexGetLastLocation( )
			trim_argument_nonphysical_ends(1) = lexGetNonphysicalTokenCount( )
		else
			is_any = FALSE
			expr2 = NULL
		end if
		hMatchRPRNT( )
		trim_arguments(0) = fbSemanticModelOriginalExpression _
			(expr1, trim_argument_starts(0), trim_argument_nonphysical_starts(0), _
			 trim_argument_ends(0), trim_argument_nonphysical_ends(0))
		trim_argument_count = 1
		if( expr2 <> NULL ) then
			trim_arguments(1) = fbSemanticModelOriginalExpression _
				(expr2, trim_argument_starts(1), trim_argument_nonphysical_starts(1), _
				 trim_argument_ends(1), trim_argument_nonphysical_ends(1))
			trim_argument_count = 2
		end if

		select case (tk)
		case FB_TK_TRIM
			expr1 = rtlStrTrim( expr1, expr2, is_any )
		case FB_TK_LTRIM
			expr1 = rtlStrLTrim( expr1, expr2, is_any )
		case FB_TK_RTRIM
			expr1 = rtlStrRTrim( expr1, expr2, is_any )
		end select

		if( expr1 = NULL ) then
			errReport( FB_ERRMSG_INVALIDDATATYPES )
			expr1 = fbSemanticModelRecoveryNode( _
				astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
				"parser/intrinsics/parser-quirk-string.bas", __LINE__)
		end if
		dim as string intrinsic_kind = iif(tk = FB_TK_TRIM, "trim", iif(tk = FB_TK_LTRIM, "ltrim", "rtrim"))
		fbSemanticModelStringIntrinsic(expr1, intrinsic_kind, trim_argument_count, trim_arguments(), is_any, intrinsic_start, intrinsic_nonphysical_start)

		function = expr1

	'' LCASE|UCASE '(' Expression{string} [, Expression{integer}] ')'
	case FB_TK_LCASE, FB_TK_UCASE
		lexSkipToken( LEXCHECK_POST_STRING_SUFFIX )

		hMatchLPRNT( )
		hMatchExpressionEx( expr1, FB_DATATYPE_STRING )

		'' Mode parameter given?
		if( hMatch( CHAR_COMMA ) ) then
			hMatchExpressionEx( expr2, FB_DATATYPE_INTEGER )
		else
			expr2 = NULL  '' Let rtlStrCase() use the default value
		end if

		hMatchRPRNT( )

		function = rtlStrCase( expr1, expr2, (tk = FB_TK_LCASE) )

	end select

end function

'' end of parser/intrinsics/parser-quirk-string.bas
