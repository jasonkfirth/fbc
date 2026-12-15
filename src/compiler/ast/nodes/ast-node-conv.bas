'' Project: FreeBASIC compiler - typed syntax tree nodes
'' -----------------------------------------
''
'' File: ast/nodes/ast-node-conv.bas
''
'' Purpose:
''
''     Build and lower AST conversion nodes.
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

'' AST conversion nodes
'' l = expression to convert; r = NULL
''
'' chng: sep/2004 written [v1ctor]

#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "backend/ir.bi"
#include once "runtime/rtl.bi"
#include once "ast/ast.bi"
#include once "support/numeric/fp-policy.bi"
#include once "tooling/semantic-numeric-conversions.bi"

private sub hConstConv( byval todtype as integer, byref l as ASTNODE )
	dim as integer ldtype = any

	ldtype = l.dtype

	if( typeGetClass( ldtype ) = FB_DATACLASS_FPOINT ) then
		select case as const( typeGetSizeType( todtype ) )
		case FB_SIZETYPE_FLOAT32
			'' SINGLE -> SINGLE: nothing to do
			'' DOUBLE -> SINGLE?
			if( typeGetDtAndPtrOnly( ldtype ) = FB_DATATYPE_DOUBLE ) then
				'' Truncate DOUBLE to SINGLE (note: csng()
				'' before 0.25 didn't truncate in this case,
				'' so using an explicit temp var instead)
				dim as single f = any
				f = csng( l.val.f )
				l.val.f = f
			end if
		case FB_SIZETYPE_FLOAT64
			'' SINGLE/DOUBLE -> DOUBLE:
			'' Nothing to do, since float constants are stored as DOUBLE
			exit select
		case FB_SIZETYPE_BOOLEAN
			if( astConstEqZero( @l ) ) then
				l.val.i = 0
			else
				l.val.i = -1
			end if
		case FB_SIZETYPE_INT8
			l.val.i = cbyte( l.val.f )
		case FB_SIZETYPE_UINT8
			l.val.i = cubyte( l.val.f )
		case FB_SIZETYPE_INT16
			l.val.i = cshort( l.val.f )
		case FB_SIZETYPE_UINT16
			l.val.i = cushort( l.val.f )
		case FB_SIZETYPE_INT32
			l.val.i = clng( l.val.f )
		case FB_SIZETYPE_UINT32
			l.val.i = culng( l.val.f )
		case FB_SIZETYPE_INT64
			l.val.i = clngint( l.val.f )
		case FB_SIZETYPE_UINT64
			'' The shared signed value slot retains the unsigned result's bits.
			l.val.i = clngint( fbHostFloatToULongint( l.val.f ) )
		end select
	elseif( (typeGetSizeType( todtype ) = FB_SIZETYPE_INT64) orelse _
	        (typeGetSizeType( todtype ) = FB_SIZETYPE_UINT64) ) then
		'' Integer constants already occupy a 64-bit slot. Changing its
		'' signedness preserves the bits, including any sign extension.
		exit sub
	elseif( typeIsSigned( ldtype ) ) then
		select case as const( typeGetSizeType( todtype ) )
		case FB_SIZETYPE_FLOAT32
			l.val.f = csng( l.val.i )
		case FB_SIZETYPE_FLOAT64
			l.val.f = cdbl( l.val.i )
		case FB_SIZETYPE_BOOLEAN
			l.val.i = cbool( l.val.i )
		case FB_SIZETYPE_INT8
			l.val.i = cbyte( l.val.i )
		case FB_SIZETYPE_UINT8
			l.val.i = cubyte( l.val.i )
		case FB_SIZETYPE_INT16
			l.val.i = cshort( l.val.i )
		case FB_SIZETYPE_UINT16
			l.val.i = cushort( l.val.i )
		case FB_SIZETYPE_INT32
			l.val.i = clng( l.val.i )
		case FB_SIZETYPE_UINT32
			l.val.i = culng( l.val.i )
		end select
	else
		select case as const( typeGetSizeType( todtype ) )
		case FB_SIZETYPE_FLOAT32
			l.val.f = csng( cunsg( l.val.i ) )
		case FB_SIZETYPE_FLOAT64
			l.val.f = cdbl( cunsg( l.val.i ) )
		case FB_SIZETYPE_BOOLEAN
			l.val.i = cbool( cunsg( l.val.i ) )
		case FB_SIZETYPE_INT8
			l.val.i = cbyte( cunsg( l.val.i ) )
		case FB_SIZETYPE_UINT8
			l.val.i = cubyte( cunsg( l.val.i ) )
		case FB_SIZETYPE_INT16
			l.val.i = cshort( cunsg( l.val.i ) )
		case FB_SIZETYPE_UINT16
			l.val.i = cushort( cunsg( l.val.i ) )
		case FB_SIZETYPE_INT32
			l.val.i = clng( cunsg( l.val.i ) )
		case FB_SIZETYPE_UINT32
			l.val.i = culng( cunsg( l.val.i ) )
		end select
	end if
end sub

'':::::
private function hGetTypeMismatchErrMsg( byval options as AST_CONVOPT ) as integer
	if( options and AST_CONVOPT_PTRONLY ) then
		function = FB_ERRMSG_EXPECTEDPOINTER
	else
		function = FB_ERRMSG_TYPEMISMATCH
	end if
end function

function astCheckConvNonPtrToPtr _
	( _
		byval to_dtype as integer, _
		byval expr_dtype as integer, _
		byval expr as ASTNODE ptr, _
		byval options as AST_CONVOPT _
	) as integer

	assert( typeIsPtr( to_dtype ) )
	assert( typeIsPtr( expr_dtype ) = FALSE )
	if( expr = NULL ) then return hGetTypeMismatchErrMsg( options )

	if( typeGetClass( expr_dtype ) = FB_DATACLASS_INTEGER ) then
		'' Allow converting literal 0 with any integer type to any pointer type
		if( astIsCONST( expr ) ) then
			if( astConstEqZero( expr ) ) then
				return FB_ERRMSG_OK
			end if
		end if

		'' Allow integer-to-pointer casts only if same size
		if( typeGetSize( expr_dtype ) = env.pointersize ) then
			return FB_ERRMSG_OK
		end if
	end if

	return hGetTypeMismatchErrMsg( options )
end function

private function hCheckPtr _
	( _
		byval to_dtype as integer, _
		byval to_subtype as FBSYMBOL ptr, _
		byval expr_dtype as integer, _
		byref expr as ASTNODE, _
		byval options as AST_CONVOPT _
	) as integer

	function = FB_ERRMSG_OK

	'' to pointer? only allow integers of same size, and pointers
	if( typeIsPtr( to_dtype ) ) then
		if( typeIsPtr( expr_dtype ) = FALSE ) then
			return astCheckConvNonPtrToPtr( to_dtype, expr_dtype, @expr, options )
		end if

		'' Both are pointers, fall through to checks below

	'' from pointer? only allow integers of same size and pointers
	elseif( typeIsPtr( expr_dtype ) ) then
		if( typeGetClass( to_dtype ) = FB_DATACLASS_INTEGER ) then
			'' Allow converting literal 0 with any pointer type to any integer type
			if( astIsCONST( @expr ) ) then
				if( astConstEqZero( @expr ) ) then
					exit function
				end if
			end if

			'' Allow pointer-to-integer casts if same size
			if( typeGetSize( to_dtype ) = env.pointersize ) then
				exit function
			end if
		end if

		return hGetTypeMismatchErrMsg( options )
	else
		'' No pointers at all, nothing to do
		exit function
	end if

	''
	'' Both are pointers
	''
	'' If any of them is a pointer to a derived class,
	'' only allow casting to a pointer to a class from that
	'' inheritance hierarchy, or ANY PTR.
	''

	'' Recovery may have preserved a UDT type code without its symbol.
	'' Validate both ends before walking either inheritance chain.
	var target_udt = (typeGetDtOnly( to_dtype ) = FB_DATATYPE_STRUCT)
	var source_udt = (typeGetDtOnly( expr_dtype ) = FB_DATATYPE_STRUCT)
	if( (target_udt andalso (to_subtype = NULL)) orelse _
	    (source_udt andalso (expr.subtype = NULL)) ) then
		return hGetTypeMismatchErrMsg( options )
	end if

	if( target_udt andalso (to_subtype->udt.base <> NULL) ) then
		if( source_udt = FALSE ) then
			if( typeGetDtOnly( expr_dtype ) <> FB_DATATYPE_VOID ) then
				return FB_ERRMSG_CASTDERIVEDPTRFROMINCOMPATIBLE
			end if
		elseif( (symbGetUDTBaseLevel( expr.subtype, to_subtype ) = 0) andalso _
		        (symbGetUDTBaseLevel( to_subtype, expr.subtype ) = 0) ) then
			return FB_ERRMSG_CASTDERIVEDPTRFROMUNRELATED
		end if
	elseif( source_udt andalso (expr.subtype->udt.base <> NULL) ) then
		if( target_udt = FALSE ) then
			if( typeGetDtOnly( to_dtype ) <> FB_DATATYPE_VOID ) then
				return FB_ERRMSG_CASTDERIVEDPTRTOINCOMPATIBLE
			end if
		elseif( (symbGetUDTBaseLevel( to_subtype, expr.subtype ) = 0) andalso _
		        (symbGetUDTBaseLevel( expr.subtype, to_subtype ) = 0) ) then
			return FB_ERRMSG_CASTDERIVEDPTRTOUNRELATED
		end if
	end if

end function

'':::::
function astCheckCONV _
	( _
		byval to_dtype as integer, _
		byval to_subtype as FBSYMBOL ptr, _
		byval l as ASTNODE ptr _
	) as integer

	dim as integer ldtype = any

	function = FALSE
	if( l = NULL ) then exit function

	ldtype = astGetFullType( l )

	'' to or from UDT? only upcasting supported by now
	if( (typeGet( to_dtype ) = FB_DATATYPE_STRUCT) or _
		(typeGet( ldtype   ) = FB_DATATYPE_STRUCT)) then
		if( (typeGet( to_dtype ) = FB_DATATYPE_STRUCT) and _
			(typeGet( ldtype   ) = FB_DATATYPE_STRUCT)) then
			function = (symbGetUDTBaseLevel( l->subtype, to_subtype ) > 0)
		end if
		exit function
	end if

	'' string? neither
	if( typeGetClass( ldtype ) = FB_DATACLASS_STRING ) then
		exit function
	end if

	'' check pointers
	if( hCheckPtr( to_dtype, to_subtype, ldtype, *l, 0 ) <> FB_ERRMSG_OK ) then
		exit function
	end if

	select case typeGet( ldtype )
	'' CHAR and WCHAR literals are also from the INTEGER class
	case FB_DATATYPE_CHAR, FB_DATATYPE_WCHAR
		'' don't allow, unless it's a deref pointer
		if( astIsDEREF( l ) = FALSE ) then
			exit function
		end if

	end select

	function = TRUE

end function

'':::::
private function astTryOvlOpCastCONV _
	( _
		byref n as ASTNODE ptr, _
		byval to_dtype as integer, _
		byval to_subtype as FBSYMBOL ptr, _
		byval node as ASTNODE ptr, _
		byval options as AST_CONVOPT _
	) as integer

	dim as FBSYMBOL ptr proc = any
	dim as FB_ERRMSG err_num = FB_ERRMSG_OK
	dim as FB_SYMBFINDOPT find_options = FB_SYMBFINDOPT_NONE

	if( (options and AST_CONVOPT_EXACT_CAST)<>0 ) then
		find_options = FB_SYMBFINDOPT_EXPLICIT
	end if

	proc = symbFindCastOvlProc( to_dtype, to_subtype, node, @err_num, find_options )

	if( proc <> NULL ) then
		'' build a proc call
		n = astBuildCall( proc, node )
		return TRUE
	else
		if( err_num <> FB_ERRMSG_OK ) then
			n = NULL
			return TRUE
		end if
	end if

	return FALSE

end function

'':::::
function astTryOvlStringCONV( byref expr as ASTNODE ptr ) as integer

	dim as FBSYMBOL ptr proc = any, sym = any
	dim as FB_ERRMSG err_num = any
	dim as integer dtype = any

	if( expr = NULL ) then return FALSE

	if( astGetDataType( expr ) = FB_DATATYPE_STRUCT ) then
		sym = astGetSubType( expr )
		if( sym = NULL ) then return FALSE

		if( symbGetUdtIsZstring( sym ) ) then
			dtype = FB_DATATYPE_CHAR
		elseif( symbGetUdtIsWstring( sym ) ) then
			dtype = FB_DATATYPE_WCHAR
		else
			dtype = FB_DATATYPE_VOID
		end if

		if( dtype <> FB_DATATYPE_VOID ) then
			'' can cast to z|wstring?
			proc = symbFindCastOvlProc( dtype, NULL, expr, @err_num )
			if( proc ) then
				'' same type?
				if( symbGetType( proc ) = dtype ) then
					expr = astBuildCall( proc, expr )
					return TRUE
				end if
			end if
		end if
	end if

	return FALSE

end function

'':::::
private function hCheckSameTypeCONV _
	( _
		byval to_dtype as integer, _
		byval to_subtype as FBSYMBOL ptr, _
		byref l as ASTNODE, _
		byval options as AST_CONVOPT, _
		byref result as ASTNODE ptr _
	) as integer

	dim as integer ldtype = l.dtype
	function = FALSE

	if( typeGetDtAndPtrOnly( ldtype ) <> typeGetDtAndPtrOnly( to_dtype ) ) then
		exit function
	end if
	'' Preserve builtin C aliases such as CLong even when their FB type has
	'' the same width and signedness as the source expression.
	if( typeGetMangleDt( ldtype ) <> typeGetMangleDt( to_dtype ) ) then
		exit function
	end if

	if( l.subtype <> to_subtype ) then
		exit function
	end if

	'' Only CONST bits changed?
	if( typeGetConstMask( ldtype ) <> typeGetConstMask( to_dtype ) ) then
		'' CONST node? Evaluate at compile-time
		if( astIsCONST( @l ) ) then
			astSetType( @l, to_dtype, to_subtype )
			result = @l
		else
			'' Otherwise, add a CONV node to represent the changed CONST bits
			'' to the expression parser
			result = astNewNode( AST_NODECLASS_CONV, to_dtype, to_subtype )
			result->l = @l

			result->cast.doconv = FALSE
			result->cast.do_convfd2fs = FALSE

			'' data types and levels of pointer inderection are the same,
			'' always record this as const conversion
			result->cast.convconst = TRUE

			if( (options and AST_CONVOPT_DONTWARNCONST) = 0 ) then
				if( fbPdCheckIsSet( FB_PDCHECK_CONSTNESS ) ) then
					errReportWarn( FB_WARNINGMSG_CONSTQUALIFIERDISCARDED )
				end if
			end if
		end if
	else
		result = @l
	end if

	function = TRUE

end function

'':::::
private sub hCheckPtrConstCONV _
	( _
		byref n as ASTNODE, _
		byval to_dtype as integer, _
		byval to_subtype as FBSYMBOL ptr, _
		byval ldtype as integer, _
		byval lsubtype as FBSYMBOL ptr, _
		byval options as AST_CONVOPT _
	)

	dim as integer wrnmsg = any

	if( typeIsPtr( ldtype ) = FALSE ) then
		exit sub
	end if

	if( typeIsPtr( to_dtype ) = FALSE ) then
		exit sub
	end if

	n.cast.convconst = ( symbCheckConstAssign( to_dtype, ldtype, to_subtype, lsubtype, , , wrnmsg ) = FALSE )

	'' -w funcptr  -w constness
	''    no           no          don't warn anything
	''    yes          yes         warn everything
	''    yes          no          warn if wrnmsg<>0
	''    no           yes         warn everything (-w constness implies -w funcptr)
	if( n.cast.convconst = FALSE ) then
		exit sub
	end if

	'' wrnmsg is <> 0 only if funcptr check failed
	'' specific warning message takes priority over const warning
	if( wrnmsg <> 0 ) then
		if( (options and AST_CONVOPT_DONTWARNFUNCPTR) = 0 ) then
			errReportWarn( wrnmsg, , , strptr(" in function pointer") )
		end if
	else
		'' else, must be const warning
		if( (options and AST_CONVOPT_DONTWARNCONST) = 0 ) then
			if( fbPdCheckIsSet( FB_PDCHECK_CONSTNESS ) ) then
				errReportWarn( FB_WARNINGMSG_CONSTQUALIFIERDISCARDED )
			end if
		end if
	end if

end sub

'':::::
private function hConvNeedsConversion _
	( _
		byval ldtype as integer, _
		byval to_dtype as integer, _
		byval ldclass as integer _
	) as integer

	function = TRUE

	'' Only convert if the classes are different (ie, floating<->integer),
	'' if sizes are different (ie, byte<->int), or one type is BOOLEAN.
	if( ldclass = typeGetClass( to_dtype ) ) then
		select case( typeGet( to_dtype ) )
		case FB_DATATYPE_STRUCT '', FB_DATATYPE_CLASS
			function = FALSE
		case else
			if( (ldtype = FB_DATATYPE_BOOLEAN) orelse (to_dtype = FB_DATATYPE_BOOLEAN) ) then
				function = (ldtype <> to_dtype)
			else
				function = (typeGetSize( ldtype ) <> typeGetSize( to_dtype ))
			end if
		end select
	end if

	'' The GAS backend must preserve a floating-point size conversion for
	'' the backend's FPU conversion path.
	if( irGetOption( IR_OPT_FPUCONV ) ) then
		if (ldclass = FB_DATACLASS_FPOINT) and ( typeGetClass( to_dtype ) = FB_DATACLASS_FPOINT ) then
			if( typeGetSize( ldtype ) <> typeGetSize( to_dtype ) ) then
				function = TRUE
			end if
		end if
	end if

end function

'':::::
function astNewCONV _
	( _
		byval to_dtype as integer, _
		byval to_subtype as FBSYMBOL ptr, _
		byval l as ASTNODE ptr, _
		byval options as AST_CONVOPT, _
		byval perrmsg as integer ptr _
	) as ASTNODE ptr

	dim as ASTNODE ptr n = any
	dim as integer ldclass = any, ldtype = any, errmsg = any, doconv = any

	if( perrmsg ) then
		*perrmsg = FB_ERRMSG_OK
	end if

	if( astTypeIsIncompleteValue( to_dtype ) or _
	    ((l <> NULL) andalso _
	     astTypeIsIncompleteValue( astGetFullType( l ) )) ) then
		errReport( FB_ERRMSG_INCOMPLETETYPE )
		if( perrmsg ) then *perrmsg = FB_ERRMSG_INCOMPLETETYPE
		return NULL
	end if

	'' A nested conversion may have already diagnosed the missing operand.
	if( l = NULL ) then return NULL

	'' same type?
	if( hCheckSameTypeCONV( to_dtype, to_subtype, *l, options, n ) ) then
		return n
	end if

	ldtype = astGetFullType( l )
	fbSemanticModelNumericConversion(l, to_dtype, to_subtype, options)
	if( typeIsInteger128Scalar( to_dtype ) andalso _
	    typeIsInteger128Scalar( ldtype ) ) then
		'' Signed and unsigned 128-bit values have the same representation.
		astSetType( l, to_dtype, to_subtype )
		return l
	end if

	if( typeGetDtAndPtrOnly( to_dtype ) = FB_DATATYPE_USTRING ) then
		return rtlToUstr( l )
	elseif( typeGetDtAndPtrOnly( to_dtype ) = FB_DATATYPE_STRING andalso _
	        typeGetDtAndPtrOnly( ldtype ) = FB_DATATYPE_USTRING ) then
		return rtlUStrToBytes( l )
	end if

	'' UDT? check if it is z|wstring?
	if( typeGet( ldtype ) = FB_DATATYPE_STRUCT ) then
		dim as FBSYMBOL ptr subtype = astGetSubtype( l )
		if( subtype = NULL ) then return NULL

		if( symbGetUdtIsZstring( subtype ) or symbGetUdtIsWstring( subtype ) ) then
			dim as FBSYMBOL ptr proc = NULL
			dim as FB_ERRMSG err_num = any

			'' check exact casts
			proc = symbFindCastOvlProc _
				( _
					to_dtype, _
					to_subtype, _
					l, _
					@err_num, _
					FB_SYMBFINDOPT_EXPLICIT _
				)

			if( proc <> NULL ) then
				'' build a proc call
				return astBuildCall( proc, l )
			end if

			'' check exact string pointer casts
			if( symbGetUdtIsZstring( subtype ) ) then
				proc = symbFindCastOvlProc _
					( _
						typeAddrof( FB_DATATYPE_CHAR ), _
						NULL, _
						l, _
						@err_num, _
						FB_SYMBFINDOPT_EXPLICIT _
					)
			elseif( symbGetUdtIsWstring( subtype ) ) then
				proc = symbFindCastOvlProc _
					( _
						typeAddrof( FB_DATATYPE_WCHAR ), _
						NULL, _
						l, _
						@err_num, _
						FB_SYMBFINDOPT_EXPLICIT _
					)
			end if
			if( proc <> NULL ) then
				'' build a proc call
				return astBuildCall( proc, l )
			end if

			'' strings? convert.
			if( options and AST_CONVOPT_CHECKSTR ) then
				if( astTryOvlStringCONV( l ) ) then
					ldtype = astGetFullType( l )
				end if
			end if
		end if
	end if

	'' try casting op overloading
	if( astTryOvlOpCastCONV( n, to_dtype, to_subtype, l, options ) ) then
		return n
	end if

	select case as const typeGet( to_dtype )
	case FB_DATATYPE_VOID, FB_DATATYPE_STRING, FB_DATATYPE_USTRING, FB_DATATYPE_FIXSTR, _
		FB_DATATYPE_CHAR, FB_DATATYPE_WCHAR
		'' refuse void (used by uop/bop to cast to be most precise
		'' possible) and strings, as op overloading already failed
		exit function

	'' to UDT?
	case FB_DATATYPE_STRUCT ', FB_DATATYPE_CLASS
		'' not from UDT? op overloading already failed, refuse.
		if( typeGet( ldtype ) <> FB_DATATYPE_STRUCT ) then
			exit function
		end if

		'' don't allow cast to base types?
		if( (options and AST_CONVOPT_NOCONVTOBASE) <> 0 ) then
			exit function
		end if

		'' no valid cast to base type?
		if( symbGetUDTBaseLevel( l->subtype, to_subtype ) = 0 ) then
			exit function
		end if

	'' to anything else (integers/floats)
	case else
		'' from UDT? refuse, since op overloading already failed
		if( typeGet( ldtype ) = FB_DATATYPE_STRUCT ) then
			exit function
		end if

	end select

	ldclass = typeGetClass( ldtype )

	'' sign conversion?
	if( options and AST_CONVOPT_SIGNCONV ) then
		'' float? invalid
		if( ldclass <> FB_DATACLASS_INTEGER ) then
			exit function
		end if
	end if

	if( (options and AST_CONVOPT_DONTCHKPTR) = 0 ) then
		'' check pointers
		errmsg = hCheckPtr( to_dtype, to_subtype, ldtype, *l, options )
		if( errmsg <> FB_ERRMSG_OK ) then
			if( perrmsg ) then
				*perrmsg = errmsg
			end if
			exit function
		end if
	end if

	'' string?
	if( options and AST_CONVOPT_CHECKSTR ) then
		select case as const typeGet( ldtype )
		case FB_DATATYPE_STRING, FB_DATATYPE_USTRING, FB_DATATYPE_FIXSTR, _
			FB_DATATYPE_CHAR, FB_DATATYPE_WCHAR
			return rtlStrToVal( l, to_dtype )
		end select
	else
		if( ldclass = FB_DATACLASS_STRING ) then
			exit function
		'' CHAR and WCHAR literals are also from the INTEGER class
		else
			select case typeGet( ldtype )
			case FB_DATATYPE_CHAR, FB_DATATYPE_WCHAR
				'' don't allow, unless it's a deref pointer
				if( astIsDEREF( l ) = FALSE ) then
					exit function
				end if
			end select
		end if
	end if

	'' constant? evaluate at compile-time
	if( astIsCONST( l ) ) then
		astCheckConst( to_dtype, l )
		if( (typeGetSizeType( to_dtype ) <> FB_SIZETYPE_INT128) and _
		    (typeGetSizeType( to_dtype ) <> FB_SIZETYPE_UINT128) ) then
			hConstConv( to_dtype, *l )

			l->dtype = to_dtype
			l->subtype = to_subtype
			return l
		end if
	end if

	doconv = hConvNeedsConversion( ldtype, to_dtype, ldclass )

	var use_int128_helpers = astUsesInt128Helpers( )
	'' LLVM float-to-i128 uses the checked runtime conversion, including
	'' overflow and NaN handling. 32-bit libgcc also lacks i128-to-float.
	if( use_int128_helpers orElse _
	    ((env.clopt.backend = FB_BACKEND_LLVM) andalso _
	     ((fbGetBits( ) = 32) orelse _
	      (typeIsInteger128Scalar( to_dtype ) andalso ldclass = FB_DATACLASS_FPOINT))) ) then
		if( (typeIsInteger128Scalar( ldtype ) andalso _
		     typeIsInteger128Scalar( to_dtype )) = FALSE ) then
			if( typeIsInteger128Scalar( to_dtype ) ) then
				if( ldclass = FB_DATACLASS_FPOINT ) then
					return astBuildNativeInt128FromFloat( l, to_dtype )
				elseif( use_int128_helpers ) then
					return astBuildNativeInt128FromInteger( l, to_dtype )
				end if
			elseif( typeIsInteger128Scalar( ldtype ) ) then
				if( typeGetClass( to_dtype ) = FB_DATACLASS_FPOINT ) then
					return astBuildNativeInt128ToFloat( l, to_dtype )
				elseif( use_int128_helpers ) then
					return astBuildNativeInt128ToInteger( l, to_dtype )
				end if
			end if
		end if
	end if

	'' casting another cast?
	if( l->class = AST_NODECLASS_CONV ) then
		'' no conversion in both?
		if( l->cast.doconv = FALSE ) then
			if( doconv = FALSE ) then
				'' just replace the bottom cast()'s type
				astGetFullType( l ) = to_dtype
				l->subtype = to_subtype
				return l
			end if
		end if
	end if

	'' alloc new node
	n = astNewNode( AST_NODECLASS_CONV, to_dtype, to_subtype )

	n->l = l
	n->cast.doconv = doconv
	n->cast.do_convfd2fs = FALSE
	n->cast.convconst = FALSE

	'' Discarding/changing const qualifier bits ?
	hCheckPtrConstCONV( *n, to_dtype, to_subtype, ldtype, l->subtype, options )

	if( env.clopt.backend = FB_BACKEND_GAS ) then
		if( doconv ) then
			'' converting DOUBLE to SINGLE?
			if( typeGet( ldtype ) = FB_DATATYPE_DOUBLE ) then
				n->cast.do_convfd2fs = (typeGet( to_dtype ) = FB_DATATYPE_SINGLE)
			end if
		end if
	end if

	return n

end function

'':::::
function astNewOvlCONV _
	( _
		byval to_dtype as integer, _
		byval to_subtype as FBSYMBOL ptr, _
		byval l as ASTNODE ptr _
	) as ASTNODE ptr

	dim as ASTNODE ptr n = NULL

	if( astTryOvlOpCastCONV( n, to_dtype, to_subtype, l, AST_CONVOPT_NONE ) ) then
		return n
	end if

	'' nothing to do
	return l

end function

sub astUpdateCONVFD2FS _
	( _
		byval n as ASTNODE ptr, _
		byval to_dtype as integer, _
		byval is_expr as integer _
	)

	if( n = NULL ) then exit sub
	assert( n->class = AST_NODECLASS_CONV )

	'' only when converting DOUBLE to SINGLE
	if( n->cast.do_convfd2fs = FALSE ) then
		exit sub
	end if

	assert( env.clopt.backend = FB_BACKEND_GAS )

	''
	'' x86 assumptions
	''
	'' Don't do the DOUBLE to SINGLE truncation unless needed.
	''
	'' If the target dtype cannot hold bigger values than SINGLE
	'' anyways, then we don't need to do the additional truncation,
	'' that will happen automatically when storing into the target.
	''
	'' This applies to stores (ASSIGN, ARG), and to expressions
	'' that do not use the FPU stack (ST(N) registers).
	''

	'' everything >= 4 bytes, assuming that 4 byte integers can hold values
	'' that still are too big for SINGLE
	n->cast.do_convfd2fs = (typeGetSize( to_dtype ) >= sizeof( single ))

	'' to SINGLE itself? no need to do anything then, except if it's on
	'' the FPU stack, and won't be automatically truncated because of that.
	if( typeGet( to_dtype ) = FB_DATATYPE_SINGLE ) then
		n->cast.do_convfd2fs = is_expr
	end if

end sub

'':::::
function astLoadCONV _
	( _
		byref n as ASTNODE _
	) as IRVREG ptr

	dim as ASTNODE ptr l = any
	dim as IRVREG ptr vs = any, vr = NULL

	l = n.l

	if( l = NULL ) then
		return NULL
	end if

	vs = astLoad( l )

	'' n.cast
	'' doconv convconst    do_convfd2fs
	'' false  false        n/a           same size
	'' false  true         n/a           same size - different const qualifiers, doesn't matter now
	'' true   false        false         different sizes
	'' true   false        true          convert floating point double to single
	'' true   true         n/a           different sizes  - different const qualifiers, doesn't matter now

	if( ast.doemit ) then
		if( vs = NULL ) then
			errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
			astDelNode( l )
			return NULL
		end if
		vs->vector = n.vector
		if( n.cast.doconv ) then
			vr = irAllocVreg( n.dtype, n.subtype )
			vr->vector = n.vector
			irEmitConvert( vr, vs )

			if( n.cast.do_convfd2fs ) then
				'' converting DOUBLE to SINGLE?
				if( vs->dtype = FB_DATATYPE_DOUBLE ) then
					if( vr->dtype = FB_DATATYPE_SINGLE ) then
						if( vr->regFamily = IR_REG_FPU_STACK ) then
							'' Do additional conversion to truncate to SINGLE
							irEmitUOP( AST_OP_CONVFD2FS, vr, NULL )
						end if
					end if
				end if
			end if
		else
			vr = vs
			irSetVregDataType( vr, n.dtype, n.subtype )
		end if
	end if

	astDelNode( l )

	return vr

end function

function astSkipConstCASTs( byval n as ASTNODE ptr ) as ASTNODE ptr
	if( n = NULL ) then return NULL
	if( (n->class = AST_NODECLASS_CONV) andalso (n->cast.doconv = FALSE) ) then return n->l
	return n
end function

function astSkipNoConvCAST( byval n as ASTNODE ptr ) as ASTNODE ptr
	if( n = NULL ) then return NULL
	if( n->class <> AST_NODECLASS_CONV ) then return n
	if( n->cast.doconv orelse n->cast.convconst ) then return n
	return n->l
end function

function astRemoveNoConvCAST( byval n as ASTNODE ptr ) as ASTNODE ptr
	'' Use the same test as the non-destructive walk. The caller takes
	'' the child, so release just the conversion node.
	var operand = astSkipNoConvCAST( n )
	if( operand <> n ) then astDelNode( n )
	return operand
end function

function astSkipCASTs( byval n as ASTNODE ptr ) as ASTNODE ptr
	while( n <> NULL )
		if( n->class <> AST_NODECLASS_CONV ) then exit while
		n = n->l
	wend
	return n
end function

function astRemoveCASTs( byval n as ASTNODE ptr ) as ASTNODE ptr
	while( n <> NULL )
		if( n->class <> AST_NODECLASS_CONV ) then exit while
		var l = n->l
		astDelNode( n )
		n = l
	wend
	return n
end function

'' end of ast/nodes/ast-node-conv.bas
