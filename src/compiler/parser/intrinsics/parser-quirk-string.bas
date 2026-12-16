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
#include once "support/utf16.bi"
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
	expr = hMatchExpr( dtype )
	if( expr = NULL ) then return 0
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
		byref text as const zstring, _
		byval bytes as integer _
	) as longint

	dim as ulongint value = 0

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
			value = (value shl BITS_PER_BYTE) or culngint( text[i] )
		next
	else
		for i as integer = bytes - 1 to 0 step -1
			value = (value shl BITS_PER_BYTE) or culngint( text[i] )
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

private function hIsLRSetType( byval dtype as integer ) as boolean
	select case as const dtype
	case FB_DATATYPE_STRING, FB_DATATYPE_USTRING, FB_DATATYPE_FIXSTR, _
	     FB_DATATYPE_CHAR, FB_DATATYPE_WCHAR, FB_DATATYPE_STRUCT
		return TRUE
	case else
		return FALSE
	end select
end function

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
	if( hIsLRSetType( dtype1 ) ) then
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

	else
		errReport( FB_ERRMSG_INVALIDDATATYPES )
		'' error recovery: fake a var
		astDelTree( dstexpr )
		dstexpr = CREATEFAKEID( )
	end if

	'' ',' or '='
	if( hMatch( CHAR_COMMA ) = FALSE ) then
		if( cAssignToken( ) = FALSE ) then
			errReport( FB_ERRMSG_EXPECTEDCOMMA )
		end if
	end if

	'' Expression
	srcexpr = hMatchExpr( dtype1 )
	if( srcexpr = NULL ) then
		astDelTree( dstexpr )
		return FALSE
	end if

	astTryOvlStringCONV( srcexpr )

	dtype2 = astGetDataType( srcexpr )
	if( hIsLRSetType( dtype2 ) = FALSE ) then
		errReport( FB_ERRMSG_INVALIDDATATYPES )
		'' error recovery: fake a var
		astDelTree( srcexpr )
		srcexpr = CREATEFAKEID( )
	end if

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
	dim as integer i = any, cnt = 0
	dim as integer isconst = (is_wstr <> CHR_UNICODE)
	dim as ASTNODE ptr exprtb(0 to FB_MAXCHRARGS - 1) = any
	dim as longint argument_ids(0 to FB_MAXCHRARGS - 1)
	dim as ASTNODE ptr result = any

	hMatchLPRNT( )

	'' A zero code unit must stay in a counted string. If the target
	'' and host wchar sizes differ, defer non-UTF16 values to the target.
	const UTF16_UNIT_MAX = &hFFFFLL
	var cross_wchar = (is_wstr <> FALSE) andalso (sizeof(wstring) <> typeGetSize( env.target.wchar ))
	do
		dim as ASTNODE ptr expr
		argument_ids(cnt) = hStringArgument( expr, FB_DATATYPE_ULONG )
		if( expr = NULL ) then
			for i = 0 to cnt - 1
				astDelTree( exprtb(i) )
			next
			return NULL
		end if
		if( isconst ) then
			if( (astIsCONST( expr ) = FALSE) orelse astConstEqZero( expr ) ) then
				isconst = FALSE
			elseif( cross_wchar ) then
				var value = astConstGetAsInt64( expr )
				if( (value < 0) orelse (value > UTF16_UNIT_MAX) ) then isconst = FALSE
			end if
		end if
		exprtb(cnt) = expr
		cnt += 1
		if( cnt >= FB_MAXCHRARGS ) then exit do
	loop while( hMatch( CHAR_COMMA ) )

	hMatchRPRNT( )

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
			var v = culng( astConstFlushToInt( exprtb(i), FB_DATATYPE_ULONG ) )
			exprtb(i) = NULL

			if( is_wstr = FALSE ) then
				if( v > ZSTRING_LITERAL_BYTE_MAX ) then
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

'' ASC on a literal uses a one-based unit index, even beyond an embedded
'' zero. Keep it as LONGINT until the bounds are known on a 32-bit host.
private function hWideLiteralAsc( byval text as wstring ptr, byval position as longint ) as longint
	if( (text = NULL) orelse (position <= 0) ) then return 0
	var limit = text + len( *text )
	var unit_bytes = fbGetTargetWcharSize( )
	while( text < limit )
		dim as uinteger first_unit, second_unit
		var ch = hReadWstrChar( text, limit )
		var units = hTargetWstrUnits( ch, unit_bytes, first_unit, second_unit )
		if( position = 1 ) then return clngint( first_unit )
		if( position = units ) then return clngint( second_unit )
		position -= units
	wend
	return 0
end function

private function cStrASC() as ASTNODE ptr
	dim as ASTNODE ptr expr1 = any, posexpr = any
	dim as longint p = any

	hMatchLPRNT( )
	expr1 = hMatchExpr( FB_DATATYPE_STRING )
	if( expr1 = NULL ) then return NULL

	'' (',' Expression)?
	if( hMatch( CHAR_COMMA ) ) then
		posexpr = hMatchExpr( FB_DATATYPE_INTEGER )
		if( posexpr = NULL ) then
			astDelTree( expr1 )
			return NULL
		end if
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

			dim as longint value = 0
			if( astGetDataType( expr1 ) = FB_DATATYPE_WCHAR ) then
				value = hWideLiteralAsc( symbGetVarLitTextW( litsym ), p )
			else
				'' The byte count includes any embedded NUL characters.
				dim as integer textlen
				var zs = hUnescape( symbGetVarLitText( litsym ), textlen )
				if( (zs <> NULL) andalso (p > 0) andalso (p <= textlen) ) then
					value = (*zs)[p-1]
				end if
			end if

			var result = astNewCONSTi( value, FB_DATATYPE_UINT )
			astDelNode( expr1 )
			return result
		end if
	end if

	return rtlStrAsc( expr1, posexpr )
end function

'' CVI and MKI share the same explicit width syntax. Byte operations
'' use ASC and CHR, and no 128-bit runtime conversion is available.
private function hByteConversionType( ) as FB_DATATYPE
	var bits = cConstIntExpr( cGtInParensOnlyExpr( ) )
	dim as FB_DATATYPE dtype = any
	select case bits
	case sizeof(short) * BITS_PER_BYTE, sizeof(long) * BITS_PER_BYTE, sizeof(longint) * BITS_PER_BYTE
		dtype = hIntegerTypeFromBitSize( bits, FALSE )
	case else
		errReport( FB_ERRMSG_INVALIDSIZE, TRUE )
		dtype = FB_DATATYPE_INTEGER
	end select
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
	expr1 = hMatchExpr( FB_DATATYPE_STRING )
	if( expr1 = NULL ) then return NULL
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


	'' determine return type (use this to determine function name)
	dim as FB_DATATYPE functype = any
	select case as const tk
	case FB_TK_CVD
		functype = FB_DATATYPE_DOUBLE
		litsym = NULL
	case FB_TK_CVS
		functype = FB_DATATYPE_SINGLE
		litsym = NULL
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

	dim as ASTNODE ptr funcexpr = NULL
	var bytes = typeGetSize( functype )
	'' Only integer conversions can fold. A CV argument is counted binary
	'' data, so an escaped NUL is a byte even in the middle of the value.
	if( litsym <> NULL ) then
		dim as integer zslen
		var zs = hUnescape( symbGetVarLitText( litsym ), zslen )
		if( (zs <> NULL) andalso (bytes > 0) andalso _
		    (bytes <= sizeof(longint)) andalso (zslen >= bytes) ) then
			funcexpr = astNewCONSTi( hCVIntConst( *zs, bytes ), functype )
			if( funcexpr <> NULL ) then astDelTree( expr1 )
		end if
	end if

	if( funcexpr = NULL ) then
		'' CVSHORT and CVI<16> accept only a byte string.
		if( is_str orelse (functype = FB_DATATYPE_SHORT) ) then
			select case( functype )
			case FB_DATATYPE_DOUBLE
				funcexpr = astNewCALL( PROCLOOKUP( CVD ) )
			case FB_DATATYPE_SINGLE
				funcexpr = astNewCALL( PROCLOOKUP( CVS ) )
			case else
				select case( bytes )
				case sizeof(short)
					funcexpr = astNewCALL( PROCLOOKUP( CVSHORT ) )
				case sizeof(long)
					funcexpr = astNewCALL( PROCLOOKUP( CVL ) )
				case else
					funcexpr = astNewCALL( PROCLOOKUP( CVLONGINT ) )
				end select
			end select
		else
			select case( functype )
			case FB_DATATYPE_DOUBLE
				funcexpr = astNewCALL( PROCLOOKUP( CVDFROMLONGINT ) )
			case FB_DATATYPE_SINGLE
				funcexpr = astNewCALL( PROCLOOKUP( CVSFROML ) )
			case else
				if( bytes = sizeof(long) ) then
					funcexpr = astNewCALL( PROCLOOKUP( CVLFROMS ) )
				else
					funcexpr = astNewCALL( PROCLOOKUP( CVLONGINTFROMD ) )
				end if
			end select
		end if

		if( astAddOwnedArg( funcexpr, expr1 ) ) then
			var callnode = funcexpr
			funcexpr = astNewCONV( functype, NULL, callnode )
			if( funcexpr = NULL ) then astDelTree( callnode )
		else
			astDelTree( funcexpr )
			funcexpr = NULL
		end if
	end if

	if( funcexpr = NULL ) then
		'' miscellaneous problem, this message should be roughly appropriate
		errReport( FB_ERRMSG_INVALIDDATATYPES )
	end if

	'' Numeric-only CV overloads reinterpret bits without a byte sequence.
	if( is_str or (functype = FB_DATATYPE_SHORT) ) then
		fbSemanticModelNativeByteInput(funcexpr, semantic_operand, tk, bytes, _
			"unpack", semantic_start, semantic_nonphysical)
	end if
	return funcexpr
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
	expr1 = hMatchExpr( FB_DATATYPE_STRING )
	if( expr1 = NULL ) then return NULL
	dim as longint semantic_operand
	if( fbSemanticModelFullEnabled( ) ) then
		dim as LEX_LOCATION semantic_operand_end = lexGetLastLocation( )
		semantic_operand = fbSemanticModelOriginalExpression(expr1, semantic_operand_start, _
			semantic_operand_nonphysical, semantic_operand_end, lexGetNonphysicalTokenCount( ))
	end if

	hMatchRPRNT( )

	dim as ASTNODE ptr funcexpr = NULL
	dim as integer semantic_width

	'' MK results are byte strings. The runtime builds a counted
	'' descriptor so leading and embedded zero bytes survive.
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
	if( astAddOwnedArg( funcexpr, expr1 ) = FALSE ) then
		astDelTree( funcexpr )
		funcexpr = NULL
	end if

	if( funcexpr = NULL ) then
		'' miscellaneous problem, this message should be roughly appropriate
		errReport( FB_ERRMSG_INVALIDDATATYPES )
	end if

	fbSemanticModelNativeByteInput(funcexpr, semantic_operand, tk, semantic_width, _
		"pack", semantic_start, semantic_nonphysical)
	return funcexpr
end function


'' MID '(' Expression ',' Expression (',' Expression)? ')'
private function cStrMid( byref intrinsic_start as LEX_LOCATION, byval intrinsic_nonphysical_start as longint ) as ASTNODE ptr
	dim as ASTNODE ptr expr1 = any, expr2 = any, expr3 = any
	const MID_REQUIRED = 2
	const MID_MAX_ARGS = MID_REQUIRED + 1
	dim as longint mid_arguments(0 to MID_MAX_ARGS - 1)
	dim as integer mid_argument_count

	lexSkipToken( LEXCHECK_POST_STRING_SUFFIX )

	hMatchLPRNT( )
	mid_argument_count = MID_REQUIRED
	mid_arguments(0) = hStringArgument(expr1, FB_DATATYPE_STRING)
	if( expr1 = NULL ) then return NULL
	hMatchCOMMA( )
	mid_arguments(1) = hStringArgument(expr2, FB_DATATYPE_INTEGER)
	if( expr2 = NULL ) then
		astDelTree( expr1 )
		return NULL
	end if
	if( hMatch( CHAR_COMMA ) ) then
		mid_argument_count = MID_MAX_ARGS
		mid_arguments(MID_REQUIRED) = hStringArgument(expr3, FB_DATATYPE_INTEGER)
		if( expr3 = NULL ) then
			astDelTree( expr2 )
			astDelTree( expr1 )
			return NULL
		end if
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

	return expr1
end function

'' INSTR takes an optional start before the text. INSTRREV takes it
'' after the pattern. Keep each source identity with the matching AST.
private function cStrSearch _
	( _
		byval tk as FB_TOKEN, _
		byref first as LEX_LOCATION, _
		byval nonphysical_start as longint _
	) as ASTNODE ptr

	dim as ASTNODE ptr text, pattern, start_at, result
	dim as longint text_id, pattern_id, start_id
	var reverse_search = (tk = FB_TK_INSTRREV)
	lexSkipToken( LEXCHECK_POST_SUFFIX )
	hMatchLPRNT( )

	text_id = hStringArgument( text, iif( reverse_search, FB_DATATYPE_STRING, FB_DATATYPE_INTEGER ) )
	if( text = NULL ) then return NULL
	hMatchCOMMA( )
	var is_any = hMatch( FB_TK_ANY, LEXCHECK_POST_SUFFIX )
	pattern_id = hStringArgument( pattern, FB_DATATYPE_STRING )
	if( pattern = NULL ) then
		astDelTree( text )
		return NULL
	end if

	if( reverse_search ) then
		if( hMatch( CHAR_COMMA ) ) then
			start_id = hStringArgument( start_at, FB_DATATYPE_INTEGER )
		else
			start_at = astNewCONSTi( -1 )
		end if
	elseif( (is_any = FALSE) andalso hMatch( CHAR_COMMA ) ) then
		start_at = text
		start_id = text_id
		text = pattern
		text_id = pattern_id
		is_any = hMatch( FB_TK_ANY, LEXCHECK_POST_SUFFIX )
		pattern_id = hStringArgument( pattern, FB_DATATYPE_STRING )
	else
		start_at = astNewCONSTi( 1 )
	end if
	if( (start_at = NULL) orelse (pattern = NULL) ) then
		astDelTree( start_at )
		astDelTree( text )
		astDelTree( pattern )
		return NULL
	end if
	hMatchRPRNT( )

	if( reverse_search ) then
		result = rtlStrInstrRev( start_at, text, pattern, is_any )
	else
		result = rtlStrInstr( start_at, text, pattern, is_any )
	end if
	if( result = NULL ) then
		errReport( FB_ERRMSG_INVALIDDATATYPES )
		return fbSemanticModelRecoveryNode( _
			astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
			"parser/intrinsics/parser-quirk-string.bas", __LINE__)
	end if
	fbSemanticModelStringSearch( result, iif( reverse_search, "instrrev", "instr" ), _
		text_id, pattern_id, start_id, is_any, first, nonphysical_start )
	return result
end function

'' (L|R)TRIM '(' Expression{str} (',' "ANY"? Expression{str})? ')'
private function cStrTrim _
	( _
		byval tk as FB_TOKEN, _
		byref first as LEX_LOCATION, _
		byval nonphysical_start as longint _
	) as ASTNODE ptr

	const MAX_ARGS = 2
	dim as longint arguments(0 to MAX_ARGS - 1)
	dim as integer count = 1, is_any = FALSE
	dim as ASTNODE ptr text, pattern, result
	dim as string kind

	lexSkipToken( LEXCHECK_POST_STRING_SUFFIX )
	hMatchLPRNT( )
	arguments(0) = hStringArgument( text, FB_DATATYPE_STRING )
	if( text = NULL ) then return NULL
	if( hMatch( CHAR_COMMA ) ) then
		is_any = hMatch( FB_TK_ANY, LEXCHECK_POST_SUFFIX )
		arguments(1) = hStringArgument( pattern, FB_DATATYPE_STRING )
		if( pattern = NULL ) then
			astDelTree( text )
			return NULL
		end if
		count = MAX_ARGS
	end if
	hMatchRPRNT( )

	select case tk
	case FB_TK_TRIM
		kind = "trim"
		result = rtlStrTrim( text, pattern, is_any )
	case FB_TK_LTRIM
		kind = "ltrim"
		result = rtlStrLTrim( text, pattern, is_any )
	case FB_TK_RTRIM
		kind = "rtrim"
		result = rtlStrRTrim( text, pattern, is_any )
	case else
		astDelTree( text )
		astDelTree( pattern )
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return NULL
	end select
	if( result = NULL ) then
		errReport( FB_ERRMSG_INVALIDDATATYPES )
		result = fbSemanticModelRecoveryNode( _
			astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
			"parser/intrinsics/parser-quirk-string.bas", __LINE__)
	end if
	fbSemanticModelStringIntrinsic( result, kind, count, arguments(), is_any, first, nonphysical_start )
	return result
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
	dim as ASTNODE ptr expr1 = any, expr2 = any
	dim as integer is_wstr = any
	dim as LEX_LOCATION intrinsic_start = lexGetCurrentLocation( )
	dim as longint intrinsic_nonphysical_start = lexGetNonphysicalTokenCount( )
	select case tk
	case FB_TK_USTRING
		lexSkipToken( LEXCHECK_POST_SUFFIX )
		hMatchLPRNT( )
		expr1 = hMatchExpr( FB_DATATYPE_STRING )
		if( expr1 = NULL ) then return NULL
		if( hMatch( CHAR_COMMA ) ) then
			expr2 = hMatchExpr( FB_DATATYPE_INTEGER )
			if( expr2 = NULL ) then
				astDelTree( expr1 )
				return NULL
			end if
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
		return expr1

	case FB_TK_UCHR
		lexSkipToken( LEXCHECK_POST_SUFFIX )
		return cStrCHR( CHR_UNICODE, intrinsic_start, intrinsic_nonphysical_start )

	'' W|STR '(' Expression{bool|int|float|double|wstring} ')'
	case FB_TK_STR, FB_TK_WSTR
		is_wstr = (tk = FB_TK_WSTR)
		lexSkipToken( iif( is_wstr, LEXCHECK_POST_SUFFIX, LEXCHECK_POST_STRING_SUFFIX ) )

		hMatchLPRNT( )
		dim as longint format_arguments(0 to 0)
		format_arguments(0) = hStringArgument( expr1, FB_DATATYPE_INTEGER )
		if( expr1 = NULL ) then return NULL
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
		return expr1

	case FB_TK_MID
		return cStrMid( intrinsic_start, intrinsic_nonphysical_start )

	'' W|STRING '(' Expression ',' Expression{int|str} ')'
	case FB_TK_STRING, FB_TK_WSTRING
		is_wstr = (tk = FB_TK_WSTRING)
		lexSkipToken( iif( is_wstr, LEXCHECK_POST_SUFFIX, LEXCHECK_POST_STRING_SUFFIX ) )

		hMatchLPRNT( )
		expr1 = hMatchExpr( FB_DATATYPE_INTEGER )
		if( expr1 = NULL ) then return NULL
		hMatchCOMMA( )
		expr2 = hMatchExpr( FB_DATATYPE_INTEGER )
		if( expr2 = NULL ) then
			astDelTree( expr1 )
			return NULL
		end if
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

		return expr1

	'' W|CHR '(' Expression (',' Expression )* ')'
	case FB_TK_CHR, FB_TK_WCHR
		is_wstr = (tk = FB_TK_WCHR)
		lexSkipToken( iif( is_wstr, LEXCHECK_POST_SUFFIX, LEXCHECK_POST_STRING_SUFFIX ) )

		return cStrCHR(is_wstr, intrinsic_start, intrinsic_nonphysical_start)

	'' ASC '(' Expression (',' Expression)? ')'
	case FB_TK_ASC
		lexSkipToken( LEXCHECK_POST_SUFFIX )

		return cStrASC()

	case FB_TK_INSTR, FB_TK_INSTRREV
		return cStrSearch( tk, intrinsic_start, intrinsic_nonphysical_start )

	case FB_TK_TRIM to FB_TK_LTRIM
		return cStrTrim( tk, intrinsic_start, intrinsic_nonphysical_start )

	'' LCASE|UCASE '(' Expression{string} [, Expression{integer}] ')'
	case FB_TK_LCASE, FB_TK_UCASE
		lexSkipToken( LEXCHECK_POST_STRING_SUFFIX )

		hMatchLPRNT( )
		expr1 = hMatchExpr( FB_DATATYPE_STRING )
		if( expr1 = NULL ) then return NULL

		'' Mode parameter given?
		if( hMatch( CHAR_COMMA ) ) then
			expr2 = hMatchExpr( FB_DATATYPE_INTEGER )
			if( expr2 = NULL ) then
				astDelTree( expr1 )
				return NULL
			end if
		else
			expr2 = NULL  '' Let rtlStrCase() use the default value
		end if

		hMatchRPRNT( )

		return rtlStrCase( expr1, expr2, (tk = FB_TK_LCASE) )

	case else
		return NULL
	end select
end function

'' end of parser/intrinsics/parser-quirk-string.bas
