'' Project: FreeBASIC compiler - BASIC declaration grammar
'' -----------------------------------------
''
'' File: parser/declarations/parser-decl-symbtype.bas
'' Module state retains the most recently selected alias until the next type
'' parse. The symbol table owns the alias.
''
'' Purpose:
''
''     Parse symbol type (BYTE, INTEGER, STRING, ...) declarations.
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

'' symbol type (BYTE, INTEGER, STRING, ...) declarations
''
'' chng: sep/2004 written [v1ctor]


#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "tooling/semantic-type-shapes.bi"
#include once "parser/parser.bi"
#include once "ast/ast.bi"
#include once "runtime/rtl.bi"
#include once "tooling/semantic-primitive-types.bi"
#include once "tooling/semantic-recovery.bi"

declare function fbSemanticModelExpressionCheckpoint( ) as longint
declare sub fbSemanticModelUnevaluatedQuery(byval checkpoint as longint, byref query_kind as const string)
declare sub fbSemanticModelCallbackConvention(byval proc as FBSYMBOL ptr, byval is_explicit as integer, byref source as LEX_LOCATION)

declare sub fbSemanticModelExportBinding _
	( _
		byval sym as FBSYMBOL ptr, _
		byref source as LEX_LOCATION, _
		byval is_declaration as integer _
	)

function cConstIntExpr _
	( _
		byval expr as ASTNODE ptr, _
		byval dtype as integer _
	) as longint

	'' bad expression? fake a constant value
	if( expr = NULL ) then
		errReport( FB_ERRMSG_EXPECTEDEXPRESSION )
		expr = fbSemanticModelRecoveryNode( _
			astNewCONSTi( 0, dtype ), "replacement-constant", __FUNCTION__, _
			"parser/declarations/parser-decl-symbtype.bas", __LINE__)
	end if

	'' not a CONST? delete the tree and fake a constant value
	if( astIsCONST( expr ) = FALSE ) then
		errReport( FB_ERRMSG_EXPECTEDCONST )
		astDelTree( expr )
		expr = fbSemanticModelRecoveryNode( _
			astNewCONSTi( 0, dtype ), "replacement-constant", __FUNCTION__, _
			"parser/declarations/parser-decl-symbtype.bas", __LINE__)
	end if

	'' flush the expr to the specified dtype.
	'' default is FB_DATATYPE_INTEGER, if not specified in call to cConstIntExpr()
	function = astConstFlushToInt( expr, dtype )
end function

''
type RANGEVALUES
	as longint smin
	as longint smax
	as ulongint umax
end type

function hIsConstInRange _
	( _
		byval dtype as integer, _
		byval value as longint, _
		byval todtype as integer _
	) as integer

	'' These signed and unsigned views are specific to declaration parsing:
	'' they decide whether an explicit enum or alias constant fits its requested
	'' storage type. astCheckConst() has different conversion-warning semantics,
	'' so sharing this table there would couple two separate diagnostics.
	'' FB-LINTER: DISABLE-NEXT-LINE FBL006 REASON: the two conversion policies need a shared constant owner
	'' TODO: Centralize the integer limit constants used here and by
	'' astCheckConst() so the two diagnostic policies share one source of
	'' numeric bounds without sharing their decision logic.
	select case typeGetSizeType( todtype )
	case FB_SIZETYPE_INT128
		return TRUE
	case FB_SIZETYPE_UINT128
		return (typeIsSigned( dtype ) = FALSE) orelse (value >= 0)
	end select

	static range( FB_SIZETYPE_BOOLEAN to FB_SIZETYPE_UINT64 ) as RANGEVALUES = _
		{ _
			/' FB_SIZETYPE_BOOLEAN '/ (                  -1ULL,                  0LL,                  0ULL ), _
			/' FB_SIZETYPE_INT8    '/ (               -&h80ULL,               &h7fLL,               &h7fULL ), _
			/' FB_SIZETYPE_UINT8   '/ (                   0LL ,               &h7fLL,               &hffULL ), _
			/' FB_SIZETYPE_INT16   '/ (             -&h8000ULL,             &h7fffLL,             &h7fffULL ), _
			/' FB_SIZETYPE_UINT16  '/ (                   0LL ,             &h7fffLL,             &hffffULL ), _
			/' FB_SIZETYPE_INT32   '/ (         -&h80000000ULL,         &h7fffffffLL,         &h7fffffffULL ), _
			/' FB_SIZETYPE_UINT32  '/ (                   0LL ,         &h7fffffffLL,         &hffffffffULL ), _
			/' FB_SIZETYPE_INT64   '/ ( -&h8000000000000000ULL, &h7fffffffffffffffLL, &h7fffffffffffffffULL ), _
			/' FB_SIZETYPE_UINT64  '/ (                   0LL , &h7fffffffffffffffLL, &hffffffffffffffffULL ) _
		}

	dim as RANGEVALUES ptr r = @range( typeGetSizeType( todtype ) )

	if( typeIsSigned( dtype ) ) then
		if( typeIsSigned( todtype ) ) then
			return (value >= r->smin) and (value <= r->smax)
		else
			if( typeGetSizeType(dtype) = FB_SIZETYPE_INT64 and typeGetSizeType(todtype) = FB_SIZETYPE_UINT64 ) then
				return (value >= 0) and (culngint(value) <= culngint(r->smax))
			else
				return (value >= 0) and (culngint(value) <= r->umax)
			end if
		endif
	else
		if( typeIsSigned( todtype ) ) then
			if( typeGetSizeType(dtype) = FB_SIZETYPE_UINT64 and typeGetSizeType(todtype) = FB_SIZETYPE_INT64 ) then
				return (culngint(value) <= culngint(r->smax))
			else
				return (culngint(value) <= r->umax)
			end if
		else
			return (culngint(value) <= r->umax)
		endif
	end if

end function

''
function cConstIntExprRanged _
	( _
		byval expr as ASTNODE ptr, _
		byval todtype as integer _
	) as longint

	'' - this function is very similar cConstIntExpr() except that
	''   we need to save the dtype of expr before it is flushed, but
	''   if expr was invalid it might be NULL

	dim as longint value = any
	dim as integer dtype = any

	'' bad expression? fake a constant value
	if( expr = NULL ) then
		errReport( FB_ERRMSG_EXPECTEDEXPRESSION )
		expr = fbSemanticModelRecoveryNode( _
			astNewCONSTi( 0, todtype ), "replacement-constant", __FUNCTION__, _
			"parser/declarations/parser-decl-symbtype.bas", __LINE__)
	end if

	'' not a CONST? delete the tree and fake a longint constant value
	if( astIsCONST( expr ) = FALSE ) then
		errReport( FB_ERRMSG_EXPECTEDCONST )
		astDelTree( expr )
		expr = fbSemanticModelRecoveryNode( _
			astNewCONSTi( 0, FB_DATATYPE_LONGINT ), "replacement-constant", __FUNCTION__, _
			"parser/declarations/parser-decl-symbtype.bas", __LINE__)
	end if

	'' save the dtype of the expression before we flush the ast to longint
	dtype = astGetDataType( expr )

	'' flush the expr to longint, it's the largest signed integer datatype we have
	value = astConstFlushToInt( expr, FB_DATATYPE_LONGINT )

	if( not hIsConstInRange( dtype, value, todtype ) ) then
		errReportWarn( FB_WARNINGMSG_CONVOVERFLOW )
	end if

	function = value

end function

private function cSymbolTypeFuncPtr( byval is_func as integer, byval semantic_shape as integer ) as FBSYMBOL ptr
	dim as integer dtype = any, mode = any, attrib = any, pattrib = any
	dim as integer mode_is_explicit
	dim as LEX_LOCATION semantic_site = lexGetLastLocation( )
	dim as FBSYMBOL ptr proc = any, subtype = any

	function = NULL
	attrib = FB_SYMBATTRIB_NONE
	pattrib = FB_PROCATTRIB_NONE
	subtype = NULL

	' no need for naked check here, naked only effects the way a function
	' is emitted, not the way it's called

	'' mode
	mode = cProcCallingConv( FB_FUNCMODE_FBCALL, mode_is_explicit )
	fbSemanticModelTypeShapeConvention(semantic_shape, mode_is_explicit, _
		(parser.mangling <> FB_MANGLING_BASIC) and (parser.mangling <> FB_MANGLING_RTLIB))

	proc = symbPreAddProc( NULL )

	'' Parameters?
	cParameters( NULL, proc, mode, TRUE )

	'' BYREF?
	cByrefAttribute( pattrib, is_func )

	'' (AS SymbolType)?
	if( lexGetToken( ) = FB_TK_AS ) then
		'' if it was SUB, don't allow a return type
		if( is_func = FALSE ) then
			errReport( FB_ERRMSG_SYNTAXERROR )
			dtype = FB_DATATYPE_VOID
		else
			cProcRetType( attrib, pattrib, proc, TRUE, dtype, subtype )
		end if
	else
		'' if it's a function and type was not given, it can't be guessed
		if( is_func ) then
			errReport( FB_ERRMSG_EXPECTEDRESTYPE )
			'' error recovery: fake a type
			dtype = fbSemanticModelRecoveryType( _
				FB_DATATYPE_INTEGER, "replacement", __FUNCTION__, _
				"parser/declarations/parser-decl-symbtype.bas", __LINE__)
		else
			dtype = FB_DATATYPE_VOID
		end if
	end if

	dim as FBSYMBOL ptr selected_proc = symbAddProcPtr( proc, dtype, subtype, attrib, pattrib, mode )
	fbSemanticModelCallbackConvention(selected_proc, mode_is_explicit, semantic_site)
	function = selected_proc
end function

private function hGetTokenDescription( byval tk as integer ) as string
	select case( tk )
	case FB_TK_TYPEOF : function = "typeof"
	case FB_TK_LEN    : function = "len"
	case else         : function = "sizeof"
	end select
end function

type AmbiguousSizeofInfo
	as FBSYMBOL ptr typ, nontype
	declare sub checkSymChain( byval chain_ as FBSYMCHAIN ptr )
	declare sub maybeWarn( byval tk as integer, byval refers_to_type as integer )
end type

'' Walk the symchain and check whether it contains types and non-type symbols,
'' specifically vars/consts.
'' This is useful to check whether one identifier refers to both a type and
'' another kind of symbol (which is possible in FB because types are in a
'' separate namespace). However, we're only checking for variables/constants
'' and not procedures because an identifier referring to the latter can't appear
'' by itself in a sizeof() anyways (only as part of a function call or
'' address-of operation). Also, for types it looks like we only have to check
'' structs/typedefs/fwdrefs, but not enums, because it's not allowed to declare
'' vars with the same name as enums anyways.
sub AmbiguousSizeofInfo.checkSymChain( byval chain_ as FBSYMCHAIN ptr )
	do
		var sym = chain_->sym

		do
			select case( sym->class )
			case FB_SYMBCLASS_STRUCT, FB_SYMBCLASS_TYPEDEF, FB_SYMBCLASS_FWDREF
				if( typ = NULL ) then
					typ = sym
				end if
			case FB_SYMBCLASS_VAR, FB_SYMBCLASS_CONST
				if( nontype = NULL ) then
					nontype = sym
				end if
			end select

			sym = sym->hash.next
		loop while( sym )

		chain_ = symbChainGetNext( chain_ )
	loop while( chain_ )
end sub

sub AmbiguousSizeofInfo.maybeWarn( byval tk as integer, byval refers_to_type as integer )
	if( (typ = NULL) or (nontype = NULL) ) then exit sub

	'' Don't warn if it's a type and a var of that type, because then the
	'' len() or sizeof() would return the same value in either case.
	if( symbIsVar( nontype ) and _
	    (symbGetType( nontype ) = FB_DATATYPE_STRUCT) and _
	    (nontype->subtype = typ) ) then
		exit sub
	end if

	var sym1 = typ
	var sym2 = nontype
	if( refers_to_type = FALSE ) then
		swap sym1, sym2
	end if

	var msg = "Ambiguous " + hGetTokenDescription( tk ) + "()"
	msg += ", referring to " + symbDumpPrettyToStr( sym1 )
	msg += ", instead of " + symbDumpPrettyToStr( sym2 )
	errReportWarn( FB_WARNINGMSG_AMBIGIOUSLENSIZEOF, , , msg )
end sub

function cTypeOrExpression _
	( _
		byval tk as integer, _
		byref dtype as integer, _
		byref subtype as FBSYMBOL ptr, _
		byref lgt as longint, _
		byref is_fixlenstr as integer _
	) as ASTNODE ptr

	dim as ASTNODE ptr expr = any
	dim as integer maybe_type = any
	dim as longint semantic_checkpoint = fbSemanticModelExpressionCheckpoint( )

	'' This is ambiguous because functions/variables may use the same name
	'' as types, for example STRING and STRING(). The same can happen with
	'' user-defined types/aliases.
	'' Disambiguation:
	''  - Types can't be followed by an operator, except for '*', which can
	''    be used in 'STRING * N'. Note: We can't just check for
	''    '{Z|W}STRING *' because '*' also works with {z|w}string typedefs,
	''    e.g. 'myZstringTypedef * N'.
	''  - Types can't be followed by '[' or '(', except for:
	''      TYPEOF|SUB|FUNCTION(...)
	''  - Note: '.' doesn't make it an expression, because it could be a
	''    type in a namespace.

	maybe_type = TRUE

	'' If a simple identifier is given to sizeof/len, then collect
	'' information about the symbols which it could refer to. If it could
	'' refer to both a type and a non-type symbol, we may want to show a
	'' warning later. Allow FB_LANG_OPT_PERIODS to control lexing the first
	'' token but not the look ahead.  Only in the qb dialect could variables
	'' possibly have periods in the name.  In all other cases (like for types)
	'' we need to return each identifier between periods.
	dim ambiguoussizeof as AmbiguousSizeofInfo
	if( (lexGetToken( ) = FB_TK_ID) and (lexGetLookAhead( 1, LEXCHECK_NOPERIOD ) = CHAR_RPRNT) ) then
		var chain_ = lexGetSymChain( )
		'' Known symbol(s)?
		if( chain_ ) then
			ambiguoussizeof.checkSymChain( chain_ )
		end if
	end if

	'' Token followed by an operator except '*' / '<'?
	if( (lexGetLookAheadClass( 1 ) = FB_TKCLASS_OPERATOR) andalso _
	    (lexGetLookAhead( 1 ) <> CHAR_TIMES) andalso _
	    (lexGetLookAhead( 1 ) <> FB_TK_LT) ) then
		maybe_type = FALSE
	else
		'' Check for some non-operator tokens
		select case( lexGetLookAhead( 1 ) )
		case CHAR_LBRACKET    '' [
			maybe_type = FALSE
		case CHAR_LPRNT       '' (
			'' Not a TYPEOF/SUB/FUNCTION though?
			select case( lexGetToken( ) )
			case FB_TK_TYPEOF, FB_TK_SUB, FB_TK_FUNCTION
				exit select

			case else
				maybe_type = FALSE
			end select
		end select
	end if

	'' QB quirk: LEN() only takes expressions
	if( maybe_type and (tk = FB_TK_LEN) and fbLangIsSet( FB_LANG_QB ) ) then
		maybe_type = FALSE
	end if

	if( maybe_type ) then
		'' Parse as type
		assert( parser.nsprefix = NULL )
		if( cSymbolType( dtype, subtype, lgt, is_fixlenstr, FB_SYMBTYPEOPT_SAVENSPREFIX ) ) then
			'' Successful -- it's a type, not an expression
			ambiguoussizeof.maybeWarn( tk, TRUE )
			parser.nsprefix = NULL
			if( (tk = FB_TK_TYPEOF) orelse (tk = FB_TK_SIZEOF) ) then
				fbSemanticModelUnevaluatedQuery(semantic_checkpoint, hGetTokenDescription(tk))
			end if
			return NULL
		end if
	end if

	ambiguoussizeof.maybeWarn( tk, FALSE )

	'' Parse as expression, allowing NIDXARRAYs
	expr = cExpressionWithNIDXARRAY( TRUE )
	if( expr = NULL ) then
		'' was an error, so make sure to discard the namespace prefix
		parser.nsprefix = NULL
		errReport( FB_ERRMSG_EXPECTEDEXPRESSION )
		'' error recovery: fake an expr
		expr = fbSemanticModelRecoveryNode( _
			astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
			"parser/declarations/parser-decl-symbtype.bas", __LINE__)
	end if

	'' Every expression parsed inside TYPEOF/SIZEOF is unevaluated, including
	'' folded casts and call arguments no longer reachable from the final AST.
	'' The parser checkpoint retains that role without traversing source text.
	if( (tk = FB_TK_TYPEOF) orelse (tk = FB_TK_SIZEOF) ) then
		fbSemanticModelUnevaluatedQuery(semantic_checkpoint, hGetTokenDescription(tk))
	end if
	return expr
end function

sub cTypeOf _
	( _
		byref dtype as integer, _
		byref subtype as FBSYMBOL ptr, _
		byref lgt as longint, _
		byref is_fixlenstr as integer, _
		byref ret_sym as FBSYMBOL ptr _
	)

	dim as ASTNODE ptr expr = any
	dim as integer dtorlistcookie = any

	ret_sym = NULL

	astDtorListScopeBegin( )

	'' Type or an Expression
	expr = cTypeOrExpression( FB_TK_TYPEOF, dtype, subtype, lgt, is_fixlenstr )

	'' discard all dtors that may have been generated
	dtorlistcookie = astDtorListScopeEnd( )
	astDtorListScopeDelete( dtorlistcookie )

	'' Was it a type?
	if( expr = NULL ) then
		'' check for member field
		cUdtTypeMember( dtype, subtype, lgt, is_fixlenstr, ret_sym )
		exit sub
	end if

	dtype   = astGetFullType( expr )
	subtype = astGetSubtype( expr )
	lgt     = astSizeOf( expr, is_fixlenstr )
	ret_sym = astGetSymbol( expr )

	astDelTree( expr )
end sub

function hIntegerTypeFromBitSize _
	( _
		byval bitsize as longint, _
		byval is_unsigned as integer _
	) as FB_DATATYPE

	dim as FB_DATATYPE dtype

	select case bitsize
	case 8
		dtype = FB_DATATYPE_BYTE
	case 16
		dtype = FB_DATATYPE_SHORT
	case 32
		dtype = FB_DATATYPE_LONG
	case 64
		dtype = FB_DATATYPE_LONGINT
	case 128
		dtype = FB_DATATYPE_INTEGER128
	case else
		errReport( FB_ERRMSG_INVALIDSIZE, TRUE )
		dtype = FB_DATATYPE_INTEGER
	end select

	if( is_unsigned ) then
		dtype = typeToUnsigned( dtype )
	end if

	return dtype

end function

private function cMangleModifier _
	( _
		byref dtype as integer, _
		byref subtype as FBSYMBOL ptr _
	) as integer

	dim as integer clongsize = any

	function = FALSE

	assert( dtype = typeGetDtOnly( dtype ) )

	'' cMangleModifier(dtype, subtype)
	'' returns:
	''   FALSE = modifier given and invalid
	''   TRUE  = modifier is valid for the dtype, or none given
	'' modifies:
	''   dtype = original dtype with mangle modifier applied
	''   subtype = original subtype, or a clone if there
	''             are modifiers applied

	'' we are checking for specific cases and the FB_DATATYPE
	'' stored in the upper bits of the dtype in FB_DT_MANGLEMASK
	'' was selected for convenience.  In future, it might be
	'' better to have a new FB_MANGLE_DATATYPE enum for tracking
	'' the desired mapping stored in the upper bits of the
	'' dtype, especially if there are some mappings that can't
	'' be found in existing FB_DATATYPE.

	'' ALIAS?
	if( lexGetToken( ) = FB_TK_ALIAS ) then
		lexSkipToken( LEXCHECK_POST_SUFFIX )

		if( lexGetClass( ) = FB_TKCLASS_STRLITERAL ) then

			'' "long"? "char"?
			select case lcase( *lexGetText( ) )
			case "long"
				''
				'' C's long follows the target C ABI, not FB's fixed-width
				'' Long keyword.  Win64 is LLP64, while the 64bit Unix-like
				'' targets used by the C backend are LP64.  On 32bit targets
				'' C long is 32bit either way.
				''
				'' The alias is kept opt-in because normal FB types still need
				'' their usual backend spelling for ordinary generated code.
				if( fbIs64bit( ) andalso ((env.target.options and FB_TARGETOPT_UNIX) <> 0) ) then
					clongsize = 8
				else
					clongsize = 4
				end if

				select case dtype
				case FB_DATATYPE_LONG
					if( clongsize = typeGetSize( FB_DATATYPE_LONG ) ) then
						dtype = typeSetMangleDt( dtype, FB_DATATYPE_INTEGER )
					end if
					function = TRUE

				case FB_DATATYPE_ULONG
					if( clongsize = typeGetSize( FB_DATATYPE_ULONG ) ) then
						dtype = typeSetMangleDt( dtype, FB_DATATYPE_UINT )
					end if
					function = TRUE

				case FB_DATATYPE_INTEGER
					if( clongsize = typeGetSize( FB_DATATYPE_INTEGER ) ) then
						dtype = typeSetMangleDt( dtype, FB_DATATYPE_INTEGER )
						function = TRUE
					else
						errReport( FB_ERRMSG_SYNTAXERROR )
					end if

				case FB_DATATYPE_UINT
					if( clongsize = typeGetSize( FB_DATATYPE_UINT ) ) then
						dtype = typeSetMangleDt( dtype, FB_DATATYPE_UINT )
						function = TRUE
					else
						errReport( FB_ERRMSG_SYNTAXERROR )
					end if

				case else
					errReport( FB_ERRMSG_SYNTAXERROR )
				end select

			case "char"
				select case dtype
				case FB_DATATYPE_VOID
					dtype = typeSetMangleDt( dtype, FB_DATATYPE_CHAR )
				case FB_DATATYPE_BYTE, FB_DATATYPE_UBYTE
					dtype = typeSetMangleDt( dtype, FB_DATATYPE_CHAR )
				case else
					errReport( FB_ERRMSG_SYNTAXERROR )
				end select

			case "_bool"
				select case dtype
				case FB_DATATYPE_BOOLEAN
					dtype = typeSetMangleDt( dtype, FB_DATATYPE_BOOLEAN )
				case else
					errReport( FB_ERRMSG_SYNTAXERROR )
				end select

			case "__builtin_va_list", "__builtin_va_list[]"
				select case dtype
				case FB_DATATYPE_VOID
					dtype = typeSetMangleDt( dtype, FB_DATATYPE_VA_LIST )
				case FB_DATATYPE_STRUCT
					dtype = typeSetMangleDt( dtype, FB_DATATYPE_VA_LIST )

					''
					'' The mangling modifier belongs to the typedef, not
					'' to the UDT named by it.  Keep the original UDT an
					'' ordinary type by attaching the backend va_list
					'' classification to a private structural clone.
					''
					subtype = symbCloneSimpleStruct( subtype )
					symbSetUdtValistType( subtype, fbGetBackendValistType() )
				case else
					errReport( FB_ERRMSG_SYNTAXERROR )
				end select

			case ""
				errReport( FB_ERRMSG_EMPTYALIASSTRING )

			case else
				errReport( FB_ERRMSG_SYNTAXERROR )
			end select

			'' "literal"
			lexSkipToken( )
		else
			errReport( FB_ERRMSG_SYNTAXERROR )
		end if

	end if

end function

''
private sub hCheckFixedStringSize _
	( _
		byref lgt as longint _
	)

	'' min 1 char, max 2^31-1 = 2,147,483,647
	if( (lgt < 1) orelse (lgt > 2147483647LL) ) then
		errReport( FB_ERRMSG_INVALIDSIZE, TRUE )
		'' error recovery: fake a len
		lgt = 1
	end if

end sub

'' cSymbolType is synchronous and the compiler parses one unit per thread.
'' This lexical result is valid only until the next cSymbolType call. Callers
'' snapshot it before parsing initializers/defaults or other nested types.
'' Recursive type parsing retains its own local selection, then publishes it
'' on successful completion. No FBSYMBOL or AST layout changes are required.
private dim shared as FBSYMBOL ptr parser_last_type_alias

function parserGetLastTypeAlias( ) as FBSYMBOL ptr
	return parser_last_type_alias
end function

private sub hParseUserDefinedType _
	( _
		byref dtype as integer, _
		byref subtype as FBSYMBOL ptr, _
		byref lgt as longint, _
		byref is_fixlenstr as integer, _
		byref ptr_cnt as integer, _
		byval options as FB_SYMBTYPEOPT, _
		byref selected_alias as FBSYMBOL ptr _
	)

	dim as FBSYMCHAIN ptr chain_ = NULL
	dim as FBSYMBOL ptr base_parent = any
	dim as integer check_id = TRUE
	dim as LEX_LOCATION semantic_site

	if( parser.stmt.with ) then
		if( lexGetToken( ) = CHAR_DOT ) then
			'' not a '..'?
			check_id = (lexGetLookAhead( 1, LEXCHECK_NOPERIOD ) = CHAR_DOT)
		end if
	end if

	if( check_id ) then
		chain_ = cIdentifier( base_parent, _
		                      iif( options and FB_SYMBTYPEOPT_SAVENSPREFIX, FB_IDOPT_NONE, FB_IDOPT_DEFAULT or FB_IDOPT_ALLOWSTRUCT ) _
		                    )
	end if

	if( chain_ = NULL ) then
		exit sub
	end if

	semantic_site = lexGetCurrentLocation( )

	'' cTypeOrExpression() will expect that the namespace prefix
	'' will be preserved if we abort and retry as an expression.
	'' Eventually namespace prefix gets used in cIdentifier()
	if( options and FB_SYMBTYPEOPT_SAVENSPREFIX ) then
		assert( parser.nsprefix = NULL )
		select case symbGetClass( chain_->sym )
		case FB_SYMBCLASS_CONST, FB_SYMBCLASS_VAR, FB_SYMBCLASS_FIELD
			parser.nsprefix = chain_
		end select
	end if

	do
		dim as FBSYMBOL ptr sym = chain_->sym
		do
		select case symbGetClass( sym )
			case FB_SYMBCLASS_STRUCT
				fbSemanticModelExportBinding(sym, semantic_site, FALSE)
				lexSkipToken( LEXCHECK_POST_SUFFIX )
				dtype = FB_DATATYPE_STRUCT
				subtype = sym
				lgt = symbGetSizeOf( sym )
				cMangleModifier( dtype, subtype )
				exit do, do

			case FB_SYMBCLASS_ENUM
				fbSemanticModelExportBinding(sym, semantic_site, FALSE)
				lexSkipToken( LEXCHECK_POST_SUFFIX )
				dtype = FB_DATATYPE_ENUM
				subtype = sym
				lgt = typeGetSize( FB_DATATYPE_ENUM )
				exit do, do

			case FB_SYMBCLASS_TYPEDEF
				selected_alias = sym
				'' Check access on the typedef only.  The final type
				'' will be checked after it is returned.
				if( symbCheckAccess( sym ) = FALSE ) then
					errReport( FB_ERRMSG_ILLEGALMEMBERACCESS )
				end if
				fbSemanticModelExportBinding(sym, semantic_site, FALSE)
				lexSkipToken( LEXCHECK_POST_SUFFIX )
				dtype = symbGetFullType( sym )
				subtype = symbGetSubtype( sym )
				lgt = symbGetSizeOf( sym )
				is_fixlenstr = symbGetIsFixLenStr( sym )
				ptr_cnt += typeGetPtrCnt( dtype )
				exit do, do
			end select

			sym = sym->hash.next
		loop while( sym <> NULL )

		chain_ = symbChainGetNext( chain_ )
	loop while( chain_ <> NULL )

	'' Discard the namespace prefix if it will not be needed later.
	if( options and FB_SYMBTYPEOPT_SAVENSPREFIX ) then
		if( dtype <> FB_DATATYPE_INVALID ) then
			parser.nsprefix = NULL
		end if
	end if

end sub

private sub hApplyUnsignedType( byref dtype as integer )

	'' Remap the signed spelling while preserving any C type modifier.
	select case as const typeGet( dtype )
	case FB_DATATYPE_BYTE
		if( typeHasMangleDt( dtype ) ) then
			dtype = typeSetMangleDt( FB_DATATYPE_UBYTE, FB_DATATYPE_CHAR )
		else
			dtype = FB_DATATYPE_UBYTE
		end if

	case FB_DATATYPE_SHORT
		dtype = FB_DATATYPE_USHORT

	case FB_DATATYPE_INTEGER
		dtype = FB_DATATYPE_UINT

	case FB_DATATYPE_LONG
		if( typeHasMangleDt( dtype ) ) then
			dtype = typeSetMangleDt( FB_DATATYPE_ULONG, FB_DATATYPE_UINT )
		else
			dtype = FB_DATATYPE_ULONG
		end if

	case FB_DATATYPE_LONGINT
		dtype = FB_DATATYPE_ULONGINT

	case else
		errReport( FB_ERRMSG_SYNTAXERROR, TRUE )
	end select

end sub

'':::::
''SymbolType      =   CONST? UNSIGNED? (
''                    ANY
''                |   BOOLEAN (BYTE|INTEGER)?
''                |   CHAR|BYTE
''                |   SHORT|WORD
''                |   INTEGER|LONG|DWORD
''                |   SINGLE
''                |   DOUBLE
''                |   STRING ('*' NUM_LIT)?
''                |   USERDEFTYPE
''                |   (FUNCTION|SUB) ('(' args ')') (AS SymbolType)?
''                    (CONST? (PTR|POINTER))* .
''
'' Type parsing is an ordered grammar with shared qualifier and subtype state.
''
private function hParseSymbolType _
	( _
		byref dtype as integer, _
		byref subtype as FBSYMBOL ptr, _
		byref lgt as longint, _
		byref is_fixlenstr as integer, _
		byval options as FB_SYMBTYPEOPT, _
		byval semantic_shape as integer _
	) as integer

	dim as integer isunsigned = any, isfunction = any
	dim as FBSYMBOL ptr selected_alias = NULL
	parser_last_type_alias = NULL
	dim as integer semantic_primitive_token = 0
	dim as integer semantic_written_pointers = 0
	dim as LEX_LOCATION semantic_primitive_site

	dtype = FB_DATATYPE_INVALID
	subtype = NULL
	lgt = 0
	is_fixlenstr = FALSE

	dim as integer is_const = FALSE
	dim as integer ptr_cnt = 0

	'' TYPEOF?
	if( lexGetToken( ) = FB_TK_TYPEOF ) then
		fbSemanticModelTypeShapeKind(semantic_shape, "typeof")
		lexSkipToken( LEXCHECK_POST_SUFFIX )

		'' '('
		if( hMatch( CHAR_LPRNT ) = FALSE ) then
			errReport( FB_ERRMSG_EXPECTEDLPRNT )
			'' error recovery: skip until ')'
			hSkipUntil( CHAR_RPRNT, TRUE )
		end if

		'' datatype
		cTypeOf( dtype, subtype, lgt, is_fixlenstr )

		'' ')'
		if( hMatch( CHAR_RPRNT ) = FALSE ) then
			errReport( FB_ERRMSG_EXPECTEDRPRNT )
			'' error recovery: skip until ')'
			hSkipUntil( CHAR_RPRNT, TRUE )
		end if
	else
		'' CONST?
		if( lexGetToken( ) = FB_TK_CONST ) then
			lexSkipToken( LEXCHECK_POST_SUFFIX )
			is_const = TRUE
		end if

		'' UNSIGNED?
		isunsigned = hMatch( FB_TK_UNSIGNED, LEXCHECK_POST_SUFFIX )

		'' Keep the actual base token before pointer/length modifiers.
		'' Named types and callback containers are filtered by the observer.
		semantic_primitive_token = lexGetToken( )
		semantic_primitive_site = lexGetCurrentLocation( )

		select case semantic_primitive_token
		case FB_TK_FUNCTION, FB_TK_SUB
			fbSemanticModelTypeShapeKind(semantic_shape, "callback")
		case FB_TK_ANY, FB_TK_BOOLEAN, FB_TK_BYTE, FB_TK_UBYTE, FB_TK_SHORT, FB_TK_USHORT, _
			FB_TK_INTEGER, FB_TK_UINT, FB_TK_LONG, FB_TK_ULONG, FB_TK_LONGINT, FB_TK_ULONGINT, _
			FB_TK_SINGLE, FB_TK_DOUBLE, FB_TK_STRING, FB_TK_USTRING, FB_TK_ZSTRING, FB_TK_WSTRING
			fbSemanticModelTypeShapeKind(semantic_shape, "primitive")
		case else
			fbSemanticModelTypeShapeKind(semantic_shape, "named")
		end select

		''
		select case as const lexGetToken( )
		case FB_TK_ANY
			lexSkipToken( LEXCHECK_POST_SUFFIX )
			dtype = FB_DATATYPE_VOID
			cMangleModifier( dtype, subtype )

		case FB_TK_BOOLEAN
			lexSkipToken( LEXCHECK_POST_SUFFIX )
			dtype = FB_DATATYPE_BOOLEAN
			cMangleModifier( dtype, subtype )

		case FB_TK_BYTE
			lexSkipToken( LEXCHECK_POST_SUFFIX )
			dtype = FB_DATATYPE_BYTE
			cMangleModifier( dtype, subtype )

		case FB_TK_UBYTE
			lexSkipToken( LEXCHECK_POST_SUFFIX )
			dtype = FB_DATATYPE_UBYTE
			cMangleModifier( dtype, subtype )

		case FB_TK_SHORT
			lexSkipToken( LEXCHECK_POST_SUFFIX )
			dtype = FB_DATATYPE_SHORT

		case FB_TK_USHORT
			lexSkipToken( LEXCHECK_POST_SUFFIX )
			dtype = FB_DATATYPE_USHORT

		case FB_TK_INTEGER
			lexSkipToken( LEXCHECK_POST_SUFFIX )

			'' ['<' lgt '>']
			if( hMatch( FB_TK_LT ) ) then

				'' expr
				lgt = cConstIntExpr( cGtInParensOnlyExpr( ) )

				dtype = hIntegerTypeFromBitSize( lgt, FALSE )

				if( hMatch( FB_TK_GT ) = FALSE ) then
					errReport( FB_ERRMSG_EXPECTEDGT, TRUE )
				end if
			else

				dtype = env.lang.integerkeyworddtype

			end if
			cMangleModifier( dtype, subtype )

		case FB_TK_UINT
			lexSkipToken( LEXCHECK_POST_SUFFIX )

			'' ['<' lgt '>']
			if( hMatch( FB_TK_LT ) ) then

				'' expr
				lgt = cConstIntExpr( cGtInParensOnlyExpr( ) )

				dtype = hIntegerTypeFromBitSize( lgt, TRUE )

				if( hMatch( FB_TK_GT ) = FALSE ) then
					errReport( FB_ERRMSG_EXPECTEDGT, TRUE )
				end if

			else

				dtype = FB_DATATYPE_UINT

			end if
			cMangleModifier( dtype, subtype )

		case FB_TK_LONG
			lexSkipToken( LEXCHECK_POST_SUFFIX )
			dtype = FB_DATATYPE_LONG
			cMangleModifier( dtype, subtype )

		case FB_TK_ULONG
			lexSkipToken( LEXCHECK_POST_SUFFIX )
			dtype = FB_DATATYPE_ULONG
			cMangleModifier( dtype, subtype )

		case FB_TK_LONGINT
			lexSkipToken( LEXCHECK_POST_SUFFIX )
			dtype = FB_DATATYPE_LONGINT

		case FB_TK_ULONGINT
			lexSkipToken( LEXCHECK_POST_SUFFIX )
			dtype = FB_DATATYPE_ULONGINT

		case FB_TK_SINGLE
			lexSkipToken( LEXCHECK_POST_SUFFIX )
			dtype = FB_DATATYPE_SINGLE

		case FB_TK_DOUBLE
			lexSkipToken( LEXCHECK_POST_SUFFIX )
			dtype = FB_DATATYPE_DOUBLE

		case FB_TK_STRING
			lexSkipToken( LEXCHECK_POST_SUFFIX )

			'' assume it's a var-len string, see below for fixed-len
			dtype = FB_DATATYPE_STRING

		case FB_TK_USTRING
			lexSkipToken( LEXCHECK_POST_SUFFIX )
			dtype = FB_DATATYPE_USTRING

		case FB_TK_ZSTRING
			lexSkipToken( LEXCHECK_POST_SUFFIX )

			dtype = FB_DATATYPE_CHAR

		case FB_TK_WSTRING
			lexSkipToken( LEXCHECK_POST_SUFFIX )

			dtype = FB_DATATYPE_WCHAR

		case FB_TK_FUNCTION, FB_TK_SUB
			isfunction = (lexGetToken( ) = FB_TK_FUNCTION)

			'' FUNCTION | SUB
			lexSkipToken( LEXCHECK_POST_SUFFIX )

			dtype = typeAddrOf( FB_DATATYPE_FUNCTION )
			ptr_cnt += 1

			subtype = cSymbolTypeFuncPtr( isfunction, semantic_shape )
			if( subtype = NULL ) then
				return FALSE
			end if

		end select

		if( dtype <> FB_DATATYPE_INVALID ) then
			select case( typeGetDtAndPtrOnly( dtype ) )
			case FB_DATATYPE_CHAR, FB_DATATYPE_WCHAR
				'' Use 0 for now; will be set later if no length
				'' given via * N (as in Z/WSTRING * N)
				lgt = 0
			case else
				lgt = typeGetSize( dtype )
			end select
		else
			hParseUserDefinedType( dtype, subtype, lgt, is_fixlenstr, _
			                       ptr_cnt, options, selected_alias )
		end if

		'' no type?
		if( dtype = FB_DATATYPE_INVALID ) then
			if( isunsigned ) then
				errReport( FB_ERRMSG_SYNTAXERROR )
			end if

			if( is_const ) then
				dtype = typeSetIsConst( FB_DATATYPE_VOID )
			end if

			return FALSE
		end if

		'' unsigned?
		if( isunsigned ) then hApplyUnsignedType( dtype )
	end if

	'' fixed-len z|w|string? (must be handled here because the typedefs)
	if( lexGetToken( ) = CHAR_TIMES ) then
		lexSkipToken( )

		'' expr
		lgt = cConstIntExpr( cEqInParensOnlyExpr( ) )
		is_fixlenstr = TRUE

		select case as const typeGet( dtype )
		case FB_DATATYPE_STRING
			hCheckFixedStringSize( lgt )

			'' remap type
			dtype = FB_DATATYPE_FIXSTR

		case FB_DATATYPE_CHAR, FB_DATATYPE_WCHAR
			hCheckFixedStringSize( lgt )

			'' note: len of "wstring * expr" symbols will be actually
			''       the number of chars times sizeof(wstring), so
			''       always use symbGetWstrLen( ) to retrieve the
			''       len in characters, not the bytes
			if( typeGet( dtype ) = FB_DATATYPE_WCHAR ) then
				lgt *= typeGetSize( env.target.wchar )
			end if

		case else
			errReport( FB_ERRMSG_SYNTAXERROR, TRUE )

		end select

		'' STRING * N can't be allowed with BYREF or pointers, because
		'' we can't represent the * N on expression data types.
		'' plus, we can't assume a NULL terminator.
		if( options and FB_SYMBTYPEOPT_ISBYREF ) then
			errReport( FB_ERRMSG_BYREFFIXSTR, TRUE )
		end if

		'' const?
		if( is_const ) then
			dtype = typeSetIsConst( dtype )
		end if
	else
		'' const?
		if( is_const ) then
			dtype = typeSetIsConst( dtype )
		end if

		'' (CONST (PTR|POINTER) | (PTR|POINTER))*
		do
			select case as const lexGetToken( )
			'' CONST PTR?
			case FB_TK_CONST
				lexSkipToken( LEXCHECK_POST_SUFFIX )

				select case lexGetToken( )
				case FB_TK_PTR, FB_TK_POINTER
					if( ptr_cnt >= FB_DT_PTRLEVELS ) then
						errReport( FB_ERRMSG_TOOMANYPTRINDIRECTIONS )
					else
						dtype = typeSetIsConst( typeAddrOf( dtype ) )
						ptr_cnt += 1
					semantic_written_pointers += 1
					end if

					lexSkipToken( LEXCHECK_POST_SUFFIX )

				case else
					errReport( FB_ERRMSG_EXPECTEDPTRORPOINTER )
					exit do
				end select

			'' PTR|POINTER?
			case FB_TK_PTR, FB_TK_POINTER
				if( ptr_cnt >= FB_DT_PTRLEVELS ) then
					errReport( FB_ERRMSG_TOOMANYPTRINDIRECTIONS )
				else
					dtype = typeAddrOf( dtype )
					ptr_cnt += 1
					semantic_written_pointers += 1
				end if

				lexSkipToken( LEXCHECK_POST_SUFFIX )

			case else
				exit do
			end select
		loop
	end if

	if( ptr_cnt > 0 ) then
		lgt = typeGetSize( dtype )
	else
		'' can't have forward typedef's if they aren't pointers
		if( typeGet( dtype ) = FB_DATATYPE_FWDREF ) then
			'' forward types are allowed in func prototypes with byref params
			if( (options and FB_SYMBTYPEOPT_ALLOWFORWARD) = 0 ) then
				errReport( FB_ERRMSG_INCOMPLETETYPE, TRUE )
				'' error recovery: fake a type
				dtype = fbSemanticModelRecoveryType( _
					typeAddrOf( FB_DATATYPE_VOID ), "pointer", __FUNCTION__, _
					"parser/declarations/parser-decl-symbtype.bas", __LINE__)
				subtype = NULL
			end if

		elseif( lgt <= 0 ) then
			select case( typeGetDtAndPtrOnly( dtype ) )
			case FB_DATATYPE_CHAR, FB_DATATYPE_WCHAR
				'' Z|WSTRING can only be used without PTR in some places:
				'' LEN()/SIZEOF(), BYREF parameters/results
				if( (options and FB_SYMBTYPEOPT_CHECKSTRPTR) <> 0 ) then
					errReport( FB_ERRMSG_EXPECTEDPOINTER )
					'' error recovery: make pointer
					dtype = fbSemanticModelRecoveryType( _
						typeAddrOf( dtype ), "pointer", __FUNCTION__, _
						"parser/declarations/parser-decl-symbtype.bas", __LINE__)
				end if
				lgt = typeGetSize( dtype )
			end select
		end if
	end if

	fbSemanticModelTypeShapePointers(semantic_shape, semantic_written_pointers)
	fbSemanticModelPrimitiveType(dtype, lgt, is_fixlenstr, semantic_primitive_token, semantic_primitive_site)
	parser_last_type_alias = selected_alias
	return TRUE

end function

function cSymbolType _
	( _
		byref dtype as integer, _
		byref subtype as FBSYMBOL ptr, _
		byref lgt as longint, _
		byref is_fixlenstr as integer, _
		byval options as FB_SYMBTYPEOPT _
	) as integer
	dim as LEX_LOCATION first = lexGetCurrentLocation()
	dim as integer semantic_shape = fbSemanticModelTypeShapeBegin(first)
	dim as integer accepted = hParseSymbolType(dtype, subtype, lgt, is_fixlenstr, options, semantic_shape)
	dim as LEX_LOCATION last = lexGetLastLocation()
	fbSemanticModelTypeShapeEnd(semantic_shape, accepted, last)
	return accepted
end function

'' end of parser/declarations/parser-decl-symbtype.bas
