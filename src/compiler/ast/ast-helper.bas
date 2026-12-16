'' Project: FreeBASIC compiler - typed syntax tree core
'' -----------------------------------------
''
'' File: ast/ast-helper.bas
''
'' Purpose:
''
''     Build shared AST operations for variables, calls, constructors, and loops.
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

'' AST misc helpers/builders
''
'' chng: sep/2006 written [v1ctor]


#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "backend/ir.bi"
#include once "ast/ast.bi"
#include once "lexer/lex.bi"
#include once "runtime/rtl.bi"
#include once "tooling/semantic-expressions.bi"
#include once "tooling/semantic-object-operations.bi"

''
'' vars
''

function astBuildVarAssign _
	( _
		byval lhs as FBSYMBOL ptr, _
		byval rhs as integer, _
		byval options as integer _
	) as ASTNODE ptr

	function = astNewASSIGN( astNewVAR( lhs ), astNewCONSTi( rhs ), options )

end function

function astBuildVarAssign _
	( _
		byval lhs as FBSYMBOL ptr, _
		byval rhs as ASTNODE ptr, _
		byval options as integer _
	) as ASTNODE ptr

	function = astNewASSIGN( astNewVAR( lhs ), rhs, options )

end function

function astBuildFakeWstringAccess( byval sym as FBSYMBOL ptr ) as ASTNODE ptr
	assert( symbGetIsTemporary( sym ) )
	function = astNewDEREF( astNewVAR( sym ) )
end function

function astBuildFakeWstringAssign _
	( _
		byval sym as FBSYMBOL ptr, _
		byval expr as ASTNODE ptr, _
		byval options as integer _
	) as ASTNODE ptr

	dim as ASTNODE ptr t = any

	assert( symbGetIsTemporary( sym ) )
	t = NULL

	'' side-effect?
	if( astHasSideFx( expr ) ) then
		t = astNewLINK( t, astRemSideFx( expr ), AST_LINK_RETURN_RIGHT )
	end if

	assert( astGetDataType( expr ) = FB_DATATYPE_WCHAR )

	'' wcharptr = WstrAlloc( WstrLen( expr ) )
	t = astNewLINK( t, _
	                astBuildVarAssign( sym, rtlWstrAlloc( rtlWstrLen( astCloneTree( expr ) ) ), options ), _
	                AST_LINK_RETURN_NONE )

	'' *wcharptr = expr
	t = astNewLINK( t, _
	                astNewASSIGN( astBuildFakeWstringAccess( sym ), expr, options ), _
	                AST_LINK_RETURN_RIGHT )

	function = t
end function

'':::::
function astBuildVarInc _
	( _
		byval lhs as FBSYMBOL ptr, _
		byval rhs as integer _
	) as ASTNODE ptr

	dim as AST_OPOPT options = any
	dim as AST_OP op = any

	if( lhs = NULL ) then return NULL

	options = AST_OPOPT_DEFAULT
	if( typeIsPtr( symbGetType( lhs ) ) ) then
		options or= AST_OPOPT_LPTRARITH
	end if

	if( rhs > 0 ) then
		op = AST_OP_ADD_SELF
	else
		op = AST_OP_SUB_SELF
		rhs = -rhs
	end if

	return astNewSelfBOP( op, astNewVAR( lhs ), _
	                          astNewCONSTi( rhs ), NULL, options )

end function

function astBuildVarDeref( byval sym as FBSYMBOL ptr ) as ASTNODE ptr
	function = astNewDEREF( astNewVAR( sym ) )
end function

function astBuildVarAddrof( byval sym as FBSYMBOL ptr ) as ASTNODE ptr
	function = astNewADDROF( astNewVAR( sym ) )
end function

function astTypeIsIncompleteValue( byval dtype as integer ) as integer
	function = (typeGetPtrCnt( dtype ) = 0) and _
	           (typeGet( dtype ) = FB_DATATYPE_FWDREF)
end function

private function hNativeInt128Arg( byval call_node as ASTNODE ptr, byval expr as ASTNODE ptr ) as integer
	if( call_node = NULL ) then
		if( expr <> NULL ) then astDelTREE( expr )
		return FALSE
	end if

	'' NULL tells astNewARG() to synthesize an omitted argument, but all these
	'' runtime helper parameters are required and must have an expression tree.
	if( expr = NULL ) then
		astDelTREE( call_node )
		return FALSE
	end if

	if( astNewARG( call_node, expr ) = NULL ) then
		astDelTREE( call_node )
		return FALSE
	end if
	return TRUE
end function

function astUsesInt128Helpers( ) as integer
	const C_BACKEND_INT128_FALLBACK_BITS = 32

	select case( env.clopt.backend )
	case FB_BACKEND_GAS, FB_BACKEND_GAS64
		return TRUE
	case FB_BACKEND_GCC, FB_BACKEND_CLANG
		'' Keep 32-bit C targets independent of compiler-specific __int128 support.
		return (fbGetBits( ) = C_BACKEND_INT128_FALLBACK_BITS)
	case FB_BACKEND_LLVM
		'' LLVM handles regular INTEGER128 arithmetic directly; operations that
		'' need checked helpers request them at their call sites.
		return FALSE
	case FB_BACKENDS
		'' FB_BACKENDS is the backend count sentinel, not a code generator.
		return FALSE
	case else
		return FALSE
	end select
end function

function astBuildNativeInt128Address( byval expr as ASTNODE ptr ) as ASTNODE ptr
	dim as integer has_byval_result = FALSE
	if( expr = NULL ) then return NULL
	while( (expr->class = AST_NODECLASS_CONV) andalso _
	       (expr->cast.doconv = FALSE) andalso (expr->cast.convconst = FALSE) )
		expr = astRemoveNoConvCAST( expr )
	wend
	if( astIsCALL( expr ) andalso typeIsInteger128Scalar( expr->dtype ) andalso _
	    symbProcReturnsOnStack( expr->sym ) ) then
		'' Stack-returned values already have addressable caller storage.
		return astNewLINK( expr, astNewADDROF( astNewVAR( expr->call.tmpres ) ), _
		                   AST_LINK_RETURN_RIGHT )
	end if
	if( astIsCALL( expr ) andalso typeIsInteger128Scalar( expr->dtype ) ) then
		if( env.clopt.backend = FB_BACKEND_GAS64 ) then
			has_byval_result = (env.target.options and FB_TARGETOPT_GAS64_SYSV_ABI) <> 0
		elseif( (env.clopt.backend = FB_BACKEND_GCC) orElse _
		        (env.clopt.backend = FB_BACKEND_CLANG) ) then
			has_byval_result = TRUE
		elseif( env.clopt.backend = FB_BACKEND_LLVM ) then
			has_byval_result = TRUE
		end if
	end if

	if( astCanTakeAddrOf( expr ) ) then
		return astNewADDROF( expr )
	end if
	if( has_byval_result ) then
		dim as FBSYMBOL ptr temp = symbAddTempVar( expr->dtype, expr->subtype )
		dim as ASTNODE ptr assignment = astNewASSIGN( astNewVAR( temp ), expr, AST_OPOPT_ISINI )
		if( assignment = NULL ) then return NULL
		return astNewLINK( assignment, astNewADDROF( astNewVAR( temp ) ), _
		                   AST_LINK_RETURN_RIGHT )
	end if

	'' A constant must live in addressable storage before the helper can read it.
	if( astIsCONST( expr ) ) then
		dim as integer temp_dtype = iif( typeIsSigned( expr->dtype ), _
			FB_DATATYPE_INTEGER128, FB_DATATYPE_UINTEGER128 )
		dim as FBSYMBOL ptr temp = symbAddTempVar( temp_dtype )
		dim as ASTNODE ptr call_node = astNewCALL( rtlProcLookup( @FB_RTL_INT128FROMU64, FB_RTL_IDX_INT128FROMU64 ) )
		dim as longint value = astConstGetAsInt64( expr )
		dim as longint sign_extend = iif( typeIsSigned( expr->dtype ) andalso (value < 0), 1, 0 )
		if( hNativeInt128Arg( call_node, astNewADDROF( astNewVAR( temp ) ) ) = FALSE ) then return NULL
		if( hNativeInt128Arg( call_node, astNewCONSTi( value, FB_DATATYPE_ULONGINT ) ) = FALSE ) then return NULL
		if( hNativeInt128Arg( call_node, astNewCONSTi( sign_extend, FB_DATATYPE_LONG ) ) = FALSE ) then return NULL
		return call_node
	end if

	errReport( FB_ERRMSG_INTEGER128UNSUPPORTED )
	return NULL
end function

function astBuildNativeInt128FromInteger( byval expr as ASTNODE ptr, byval dtype as integer ) as ASTNODE ptr
	if( expr = NULL ) then return NULL

	dim as FBSYMBOL ptr temp = symbAddTempVar( dtype )
	dim as ASTNODE ptr call_node = astNewCALL( rtlProcLookup( @FB_RTL_INT128FROMU64, FB_RTL_IDX_INT128FROMU64 ) )
	dim as integer sign_extend = iif( typeIsSigned( astGetFullType( expr ) ), 1, 0 )
	var value = astNewCONV( FB_DATATYPE_ULONGINT, NULL, astCloneTree( expr ), AST_CONVOPT_SEMANTIC_TRANSPORT )
	if( value = NULL ) then
		astDelTREE( call_node )
		return NULL
	end if
	if( hNativeInt128Arg( call_node, astNewADDROF( astNewVAR( temp ) ) ) = FALSE ) then return NULL
	if( hNativeInt128Arg( call_node, value ) = FALSE ) then return NULL
	if( hNativeInt128Arg( call_node, astNewCONSTi( sign_extend, FB_DATATYPE_LONG ) ) = FALSE ) then return NULL
	return astNewDEREF( call_node, dtype, NULL, 0 )
end function

function astBuildNativeInt128FromFloat( byval expr as ASTNODE ptr, byval dtype as integer ) as ASTNODE ptr
	if( expr = NULL ) then return NULL

	dim as FBSYMBOL ptr temp = symbAddTempVar( dtype )
	dim as ASTNODE ptr call_node
	if( env.clopt.backend = FB_BACKEND_LLVM ) then
		call_node = astNewCALL( rtlProcLookup( @FB_RTL_INT128FROMDOUBLENATIVE, FB_RTL_IDX_INT128FROMDOUBLENATIVE ) )
	else
		call_node = astNewCALL( rtlProcLookup( @FB_RTL_INT128FROMDOUBLE, FB_RTL_IDX_INT128FROMDOUBLE ) )
	end if
	var value = astNewCONV( FB_DATATYPE_DOUBLE, NULL, expr )
	if( value = NULL ) then
		astDelTREE( call_node )
		return NULL
	end if
	if( hNativeInt128Arg( call_node, astNewADDROF( astNewVAR( temp ) ) ) = FALSE ) then return NULL
	if( hNativeInt128Arg( call_node, value ) = FALSE ) then return NULL
	if( hNativeInt128Arg( call_node, astNewCONSTi( typeIsSigned( dtype ), FB_DATATYPE_LONG ) ) = FALSE ) then return NULL
	return astNewDEREF( call_node, dtype, NULL, 0 )
end function

function astBuildNativeInt128ToInteger( byval expr as ASTNODE ptr, byval dtype as integer ) as ASTNODE ptr
	dim as ASTNODE ptr source_address = astBuildNativeInt128Address( expr )
	if( source_address = NULL ) then return NULL

	if( typeGet( dtype ) = FB_DATATYPE_BOOLEAN ) then
		dim as ASTNODE ptr call_node = astNewCALL( rtlProcLookup( @FB_RTL_INT128TOBOOL, FB_RTL_IDX_INT128TOBOOL ) )
		if( hNativeInt128Arg( call_node, source_address ) = FALSE ) then return NULL
		return astNewCONV( dtype, NULL, call_node )
	else
		dim as ASTNODE ptr call_node = astNewCALL( rtlProcLookup( @FB_RTL_INT128TOU64, FB_RTL_IDX_INT128TOU64 ) )
		if( hNativeInt128Arg( call_node, source_address ) = FALSE ) then return NULL
		return astNewCONV( dtype, NULL, call_node )
	end if
end function

function astBuildNativeInt128ToFloat( byval expr as ASTNODE ptr, byval dtype as integer ) as ASTNODE ptr
	if( expr = NULL ) then return NULL

	dim as integer is_signed = typeIsSigned( astGetFullType( expr ) )
	dim as ASTNODE ptr source_address = astBuildNativeInt128Address( expr )
	if( source_address = NULL ) then return NULL
	dim as ASTNODE ptr call_node
	if( env.clopt.backend = FB_BACKEND_LLVM ) then
		call_node = astNewCALL( rtlProcLookup( @FB_RTL_INT128TODOUBLENATIVE, FB_RTL_IDX_INT128TODOUBLENATIVE ) )
	else
		call_node = astNewCALL( rtlProcLookup( @FB_RTL_INT128TODOUBLE, FB_RTL_IDX_INT128TODOUBLE ) )
	end if
	if( hNativeInt128Arg( call_node, source_address ) = FALSE ) then return NULL
	if( hNativeInt128Arg( call_node, astNewCONSTi( is_signed, FB_DATATYPE_LONG ) ) = FALSE ) then return NULL
	return astNewCONV( dtype, NULL, call_node )
end function

function astBuildNativeInt128Copy( byval lhs as ASTNODE ptr, byval rhs as ASTNODE ptr ) as ASTNODE ptr
	if( (lhs = NULL) orElse (rhs = NULL) ) then
		astDelTREE( lhs )
		astDelTREE( rhs )
		return NULL
	end if

	dim as integer dtype = astGetFullType( lhs )
	dim as FBSYMBOL ptr subtype = lhs->subtype
	dim as ASTNODE ptr destination_address = astNewADDROF( lhs )
	dim as ASTNODE ptr source_address = astBuildNativeInt128Address( rhs )
	if( (destination_address = NULL) orElse (source_address = NULL) ) then
		astDelTREE( destination_address )
		astDelTREE( source_address )
		return NULL
	end if
	dim as ASTNODE ptr call_node = astNewCALL( rtlProcLookup( @FB_RTL_INT128COPY, FB_RTL_IDX_INT128COPY ) )
	if( hNativeInt128Arg( call_node, destination_address ) = FALSE ) then return NULL
	if( hNativeInt128Arg( call_node, source_address ) = FALSE ) then return NULL
	return astNewDEREF( call_node, dtype, subtype, 0 )
end function

function astBuildNativeInt128Bop _
	( _
		byval op as integer, _
		byval lhs as ASTNODE ptr, _
		byval rhs as ASTNODE ptr, _
		byval result_dtype as integer, _
		byval operand_dtype as integer, _
		byval branch_label as FBSYMBOL ptr, _
		byval options as AST_OPOPT _
	) as ASTNODE ptr
	dim as integer operation = 0
	select case op
	case AST_OP_ADD : operation = FB_INT128_BOP_ADD
	case AST_OP_SUB : operation = FB_INT128_BOP_SUB
	case AST_OP_MUL : operation = FB_INT128_BOP_MUL
	case AST_OP_INTDIV : operation = FB_INT128_BOP_INTDIV
	case AST_OP_MOD : operation = FB_INT128_BOP_MOD
	case AST_OP_SHL : operation = FB_INT128_BOP_SHL
	case AST_OP_SHR : operation = FB_INT128_BOP_SHR
	case AST_OP_AND : operation = FB_INT128_BOP_AND
	case AST_OP_OR : operation = FB_INT128_BOP_OR
	case AST_OP_XOR : operation = FB_INT128_BOP_XOR
	case AST_OP_EQV : operation = FB_INT128_BOP_EQV
	case AST_OP_IMP : operation = FB_INT128_BOP_IMP
	case AST_OP_EQ : operation = FB_INT128_BOP_EQ
	case AST_OP_NE : operation = FB_INT128_BOP_NE
	case AST_OP_GT : operation = FB_INT128_BOP_GT
	case AST_OP_LT : operation = FB_INT128_BOP_LT
	case AST_OP_LE : operation = FB_INT128_BOP_LE
	case AST_OP_GE : operation = FB_INT128_BOP_GE
	end select
	if( operation = 0 ) then
		errReport( FB_ERRMSG_INTEGER128UNSUPPORTED )
		astDelTREE( lhs )
		astDelTREE( rhs )
		return astNewCONSTi( 0, result_dtype )
	end if
	if( (lhs = NULL) orElse (rhs = NULL) ) then
		astDelTREE( lhs )
		astDelTREE( rhs )
		return NULL
	end if

	dim as FBSYMBOL ptr result = symbAddTempVar( result_dtype )
	dim as ASTNODE ptr left_address = astBuildNativeInt128Address( lhs )
	if( left_address = NULL ) then
		astDelTREE( rhs )
		return NULL
	end if
	dim as ASTNODE ptr right_address = NULL
	dim as ASTNODE ptr shift_count = astNewCONSTi( 0, FB_DATATYPE_ULONGINT )
	if( (op = AST_OP_SHL) orElse (op = AST_OP_SHR) ) then
		right_address = astNewCONSTi( 0, typeAddrOf( FB_DATATYPE_VOID ) )
		if( astIsCONST( rhs ) ) then
			shift_count = astNewCONSTi( astConstGetAsInt64( rhs ), FB_DATATYPE_ULONGINT )
		else
			shift_count = astNewCONV( FB_DATATYPE_ULONGINT, NULL, rhs, AST_CONVOPT_SEMANTIC_TRANSPORT )
		end if
		if( shift_count = NULL ) then
			astDelTREE( left_address )
			return NULL
		end if
		astDelTREE( rhs )
	else
		right_address = astBuildNativeInt128Address( rhs )
		if( right_address = NULL ) then
			astDelTREE( left_address )
			return NULL
		end if
	end if

	dim as ASTNODE ptr call_node = astNewCALL( rtlProcLookup( @FB_RTL_INT128BOP, FB_RTL_IDX_INT128BOP ) )
	if( hNativeInt128Arg( call_node, astNewADDROF( astNewVAR( result ) ) ) = FALSE ) then return NULL
	if( hNativeInt128Arg( call_node, left_address ) = FALSE ) then return NULL
	if( hNativeInt128Arg( call_node, right_address ) = FALSE ) then return NULL
	if( hNativeInt128Arg( call_node, astNewCONSTi( operation, FB_DATATYPE_LONG ) ) = FALSE ) then return NULL
	if( hNativeInt128Arg( call_node, astNewCONSTi( typeIsSigned( operand_dtype ), FB_DATATYPE_LONG ) ) = FALSE ) then return NULL
	if( hNativeInt128Arg( call_node, shift_count ) = FALSE ) then return NULL
	dim as ASTNODE ptr result_expr = astNewDEREF( call_node, result_dtype, NULL, 0 )
	if( branch_label <> NULL ) then
		return astNewBOP( AST_OP_NE, result_expr, astNewCONSTi( 0, result_dtype ), _
		                  branch_label, options )
	end if
	return result_expr
end function

function astBuildNativeInt128Uop _
	( _
		byval op as integer, _
		byval expr as ASTNODE ptr, _
		byval result_dtype as integer, _
		byval is_signed as integer _
	) as ASTNODE ptr
	dim as integer operation = 0
	select case op
	case AST_OP_NEG : operation = FB_INT128_UOP_NEG
	case AST_OP_NOT : operation = FB_INT128_UOP_NOT
	case AST_OP_ABS : operation = FB_INT128_UOP_ABS
	case AST_OP_SGN : operation = FB_INT128_UOP_SGN
	end select
	if( operation = 0 ) then
		errReport( FB_ERRMSG_INTEGER128UNSUPPORTED )
		astDelTREE( expr )
		return astNewCONSTi( 0, result_dtype )
	end if
	if( expr = NULL ) then return NULL

	dim as FBSYMBOL ptr result = symbAddTempVar( result_dtype )
	dim as ASTNODE ptr source_address = astBuildNativeInt128Address( expr )
	if( source_address = NULL ) then return NULL
	dim as ASTNODE ptr call_node = astNewCALL( rtlProcLookup( @FB_RTL_INT128UOP, FB_RTL_IDX_INT128UOP ) )
	if( hNativeInt128Arg( call_node, astNewADDROF( astNewVAR( result ) ) ) = FALSE ) then return NULL
	if( hNativeInt128Arg( call_node, source_address ) = FALSE ) then return NULL
	if( hNativeInt128Arg( call_node, astNewCONSTi( operation, FB_DATATYPE_LONG ) ) = FALSE ) then return NULL
	if( hNativeInt128Arg( call_node, astNewCONSTi( is_signed, FB_DATATYPE_LONG ) ) = FALSE ) then return NULL
	return astNewDEREF( call_node, result_dtype, NULL, 0 )
end function

function astBuildVarDtorCall overload _
	( _
		byval varexpr as ASTNODE ptr _
	) as ASTNODE ptr

	'' Scalars without a destructor need no cleanup tree.
	function = NULL
	'' Construction may have failed before a cleanup expression exists.
	if( varexpr = NULL ) then exit function
	if( typeIsDynamicString( astGetDataType( varexpr ) ) ) then
		function = rtlStrDelete( varexpr )
	elseif( typeHasDtor( varexpr->dtype, varexpr->subtype ) ) then
		function = astBuildDtorCall( varexpr->subtype, varexpr )
	end if

end function

function astBuildVarDtorCall overload _
	( _
		byval s as FBSYMBOL ptr, _
		byval check_access as integer _
	) as ASTNODE ptr

	'' assuming conditions were checked already
	function = NULL
	if( s = NULL ) then exit function

	assert( symbIsRef( s ) = FALSE )

	'' array? dims can be -1 with "DIM foo()" arrays..
	if( symbGetArrayDimensions( s ) <> 0 ) then
		'' destruct and/or free array, if needed
		function = rtlArrayErase( astNewNIDXARRAY( astNewVAR( s ) ), symbIsDynamic( s ), check_access )
	else
		select case symbGetType( s )
		'' dyn string?
		case FB_DATATYPE_STRING, FB_DATATYPE_USTRING
			function = rtlStrDelete( astNewVAR( s ) )

		'' wchar ptr marked as "dynamic wstring"?
		case typeAddrOf( FB_DATATYPE_WCHAR )
			assert( symbGetIsTemporary( s ) ) '' This check should be done in symbGetVarHasDtor() already
			'' It points to a dynamically allocated wchar buffer
			'' that must be deallocated.
			function = rtlStrDelete( astNewVAR( s ) )

		case else
			'' UDT var with dtor?
			if( symbHasDtor( s ) ) then
				if( check_access ) then
					'' Check visibility of the destructor
					if( symbCheckAccess( symbGetCompDtor1( symbGetSubtype( s ) ) ) = FALSE ) then
						errReport( FB_ERRMSG_NOACCESSTODTOR )
					end if
				end if
				function = astBuildDtorCall( symbGetSubtype( s ), astNewVAR( s ) )
			end if
		end select
	end if

end function

'' Build a field access on the target:
''    n = *cptr( dtype ptr, @n + offset )
'' If offset = 0, then it's basically just a type cast.
function astBuildDerefAddrOf overload _
	( _
		byval n as ASTNODE ptr, _
		byval offsetexpr as ASTNODE ptr, _
		byval dtype as integer, _
		byval subtype as FBSYMBOL ptr, _
		byval maybeafield as FBSYMBOL ptr _
	) as ASTNODE ptr

	if( n = NULL ) then
		astDelTREE( offsetexpr )
		return NULL
	end if

	n = astNewADDROF( n )
	if( n = NULL ) then
		astDelTREE( offsetexpr )
		return NULL
	end if

	'' Note: should not do +0 here, because astNewBOP() won't (yet)
	'' remove it immediately. And a +0 BOP between the DEREF/ADDROF prevents
	'' those being folded immediately, which affects other parts in the
	'' compiler that expects VARs and is suddenly seeing DEREF(ADDROF(VAR)),
	'' e.g. DEREF'ed zstring ptrs behave differently than zstring VARs in
	'' many places. This matters only because some astBuildDerefAddrOf()
	'' callers (i.e. astTypeIniFlush()) use it even when assigning to normal
	'' variables, while it should only be used for field accesses...
	if( offsetexpr ) then
		n = astNewBOP( AST_OP_ADD, n, offsetexpr )
		if( n = NULL ) then return NULL
	end if

	'' Don't warn on CONST qualifier changes, astBuildDerefAddrOf() is only
	'' called for internal expressions in:
	''      - astBuildVarField(),
	''      - hShallowCopy()
	''      - hCallCtorList()
	''      - cDynamicArrayIndex()
	''      - cVariableEx()
	''      - hAssignDynamicArray()
	'' Except:
	''      - astTypeIniFlush(), HOWEVER, astNewASSIGN() does it's own
	''        checks and calls astNewCONV()

	n = astNewCONV( typeAddrOf( dtype ), subtype, n, AST_CONVOPT_DONTCHKPTR or AST_CONVOPT_DONTWARNCONST )
	if( n = NULL ) then return NULL
	n = astNewDEREF( n )

	if( maybeafield ) then
		if( symbIsField( maybeafield ) ) then
			n = astNewFIELD( n, maybeafield )
		end if
	end if

	return n
end function

function astBuildDerefAddrOf overload _
	( _
		byval n as ASTNODE ptr, _
		byval offset as longint, _
		byval dtype as integer, _
		byval subtype as FBSYMBOL ptr, _
		byval maybeafield as FBSYMBOL ptr _
	) as ASTNODE ptr

	dim as ASTNODE ptr offsetexpr = any

	if( offset = 0 ) then
		offsetexpr = NULL
	else
		offsetexpr = astNewCONSTi( offset )
	end if

	function = astBuildDerefAddrOf( n, offsetexpr, dtype, subtype, maybeafield )
end function

function astBuildVarField _
	( _
		byval sym as FBSYMBOL ptr, _
		byval fld as FBSYMBOL ptr, _
		byval offset as longint _
	) as ASTNODE ptr

	dim as ASTNODE ptr n = any

	if( sym = NULL ) then return NULL

	'' Do implicit DEREF if it's a byref symbol
	if( symbIsParamVarByRef( sym ) or symbIsImport( sym ) ) then
		n = astNewDEREF( astNewVAR( sym, , typeAddrOf( symbGetFullType( sym ) ), symbGetSubtype( sym ) ) )
	else
		n = astNewVAR( sym )
	end if

	if( fld ) then
		offset += symbGetOfs( fld )
		n = astBuildDerefAddrOf( n, offset, symbGetFullType( fld ), symbGetSubtype( fld ), fld )
	else
		n = astBuildDerefAddrOf( n, offset, symbGetFullType( sym ), symbGetSubtype( sym ), NULL )
	end if

	return n
end function

function astBuildTempVarClear( byval sym as FBSYMBOL ptr ) as ASTNODE ptr
	if( sym = NULL ) then return NULL

	'' Don't need to clear if it's a STATIC, it will be initialized on
	'' startup, and e.g. we should definitely not overwrite a string var
	'' that was already initialized/used (which could happen with a STATIC),
	'' because then we'd leak the string memory if any was allocated.
	if( symbIsStatic( sym ) ) then
		return NULL
	end if

	assert( symbIsShared( sym ) = FALSE )

	'' Usually this will be called on TEMP vars only, except if their
	'' lifetime was extended and the TEMP flag was removed (e.g. done by
	'' WITH compound).

	'' Clear variable's memory
	return astNewMEM( AST_OP_MEMFILL, astNewVAR( sym ), _
	                      astNewCONSTi( symbGetSizeOf( sym ) ) )
end function

''
'' loops
''

'' While Counter:
''
''     CNT = INIVALUE
''     WHILE( CNT )
''        <user code>
''        CNT -= 1
''     WEND

function astBuildWhileCounterBegin _
	( _
		byval tree as ASTNODE ptr, _
		byval cnt as FBSYMBOL ptr, _
		byval label as FBSYMBOL ptr, _
		byval exitlabel as FBSYMBOL ptr, _
		byval initexpr as ASTNODE ptr, _
		byval flush_label as integer _
	) as ASTNODE ptr

	'' counter = initvalue
	tree = astNewLINK( tree, astBuildVarAssign( cnt, initexpr ), AST_LINK_RETURN_NONE )

	'' do
	tree = astNewLINK( tree, astNewLABEL( label, flush_label ), AST_LINK_RETURN_NONE )

	'' if( counter = 0 ) then
	''     goto exitlabel
	'' end if
	tree = astNewLINK( tree, _
		astBuildBranch( _
			astNewBOP( AST_OP_EQ, astNewVAR( cnt ), astNewCONSTi( 0 ) ), _
			exitlabel, TRUE ), AST_LINK_RETURN_NONE )

	function = tree
end function

function astBuildWhileCounterEnd _
	( _
		byval tree as ASTNODE ptr, _
		byval cnt as FBSYMBOL ptr, _
		byval label as FBSYMBOL ptr, _
		byval exitlabel as FBSYMBOL ptr, _
		byval flush_label as integer _
	) as ASTNODE ptr

	'' counter -= 1
	tree = astNewLINK( tree, astBuildVarInc( cnt, -1 ), AST_LINK_RETURN_NONE )

	'' goto label
	tree = astNewLINK( tree, astNewBranch( AST_OP_JMP, label ), AST_LINK_RETURN_NONE )

	'' loop
	tree = astNewLINK( tree, astNewLABEL( exitlabel, flush_label ), AST_LINK_RETURN_NONE )

	function = tree
end function

'' For:
''
''     CNT = INIVALUE
''     DO
''         <user code>
''         CNT += 1
''     LOOP UNTIL CNT=ENDVALUE

function astBuildForBegin _
	( _
		byval tree as ASTNODE ptr, _
		byval cnt as FBSYMBOL ptr, _
		byval label as FBSYMBOL ptr, _
		byval inivalue as integer, _
		byval flush_label as integer _
	) as ASTNODE ptr

	'' cnt = 0
	tree = astNewLINK( tree, astBuildVarAssign( cnt, inivalue ), AST_LINK_RETURN_NONE )

	'' do
	tree = astNewLINK( tree, astNewLABEL( label, flush_label ), AST_LINK_RETURN_NONE )

	function = tree
end function

function astBuildForEnd _
	( _
		byval tree as ASTNODE ptr, _
		byval cnt as FBSYMBOL ptr, _
		byval label as FBSYMBOL ptr, _
		byval endvalue as ASTNODE ptr _
	) as ASTNODE ptr

	'' counter += stepvalue
	tree = astNewLINK( tree, astBuildVarInc( cnt, 1 ), AST_LINK_RETURN_NONE )

	'' if( counter = endvalue ) then
	''     goto label
	'' end if
	tree = astNewLINK( tree, _
		astBuildBranch( _
			astNewBOP( AST_OP_EQ, astNewVAR( cnt ), endvalue ), _
			label, FALSE ), AST_LINK_RETURN_NONE )

	function = tree
end function

''
'' calls
''

function astBuildVtableLookup _
	( _
		byval proc as FBSYMBOL ptr, _
		byref thisexpr as ASTNODE ptr _
	) as ASTNODE ptr

	dim as ASTNODE ptr p = any
	dim as integer vtableindex = any

	if( symbIsVirtual( proc ) ) then
		vtableindex = symbProcGetVtableIndex( proc )
		assert( vtableindex >= VTABLE_HEADER_SLOTS )

		'' calling virtual method
		''    method( this )
		'' becomes
		''    (*(this.vptr[vtableindex]))( this )
		'' i.e. the procptr must be read out from the vtable based on
		'' the vtable index of this method, and then it is called.
		''
		'' The this.vptr points to the 3rd element of the vtable,
		'' but the vtable index actually is absolute, not relative to
		'' the 3rd element, so it actually should be:
		''    (*(this.vptr[vtableindex-2]))( this )
		''
		'' Also, the vptr always is at the top of the object,
		'' so we can just do:
		''    (*((*cptr( any ptr ptr ptr, @this ))[vtableindex-2]))( this )

		'' Get the vtable pointer of type ANY PTR PTR
		const VTABLE_POINTER_DEPTH = 3
		'' Arguments load before the call target. Capture a receiver with
		'' side effects in THIS, then use its reference for the lookup.
		dim as ASTNODE ptr before = NULL
		if( astHasSideFx( thisexpr ) ) then
			before = astMakeRef( thisexpr )
		end if
		p = astCloneTree( thisexpr )
		thisexpr = astNewLINK( before, thisexpr, AST_LINK_RETURN_RIGHT )
		p = astNewADDROF( p )
		p = astNewCONV( typeMultAddrOf( FB_DATATYPE_VOID, VTABLE_POINTER_DEPTH ), NULL, p, AST_CONVOPT_DONTCHKPTR )
		'' Check the receiver before reading its vptr. The abstract slot
		'' check below validates the method address only after that load.
		if( env.clopt.nullptrchk ) then
			p = astBuildPTRCHK( p )
		end if
		p = astNewDEREF( p )

		'' Apply the index
		p = astNewBOP( AST_OP_ADD, p, astNewCONSTi( vtableindex - VTABLE_HEADER_SLOTS ), _
		               NULL, AST_OPOPT_DEFAULT or AST_OPOPT_DOPTRARITH )

		'' Deref to get the procptr stored in that vtable slot
		p = astNewDEREF( p )

		'' Cast to proper procptr type
		'' (this is important for C/LLVM backends, which are pretty strict about types)
		p = astNewCONV( typeAddrOf( FB_DATATYPE_FUNCTION ), symbAddProcPtrFromFunction( proc ), p )

		'' null pointer checking for ABSTRACTs
		'' (in case it wasn't overridden)
		if( env.clopt.nullptrchk ) then
			if( symbIsAbstract( proc ) ) then
				p = astBuildPTRCHK( p )
			end if
		end if
	else
		'' Calling normal non-virtual method, nothing to do
		p = NULL
	end if

	function = p
end function

function astBuildCall _
	( _
		byval proc as FBSYMBOL ptr, _
		byval arg1 as ASTNODE ptr, _
		byval arg2 as ASTNODE ptr, _
		byval arg3 as ASTNODE ptr _
	) as ASTNODE ptr

	dim as ASTNODE ptr p = any, ptrexpr = any

	'' astBuildCall() is used to call operator overloads - they can be
	'' virtual methods, at least for self-ops.
	if( symbIsVirtual( proc ) ) then
		'' The first arg should be the THIS ptr
		assert( symbIsMethod( proc ) )
		assert( astGetDataType( arg1 ) = FB_DATATYPE_STRUCT )
		assert( astGetSubtype( arg1 ) = symbGetNamespace( proc ) )

		ptrexpr = astBuildVtableLookup( proc, arg1 )
	else
		ptrexpr = NULL
	end if

	p = astNewCALL( proc, ptrexpr )

	if( arg1 ) then
		if( astNewARG( p, arg1 ) = NULL ) then
			return NULL
		end if
	end if

	if( arg2 ) then
		if( astNewARG( p, arg2 ) = NULL ) then
			return NULL
		end if
	end if

	if( arg3 ) then
		if( astNewARG( p, arg3 ) = NULL ) then
			return NULL
		end if
	end if

	'' Take care of functions returning BYREF
	p = astBuildByrefResultDeref( p )

	return p
end function

function astBuildCtorCall _
	( _
		byval sym as FBSYMBOL ptr, _
		byval thisexpr as ASTNODE ptr _
	) as ASTNODE ptr

	dim as FBSYMBOL ptr ctor = any
	dim as ASTNODE ptr proc = any
	dim as integer params = any

	ctor = symbGetCompDefCtor( sym )
	dim as longint semantic_operation = fbSemanticModelObjectOperationBegin("default-constructor-call", sym, NULL, ctor)
	if( ctor = NULL ) then
		fbSemanticModelObjectOperationEnd(semantic_operation, NULL, "empty")
		return NULL
	end if

	proc = astNewCALL( ctor )

	astNewARG( proc, thisexpr )

	'' add the optional params, if any
	params = symbGetProcParams( ctor ) - 1
	do while( params > 0 )
		astNewARG( proc, NULL )
		params -= 1
	loop

	fbSemanticModelObjectOperationEnd(semantic_operation, proc, "built")
	return proc

end function

function astBuildDtorCall _
	( _
		byval sym as FBSYMBOL ptr, _
		byval thisexpr as ASTNODE ptr, _
		byval ignore_virtual as integer _
	) as ASTNODE ptr

	dim as FBSYMBOL ptr dtor = any
	dim as ASTNODE ptr callexpr = any

	'' Can be virtual
	dtor = symbGetCompDtor1( sym )
	dim as longint semantic_operation = fbSemanticModelObjectOperationBegin("destructor-call", sym, NULL, dtor, abs(ignore_virtual <> FALSE))
	if( ignore_virtual ) then
		callexpr = astNewCALL( dtor )
	else
		callexpr = astNewCALL( dtor, astBuildVtableLookup( dtor, thisexpr ) )
	end if

	astNewARG( callexpr, thisexpr )

	fbSemanticModelObjectOperationChoice("dispatch", iif(callexpr->l = NULL, "direct", "virtual"))
	fbSemanticModelObjectOperationEnd(semantic_operation, callexpr, "built")
	function = callexpr
end function

private function astFakeInstPtr( byval subtype as FBSYMBOL ptr ) as ASTNODE ptr
	assert( symbIsStruct( subtype ) )
	function = astNewCONSTi( 0, typeAddrOf( FB_DATATYPE_STRUCT ), subtype )
end function

function astPatchCtorCall _
	( _
		byval procexpr as ASTNODE ptr, _
		byval thisexpr as ASTNODE ptr _
	) as ASTNODE ptr

	'' Note: ctors cannot be virtual, so there's no need to worry about
	'' updating any vtable lookup here (which would use the thisexpr too)
	assert( astIsCALL( procexpr ) )
	assert( symbProcGetVtableIndex( procexpr->sym ) = 0 )

	'' replace the instance pointer
	astReplaceInstanceArg( procexpr, thisexpr )

	function = procexpr
end function

function astCALLCTORToCALL _
	( _
		byval n as ASTNODE ptr _
	) as ASTNODE ptr

	dim as FBSYMBOL ptr sym = any
	dim as ASTNODE ptr procexpr = any

	assert( astIsCALLCTOR( n ) )
	assert( astIsVAR( n->r ) )

	sym = astGetSymbol( n->r )

	'' the function call is in the left leaf
	procexpr = n->l

	'' Update the CALL: Replace the old THIS ptr ARG with a NULL ptr (given
	'' BYVAL to the BYREF THIS param), since the temp var will be deleted.
	assert( symbGetType( sym ) = FB_DATATYPE_STRUCT )
	astReplaceInstanceArg( procexpr, astFakeInstPtr( symbGetSubtype( sym ) ), FB_PARAMMODE_BYVAL )

	'' remove right leaf (the VAR access on the temp var)
	astDelTree( n->r )

	'' if the temp has a dtor it was added to the dtor list,
	'' remove it too
	astDtorListDel( sym )

	'' Delete the temp var itself
	symbDelSymbol( sym )

	'' remove the CALLCTOR node
	astDelNode( n )

	function = procexpr
end function

function astBuildImplicitCtorCall _
	( _
		byval subtype as FBSYMBOL ptr, _
		byval expr as ASTNODE ptr, _
		byval arg_mode as FB_PARAMMODE, _
		byref is_ctorcall as integer _
	) as ASTNODE ptr

	dim as integer err_num = FB_ERRMSG_OK
	dim as FBSYMBOL ptr proc = any

	proc = symbFindCtorOvlProc( subtype, expr, arg_mode, @err_num )
	dim as longint semantic_operation = fbSemanticModelObjectOperationBegin("implicit-construction", subtype, NULL, proc, arg_mode, err_num)
	if( proc = NULL ) then
		is_ctorcall = FALSE

		if( err_num <> FB_ERRMSG_OK ) then
			errReportParam( symbGetCompCtorHead( subtype ), 0, NULL, err_num )
			fbSemanticModelObjectOperationEnd(semantic_operation, NULL, "error")
			return NULL
		end if

		'' could be a shallow copy..
		fbSemanticModelObjectOperationEnd(semantic_operation, expr, "shallow")
		return expr
	end if

	'' Check visibility of the constructor
	dim as integer semantic_access = symbCheckAccess( proc )
	fbSemanticModelObjectOperationChoice("access", iif(semantic_access, "accessible", "inaccessible"))
	if( semantic_access = FALSE ) then
		errReport( FB_ERRMSG_NOACCESSTOCTOR )
	end if

	'' build a ctor call
	dim as ASTNODE ptr procexpr = astNewCALL( proc )

	'' Use a fake THIS ptr for now,
	'' a NULL ptr given BYVAL to the BYREF THIS param
	astNewARG( procexpr, astFakeInstPtr( subtype ), , FB_PARAMMODE_BYVAL )

	astNewARG( procexpr, expr, , arg_mode )

	'' add the optional params, if any
	dim as integer params = symbGetProcParams( proc ) - 2
	do while( params > 0 )
		astNewARG( procexpr, NULL )
		params -= 1
	loop

	is_ctorcall = TRUE
	fbSemanticModelObjectOperationEnd(semantic_operation, procexpr, "built")
	return procexpr

end function

'':::::
function astBydescArrayArg( byval arg as ASTNODE ptr ) as FB_PARAMMODE
	function = INVALID
	'' astIsNIDXARRAY is a direct node-class macro and dereferences its input.
	if( arg = NULL ) then exit function
	if( astIsNIDXARRAY( arg ) ) then
		function = FB_PARAMMODE_BYDESC
	end if
end function

'':::::
function astBuildImplicitCtorCallEx _
	( _
		byval sym as FBSYMBOL ptr, _
		byval expr as ASTNODE ptr, _
		byval arg_mode as FB_PARAMMODE, _
		byref is_ctorcall as integer _
	) as ASTNODE ptr

	dim as FBSYMBOL ptr subtype = any

	function = NULL
	'' The caller can reach this after expression parsing or AST construction fails.
	if( sym = NULL ) then
		astDelTREE( expr )
		is_ctorcall = FALSE
		exit function
	end if
	if( expr = NULL ) then
		is_ctorcall = FALSE
		exit function
	end if

	subtype = symbGetSubType( sym )

	'' check ctor call
	if( astIsCALLCTOR( expr ) ) then
		if( symbGetSubtype( expr ) = subtype ) then
			is_ctorcall = TRUE
			'' remove the the anon/temp instance
			dim as ASTNODE ptr semantic_tree = astCALLCTORToCALL( expr )
			if( semantic_tree = NULL ) then
				is_ctorcall = FALSE
				exit function
			end if
			dim as longint semantic_operation = fbSemanticModelObjectOperationBegin("reused-construction", subtype, sym, semantic_tree->sym)
			fbSemanticModelObjectOperationEnd(semantic_operation, semantic_tree, "reused")
			function = semantic_tree
			exit function
		end if
	end if

	'' try calling any ctor with the expression
	function = astBuildImplicitCtorCall( subtype, expr, arg_mode, is_ctorcall )

end function

''
'' procs
''

function astBuildProcAddrof( byval proc as FBSYMBOL ptr ) as ASTNODE ptr
	symbSetIsAccessed( proc )
	function = astNewADDROF( astNewVAR( proc ) )
end function

'' For accessing the function result from within the function
function astBuildProcResultVar _
	( _
		byval proc as FBSYMBOL ptr, _
		byval res as FBSYMBOL ptr _
	) as ASTNODE ptr

	'' Stack-returned values use a hidden byref result parameter.
	if( symbProcReturnsOnStack( proc ) ) then
		function = astNewDEREF( astNewVAR( res, 0, typeAddrOf( symbGetFullType( proc ) ), _
		                                  symbGetSubType( proc ) ) )
	else
		function = astNewVAR( res )
	end if

end function

''
'' misc
''

'':::::
function astBuildTypeIniCtorList _
	( _
		byval sym as FBSYMBOL ptr _
	) as ASTNODE ptr

	dim as ASTNODE ptr tree

	tree = astTypeIniBegin( symbGetFullType( sym ), symbGetSubtype( sym ), TRUE )

	astTypeIniAddCtorList( tree, sym, symbGetArrayElements( sym ) )

	astTypeIniEnd( tree, TRUE )

	function = tree

end function

'':::::
function astBuildMultiDeref _
	( _
		byval cnt as integer, _
		byval expr as ASTNODE ptr, _
		byval dtype as integer, _
		byval subtype as FBSYMBOL ptr _
	) as ASTNODE ptr

	do while( cnt > 0 )
		if( typeIsPtr( dtype ) = FALSE ) then
			if( symb.globOpOvlTb(AST_OP_DEREF).head = NULL ) then
				errReport( FB_ERRMSG_EXPECTEDPOINTER, TRUE )
				exit do
			end if

			'' check op overloading
			dim as FBSYMBOL ptr proc = any
			dim as FB_ERRMSG err_num = any

			proc = symbFindUopOvlProc( AST_OP_DEREF, expr, @err_num )
			if( proc <> NULL ) then
				'' build a proc call
				expr = astBuildCall( proc, expr )
				if( expr = NULL ) then
					return NULL
				end if

				dtype = astGetFullType( expr )
				subtype = astGetSubType( expr )
			else
				errReport( FB_ERRMSG_EXPECTEDPOINTER, TRUE )
				exit do
			end if
		else
			dtype = typeDeref( dtype )

			'' incomplete type?
			select case typeGet( dtype )
			case FB_DATATYPE_VOID, FB_DATATYPE_FWDREF
				errReport( FB_ERRMSG_INCOMPLETETYPE, TRUE )
				'' error recovery: fake a type
				dtype = FB_DATATYPE_BYTE

			'' Function pointer?
			case FB_DATATYPE_FUNCTION
				'' Disallow dereferencing them with '*', because that would only access
				'' the function's code, that's not a good idea.
				'' (This is only a parser check though, using cast() it's still possible)
				errReport( FB_ERRMSG_TYPEMISMATCH, TRUE )
				dtype = FB_DATATYPE_BYTE

			end select

			'' null pointer checking
			if( env.clopt.nullptrchk ) then
				expr = astBuildPTRCHK( expr )
			end if

			expr = astNewDEREF( expr, dtype, subtype )
		end if

		cnt -= 1
	loop

	return expr

end function

''
'' arrays
''

'':::::
function astBuildArrayDescIniTree _
	( _
		byval desc as FBSYMBOL ptr, _
		byval array as FBSYMBOL ptr, _
		byval array_expr as ASTNODE ptr _
	) as ASTNODE ptr

	dim as ASTNODE ptr tree = any
	dim as integer dtype = any, dimensions = any, max_dimensions = any, flags = 0
	dim as FBSYMBOL ptr elm = any, dimtb = any, subtype = any

	function = NULL
	if( (desc = NULL) orElse (array = NULL) ) then
		astDelTREE( array_expr )
		exit function
	end if

	'' COMMON or EXTERN? Cannot be initialized
	if( symbIsCommon( array ) or symbIsExtern( array ) ) then
		exit function
	end if

	if( symbIsDynamic( array ) = FALSE ) then
		'' Fixed array fields need their containing-object access expression.
		if( array_expr = NULL ) then
			if( symbIsVar( array ) = FALSE ) then
				assert( symbIsVar( array ) )
				exit function
			end if
		elseif( symbIsField( array ) = FALSE ) then
			assert( symbIsField( array ) )
			exit function
		end if
	end if

	assert( symbIsDescriptor( desc ) )
	assert( symbGetType( desc ) = FB_DATATYPE_STRUCT )
	assert( symbIsDescriptor( desc->subtype ) )
	assert( symbIsParamVarBydesc( array ) = FALSE )
	assert( symbIsVar( desc ) or symbIsField( desc ) )

	tree = astTypeIniBegin( symbGetFullType( desc ), symbGetSubtype( desc ), not symbIsField( desc ), symbGetOfs( desc ) )

	dtype = symbGetFullType( array )
	subtype = symbGetSubType( array )

	elm = symbGetUDTSymbTbHead( symbGetSubtype( desc ) )
	assert( symbIsField( elm ) )

	if( symbIsDynamic( array ) ) then
		'' Dynamic arrays: Initializing the descriptor to its initial
		'' "unallocated" state, ptr = NULL
		array_expr = astNewCONSTi( 0, typeAddrOf( dtype ), subtype )
	else
		'' Fixed-size arrays: Initializing the descriptor to point to
		'' the existing array.
		'' For vars, build the access here. Fields must supply their access
		'' expression because it depends on the containing object.
		if( array_expr = NULL ) then
			array_expr = astNewVAR( array )
		end if
		array_expr = astNewADDROF( array_expr )
		flags or= FBARRAY_FLAGS_FIXED_LEN
	end if

	astTypeIniScopeBegin( tree, desc, FALSE )

	'' .data = @array(0) + diff
	astTypeIniAddAssign( tree, _
		astNewBOP( AST_OP_ADD, astCloneTree( array_expr ), _
			astNewCONSTi( _
				iif( symbIsDynamic( array ), _
					0LL, _
					symbGetArrayDiff( array ) ) ) ), _
		elm )

	elm = symbGetNext( elm )

	'' .ptr = @array(0)
	astTypeIniAddAssign( tree, array_expr, elm )

	elm = symbGetNext( elm )

	'' .size = len( array ) * elements( array )
	astTypeIniAddAssign( tree, _
		                     astNewCONSTi( iif( symbIsDynamic( array ), 0LL, symbGetRealSize( array ) ) ), _
	                     elm )

	elm = symbGetNext( elm )

	'' .element_len = len( array )
	astTypeIniAddAssign( tree, astNewCONSTi( symbGetSizeOf( array ) ), elm )

	elm = symbGetNext( elm )

	'' .dimensions = dims( array )
	dimensions = symbGetArrayDimensions( array )
	'' If the dimensions count is unknown at compile-time, then the
	'' descriptor must have room for FB_MAXARRAYDIMS and we have to
	'' initialize the dimensions field to 0, so that the rtlib can detect
	'' this as a special case (see also fb_hArrayAlloc()).
	if( dimensions = -1 ) then
		assert( symbDescriptorHasRoomFor( desc, FB_MAXARRAYDIMS ) )
		dimensions = 0
		max_dimensions = FB_MAXARRAYDIMS
	else
		assert( symbDescriptorHasRoomFor( desc, dimensions ) )
		max_dimensions = dimensions
		flags or= FBARRAY_FLAGS_FIXED_DIM
	end if
	assert( dimensions >= 0 )
	astTypeIniAddAssign( tree, astNewCONSTi( dimensions ), elm )

	elm = symbGetNext( elm )

	'' .flags = flags
	flags or= ( max_dimensions and FBARRAY_FLAGS_DIMENSIONS )
	astTypeIniAddAssign( tree, astNewCONSTi( flags ), elm )

	elm = symbGetNext( elm )

	'' setup dimTB
	var dimtbfield = elm
	dimtb = symbGetUDTSymbTbHead( symbGetSubtype( elm ) )

	astTypeIniScopeBegin( tree, dimtbfield, TRUE )

	'' static array?
	if( symbGetIsDynamic( array ) = FALSE ) then
		for i as integer = 0 to symbGetArrayDimensions( array ) - 1
			elm = dimtb

			astTypeIniScopeBegin( tree, dimtbfield, FALSE )

			'' .elements = (ubound( array, d ) - lbound( array, d )) + 1
			astTypeIniAddAssign( tree, astNewCONSTi( symbArrayUbound( array, i ) - symbArrayLbound( array, i ) + 1 ), elm )

			elm = symbGetNext( elm )

			'' .lbound = lbound( array, d )
			astTypeIniAddAssign( tree, astNewCONSTi( symbArrayLbound( array, i ) ), elm )

			elm = symbGetNext( elm )

			'' .ubound = ubound( array, d )
			astTypeIniAddAssign( tree, astNewCONSTi( symbArrayUbound( array, i ) ), elm )

			astTypeIniScopeEnd( tree, dimtbfield )
		next
	else
		'' Just clear the dimTB entries (dynamic array; not yet allocated)
		dimensions = symbGetArrayDimensions( array )
		'' If the dimensions count is unknown at compile-time, then the
		'' descriptor must have room for FB_MAXARRAYDIMS (see above).
		if( dimensions = -1 ) then
			dimensions = FB_MAXARRAYDIMS
		end if
		assert( dimensions > 0 )
		assert( symbDescriptorHasRoomFor( desc, dimensions ) )
		astTypeIniAddPad( tree, dimensions * symbGetSizeOf( symb.fbarraydim ) )
	end if

	astTypeIniScopeEnd( tree, dimtbfield )
	astTypeIniScopeEnd( tree, desc )
	astTypeIniEnd( tree, TRUE )

	function = tree
end function

private function hConstBound _
	( _
		byref arrayexpr as ASTNODE, _
		byref dimexpr as ASTNODE, _
		byval is_lbound as integer _
	) as ASTNODE ptr

	dim as FBSYMBOL ptr array = any
	dim as longint bound = any

	'' A failed fold leaves both expressions for the runtime call.
	function = NULL

	'' We must know the array symbol, it's carrying the bounds information
	select case( arrayexpr.class )
	case AST_NODECLASS_VAR, AST_NODECLASS_FIELD, AST_NODECLASS_NIDXARRAY
		exit select

	case else
		exit function
	end select

	array = arrayexpr.sym
	if( array = NULL ) then
		exit function
	end if

	'' It must be a fixed-size array
	if( symbGetIsDynamic( array ) ) then
		exit function
	end if

	'' The dimension argument must be constant
	if( astIsCONST( @dimexpr ) = FALSE ) then
		exit function
	end if

	'' Check the one-based argument at full width. Subtracting first
	'' would overflow at the most negative target INTEGER, and narrowing
	'' to a 32-bit host index first can select a different dimension.
	assert( astGetDataType( @dimexpr ) = FB_DATATYPE_INTEGER )
	dim as longint requested = astConstGetInt( @dimexpr )
	if( (requested > 0) andalso (requested <= symbGetArrayDimensions( array )) ) then
		dim as integer dimension = cint( requested - 1 )
		if( is_lbound ) then
			bound = symbArrayLbound( array, dimension )
		else
			bound = symbArrayUbound( array, dimension )
			'' Ellipsis ubound? can happen if ubound() is used in
			'' an array initializer, when the ubound isn't fully
			'' known yet, e.g. in this case:
			''    dim array(0 to ...) as integer = { 1, ubound( array ), 3 }
			if( bound = FB_ARRAYDIM_UNKNOWN ) then
				exit function
			end if
		end if
	elseif( requested = 0 ) then
		'' Dimension zero asks for the bounds of the dimension table.
		bound = iif( is_lbound, 1, symbGetArrayDimensions( array ) )
	else
		bound = iif( is_lbound, 0, -1 )
	end if

	function = astNewCONSTi( bound )
end function

function astBuildArrayBound _
	( _
		byval arrayexpr as ASTNODE ptr, _
		byval dimexpr as ASTNODE ptr, _
		byval tk as integer, _
		byval selected_dimension as ASTNODE ptr ptr _
	) as ASTNODE ptr

	if( selected_dimension <> NULL ) then *selected_dimension = NULL
	if( (arrayexpr = NULL) orelse (dimexpr = NULL) ) then
		astDelTree( arrayexpr )
		astDelTree( dimexpr )
		return NULL
	end if

	'' The constant and runtime paths take the same INTEGER dimension.
	'' A failed conversion leaves the original argument with us. Neither
	'' expression may be reused as an argument after it has been released.
	const DIMENSION_PARAM = 2
	errPushParamLocation( NULL, tk, DIMENSION_PARAM, "dimension" )
	var converted = astNewCONV( FB_DATATYPE_INTEGER, NULL, dimexpr )
	if( converted = NULL ) then
		errReport( FB_ERRMSG_PARAMTYPEMISMATCHAT )
		errPopParamLocation( )
		astDelTree( arrayexpr )
		astDelTree( dimexpr )
		return NULL
	end if
	errPopParamLocation( )

	'' Export a private copy before folding or passing the dimension on.
	if( selected_dimension <> NULL ) then
		*selected_dimension = astCloneTree( converted )
	end if

	var is_lbound = (tk = FB_TK_LBOUND)
	var expr = hConstBound( *arrayexpr, *converted, is_lbound )
	if( expr = NULL ) then
		return rtlArrayBound( arrayexpr, converted, is_lbound )
	end if

	astDelTree( arrayexpr )
	astDelTree( converted )
	return expr
end function

''
'' strings
''

function astBuildStrPtr( byval lhs as ASTNODE ptr ) as ASTNODE ptr
	'' note: only var-len strings expressions should be passed
	dim as ASTNODE ptr expr = any
	dim as integer dtype = any

	'' *cast( [const] zstring const ptr ptr, @lhs )
	'' - preserving string's CONSTness, like string indexing, or field
	''   access for UDTs
	'' - making result pointer CONST too, to prevent assignments like
	''   <STRPTR(s) = 0>
	dtype = FB_DATATYPE_CHAR
	if( typeIsConst( lhs->dtype ) ) then
		dtype = typeSetIsConst( dtype )
	end if
	dtype = typeSetIsConst( typeAddrOf( dtype ) )
	dtype = typeAddrOf( dtype )

	'' Don't warn on CONST qualifier changes, we are explicitly forcing the conversion
	expr = astNewDEREF( astNewCONV( dtype, NULL, astNewADDROF( lhs ), AST_CONVOPT_DONTWARNCONST ) )

	return expr
end function

'' end of ast/ast-helper.bas
