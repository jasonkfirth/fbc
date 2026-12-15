'' Project: FreeBASIC compiler - typed syntax tree nodes
'' -----------------------------------------
''
'' File: ast/nodes/ast-node-const.bas
''
'' Purpose:
''
''     Build and lower AST constant nodes.
''
'' Responsibilities:
''
''     - check operand types and build the node family described below
''     - lower nodes through the common IR and runtime call interfaces
''
'' This file intentionally does NOT contain:
''
''     - token scanning or physical register allocation
''

'' AST constant nodes
'' l = NULL; r = NULL
''
'' chng: sep/2004 written [v1ctor]

#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "backend/ir.bi"
#include once "ast/ast.bi"
#include once "runtime/rtl.bi"
#include once "support/numeric/fp-policy.bi"

'' const = 0?
function astConstEqZero( byval n as ASTNODE ptr ) as integer
	if( n = NULL ) then return FALSE
	assert( astIsCONST( n ) )
	if( typeGetClass( n->dtype ) = FB_DATACLASS_FPOINT ) then
		return fbHostFloatIsZero( n->val.f )
	else
		return (n->val.i = 0)
	end if
end function

'' const >= 0?
function astConstGeZero( byval n as ASTNODE ptr ) as integer
	if( n = NULL ) then return FALSE
	assert( astIsCONST( n ) )
	if( typeGetClass( n->dtype ) = FB_DATACLASS_FPOINT ) then
		return fbHostFloatGeZero( n->val.f )
	elseif( typeIsSigned( n->dtype ) ) then
		return (n->val.i >= 0)
	else
		'' Unsigned always is >= 0
		return TRUE
	end if
end function

function astIsConst0OrMinus1( byval n as ASTNODE ptr ) as integer
	if( n = NULL ) then return FALSE
	if( astIsCONST( n ) ) then
		dim value as longint = astConstGetAsInt64( n )
		if( (value = 0) orelse (value = -1) ) then
			return TRUE
		end if
	end if
	return FALSE
end function

function astNewCONSTstr( byval v as const zstring ptr ) as ASTNODE ptr
	dim as FBSYMBOL ptr tc = any

	'' assuming no escape sequences are used
	function = NULL
	tc = symbAllocStrConst( v, -1 )
	if( tc = NULL ) then
		exit function
	end if

	function = astNewVAR( tc )
end function

function astNewCONSTwstr( byval v as wstring ptr ) as ASTNODE ptr
	dim as FBSYMBOL ptr tc = any

	'' assuming no escape sequences are used
	function = NULL
	tc = symbAllocWstrConst( v, -1 )
	if( tc = NULL ) then
		exit function
	end if

	function = astNewVAR( tc )
end function

function astNewCONSTi _
	( _
		byval value as longint, _
		byval dtype as integer, _
		byval subtype as FBSYMBOL ptr _
	) as ASTNODE ptr

	dim as ASTNODE ptr n = any

	n = astNewNode( AST_NODECLASS_CONST, FB_DATATYPE_LONGINT, NULL )
	n->val.i = value
	n->val.hassuffix = FALSE

	n = astNewCONV( dtype, subtype, n, AST_CONVOPT_DONTCHKPTR )
	assert( n )
	assert( n->class = AST_NODECLASS_CONST )

	function = n
end function

function astNewCONSTf _
	( _
		byval value as double, _
		byval dtype as integer _
	) as ASTNODE ptr

	dim as ASTNODE ptr n = any

	n = astNewNode( AST_NODECLASS_CONST, FB_DATATYPE_DOUBLE )
	n->val.f = value
	n->val.hassuffix = FALSE

	function = astNewCONV( dtype, NULL, n )
end function

function astNewCONST _
	( _
		byval v as FBVALUE ptr, _
		byval dtype as integer, _
		byval subtype as FBSYMBOL ptr _
	) as ASTNODE ptr

	if( typeGetClass( dtype ) = FB_DATACLASS_FPOINT ) then
		function = astNewCONSTf( v->f, dtype )
	else
		function = astNewCONSTi( v->i, dtype, subtype )
	end if

end function

function astNewCONSTz _
	( _
		byval dtype as integer, _
		byval subtype as FBSYMBOL ptr _
	) as ASTNODE ptr

	dim as ASTNODE ptr tree = any
	dim as FBSYMBOL ptr fld = any

	select case as const( typeGetDtAndPtrOnly( dtype ) )
	case FB_DATATYPE_VOID
		'' A CONST expression with VOID type doesn't make sense,
		'' but astNewCONSTz() can be called for BYREF AS ANY parameters.
		'' Any expression type should be ok for error recovery.
		function = astNewCONSTi( 0 )

	case FB_DATATYPE_STRING, FB_DATATYPE_USTRING, FB_DATATYPE_FIXSTR, FB_DATATYPE_CHAR
		function = astNewCONSTstr( NULL )

	case FB_DATATYPE_WCHAR
		function = astNewCONSTwstr( NULL )

	case FB_DATATYPE_STRUCT
		'' Build a TYPEINI tree for this struct, with a CONST( 0 )
		'' initializer for each member
		tree = astTypeIniBegin( FB_DATATYPE_STRUCT, subtype, TRUE )
		astTypeIniScopeBegin( tree, NULL, FALSE )

		fld = symbUdtGetFirstField( subtype )
		while( fld )
			'' field = CONST( 0 )
			astTypeIniAddAssign( tree, astNewCONSTz( symbGetFullType( fld ), symbGetSubtype( fld ) ), fld )
			fld = symbUdtGetNextInitableField( fld )
		wend

		astTypeIniScopeEnd( tree, NULL )
		astTypeIniEnd( tree, FALSE )

		function = tree

	case else
		if( dtype = FB_DATATYPE_INVALID ) then
			dtype = FB_DATATYPE_INTEGER
		end if

		if( typeGetClass( dtype ) = FB_DATACLASS_FPOINT ) then
			function = astNewCONSTf( 0.0, dtype )
		else
			function = astNewCONSTi( 0, dtype, subtype )
		end if
	end select

end function

function astLoadCONST( byref n as ASTNODE ) as IRVREG ptr
	dim as integer dtype = any

	if( ast.doemit ) then
		'' Keep C builtin aliases such as CLong on immediate values. The C
		'' backend needs that spelling when a constant crosses a variadic call.
		dtype = n.dtype
		if( typeGetClass( dtype ) = FB_DATACLASS_FPOINT ) then
			return irAllocVrImmF( dtype, n.subtype, n.val.f )
		else
			return irAllocVrImm( dtype, n.subtype, n.val.i )
		end if
	end if
	return NULL
end function

function astConstFlushToInt _
	( _
		byval n as ASTNODE ptr, _
		byval dtype as integer _
	) as longint

	'' A failed conversion leaves ownership of the source tree here.
	dim as ASTNODE ptr original = n
	n = astNewCONV( dtype, NULL, n )

	if( n = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		astDelTree( original )
		return 0
	end if
	assert( astIsCONST( n ) )
	var value = n->val.i

	astDelNode( n )
	return value
end function

function astConstFlushToStr( byval n as ASTNODE ptr ) as string
	if( n = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		function = ""
		exit function
	end if
	assert( astIsCONST( n ) )

	if( typeGetClass( n->dtype ) = FB_DATACLASS_FPOINT ) then
		if( typeGetDtAndPtrOnly( n->dtype ) = FB_DATATYPE_DOUBLE ) then
			function = str( n->val.f )
		else
			function = str( csng( n->val.f ) )
		end if
	elseif( typeGetDtAndPtrOnly( n->dtype ) = FB_DATATYPE_BOOLEAN ) then
		function = INT_BOOL_TO_STR( cbool(n->val.i) )
	elseif( typeIsSigned( n->dtype ) ) then
		function = str( n->val.i )
	else
		function = str( cunsg( n->val.i ) )
	end if

	astDelNode( n )
end function

function astConstFlushToWstr( byval n as ASTNODE ptr ) as wstring ptr
	'' Allow room for the sign, digits and exponent, plus the terminator.
	const NUMBER_CHARS = 64
	static as wstring * (NUMBER_CHARS + 1) w

	if( n = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		w = ""
		return @w
	end if
	assert( astIsCONST( n ) )

	if( typeGetClass( n->dtype ) = FB_DATACLASS_FPOINT ) then
		if( typeGetDtAndPtrOnly( n->dtype ) = FB_DATATYPE_DOUBLE ) then
			w = wstr( n->val.f )
		else
			w = wstr( csng( n->val.f ) )
		end if
	elseif( typeGetDtAndPtrOnly( n->dtype ) = FB_DATATYPE_BOOLEAN ) then
		w = INT_BOOL_TO_WSTR( cbool(n->val.i) )
	elseif( typeIsSigned( n->dtype ) ) then
		w = wstr( n->val.i )
	else
		w = wstr( cunsg( n->val.i ) )
	end if

	astDelNode( n )
	return @w
end function

function astConstGetAsInt64( byval n as ASTNODE ptr ) as longint
	if( n = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return 0
	end if
	assert( astIsCONST( n ) )
	if( typeGetClass( n->dtype ) = FB_DATACLASS_FPOINT ) then
		return clngint( n->val.f )
	else
		return n->val.i
	end if
end function

function astConstGetAsDouble( byval n as ASTNODE ptr ) as double
	if( n = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return 0
	end if
	assert( astIsCONST( n ) )
	if( typeGetClass( n->dtype ) = FB_DATACLASS_FPOINT ) then
		return n->val.f
	elseif( typeIsSigned( n->dtype ) ) then
		return cdbl( n->val.i )
	else
		return cdbl( cunsg( n->val.i ) )
	end if
end function

function astBuildConst( byval sym as FBSYMBOL ptr ) as ASTNODE ptr
	dim as integer dtype = any
	dim as FBSYMBOL ptr subtype = any

	if( sym = NULL ) then return NULL
	assert( symbIsConst( sym ) )
	dtype = symbGetFullType( sym )
	subtype = symbGetSubType( sym )

	select case( typeGetDtAndPtrOnly( dtype ) )
	case FB_DATATYPE_USTRING
		'' The constant owns encoded literal bytes. Each expression constructs
		'' a temporary descriptor, with normal runtime ownership and constness.
		var text = rtlToUstr( astNewVAR( symbGetConstStr( sym ) ) )
		astSetType( text, typeSetIsConst( FB_DATATYPE_USTRING ), NULL )
		return text
	case FB_DATATYPE_CHAR, FB_DATATYPE_WCHAR
		return astNewVAR( symbGetConstStr( sym ) )
	case else
		return astNewCONST( symbGetConstVal( sym ), dtype, subtype )
	end select
end function

function astConvertRawCONSTi _
	( _
		byval dtype as integer, _
		byval subtype as FBSYMBOL ptr, _
		byval l as ASTNODE ptr _
	) as ASTNODE ptr

	if( l = NULL ) then return NULL
	assert( typeGetClass( l->dtype ) = FB_DATACLASS_INTEGER )

	'' Pretend the CONST is a 64bit value for a moment, then do a CONV to
	'' the destination type. This is useful for code that stores values into
	'' the 64bit ASTNODE.val.i field directly and wants to convert it to
	'' a certain type, possibly with truncation.
	''
	'' The reason for having this is that the compiler now uses 64bit
	'' LONGINTs for all the internal constant evaluation etc. If someone
	'' was compiling something like "&hFFFFFFFFu + &hFFFFFFFFu", the 64bit
	'' value temporarily stored would be &h1FFFFFFFE which is too big to
	'' fit in 32bit. If compiling that for 32bit, the stored value must be
	'' converted from 64bit LONGINT to some 32bit type (INTEGER/LONG) in
	'' order to be truncated. This is done here with the help of
	'' astNewCONV(). When compiling for 64bit, it would be converted from
	'' 64bit LONGINT to 64bit INTEGER, thus stay the same.

	l->dtype = iif( typeIsSigned( l->dtype ), _
			FB_DATATYPE_LONGINT, FB_DATATYPE_ULONGINT )
	l->subtype = NULL

	astBeginHideWarnings( )
	l = astNewCONV( dtype, subtype, l, AST_CONVOPT_DONTCHKPTR )
	astEndHideWarnings( )

	return l
end function

'' end of ast/nodes/ast-node-const.bas
