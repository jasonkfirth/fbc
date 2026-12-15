'' Project: FreeBASIC compiler - typed syntax tree core
'' -----------------------------------------
''
'' File: ast/ast-misc.bas
'' Ownership: The AST context owns the temporary destructor list.
''
'' Purpose:
''
''     Analyze tree effects and types and manage temporary destructor lifetimes.
''
'' Responsibilities:
''
''     - own tree nodes and expression lifetimes
''     - build shared semantic operations and coordinate lowering to IR
''
'' This file intentionally does NOT contain:
''
''     - token scanning or target instruction encoding
''

'' misc AST function
''
'' chng: sep/2004 written [v1ctor]

#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "support/containers/list.bi"
#include once "backend/ir.bi"
#include once "runtime/rtl.bi"
#include once "ast/ast.bi"
#include once "tooling/semantic-numeric-conversions.bi"
#include once "tooling/semantic-temporaries.bi"
#include once "support/hlp.bi"

declare sub astReplaceSymbolOnCALL _
	( _
		byval n as ASTNODE ptr, _
		byval old_sym as FBSYMBOL ptr, _
		byval new_sym as FBSYMBOL ptr _
	)

declare sub fbSemanticModelExportTemporaryDestructor _
	( _
		byval owner as FBSYMBOL ptr, _
		byval target as FBSYMBOL ptr, _
		byval source_dependency as integer, _
		byval start_line as integer, _
		byval start_column as integer, _
		byval end_line as integer, _
		byval end_column as integer _
	)

declare sub fbSemanticModelAssociateTemporaryDestructorsForRange _
	( _
		byval generation as ulongint, _
		byval source_range as AST_SEMANTIC_SOURCE_RANGE ptr _
	)

sub astMiscInit( )
	const INITIAL_DTOR_CAPACITY = 64
	listInit( @ast.dtorlist, INITIAL_DTOR_CAPACITY, len( AST_DTORLIST_ITEM ), LIST_FLAGS_NOCLEAR )
	with( ast.dtorlistscopes )
		.cookies = NULL
		.count = 0
		.room = 0
	end with
	ast.dtorlistcookies = 0
	ast.dtorlistgeneration = 0
	ast.flushdtorlist = TRUE
end sub

sub astMiscEnd( )
	with( ast.dtorlistscopes )
		assert( .count = 0 )
		deallocate( .cookies )
	end with
	listEnd( @ast.dtorlist )
end sub

'':::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::
'' tree scanning
'':::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::

''::::
function astIsTreeEqual _
	( _
		byval l as ASTNODE ptr, _
		byval r as ASTNODE ptr _
	) as integer

	function = FALSE

	if( l = NULL ) then
		function = (r = NULL)
		exit function
	end if

	if( r = NULL ) then
		exit function
	end if

	if( l->class <> r->class ) then
		exit function
	end if

	if( astGetFullType( l ) <> astGetFullType( r ) ) then
		exit function
	end if

	if( l->subtype <> r->subtype ) then
		exit function
	end if

	select case as const l->class
	case AST_NODECLASS_VAR
		if( l->sym <> r->sym ) then
			exit function
		end if

		if( l->var_.ofs <> r->var_.ofs ) then
			exit function
		end if

	case AST_NODECLASS_FIELD
		if( l->sym <> r->sym ) then
			exit function
		end if

	case AST_NODECLASS_CONST
		select case( typeGetClass( l->dtype ) )
		case FB_DATACLASS_FPOINT
			'' AST constants compare by exact value; a tolerance would merge distinct literals.
			if( l->val.f <> r->val.f ) then
				exit function
			end if

		case FB_DATACLASS_INTEGER
			if( l->val.i <> r->val.i ) then
				exit function
			end if

		case else
			exit function

		end select

	case AST_NODECLASS_DEREF
		if( l->ptr.ofs <> r->ptr.ofs ) then
			exit function
		end if

	case AST_NODECLASS_IDX
		if( l->idx.ofs <> r->idx.ofs ) then
			exit function
		end if

		if( l->idx.mult <> r->idx.mult ) then
			exit function
		end if

	case AST_NODECLASS_BOP
		if( l->op.op <> r->op.op ) then
			exit function
		end if

		if( l->op.options <> r->op.options ) then
			exit function
		end if

		if( l->op.ex <> r->op.ex ) then
			exit function
		end if

	case AST_NODECLASS_UOP
		if( l->op.op <> r->op.op ) then
			exit function
		end if

		if( l->op.options <> r->op.options ) then
			exit function
		end if

	case AST_NODECLASS_ADDROF
		if( l->sym <> r->sym ) then
			exit function
		end if

		if( l->op.op <> r->op.op ) then
			exit function
		end if

	case AST_NODECLASS_OFFSET
		if( l->sym <> r->sym ) then
			exit function
		end if

		if( l->ofs.ofs <> r->ofs.ofs ) then
			exit function
		end if

	case AST_NODECLASS_CONV
		'' Compare the conversion child below; its type was checked above.
		exit select

	case else
		'' Calls, assignments and other unhandled nodes can have side effects.
		exit function

	end select

	'' check childs
	if( astIsTreeEqual( l->l, r->l ) = FALSE ) then
		exit function
	end if

	if( astIsTreeEqual( l->r, r->r ) = FALSE ) then
		exit function
	end if

	''
	function = TRUE

end function

''
'' Check whether two parameter initializers are the same (for comparing
'' initializer expressions from prototype and body). This is basically the same
'' as astIsTreeEqual(), except it allows CALLs and such aswell as temp vars,
'' because for a param initializer those things can be treated equal.
''
'' For example, two calls f(1) and f(1) are equal as far as param initializers
'' are concerned, but astIsTreeEqual() wouldn't treat them as equal, so we need
'' a custom function.
''
'' Also, two expressions such as iif(a,b,c) and iif(a,b,c) are equal for param
'' initializers. The two iif()'s will use separate temp vars, causing
'' astIsTreeEqual() to treat them as different, but that doesn't matter for
'' param initializers where the expression and the temp vars it uses will be
'' duplicated & inserted into the call scopes.
''
'' Temp labels stored in BOP's or LOOP's ASTNODE.op.ex field should be treated
'' equal too (e.g. used by iif()).
''
private function hParamInitSymbolsMatch _
	( _
		byval left_sym as FBSYMBOL ptr, _
		byval right_sym as FBSYMBOL ptr _
	) as integer
	'' Parameter initializer insertion duplicates temporary variables, so
	'' two different temporary symbols are equivalent in this comparison.
	if( left_sym = right_sym ) then return TRUE
	if( (left_sym = NULL) orElse (right_sym = NULL) ) then return FALSE
	if( symbIsTemp( left_sym ) = FALSE ) then return FALSE
	return symbIsTemp( right_sym )
end function

'' A scalar default is wrapped in a TYPEINI containing one assignment to
'' its formal parameter. Each declaration owns a different formal symbol.
'' Compare the value only for this shape, never for field or list initializers.
private function hParamDefaultValue( byref tree as const ASTNODE ) as ASTNODE ptr
	dim as ASTNODE ptr item = tree.l
	if( (item = NULL) orelse (tree.r <> NULL) ) then return NULL
	if( (item->class <> AST_NODECLASS_TYPEINI_ASSIGN) orelse (item->r <> NULL) ) then return NULL
	if( (item->sym = NULL) orelse (symbIsParam( item->sym ) = FALSE) ) then return NULL
	if( (item->dtype <> tree.dtype) orelse (item->subtype <> tree.subtype) ) then return NULL
	if( (item->typeini.ofs <> 0) orelse (item->typeini.bytes <> tree.typeini.bytes) ) then return NULL
	return item->l
end function

function astIsEqualParamInit _
	( _
		byval l as ASTNODE ptr, _
		byval r as ASTNODE ptr _
	) as integer

	function = FALSE

	if( l = NULL ) then
		function = (r = NULL)
		exit function
	end if

	if( r = NULL ) then
		exit function
	end if

	if( l->class <> r->class ) then
		exit function
	end if

	if( l->dtype <> r->dtype ) then
		exit function
	end if

	if( l->subtype <> r->subtype ) then
		'' If it's a function pointer, the subtype may point to different proc
		'' symbols, but if they have the same signature they should still be
		'' treated equal here.
		if( typeGetDtOnly( l->dtype ) = FB_DATATYPE_FUNCTION ) then
			if( symbCalcProcMatch( l->subtype, r->subtype, 0 ) = FB_OVLPROC_NO_MATCH ) then
				exit function
			end if
		else
			exit function
		end if
	end if

	select case as const( l->class )
	case AST_NODECLASS_TYPEINI
		if( l->typeini.bytes <> r->typeini.bytes ) then exit function
		if( l->typeini.ofs <> r->typeini.ofs ) then exit function
		dim as ASTNODE ptr lhs = hParamDefaultValue( *l )
		dim as ASTNODE ptr rhs = hParamDefaultValue( *r )
		if( (lhs = NULL) orelse (rhs = NULL) ) then exit function
		function = astIsEqualParamInit( lhs, rhs )
		exit function

	case AST_NODECLASS_LINK
		if( l->link.ret <> r->link.ret ) then
			exit function
		end if

	case AST_NODECLASS_VAR
		if( hParamInitSymbolsMatch( l->sym, r->sym ) = FALSE ) then
			exit function
		end if

		if( l->var_.ofs <> r->var_.ofs ) then
			exit function
		end if

	case AST_NODECLASS_FIELD
		if( hParamInitSymbolsMatch( l->sym, r->sym ) = FALSE ) then
			exit function
		end if

	case AST_NODECLASS_CONST
		if( typeGetClass( l->dtype ) = FB_DATACLASS_FPOINT ) then
			'' Initializer constants require exact equality; tolerances could merge distinct values.
			if( l->val.f <> r->val.f ) then
				exit function
			end if
		else
			if( typeGetClass( l->dtype ) <> FB_DATACLASS_INTEGER ) then
				exit function
			end if
			if( l->val.i <> r->val.i ) then
				exit function
			end if
		end if

	case AST_NODECLASS_DEREF
		if( l->ptr.ofs <> r->ptr.ofs ) then
			exit function
		end if

	case AST_NODECLASS_IDX
		if( l->idx.ofs <> r->idx.ofs ) then
			exit function
		end if

		if( l->idx.mult <> r->idx.mult ) then
			exit function
		end if

	case AST_NODECLASS_BOP, AST_NODECLASS_UOP
		if( l->op.op <> r->op.op ) then
			exit function
		end if

		if( l->op.options <> r->op.options ) then
			exit function
		end if

	case AST_NODECLASS_ADDROF
		if( hParamInitSymbolsMatch( l->sym, r->sym ) = FALSE ) then
			exit function
		end if

		if( l->op.op <> r->op.op ) then
			exit function
		end if

	case AST_NODECLASS_OFFSET
		if( hParamInitSymbolsMatch( l->sym, r->sym ) = FALSE ) then
			exit function
		end if

		if( l->ofs.ofs <> r->ofs.ofs ) then
			exit function
		end if

	case AST_NODECLASS_CALL
		if( l->sym <> r->sym ) then
			exit function
		end if

	case else
		'' Unknown node payloads are not safe to compare by children alone.
		exit function
	end select

	if( astIsEqualParamInit( l->l, r->l ) = FALSE ) then
		exit function
	end if

	if( astIsEqualParamInit( l->r, r->r ) = FALSE ) then
		exit function
	end if

	function = TRUE
end function

function astHasSideFx( byval n as ASTNODE ptr ) as integer
	if( n = NULL ) then
		exit function
	end if

	'' C range folding retains mandatory reads through this macro. Later
	'' simplification must neither discard nor duplicate those evaluations.
	if( n->class = AST_NODECLASS_MACRO andalso n->op.op = AST_OP_C_EVAL ) then
		return TRUE
	end if

	'' Most CALLs are treated as having side-effects, i.e. mustn't be
	'' duplicated. But for some RTL procedures we know that it's safe to
	'' duplicate calls to them, so they can be excluded here (but the CALL's
	'' arguments must still be checked recursively)
	if( n->class = AST_NODECLASS_CALL ) then
		assert( symbIsProc( n->sym ) )
		if( (n->sym->stats and FB_SYMBSTATS_CANBECLONED) = 0 ) then
			return TRUE
		end if
	end if

	if( astHasSideFx( n->l ) ) then
		return TRUE
	end if
	return astHasSideFx( n->r )
end function

''::::
function astIsSymbolOnTree _
	( _
		byval sym as FBSYMBOL ptr, _
		byval n as ASTNODE ptr _
	) as integer

	dim as FBSYMBOL ptr s = any

	if( n = NULL ) then
		return FALSE
	end if

	select case as const n->class
	case AST_NODECLASS_VAR, AST_NODECLASS_IDX, AST_NODECLASS_FIELD, _
		 AST_NODECLASS_ADDROF, AST_NODECLASS_OFFSET

		s = astGetSymbol( n )
		'' same symbol?
		if( s = sym ) then
			return TRUE
		end if

		'' passed by ref or by desc? can't do any assumption..
		if( s <> NULL ) then
			if (symbIsParamVarBydescOrByref(s)) then
				return TRUE
			end if
		end if

	case else
		'' A dereference can alias the symbol. Unknown nodes may carry hidden references too.
		return TRUE
	end select

	'' walk
	if( n->l <> NULL ) then
		if( astIsSymbolOnTree( sym, n->l ) ) then
			return TRUE
		end if
	end if

	if( n->r <> NULL ) then
		if( astIsSymbolOnTree( sym, n->r ) ) then
			return TRUE
		end if
	end if

	return FALSE

end function

'':::::
sub astReplaceSymbolOnTree _
	( _
		byval n as ASTNODE ptr, _
		byval old_sym as FBSYMBOL ptr, _
		byval new_sym as FBSYMBOL ptr _
	)

	if( n = NULL ) then
		return
	end if

	if( n->sym = old_sym ) then
		n->sym = new_sym
	end if

	'' assuming no other complex node will be on the
	'' tree (TypeIniTree's won't have blocks, breaks, etc)

	select case as const n->class
	case AST_NODECLASS_BOP, AST_NODECLASS_UOP, _
	     AST_NODECLASS_BRANCH, AST_NODECLASS_LOOP
		if( n->op.ex = old_sym ) then
			n->op.ex = new_sym
		end if

	case AST_NODECLASS_IIF
		if( n->iif.falselabel = old_sym ) then
			n->iif.falselabel = new_sym
		end if

	case AST_NODECLASS_CALL
		'' too complex, let a helper function replace the symbols
		astReplaceSymbolOnCALL( n, old_sym, new_sym )

	case else
		'' Keep the common symbol slot and child walk handled above.
		exit select

	end select

	'' walk
	if( n->l <> NULL ) then
		astReplaceSymbolOnTree( n->l, old_sym, new_sym )
	end if

	if( n->r <> NULL ) then
		astReplaceSymbolOnTree( n->r, old_sym, new_sym )
	end if

end sub

sub astReplaceFwdref _
	( _
		byval n as ASTNODE ptr, _
		byval oldsubtype as FBSYMBOL ptr, _
		byval newdtype as integer, _
		byval newsubtype as FBSYMBOL ptr _
	)

	if( n = NULL ) then
		return
	end if

	if( (typeGetDtOnly( n->dtype ) = FB_DATATYPE_FWDREF) and _
	    (n->subtype = oldsubtype) ) then
		n->dtype = typeMerge( n->dtype, newdtype )
		n->subtype = newsubtype
	end if

	if( n->l ) then
		astReplaceFwdref( n->l, oldsubtype, newdtype, newsubtype )
	end if
	if( n->r ) then
		astReplaceFwdref( n->r, oldsubtype, newdtype, newsubtype )
	end if

end sub

'':::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::
'' const helpers
'':::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::

function astIsConstant( byval expr as ASTNODE ptr ) as integer
	'' Checks whether an expression is a CONST node (number literals,
	'' numeric constants), an access to a constant symbol (string literals
	'' and string constants are accessed through VAR nodes), or whether it
	'' has CONST on its data type.
	if( expr = NULL ) then return FALSE

	if( expr->sym ) then
		if( symbIsConstant( expr->sym ) ) then
			return TRUE
		end if
	end if

	return (astIsCONST( expr ) or typeIsConst( astGetFullType( expr ) ))
end function

'':::::
function astGetStrLitSymbol _
	( _
		byval n as ASTNODE ptr _
	) as FBSYMBOL ptr

	if( n = NULL ) then return NULL
	if( astIsVAR( n ) = FALSE ) then return NULL

	dim as FBSYMBOL ptr s = astGetSymbol( n )
	if( s = NULL ) then return NULL
	if( symbGetIsLiteral( s ) = FALSE ) then return NULL
	return s
end function

'':::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::
'' checks
'':::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::

sub astCheckConst _
	( _
		byval dtype as integer, _
		byval n as ASTNODE ptr _
	)

	dim as integer result = any
	dim as double dval = any
	dim as single sval = any
	dim as longint lval = any
	const FLOAT_ZERO = 0.0
	'' Only values near the SINGLE limits need the slower conversion check.
	const SINGLE_SAFE_MIN = 2e-45
	const SINGLE_SAFE_MAX = 3e+38

	result = TRUE
	if( n = NULL ) then exit sub

	''
	'' We don't want to show overflow warnings for conversions where only
	'' the sign differs, such as integer <-> uinteger, because in that case
	'' there is no data/precision loss. Technically speaking there can be
	'' overflows in such a conversion, but it's trivial to convert back
	'' and nothing is lost. It would probably be rather annoying to have
	'' warnings about it in many cases, such as:
	''    dim a as uinteger = -1
	''    dim b as uinteger = 1 shl 31
	''
	'' FB-LINTER: DISABLE-NEXT-LINE FBL006 REASON: bitfield width validation needs metadata to reach conversion checking
	'' TODO: Extend this check so bitfield assignments can be validated
	'' against the declared field width instead of only the container type.
	'' That requires passing bitfield metadata through the conversion path.
	''
	'' Bitfield assignments are range-masked by astSetBitfield(). This
	'' routine receives only a datatype, so it checks scalar conversions.

	select case as const( typeGetDtAndPtrOnly( dtype ) )
	''case FB_DATATYPE_DOUBLE
		'' DOUBLE can hold all the other dtype's values;
		'' perhaps not with 100% precision (e.g. huge ULONGINTs will
		'' lose some least-significant digits), but the DOUBLE doesn't
		'' overflow to INF (the same can be seen with SINGLEs, but at
		'' least those can be overflown with really huge DOUBLEs).
		'' Thus, no checks are needed for DOUBLE.

	case FB_DATATYPE_SINGLE
		'' anything to SINGLE: show warning when out of SINGLE limits
		'' min = 1.401298e-45
		'' max = 3.402823e+38

		dval = astConstGetAsDouble( n )

		select case abs( dval )
		case FLOAT_ZERO, SINGLE_SAFE_MIN to SINGLE_SAFE_MAX
			result = TRUE
		case else '' might overflow - slower/more thorough test

			sval = csng( dval )

			'' Exact equality detects the fixed points of doubling: zero and infinity.
			'' A tolerance could admit finite values and hide overflow or underflow.
			#define IS_INFINITY_OR_ZERO(x) ( (x) + (x) = (x) )
			'' If sval is infinite or zero, dval must also have been; otherwise
			'' the conversion overflowed or underflowed.
			if IS_INFINITY_OR_ZERO( sval ) then
				result = IS_INFINITY_OR_ZERO( dval )
			else
				result = TRUE
			end if
		end select

	case FB_DATATYPE_BOOLEAN
		lval = astConstGetAsInt64( n )
		result = (lval = 0) orElse (lval = 1) orElse (lval = -1)

	case else
		select case as const( typeGetSizeType( dtype ) )
		case FB_SIZETYPE_INT8, FB_SIZETYPE_UINT8
			'' A byte-sized constant must fit either signed or unsigned 8-bit range.
			const BYTE_MIN = -128
			const UBYTE_MAX = 255
			const BYTE_MIN_AS_DOUBLE = -128.0
			const UBYTE_MAX_UNSIGNED = 255ull
			const UBYTE_MAX_AS_DOUBLE = 255.0
			if( typeGetClass( n->dtype ) = FB_DATACLASS_FPOINT ) then
				dval = astConstGetAsDouble( n )
				result = ((dval >= BYTE_MIN_AS_DOUBLE) andAlso (dval <= UBYTE_MAX_AS_DOUBLE))
			elseif( typeIsSigned( n->dtype ) ) then
				lval = astConstGetAsInt64( n )
				result = ((lval >= BYTE_MIN) andAlso (lval <= UBYTE_MAX))
			else
				result = (cunsg( n->val.i ) <= UBYTE_MAX_UNSIGNED)
			end if

		case FB_SIZETYPE_INT16, FB_SIZETYPE_UINT16
			const SHORT_MIN = -32768
			const USHORT_MAX = 65535
			const SHORT_MIN_AS_DOUBLE = -32768.0
			const USHORT_MAX_UNSIGNED = 65535ull
			const USHORT_MAX_AS_DOUBLE = 65535.0
			if( typeGetClass( n->dtype ) = FB_DATACLASS_FPOINT ) then
				dval = astConstGetAsDouble( n )
				result = ((dval >= SHORT_MIN_AS_DOUBLE) andAlso (dval <= USHORT_MAX_AS_DOUBLE))
			elseif( typeIsSigned( n->dtype ) ) then
				lval = astConstGetAsInt64( n )
				result = ((lval >= SHORT_MIN) andAlso (lval <= USHORT_MAX))
			else
				result = (cunsg( n->val.i ) <= USHORT_MAX_UNSIGNED)
			end if

		case FB_SIZETYPE_INT32, FB_SIZETYPE_UINT32
			const LONG_MIN = -2147483648LL
			const ULONG_MAX = 4294967295LL
			const LONG_MIN_AS_DOUBLE = -2147483648.0
			const ULONG_MAX_UNSIGNED = 4294967295ull
			const ULONG_MAX_AS_DOUBLE = 4294967295.0
			if( typeGetClass( n->dtype ) = FB_DATACLASS_FPOINT ) then
				dval = astConstGetAsDouble( n )
				result = ((dval >= LONG_MIN_AS_DOUBLE) andAlso (dval <= ULONG_MAX_AS_DOUBLE))
			elseif( typeIsSigned( n->dtype ) ) then
				lval = astConstGetAsInt64( n )
				result = ((lval >= LONG_MIN) andAlso (lval <= ULONG_MAX))
			else
				result = (cunsg( n->val.i ) <= ULONG_MAX_UNSIGNED)
			end if

		case FB_SIZETYPE_INT64, FB_SIZETYPE_UINT64
			'' longints can hold most other type's values, except floats
			'' float?
			if( typeGetClass( n->dtype ) = FB_DATACLASS_FPOINT ) then
				dval = astConstGetAsDouble( n )
				'' Floating values must fit the requested signed or unsigned
				'' destination. UINT64_MAX rounds up to 2^64 as DOUBLE, so use
				'' exact powers of two as exclusive upper bounds.
				const INT64_MIN_AS_DOUBLE = -9223372036854775808.0
				const INT64_LIMIT_AS_DOUBLE = 9223372036854775808.0
				const UINT64_LIMIT_AS_DOUBLE = 9223372036854775808.0 * 2.0
				if( typeGetSizeType( dtype ) = FB_SIZETYPE_INT64 ) then
					result = ((dval >= INT64_MIN_AS_DOUBLE) andAlso _
						  (dval < INT64_LIMIT_AS_DOUBLE))
				else
					result = ((dval >= FLOAT_ZERO) andAlso _
						  (dval < UINT64_LIMIT_AS_DOUBLE))
				end if
			end if

		case FB_SIZETYPE_INT128
			if( typeGetClass( n->dtype ) = FB_DATACLASS_FPOINT ) then
				dval = astConstGetAsDouble( n )
				const INT128_LIMIT = 1.7014118346046923173e38
				result = (dval >= -INT128_LIMIT) andalso (dval < INT128_LIMIT)
			else
				result = TRUE
			end if

		case FB_SIZETYPE_UINT128
			if( typeGetClass( n->dtype ) = FB_DATACLASS_FPOINT ) then
				dval = astConstGetAsDouble( n )
				const UINT128_LIMIT = 3.4028236692093846346e38
				result = (dval >= FLOAT_ZERO) andalso (dval < UINT128_LIMIT)
			else
				result = (typeIsSigned( n->dtype ) = FALSE) or _
				         (astConstGetAsInt64( n ) >= 0)
			end if
		end select

	end select

	if( (result = FALSE) and astShouldShowWarnings( ) ) then
		errReportWarn( FB_WARNINGMSG_CONVOVERFLOW )
	end if
end sub

function astPtrCheck _
	( _
		byval pdtype as integer, _
		byval psubtype as FBSYMBOL ptr, _
		byval pparammode as integer, _
		byval expr as ASTNODE ptr _
	) as integer

	assert( typeIsPtr( pdtype ) )
	if( expr = NULL ) then return FALSE
	var edtype = astGetFullType( expr )

	'' expr not a pointer?
	if( typeIsPtr( edtype ) = FALSE ) then
		'' Only ok if it's a 0 constant
		if( astIsCONST( expr ) ) then
			if( typeGetClass( edtype ) = FB_DATACLASS_INTEGER ) then
				return astConstEqZero( expr )
			end if
		end if
		return FALSE
	end if

	'' Are ANY PTRs involved? Then we don't need to do exact type checks
	if( typeGetDtOnly( pdtype ) = FB_DATATYPE_VOID ) then
		if( typeGetDtOnly( edtype ) = FB_DATATYPE_VOID ) then
			return TRUE
		end if
		return (typeGetPtrCnt( pdtype ) <= typeGetPtrCnt( edtype ))
	elseif( typeGetDtOnly( edtype ) = FB_DATATYPE_VOID ) then
		return (typeGetPtrCnt( pdtype ) >= typeGetPtrCnt( edtype ))
	end if

	'' Check type compatibility, but without checking CONSTness. Users of astPtrCheck()
	'' do this manually already (and if there is a CONSTness mismatch, they show an error,
	'' not just a warning, which is astPtrCheck()'s main purpose).
	return (typeCalcMatch( typeGetDtAndPtrOnly( pdtype ), psubtype, pparammode, _
	                           typeGetDtAndPtrOnly( edtype ), expr->subtype ) > FB_OVLPROC_NO_MATCH)
end function

'':::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::
'' node type update
'':::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::

function astUpdStrConcat( byval n as ASTNODE ptr ) as ASTNODE ptr
	dim as ASTNODE ptr l = any, r = any

	function = n

	if( n = NULL ) then
		exit function
	end if

	select case as const astGetDataType( n )
	case FB_DATATYPE_STRING, FB_DATATYPE_USTRING, FB_DATATYPE_FIXSTR, _
		 FB_DATATYPE_WCHAR
		'' These types may contain concatenation nodes that need rewriting below.
		exit select

	case else
		exit function
	end select

	'' walk
	l = n->l
	if( l <> NULL ) then
		n->l = astUpdStrConcat( l )
	end if

	r = n->r
	if( r <> NULL ) then
		n->r = astUpdStrConcat( r )
	end if

	'' convert "string + string" to "StrConcat( string, string )"
	if( n->class = AST_NODECLASS_BOP ) then
		if( n->op.op = AST_OP_ADD ) then
			l = n->l
			r = n->r
			if( (l = NULL) orelse (r = NULL) ) then
				'' A failed nested concatenation cannot yield an operand type.
				astDelTree( n )
				function = NULL
				exit function
			end if
			dim as integer ldtype = astGetDataType( l )
			dim as integer rdtype = astGetDataType( r )
			if( astGetDataType( n ) <> FB_DATATYPE_WCHAR ) then
				function = rtlStrConcat( l, ldtype, r, rdtype )
			else
				function = rtlWstrConcat( l, ldtype, r, rdtype )
			end if
			astDelNode( n )
		end if
	end if

end function

private function hPrepareBranchExpr _
	( _
		byref expr as ASTNODE ptr, _
		byref dtype as integer _
	) as integer

	'' Finalize the toplevel BOP before testing its x86 flag behavior below.
	expr = astOptimizeTree( expr )
	dtype = astGetFullType( expr )

	if( typeGetClass( dtype ) = FB_DATACLASS_STRING ) then
		return FALSE
	end if

	'' CHAR and WCHAR literals are also from the INTEGER class.
	select case as const typeGetDtAndPtrOnly( dtype )
	case FB_DATATYPE_CHAR, FB_DATATYPE_WCHAR
		if( astIsDEREF( expr ) = FALSE ) then
			return FALSE
		end if

	case FB_DATATYPE_STRUCT ', FB_DATATYPE_CLASS
		dim as FB_ERRMSG err_num = any
		dim as FBSYMBOL ptr ovlProc = any

		'' First look for a scalar cast, then for a pointer cast.
		ovlProc = symbFindCastOvlProc( FB_DATATYPE_VOID, NULL, expr, @err_num )
		if( ovlProc = NULL ) then
			ovlProc = symbFindCastOvlProc( typeAddrOf( FB_DATATYPE_VOID ), NULL, expr, @err_num )
			if( ovlProc = NULL ) then
				ovlProc = symbGetCompOpOvlHead( expr->subtype, AST_OP_CAST )
				if( ovlProc = NULL ) then
					errReport( FB_ERRMSG_NOMATCHINGPROC, TRUE, _
					           " """ & *symbGetName( expr->subtype ) & ".cast()""" )
					return FALSE
				end if

				errReport( FB_ERRMSG_NOMATCHINGPROC, TRUE )
				return FALSE
			end if
		end if

		dim as longint original_expression = expr->semantic_expression
		expr = astBuildCall( ovlProc, expr )
		dtype = astGetFullType( expr )
		'' The selected scalar call has no parser occurrence of its own.
		'' Preserve the written object's site only for this truth observation;
		'' do not make it another executable expression association on the call.
		if( (typeGetClass( dtype ) = FB_DATACLASS_FPOINT) andalso (expr->semantic_expression = 0) ) then
			fbSemanticModelNumericConversionSource(expr, FB_DATATYPE_BOOLEAN, NULL, 0, original_expression)
		end if
	end select

	return TRUE
end function

private sub hPrepareFloatBranchExpr _
	( _
		byref expr as ASTNODE ptr, _
		byval dtype as integer _
	)

	if( typeGetClass( dtype ) = FB_DATACLASS_FPOINT ) then
		if( env.clopt.fpmode = FB_FPMODE_PRECISE ) then
			expr = astNewCONV( FB_DATATYPE_BOOLEAN, NULL, expr, AST_CONVOPT_SEMANTIC_TRANSPORT )
		end if
	end if
end sub

'' Turn a comparison expression (or anything that can be compared = 0)
'' into a (conditional) branch
function astBuildBranch _
	( _
		byval expr as ASTNODE ptr, _
		byval label as FBSYMBOL ptr, _
		byval is_inverse as integer, _
		byval is_iif as integer, _
		byval semantic_source_range as AST_SEMANTIC_SOURCE_RANGE ptr _
	) as ASTNODE ptr

	dim as ASTNODE ptr n = any, parentlink = any, m = any
	dim as integer dtype = any, call_dtors = any
	dim as FBSYMBOL ptr temp = any
	dim as ulongint semantic_dtor_generation = ast.dtorlistgeneration

	if( expr = NULL ) then
		return NULL
	end if

	if( hPrepareBranchExpr( expr, dtype ) = FALSE ) then
		return NULL
	end if

	'' A floating condition normalizes truth even when folding removes the
	'' branch or a backend compares directly against zero. Its later boolean
	'' carrier is internal; record the source boundary only here.
	if( typeGetClass( dtype ) = FB_DATACLASS_FPOINT ) then
		fbSemanticModelNumericConversion(expr, FB_DATATYPE_BOOLEAN, NULL, 0)
	end if

	'' If the condition expression uses temp vars, we may have to call their
	'' dtors before branching (or instead insert the dtor calls at the two
	'' possible code blocks reached after the conditional branch).
	''
	'' For iif(), it's better to call the temp var dtors later, because
	'' we're still in the middle of an expression. A manual call to
	'' astDtorListFlush() may accidentally emit dtor calls for temp vars
	'' outside the iif(), e.g. in a statement like:
	''    foo = returnUdt( ).field + iif( returnUdt.field = 0, 1, 2 )
	''
	'' If it's a statement though (IF blocks, WHILE/UNTIL loops), we must
	'' call the temp var dtors manually (instead of letting astAdd() do it)
	'' in front of the branch, or else astAdd() would insert them behind
	'' the branch, where they would be unreachable dead code.
	''
	'' This only affects astBuildBranch() calls that may use a condition
	'' expression with temp vars, and are not immediately astAdd()'ed,
	'' but LINKed together with something instead.

	'' Update any remaining TYPEINIs in the condition expression, in case
	'' they result in temp vars with dtors, otherwise astAdd() later would
	'' do that, causing the dtor calls to appear at the end of the
	'' statement (i.e. as dead code behind the branch...)
	expr = astTypeIniUpdate( expr )
	'' TYPEINI lowering can append dtor-bearing temporaries after cExpression()
	'' has already attached its own source range. Keep those later temporaries
	'' with the same verified condition range before either cleanup path flushes.
	if( semantic_source_range <> NULL ) then
		fbSemanticModelAssociateTemporaryDestructorsForRange( _
			semantic_dtor_generation, semantic_source_range )
	end if

	call_dtors = not (is_iif or astDTorListIsEmpty( ))

	if( call_dtors = FALSE ) then
		'' Skip LINK nodes, if any
		n = expr
		parentlink = NULL
		while( (n <> NULL) andalso (n->class = AST_NODECLASS_LINK) )
			parentlink = n
			select case n->link.ret
			case AST_LINK_RETURN_LEFT
				n = n->l
			case AST_LINK_RETURN_RIGHT
				n = n->r
			case else
				n = NULL
			end select
		wend

		'' A branch needs a value. Do not dereference an empty LINK result
		'' left by lowering or error recovery, even with assertions disabled.
		if( n = NULL ) then
			if( errGetCount( ) = 0 ) then errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
			astDelTree( expr )
			return NULL
		end if

		assert( n )

		select case( n->class )
		case AST_NODECLASS_CONST
			'' Note: a CONST expression will never use temp vars.
			'' Although the AST may have dtors registered from other parts
			'' of the expression if it's an iif(), iif() will (currently)
			'' optimize out itself when the condition is CONST.  However,
			'' iif() won't apply optimizations from astOptimize(), so this
			'' could still be an iif() after the astOptimize() earlier in
			'' this procedure

			assert( call_dtors = FALSE )

			'' If the condition is...
			'' a) false (or true but inverted), emit a simple jump to jump
			''    over the IF block.
			'' b) true (or false but inverted), don't emit a jump at all,
			''    but fall trough to the IF block.
			if( astConstEqZero( n ) <> is_inverse ) then
				m = astNewBRANCH( AST_OP_JMP, label, NULL )
			else
				m = astNewNOP( )
			end if

			astDelNode( n )
			n = m

		case AST_NODECLASS_BOP

			'' relational operator?
			select case as const( n->op.op )
			case AST_OP_EQ to AST_OP_LE

				'' Not possible if dtors have to be called,
				'' since they must be emitted in between the
				'' expression and the branch...
				assert( call_dtors = FALSE )

				'' Directly update this BOP to do the branch itself
				n->op.ex = label
				if( is_inverse = FALSE ) then
					'' floating point? let the backend optimize the inverse
					'' operation.  We can't simply swap for an inverse-op here
					'' because of the expected handling of NaN's.
					''   The comparison needs to occur first
					''   Then apply logical not to do the inverse
					'' To handle in AST we probably would need to implement
					'' AST_OP_BOOLNOT for all backends or add inverse versions
					'' of the relational ops - AST_OP_NEQ, NNE, NGT, etc)
					'' if '-fpmode fast', then disregard

					if( (typeGetClass( astGetDataType( expr->l )) = FB_DATACLASS_FPOINT) and _
					    (env.clopt.fpmode = FB_FPMODE_PRECISE) ) then
						n->op.options xor= AST_OPOPT_DOINVERSE
					else
						n->op.op = astGetInverseLogOp( n->op.op )
					end if
				end if

			'' BOP that sets x86 flags?
			case AST_OP_ADD, AST_OP_SUB, AST_OP_SHL, AST_OP_SHR, _
			     AST_OP_AND, AST_OP_OR, AST_OP_XOR, AST_OP_IMP
			     ''AST_OP_EQV -- NOT doesn't set any flags, so EQV can't be optimized (x86 assumption)

				'' Can't optimize if dtors have be called, they'd trash the flags
				assert( call_dtors = FALSE )

				dim as integer doopt = any

				if( typeGetClass( dtype ) = FB_DATACLASS_INTEGER ) then
					doopt = irGetOption( IR_OPT_CPUBOPFLAGS )
					if( doopt ) then
						select case as const typeGetDtAndPtrOnly( dtype )
						case FB_DATATYPE_LONGINT, FB_DATATYPE_ULONGINT
							'' can't be done with longints either, as flag is set twice
							doopt = irGetOption( IR_OPT_64BITCPUREGS )
						end select
					end if
				else
					doopt = irGetOption( IR_OPT_FPUBOPFLAGS )
				end if

				if( doopt ) then
					'' Check against zero (= FALSE), relying on the flags set by the BOP;
					'' so it must not be removed by later astAdd() optimizations.
					n = astNewBRANCH( iif( is_inverse, AST_OP_JNE, AST_OP_JEQ ), label, n )
				else
					n = NULL
				end if

			case else
				n = NULL
			end select

		case else
			n = NULL
		end select

		'' An optimization was done?
		if( n ) then
			'' Update the parent LINK node, if any
			if( parentlink ) then
				select case parentlink->link.ret
				case AST_LINK_RETURN_LEFT
					parentlink->l = n
				case AST_LINK_RETURN_RIGHT
					parentlink->r = n
				case else
					expr = n
				end select
			else
				'' Otherwise the whole expression was replaced
				expr = n
			end if

			return expr
		end if
	else
		n = NULL
	end if

	'' No optimization could be done, check expression against zero

	'' Remap zstring/wstring types, we don't want the temp var to be a
	'' string, or the comparison against zero to be a string comparison...
	select case typeGetDtAndPtrOnly( dtype )
	case FB_DATATYPE_CHAR, FB_DATATYPE_WCHAR
		'' don't use typeRemap(), we are preserving const
		dtype = typeJoin( dtype, symbGetDatatypeInfo(typeGetDtAndPtrOnly( dtype )).remaptype )
	end select

	if( call_dtors ) then
		'' 1. assign the condition to a temp var
		temp = symbAddTempVar( dtype, expr->subtype )
		n = astBuildVarAssign( temp, expr, AST_OPOPT_ISINI )

		'' 2. call dtors
		if( semantic_source_range <> NULL ) then
			fbSemanticModelAssociateTemporaryDestructorsForRange( _
				semantic_dtor_generation, semantic_source_range )
		end if
		n = astNewLINK( n, astDtorListFlush( ), AST_LINK_RETURN_NONE )

		'' 3. branch if tempvar = zero
		expr = astNewVAR( temp )
	end if

	'' In precise floating-point mode, branch on an explicit boolean conversion.
	hPrepareFloatBranchExpr( expr, dtype )

	'' Check expression against zero (= FALSE)
	n = astNewLINK( n, _
	    astNewBOP( iif( is_inverse, AST_OP_NE, AST_OP_EQ ), _
	        expr, astNewCONSTz( dtype, expr->subtype ), _
	        label, AST_OPOPT_NONE ), AST_LINK_RETURN_NONE )

	return n
end function

'':::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::
'' temp destructors handling
'':::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::

private function hHasDtor( byval sym as FBSYMBOL ptr ) as integer
	if( sym = NULL ) then return FALSE
	assert( symbIsVar( sym ) )
	assert( symbIsRef( sym ) = FALSE )

	'' Everything with a destructor (classes)
	if( symbHasDtor( sym ) ) then return TRUE

	'' But also dynamic [w]strings
	select case( symbGetType( sym ) )
	case FB_DATATYPE_STRING, FB_DATATYPE_USTRING
		return TRUE

	case typeAddrOf( FB_DATATYPE_WCHAR )
		if( symbGetIsTemporary( sym ) ) then
			return TRUE
		end if

	end select
	return FALSE
end function

#if __FB_DEBUG__
sub astDtorListDump( )
	dim as AST_DTORLIST_ITEM ptr i = any

	print "-------------- dtorlist: ------------------"
	i = listGetTail( @ast.dtorlist )
	while( i )
		if( i->cookie = -1 ) then
			print "    "; "*deleted*"; " cookie: ";i->cookie;" refcount: ";i->refcount
		else
			print "    ";symbDumpToStr( i->sym );" cookie: ";i->cookie;" refcount: ";i->refcount;" has dtor? ";hHasDtor( i->sym )
		end if
		i = listGetPrev( i )
	wend
end sub
#endif

sub astDtorListAdd( byval sym as FBSYMBOL ptr )
	if( sym = NULL ) then exit sub
	dim as AST_DTORLIST_ITEM ptr n = any

	if( hHasDtor( sym ) = FALSE ) then
		exit sub
	end if

	n = listNewNode( @ast.dtorlist )
	n->sym = sym
	ast.dtorlistgeneration += 1
	n->semantic_generation = ast.dtorlistgeneration
	n->semantic_dependency = sym->semantic_dtor_dependency
	n->semantic_start_line = sym->semantic_dtor_start_line
	n->semantic_start_column = sym->semantic_dtor_start_column
	n->semantic_end_line = sym->semantic_dtor_end_line
	n->semantic_end_column = sym->semantic_dtor_end_column

	with( ast.dtorlistscopes )
		'' If inside a dtorlist scope, mark the new entry
		'' with the scope's cookie
		if( .count > 0 ) then
			n->cookie = .cookies[.count-1]
		else
			n->cookie = 0
		end if
	end with

	n->refcount = 0
	fbSemanticModelTemporaryAdd(n)
end sub

sub astDtorListAddRef( byval sym as FBSYMBOL ptr )
	dim as AST_DTORLIST_ITEM ptr i = any

	if( hHasDtor( sym ) = FALSE ) then
		exit sub
	end if

	'' Find the entry for this symbol (if any still exists)
	'' and increase its refcount
	i = listGetTail( @ast.dtorlist )
	while( i )
		if( i->sym = sym ) then
			i->refcount += 1
			fbSemanticModelTemporaryReference(i, TRUE)
			exit while
		end if

		i = listGetPrev( i )
	wend
end sub

sub astDtorListRemoveRef( byval sym as FBSYMBOL ptr )
	dim as AST_DTORLIST_ITEM ptr i = any

	if( hHasDtor( sym ) = FALSE ) then
		exit sub
	end if

	'' Find the entry for this symbol (if any still exists)
	'' and decrease its refcount
	i = listGetTail( @ast.dtorlist )
	while( i )
		if( i->sym = sym ) then
			assert( i->refcount > 0 )
			i->refcount -= 1
			fbSemanticModelTemporaryReference(i, FALSE)

			if( i->refcount <= 0 ) then
				fbSemanticModelTemporaryRemove(i, "reference-release")
				listDelNode( @ast.dtorlist, i )
			end if

			exit while
		end if

		i = listGetPrev( i )
	wend
end sub

function astDtorListFlush( byval cookie as integer, byval semantic_identity as longint ptr ) as ASTNODE ptr
	dim as AST_DTORLIST_ITEM ptr n = any, p = any
	dim as ASTNODE ptr t = any
	dim as longint semantic_flush = fbSemanticModelTemporaryFlushBegin(cookie)
	dim as integer semantic_actions = 0, semantic_removed = 0
	if( semantic_identity <> NULL ) then *semantic_identity = semantic_flush

	'' call the dtors in the reverse order
	t = NULL
	n = listGetTail( @ast.dtorlist )
	while( n )
		p = listGetPrev( n )

		'' astDtorListFlush(0) shouldn't be called without a cookie
		'' while there still are entries registered with cookies.
		'' Any scopes should have either called:
		''    - astDtorListScopeDelete(cookie) to delete the dtors
		''    - astDtorListUnscope(cookie) to move the dtors to after the
		''      expression
		'' Or if a cookie was given (>0) then only flush dtors for
		'' the cookie number given

		assert( iif( cookie = 0, (n->cookie = 0) or (n->cookie = -1), TRUE ) )

		'' Only flush dtors for the given cookie number
		if( n->cookie = cookie ) then
			dim as ASTNODE ptr dtorcall = astBuildVarDtorCall( n->sym )
			fbSemanticModelTemporaryFlushAction(semantic_flush, n, dtorcall)
			semantic_actions += 1
			if( n->semantic_dependency >= 0 ) then
				dim as FBSYMBOL ptr subtype = symbGetSubtype( n->sym )
				dim as FBSYMBOL ptr dtor = NULL
				if( subtype <> NULL ) then
					if( symbIsStruct( subtype ) ) then
						dtor = symbGetCompDtor1( subtype )
					end if
				end if
				if( (dtorcall <> NULL) andAlso (dtor <> NULL) ) then
					fbSemanticModelExportTemporaryDestructor( _
						subtype, dtor, n->semantic_dependency, _
						n->semantic_start_line, n->semantic_start_column, _
						n->semantic_end_line, n->semantic_end_column )
				end if
			end if
			t = astNewLINK( t, dtorcall, AST_LINK_RETURN_NONE )
			fbSemanticModelTemporaryRemove(n, "flush")
			semantic_removed += 1
			listDelNode( @ast.dtorlist, n )

		'' or delete the cookie was marked for delete
		elseif( n->cookie = -1 ) then
			fbSemanticModelTemporaryRemove(n, "discard")
			semantic_removed += 1
			listDelNode( @ast.dtorlist, n )
		end if

		n = p
	wend

	if( cookie = 0 ) then
		ast.dtorlistcookies = 0  '' Can aswell be reset
	end if
	fbSemanticModelTemporaryFlushEnd(semantic_flush, cookie, semantic_actions, semantic_removed)

	function = t
end function

sub astDtorListDel( byval sym as FBSYMBOL ptr )
	dim as AST_DTORLIST_ITEM ptr n = any

	if( hHasDtor( sym ) = FALSE ) then
		exit sub
	end if

	n = listGetTail( @ast.dtorlist )
	while( n )
		if( n->sym = sym ) then
			fbSemanticModelTemporaryRemove(n, "explicit-delete")
			listDelNode( @ast.dtorlist, n )
			exit while
		end if
		n = listGetPrev( n )
	wend
end sub

'' Opens a new dtorlist "scope", the newly allocated cookie number will be used
'' to mark all dtorlist entries added by astDtorListAdd()'s while in this scope.
'' If a "cookie" is given then that will be used to mark new entries, instead of
'' allocating a new cookie.
sub astDtorListScopeBegin( byval cookie as integer )
	dim as integer semantic_allocated = (cookie = 0)
	if( cookie = 0 ) then
		'' Allocate new cookie
		ast.dtorlistcookies += 1
		cookie = ast.dtorlistcookies
	end if

	'' Add new scope with that cookie
	with( ast.dtorlistscopes )
		'' No more room? Enlarge the array
		if( .count = .room ) then
			const SCOPE_GROWTH = 8
			.room += SCOPE_GROWTH
			.cookies = xreallocate( .cookies, sizeof( *.cookies ) * .room )
		end if
		.cookies[.count] = cookie
		.count += 1
	end with
	fbSemanticModelTemporaryScopeBegin(cookie, semantic_allocated, ast.dtorlistscopes.count)
end sub

'' Closes the scope and returns its cookie number so it can be passed through
'' to the following astNewIIF()
function astDtorListScopeEnd( ) as integer
	'' Pop entry from the scopes stack
	with( ast.dtorlistscopes )
		assert( .count > 0 )
		function = .cookies[.count-1]
		.count -= 1
		fbSemanticModelTemporaryScopeEnd(.cookies[.count], .count)
	end with
end function

'' Remove cookie markers from the dtor list entries for the given scope,
'' indicating that they should be handled by the next toplevel
'' astDtorListFlush(0).
''
'' if cookie = 0 then emit the dtor at the next astDtorListFlush(0)
''    This is useful if an expression was at first parsed with a,
''    dtor list scope, but then it turns out that it's needed but
''    only after the expression is fully composed.
''
'' if cookie = -1 then delete the dtor at next astDtorListFlush(0)
''    This is useful if an expression was at first parsed with a,
''    dtor list scope, but then it turns out that it's not needed,
''    and can be undone using this function
''
private sub hastDtorListRescope( byval cookie as integer, byval newcookie as integer )
	dim as AST_DTORLIST_ITEM ptr i = any
	i = listGetTail( @ast.dtorlist )
	while( i )
		if( i->cookie = cookie ) then
			fbSemanticModelTemporaryRescope(i, newcookie)
			i->cookie = newcookie
		end if
		i = listGetPrev( i )
	wend
end sub

sub astDtorListUnscope( byval cookie as integer )
	'' Unscope dtors and emit after the expression
	hastDtorListRescope( cookie, 0 )
end sub

sub astDtorListScopeDelete( byval cookie as integer )
	'' Delete dtors
	'' use a cookie of '-1' to indicate delete
	hastDtorListRescope( cookie, -1 )
end sub

'':::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::
'' hacks
'':::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::

'':::::
sub astSetType _
	( _
		byval n as ASTNODE ptr, _
		byval dtype as integer, _
		byval subtype as FBSYMBOL ptr _
	)

	if( n = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

#if __FB_DEBUG__
	if( astIsTYPEINI( n ) ) then
		'' TYPEINI types shouldn't be changed by optimizations,
		'' it would cause astTypeIniUpdate() to use the wrong type
		'' for the temp var.
		'' (astSetType() can still be called, e.g. from astNewDEREF(),
		'' just the type shouldn't be changed)
		assert( typeGetDtAndPtrOnly( n->dtype ) = typeGetDtAndPtrOnly( dtype ) )
		assert( n->subtype = subtype )
	end if
#endif

	astGetFullType( n ) = dtype
	n->subtype = subtype

	select case n->class
	case AST_NODECLASS_LINK
		select case n->link.ret
		case AST_LINK_RETURN_LEFT
			astSetType( n->l, dtype, subtype )
		case AST_LINK_RETURN_RIGHT
			astSetType( n->r, dtype, subtype )
		case else
			exit select
		end select

	case AST_NODECLASS_FIELD
		astSetType( n->l, dtype, subtype )

	case AST_NODECLASS_CALLCTOR
		'' Propagate type change up to the temp VAR access, since that's
		'' what will be returned by astLoadCALLCTOR().
		astSetType( n->r, dtype, subtype )

		'' This happens with field accesses on a CALLCTOR expression
		'' such as (UDT( )).field. The access to offset 0 of the temp
		'' UDT var is optimized out, causing the CALLCTOR expression to
		'' be changed over to the field's dtype for a "direct" access.

	case AST_NODECLASS_IIF
		astSetType( n->l, dtype, subtype )

	case else
		'' Scalar and leaf nodes need only the type update above.
		exit select

	end select

end sub

function astSizeOf( byval n as ASTNODE ptr, byref is_fixlenstr as integer ) as longint
	is_fixlenstr = FALSE
	if( n = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return 0
	end if

	'' If it's a STRING * N, we must get the real length from the
	'' associated symbol, since the N isn't encoded in the dtype/subtype.
	select case( typeGetDtAndPtrOnly( n->dtype ) )
	case FB_DATATYPE_CHAR, FB_DATATYPE_WCHAR, FB_DATATYPE_FIXSTR
		if( n->sym ) then
			is_fixlenstr = TRUE
			return symbGetSizeOf( n->sym )
		end if
	end select
	return symbCalcLen( n->dtype, n->subtype )
end function

private function hSymbIsOnLocalStack( byval sym as FBSYMBOL ptr ) as integer
	if( sym = NULL ) then return FALSE
	return symbIsLocal( sym ) andalso (symbIsStatic( sym ) = FALSE)
end function

function astIsAccessToLocal( byval expr as ASTNODE ptr ) as integer
	if( expr = NULL ) then return FALSE

	select case astGetClass( expr )
	case AST_NODECLASS_VAR
		'' BYREF accesses have a DEREF at the top instead.
		return hSymbIsOnLocalStack( expr->sym )

	case AST_NODECLASS_IDX
		'' BYDESC parameters refer to caller-owned storage.
		if( expr->sym = NULL ) then return FALSE
		if( symbIsParamVarBydesc( expr->sym ) ) then return FALSE
		return hSymbIsOnLocalStack( expr->sym )

	case AST_NODECLASS_CALL
		'' Results live in registers or in a local temporary. A function
		'' returning BYREF has a DEREF above the CALL.
		return TRUE

	case AST_NODECLASS_FIELD
		dim as ASTNODE ptr base_expr = expr->l
		if( base_expr = NULL ) then return FALSE
		if( astIsDEREF( base_expr ) = FALSE ) then return astIsAccessToLocal( base_expr )

		'' Follow DEREF(ADD(ADDROF(base), offset)) back to its storage.
		'' A constant address has no child under the DEREF.
		dim as ASTNODE ptr offset_expr = base_expr->l
		if( offset_expr = NULL ) then return FALSE
		if( astIsBOP( offset_expr, AST_OP_ADD ) = FALSE ) then return FALSE
		dim as ASTNODE ptr address = offset_expr->l
		if( address = NULL ) then return FALSE
		if( astGetClass( address ) <> AST_NODECLASS_ADDROF ) then return FALSE
		return astIsAccessToLocal( address->l )

	case else
		return FALSE
	end select
end function

function astIsRelationalBop( byval n as ASTNODE ptr ) as integer
	if( n = NULL ) then return FALSE
	if( n->class = AST_NODECLASS_BOP ) then
		return astOpIsRelational( n->op.op )
	end if
	return FALSE
end function

'' end of ast/ast-misc.bas
