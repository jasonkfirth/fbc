'' Project: FreeBASIC compiler - typed syntax tree nodes
'' -----------------------------------------
''
'' File: ast/nodes/ast-node-arg.bas
''
'' Purpose:
''
''     Build and lower AST function argument nodes.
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

'' AST function argument nodes
'' l = expression; r = next argument
''
'' chng: sep/2004 written [v1ctor]


#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "tooling/semantic-hooks.bi"
#include once "tooling/semantic-expressions.bi"
#include once "support/containers/list.bi"
#include once "backend/ir.bi"
#include once "runtime/rtl.bi"
#include once "ast/ast.bi"

private function hAllocTempArrayDesc _
	( _
		byval array as FBSYMBOL ptr, _
		byval array_expr as ASTNODE ptr, _
		byref tree as ASTNODE ptr _
	) as FBSYMBOL ptr

	dim as FBSYMBOL ptr desc = any
	dim as ASTNODE ptr initree = any

	'' create
	desc = symbAddArrayDesc( array )
	initree = astBuildArrayDescIniTree( desc, array, array_expr )

	'' declare, no clear
	tree = astNewDECL( desc, FALSE )

	'' flush (see symbAddArrayDesc(), the desc can't never be static)
	tree = astNewLINK( tree, astTypeIniFlush( desc, initree, FALSE, AST_OPOPT_ISINI ), AST_LINK_RETURN_NONE )

	function = desc
end function

private function hAddToCopyBackList _
	( _
		byval parent as ASTNODE ptr, _
		byval temp as FBSYMBOL ptr, _
		byval n as ASTNODE ptr _
	) as AST_TMPSTRLIST_ITEM ptr

	dim as AST_TMPSTRLIST_ITEM ptr t = any

	t = listNewNode( @ast.call.tmpstrlist )

	t->prev = parent->call.strtail
	parent->call.strtail = t

	t->sym = temp
	t->srctree = astOptimizeTree( astCloneTree( n ) )

	function = t
end function

private function hAllocTempString _
	( _
		byval parent as ASTNODE ptr, _
		byval n as ASTNODE ptr, _
		byval copyback as integer, _
		byval dtype as integer = FB_DATATYPE_INVALID _
	) as ASTNODE ptr

	dim as FBSYMBOL ptr temp = any
	dim as ASTNODE ptr before = NULL

	'' A copied BYREF argument may be an indexed variable with side effects.
	'' Capture its address once so copying back writes to the same element.
	if( copyback and astHasSideFx( n ) ) then before = astMakeRef( n )

	if( dtype = FB_DATATYPE_INVALID ) then
		dtype = iif( astGetDataType( n ) = FB_DATATYPE_USTRING, FB_DATATYPE_USTRING, FB_DATATYPE_STRING )
	end if
	temp = symbAddTempVar( dtype )
	astDtorListAdd( temp )

	if( copyback ) then
		hAddToCopyBackList( parent, temp, n )
	end if

	'' temp string = src string
	var result = astNewLINK( _
		astNewLINK( _
			astBuildTempVarClear( temp ), _
			rtlStrAssign( astNewVAR( temp ), n ), _
			AST_LINK_RETURN_NONE ), _
		astNewVAR( temp ), _
		AST_LINK_RETURN_RIGHT )
	function = astNewLINK( before, result, AST_LINK_RETURN_RIGHT )
end function

private function hAllocTempWstrPtr _
	( _
		byval n as ASTNODE ptr _
	) as ASTNODE ptr

	dim as FBSYMBOL ptr temp = any

	temp = symbAddTempVar( typeAddrOf( FB_DATATYPE_WCHAR ) )
	symbSetIsTemporary( temp )
	astDtorListAdd( temp )

	'' A function returning a "wstring" uses a pointer as its AST result here.
	'' NewAssign() must copy the pointer without copying the string.
	astSetType( n, typeAddrOf( FB_DATATYPE_WCHAR ), NULL )

	'' temp string = src string
	function = astNewASSIGN( astNewVAR( temp ), n )
end function

private function hCheckArgForStringParam _
	( _
		byval parent as ASTNODE ptr, _
		byval param as FBSYMBOL ptr, _
		byval arg as ASTNODE ptr _
	) as ASTNODE ptr

	dim as integer argdtype = any, copyback = any

	if( parent = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return NULL
	end if
	if( parent->sym = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return NULL
	end if
	if( param = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return NULL
	end if
	if( arg = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return NULL
	end if

	argdtype = astGetDatatype( arg )

	'' Crossing the STRING/USTRING boundary requires a copy. A user BYREF
	'' procedure may write arbitrary bytes; copying back through assignment
	'' validates UTF-8 while preserving the caller's variable semantics.
	var paramdtype = typeGetDtAndPtrOnly( symbGetType( param ) )
	if( parent->call.isrtl andalso paramdtype = FB_DATATYPE_STRING andalso _
	    (parent->sym->stats and FB_SYMBSTATS_UTF8ARGS) ) then
		if( argdtype = FB_DATATYPE_WCHAR ) then
			if( typeIsConst( symbGetFullType( param ) ) ) then return rtlToUstr( arg )
			copyback = (not astIsConstant( arg )) and astCanTakeAddrOf( arg )
			return hAllocTempString( parent, arg, copyback, FB_DATATYPE_USTRING )
		elseif( argdtype = FB_DATATYPE_USTRING andalso not typeIsConst( symbGetFullType( param ) ) ) then
			copyback = (not astIsConstant( arg )) and astCanTakeAddrOf( arg )
			return hAllocTempString( parent, arg, copyback, FB_DATATYPE_STRING )
		end if
	end if

	if( paramdtype = FB_DATATYPE_USTRING andalso argdtype <> FB_DATATYPE_USTRING ) then
		if( parent->call.isrtl ) then return rtlToUstr( arg )
		copyback = (symbGetParamMode( param ) = FB_PARAMMODE_BYREF) and _
		           (not typeIsConst( symbGetFullType( param ) )) and _
		           (not astIsConstant( arg )) and astCanTakeAddrOf( arg )
		return hAllocTempString( parent, arg, copyback, FB_DATATYPE_USTRING )
	elseif( paramdtype = FB_DATATYPE_STRING andalso argdtype = FB_DATATYPE_USTRING andalso _
	        parent->call.isrtl = FALSE ) then
		copyback = (symbGetParamMode( param ) = FB_PARAMMODE_BYREF) and _
		           (not typeIsConst( symbGetFullType( param ) )) and _
		           (not astIsConstant( arg )) and astCanTakeAddrOf( arg )
		return hAllocTempString( parent, arg, copyback, FB_DATATYPE_STRING )
	end if

	if( parent->call.isrtl andalso argdtype = FB_DATATYPE_USTRING andalso _
	    symbGetParamMode( param ) = FB_PARAMMODE_BYREF andalso _
	    not typeIsConst( symbGetFullType( param ) ) andalso astIsCALL( arg ) ) then
		'' A writable temporary needs a variable with a tracked destructor.
		'' Read-only runtime arguments keep the normal consume-on-call path.
		return hAllocTempString( parent, arg, FALSE, FB_DATATYPE_USTRING )
	end if

	'' Calling an rtlib function?
	if( parent->call.isrtl ) then
		'' passed byref?
		if( symbGetParamMode( param ) = FB_PARAMMODE_BYREF ) then
			select case( argdtype )
			'' rtlib functions with BYREF AS STRING parameters will
			'' automatically free temp strings (i.e. CALL results),
			'' thus we don't need to do anything manually here in
			'' that case.
			case FB_DATATYPE_STRING, FB_DATATYPE_USTRING
				if( astIsCALL( arg ) ) then
					assert( typeIsDynamicString( symbGetType( param ) ) )
					return arg
				end if

			'' Passing a fixed-length string or string literal to an
			'' rtlib function with BYREF AS STRING parameter.
			'' Optimization: Instead of creating a temp STRING to
			'' hold a copy of the string data, just create a temp
			'' string descriptor that references the existing data,
			'' but with read-only access. That's assuming the rtlib
			'' functions don't ever modify it.
			case FB_DATATYPE_CHAR, FB_DATATYPE_FIXSTR
				assert( typeIsDynamicString( symbGetType( param ) ) )
				return rtlStrAllocTempDesc( arg )
			end select
		end if
	end if

	copyback = FALSE

	if( symbGetParamMode( param ) = FB_PARAMMODE_BYREF ) then
		select case( argdtype )
		'' Fixed-length string to BYREF AS STRING param
		case FB_DATATYPE_FIXSTR
			'' must be copied to a temp STRING, which is then passed
			'' to the procedure. It may modify the given STRING,
			'' and the modified string should be copied back to the
			'' original fixed-length string after the procedure has
			'' returned.
			copyback = TRUE

			'' If the fixed-length string were a function result,
			'' then it'd be discarded and copying back wouldn't be
			'' needed. But currently we don't support returning
			'' fixed-length strings from functions.
			assert( astIsCALL( arg ) = FALSE )

		''
		'' Copy back for z/wstrings can't always be done safely.
		''
		'' If given a DEREF'ed zstring pointer, there's no way of
		'' knowing what it points to:
		''
		'' It could be a read-only string literal which we must never
		'' write to. It'd be nice right here if we could rely on
		'' CONSTness to detect that, but we can't because FB doesn't
		'' enforce CONSTness on string literals.
		''
		'' And either way, there's no way of knowing whether the given
		'' buffer will be big enough to hold the string that's supposed
		'' to be copied back.
		''
		'' Both these issues can be avoided by only copying back when
		'' given z/wstring vars, then the behaviour is consistent with
		'' other fixed length string types where the length is known.
		''

		'' ZSTRINGs too
		case FB_DATATYPE_CHAR
			'' ditto, but must exclude string literals which have
			'' CHAR type (string literals are allowed to be passed
			'' to BYREF AS STRING parameters, through an implicitly
			'' created copy, but of course the string data can't be
			'' copied back into the read-only string literal), and
			'' DEREF'ed zstring pointers, because there's no way of
			'' knowing whether we can safely copyback in this case.
			copyback = (astGetStrLitSymbol( arg ) = NULL) and _
				(not astIsDEREF( arg ))

			'' ditto
			assert( astIsCALL( arg ) = FALSE )

		'' WSTRINGs too
		case FB_DATATYPE_WCHAR
			'' ditto, and also excluding CALLs because of the
			'' special WSTRING function results (no need to copy
			'' back into function results, they'll be discarded).
			copyback = (astGetStrLitSymbol( arg ) = NULL) and _
				(not astIsDEREF( arg )) and _
				(not astIsCALL( arg ))

		'' STRING to BYREF AS STRING
		case FB_DATATYPE_STRING, FB_DATATYPE_USTRING
			'' Can pass as-is (preserving BYREF semantics) unless
			'' it's a function result, in which case a temp STRING
			'' is needed. (STRING results are special temp strings)
			if( astIsCALL( arg ) = FALSE ) then
				return arg
			end if
		end select
	end if

	'' Copy arg to temp STRING, then pass that temp
	return hAllocTempString( parent, arg, copyback )
end function

private sub hStrArgToStrPtrParam _
	( _
		byval parent as ASTNODE ptr, _
		byref n as ASTNODE, _
		byval checkrtl as integer _
	)

	if( checkrtl = FALSE ) then
		'' rtl? don't mess..
		if( parent->call.isrtl ) then
			return
		end if
	end if

	select case( astGetDatatype( n.l ) )
	case FB_DATATYPE_STRING, FB_DATATYPE_USTRING
		'' If it's a STRING function result, copy to temp STRING so
		'' that the result is automatically freed later.
		if( astIsCALL( n.l ) ) then
			n.l = hAllocTempString( parent, n.l, FALSE )
		end if

		'' *cast( [const] zstring const ptr ptr, @expr )
		'' Don't worry about preserving CONST bits, astNewARG() should have checked.
		n.l = astBuildStrPtr( n.l )

	case FB_DATATYPE_FIXSTR
		assert( astIsCALL( n.l ) = FALSE )

		n.l = astNewCONV( typeAddrOf( FB_DATATYPE_CHAR ), NULL, astNewADDROF( n.l ) )

	case FB_DATATYPE_CHAR
		n.l = astNewADDROF( n.l )

	case FB_DATATYPE_WCHAR
		'' If it's a WSTRING function result, copy to temp WSTRING so
		'' that the result is automatically freed later.
		if( astIsCALL( n.l ) ) then
			n.l = hAllocTempWstrPtr( n.l )
		else
			n.l = astNewADDROF( n.l )
		end if

	end select
end sub

private sub hBuildByrefArg( byref param as FBSYMBOL, byref n as ASTNODE )
	n.l = astNewADDROF( astRemoveNoConvCAST( n.l ) )
	'' Don't warn on CONST qualifier changes, astNewARG() should have checked
	n.l = astNewCONV( typeAddrOf( symbGetFullType( @param ) ), symbGetSubtype( @param ), n.l, AST_CONVOPT_DONTWARNCONST )
	assert( n.l )
	n.arg.mode = FB_PARAMMODE_BYVAL
end sub

private function hByrefArgNeedsTemp( byval tree as ASTNODE ptr ) as integer

	tree = astSkipConstCASTs(tree)
	if( astCanTakeAddrOf(tree) = FALSE ) then return TRUE
	'' IIF and TYPEINI expose addresses only after materializing their value.
	'' A pointer value there still owns a fresh slot, not the selected source
	'' variable's slot. Links retain the value category of their result branch.
	select case tree->class
	case AST_NODECLASS_IIF, AST_NODECLASS_TYPEINI
		return typeIsPtr(astGetFullType(tree))
	case AST_NODECLASS_LINK
		select case tree->link.ret
		case AST_LINK_RETURN_LEFT
			return hByrefArgNeedsTemp(tree->l)
		case AST_LINK_RETURN_RIGHT
			return hByrefArgNeedsTemp(tree->r)
		case else
			return FALSE
		end select
	case else
		return FALSE
	end select
end function

private sub hCheckByrefParam _
	( _
		byref param as FBSYMBOL, _
		byref n as ASTNODE, _
		byval is_byref_void as boolean _
	)

	dim as ASTNODE ptr t = any

	'' skip any casting if they won't do any conversion
	'' astSkipConstCASTs() removes CONST conversions. This is safe while
	'' generating the final AST because CONST no longer affects code generation.
	'' Parser-stage checks that must preserve a CONST conversion must not use it.
	'' Using it here fixes the crash reported in sf.net bug #910.
	t = astSkipConstCASTs( n.l )

	'' If it's a CALL returning a STRING, it actually returns a pointer,
	'' which can be passed to the BYREF param as-is
	if( astIsCALL( t ) ) then
		select case as const( astGetDataType( t ) )
		case FB_DATATYPE_STRING, FB_DATATYPE_USTRING, FB_DATATYPE_FIXSTR, _
			FB_DATATYPE_CHAR, FB_DATATYPE_WCHAR
			exit sub
		end select
	end if

	'' If given a variable/object, we can just take its address and pass
	'' that (BYREF semantics). For other expressions though (especially
	'' BOPs, CONSTs, etc.) we have to create a temp var to hold the arg's
	'' value and then pass the temp var byref.
	if( hByrefArgNeedsTemp(t) ) then
		assert( param.class = FB_SYMBCLASS_PARAM )

		''
		'' Show warning for suspicious cases where using the temp var was probably not intended.
		''
		'' For example, passing ADDROF(VAR()) to a BYREF param seems likely to be a typo,
		'' especially for functions like CLEAR (memset() but with BYREF AS ANY params).
		'' The user probably meant to pass just the VAR(), instead of having CLEAR operate on a temp var.
		'' This check seems like it would also apply to other cases,
		'' i.e. built-in GET#/PUT#/INPUT/etc. functions, user-defined functions,
		'' and also BYREF AS CONST ANY parameters (in which case
		'' it's about potentially reading from the wrong memory location).
		''
		'' For BYREF AS <CONCRETE_TYPE>, there typically already are warnings for such typos,
		'' such as "passing pointer to scalar" or "passing different pointer types",
		'' but not for BYREF AS ANY.
		''
		'' Don't warn about passing constants though, they are allowed here just like for normal BYREF parameters.
		'' An arbitrary constant is probably not meant to be passed as pointer,
		'' so using the temp var should be fine. NULL might be an exception,
		'' but should we warn specifically about passing 0? At least for CLEAR,
		'' this doesn't seem like a common typo.
		''
		if( is_byref_void and not astIsCONST( t ) ) then
			errReportWarn( FB_WARNINGMSG_BYREFTEMPVAR )
		end if

		'' The temporary is a fresh pointer slot, not an alias of caller
		'' storage. Apply safe value qualification before taking its address,
		'' so the C ABI does not need an incompatible pointer-to-pointer cast.
		dim as integer temp_dtype = n.l->dtype
		if( (is_byref_void = FALSE) andalso typeIsPtr(temp_dtype) andalso _
		    (n.l->subtype = symbGetSubtype(@param)) ) then
			var param_dtype = symbGetFullType(@param)
			if( typeGetDtAndPtrOnly(temp_dtype) = typeGetDtAndPtrOnly(param_dtype) andalso _
			    symbHasUnsafeConstAddition(param_dtype, temp_dtype) = FALSE ) then
				temp_dtype = param_dtype
			end if
		end if
		n.l = astNewASSIGN( _
			astNewVAR( symbAddTempVar( temp_dtype, n.l->subtype ) ), _
			n.l, _
			AST_OPOPT_DONTCHKPTR or AST_OPOPT_ISINI )
	end if

	'' take the address of
	hBuildByrefArg( param, n )
end sub

'' Check whether an array (could be a var/field or a paramvar itself) can be passed
'' to an array parameter.
'' 1. If the BYDESC param itself has unknown dimensions, it can accept any arrays
'' 2. If the argument array has unknown dimensions, it can be passed to any array parameter
'' 3. Otherwise (if both have known dimensions) they must have the same dimension count
private function hCheckBydescDimensions( byval param as FBSYMBOL ptr, byval arg as FBSYMBOL ptr ) as integer
	assert( param->class = FB_SYMBCLASS_PARAM )
	assert( symbIsVar( arg ) or symbIsField( arg ) )

	return (symbGetArrayDimensions( arg ) = -1) or _
		(param->param.bydescdimensions = -1) or _
		(param->param.bydescdimensions = symbGetArrayDimensions( arg ))
end function

private function hCheckByDescParam _
	( _
		byref parent as ASTNODE, _
		byref param as FBSYMBOL, _
		byref n as ASTNODE _
	) as integer

	dim as ASTNODE ptr desc_tree = any, l = any
	dim as integer arg_dtype = any, sym_dtype = any
	dim as FBSYMBOL ptr s = any, desc = any

	function = FALSE

	'' is arg a pointer?
	if( n.arg.mode = FB_PARAMMODE_BYVAL ) then
		return (symbIsByvalArray( @param ) = FALSE)
	end if

	'' for a non-indexed array reference, perform the checks
	'' on the non-indexed variable / field instead of the
	'' non-indexed array node (AST_NODECLASS_ARRAY, indexed = FALSE)
	if( astIsNIDXARRAY( n.l ) ) then
		l = n.l->l
	else
		l = n.l
	end if

	if( l = NULL ) then exit function
	arg_dtype = astGetDatatype( l )

	s = astGetSymbol( l )
	if( s = NULL ) then
		exit function
	end if

	'' The descriptor must describe storage with exactly the element
	'' representation the callee will copy and eventually destroy.
	if( symbIsByvalArray( @param ) ) then
		if( n.arg.mode <> FB_PARAMMODE_BYDESC orelse _
		    typeUnsetIsConst( astGetFullType( l ) ) <> typeUnsetIsConst( symbGetFullType( @param ) ) orelse _
		    astGetSubtype( l ) <> symbGetSubtype( @param ) orelse _
		    (typeIsConst( astGetFullType( l ) ) andalso symbByvalArrayNeedsMutableSource( @param )) ) then
			exit function
		end if
	end if

	'' same type? (don't check if it's a rtl proc, or a forward call)
	sym_dtype = symbGetType( @param )
	if( symbParamWasDeclaredAsAny( @param ) ) then
		sym_dtype = FB_DATATYPE_VOID
	end if
	if( (parent.call.isrtl = FALSE) andalso (sym_dtype <> FB_DATATYPE_VOID) ) then
		if( (typeGetClass( arg_dtype ) <> typeGetClass( sym_dtype )) or _
			(typeGetSize( arg_dtype ) <> typeGetSize( sym_dtype )) ) then
			exit function
		end if
	end if

	'' both UDT?
	if( (sym_dtype = FB_DATATYPE_STRUCT) andalso (arg_dtype = FB_DATATYPE_STRUCT) ) then
		if( l->subtype <> symbGetSubtype( @param ) ) then
			errReport( FB_ERRMSG_PARAMTYPEMISMATCHAT )
			exit function
		end if
	end if

	if( astIsVAR( l ) ) then
		assert( symbIsVar( s ) )

		'' BYDESC param passed to BYDESC param?
		if( symbIsParamVarByDesc( s ) ) then
			if( hCheckBydescDimensions( @param, s ) = FALSE ) then
				exit function
			end if

			'' it's a pointer, but it will be seen as anything else
			'' (ie: "array() as string"), so, remap the type
			assert( symbIsStruct( s->var_.array.desctype ) and symbIsDescriptor( s->var_.array.desctype ) )
			astSetType( l, typeAddrOf( FB_DATATYPE_STRUCT ), s->var_.array.desctype )

			if( astIsNIDXARRAY( n.l ) ) then
				astDelNode( n.l )
				n.l = l
			end if

			return TRUE
		end if

		'' Variable: If it's an array, then it will have an array descriptor,
		'' except if it's still incomplete (during initialization of array with
		'' ellipsis)
		desc = symbGetArrayDescriptor( s )
		if( desc ) then
			if( hCheckBydescDimensions( @param, s ) = FALSE ) then
				exit function
			end if

			astDelTree( n.l )
			n.l = astNewADDROF( astNewVAR( desc ) )
			return TRUE
		end if

	elseif( astIsFIELD( l ) ) then
		assert( symbIsField( s ) )

		if( symbIsDynamic( s ) ) then
			if( hCheckBydescDimensions( @param, s ) = FALSE ) then
				exit function
			end if

			'' Dynamic array fields: If an access to the fake array field is given,
			'' how to build the access to descriptor? The FIELD node may be optimized
			'' already, and there probably is no way to tell the UDT access expression
			'' apart from the field offset expression.
			''
			'' Luckily the fake dynamic array field is given the same field offset as
			'' the descriptor, so the expressions would be the same, except for the
			'' data types, which we can fix up here though.
			desc = symbGetArrayDescriptor( s )
			astSetType( l, symbGetFullType( desc ), symbGetSubtype( desc ) )

			if( astIsNIDXARRAY( n.l ) ) then
				astDelNode( n.l )
			end if

			'' + the implicit ADDROF
			l = astNewADDROF( l )
			n.l = l
			return TRUE

		elseif( symbGetArrayDimensions( s ) > 0 ) then
			if( hCheckBydescDimensions( @param, s ) = FALSE ) then
				exit function
			end if

			if( astIsNIDXARRAY( n.l ) = FALSE ) then
				return FALSE
			end if

			astDelNode( n.l )

			'' Static array field: Create a temp array descriptor
			desc = hAllocTempArrayDesc( s, l, desc_tree )
			l = astNewLINK( astNewADDROF( astNewVAR( desc ) ), desc_tree, AST_LINK_RETURN_LEFT )
			n.l = l
			return TRUE
		end if
	end if
end function

'':::::
private function hCheckVarargParam _
	( _
		byval parent as ASTNODE ptr, _
		byref n as ASTNODE _
	) as integer

	dim as integer arg_dtype = astGetDatatype( n.l )

	select case as const typeGetClass( arg_dtype )
	'' var-len string? check..
	case FB_DATACLASS_STRING
		hStrArgToStrPtrParam( parent, n, FALSE )

	case FB_DATACLASS_INTEGER
		select case arg_dtype
		'' w|zstring? ditto..
		case FB_DATATYPE_CHAR, FB_DATATYPE_WCHAR
			hStrArgToStrPtrParam( parent, n, FALSE )

		case else
			'' C promotes every integer type narrower than int to int when all
			'' its values fit. These targets use a 32-bit C int, so both signed
			'' and unsigned 8- and 16-bit arguments fit without changing value.
			if( typeGetSize( arg_dtype ) < 4 ) then
				'' Native C performs the unsigned byte/short promotion itself.
				'' Keeping that operand type lets its format checker retain the
				'' original unsigned range. Explicit source LONG casts already
				'' have LONG type here and keep their own format diagnostics.
				if( ((env.clopt.backend = FB_BACKEND_GCC) orelse (env.clopt.backend = FB_BACKEND_CLANG)) andalso _
				    ((arg_dtype = FB_DATATYPE_UBYTE) orelse (arg_dtype = FB_DATATYPE_USHORT)) ) then
					return TRUE
				end if
				n.l = astNewCONV( FB_DATATYPE_LONG, NULL, n.l )
			end if
		end select

	case FB_DATACLASS_FPOINT
		'' float? convert it to double (C ABI)
		if( arg_dtype = FB_DATATYPE_SINGLE ) then
			n.l = astNewCONV( FB_DATATYPE_DOUBLE, NULL, n.l )
		end if

	case FB_DATACLASS_UDT
		'' C variadic arguments may carry aggregates by value. Their layout and
		'' register classification are preserved by the selected call backend.
		'' The GAS32 stack emitter needs the aggregate byte count to copy it.
		n.arg.lgt = symbGetSizeOf( astGetSubType( n.l ) )

	case else
		errReport( FB_ERRMSG_PARAMTYPEMISMATCHAT )
		return FALSE
	end select

	return TRUE

end function

private sub hCheckVoidParam _
	( _
		byval parent as ASTNODE ptr, _
		byref param as FBSYMBOL, _
		byref n as ASTNODE _
	)

	if( n.arg.mode = FB_PARAMMODE_BYVAL ) then
		'' check strings passed BYVAL
		hStrArgToStrPtrParam( parent, n, FALSE )
		return
	end if

	'' another quirk: constants, pass byval even if BYVAL wasn't given
	if( env.clopt.lang <> FB_LANG_QB ) then
		if( astIsCONST( n.l ) or astIsOFFSET( n.l ) ) then
			return
		end if
	end if

	'' pass BYREF, check if a temp param isn't needed
	assert( symbIsProc( parent->sym ) )
	hCheckByrefParam( param, n, TRUE )
end sub

private function hCheckStrParam _
	( _
		byval parent as ASTNODE ptr, _
		byref param as FBSYMBOL, _
		byref n as ASTNODE _
	) as integer

	dim as integer argdtype = astGetDatatype( n.l )

	'' check arg type
	select case as const( argdtype )
	case FB_DATATYPE_STRING, FB_DATATYPE_USTRING, FB_DATATYPE_FIXSTR

	'' a z|wstring?
		exit select
	case FB_DATATYPE_CHAR, FB_DATATYPE_WCHAR

	'' not a string?
		exit select
	case else
		errReport( FB_ERRMSG_PARAMTYPEMISMATCHAT )
		return FALSE
	end select

	n.l = hCheckArgForStringParam( parent, @param, n.l )
	'' A redeclared runtime helper can reject the descriptor conversion.
	'' Preserve that failure before inspecting or taking the argument address.
	if( n.l = NULL ) then
		return FALSE
	end if

	select case( symbGetParamMode( @param ) )
	'' BYREF AS STRING? Do the implicit address-of
	case FB_PARAMMODE_BYREF
		'' Unless it's a STRING function result, then it already is a
		'' pointer implicitly
		if( astIsCALL( n.l ) = FALSE ) then
			hBuildByrefArg( param, n )
		end if
	'' BYVAL AS STRING? Ditto (STRINGs are non-trivial, so a temp copy is
	'' passed BYREF implicitly)
	case FB_PARAMMODE_BYVAL
		hBuildByrefArg( param, n )
	case else
		'' Scalar STRING parameters can only be declared BYREF or BYVAL.
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return FALSE
	end select

	return TRUE
end function

private sub hByteByByte( byref param as FBSYMBOL, byref n as ASTNODE )
	'' UDT in memory, push byte-by-byte, by setting ASTNODE.arg.lgt,
	'' telling irEmitPUSHARG() to push this arg to stack byte-by-byte.
	'' Note: No rounding, to prevent overruns in the ASM
	n.arg.lgt = symbGetSizeOf( symbGetSubtype( @param ) )
end sub

private sub hUDTPassByval _
	( _
		byref param as FBSYMBOL, _
		byref n as ASTNODE, _
		byval semantic_source_range as AST_SEMANTIC_SOURCE_RANGE ptr _
	)

	dim as FBSYMBOL ptr tmp = any
	dim as ASTNODE ptr t = any
	dim as integer is_ctorcall = any

	t = astSkipNoConvCAST( n.l )

	'' no dtor, copy-ctor or virtual members?
	if( symbCompIsTrivial( symbGetSubtype( @param ) ) ) then
		if( astIsCALL( t ) ) then
			n.l = astRemoveNoConvCAST( n.l )
			assert( astIsCALL( n.l ) )
			if( symbProcReturnsOnStack( n.l->sym ) orElse _
			    symbIsGAS32CLongDoubleCAbiResult( n.l->sym ) ) then
				'' Copy from the caller-owned result slot.
				n.l = astBuildCallResultVar( n.l )
				hByteByByte( param, n )
			else
				assert( symbIsReturnByRef( n.l->sym ) = FALSE )
				'' CALL with result in registers, patch the type
				astSetType( n.l, symbGetProcRealType( n.l->sym ), _
						symbGetProcRealSubtype( n.l->sym ) )
			end if
		else
			'' not a CALL, so it must be an UDT in memory
			hByteByByte( param, n )
		end if

		exit sub
	end if

	'' Non-trivial type, pass a pointer to a temp copy (implicit BYREF)
	tmp = symbAddTempVar( symbGetFullType( @param ), symbGetSubtype( @param ) )
	astDtorListAdd( tmp )

	if( astIsTYPEINI( t ) ) then
		'' TYPEINI (e.g. from parameter initializer), assign to the temp
		'' directly (it will probably always be a ctor call too, since
		'' the parameter initializer wouldn't have allowed anything else)
		n.l = astRemoveNoConvCAST( n.l )
		assert( astIsTYPEINI( n.l ) )
		n.l = astNewLINK( astTypeIniFlush( tmp, n.l, TRUE, AST_OPOPT_ISINI ), astNewVAR( tmp ), AST_LINK_RETURN_RIGHT )
	else
		'' Otherwise, call a constructor
		n.l = astBuildImplicitCtorCallEx( @param, n.l, n.arg.mode, is_ctorcall )
		if( is_ctorcall ) then
			fbSemanticModelExportArgumentConstructor(@param, n.l->sym, semantic_source_range)
			'' Wrap in a CALLCTOR again just for fun
			n.l = astNewCALLCTOR( astPatchCtorCall( n.l, astNewVAR( tmp ) ), astNewVAR( tmp ) )
		else
			'' Shallow copy, and return a VAR access on the temp var
			n.l = astNewLINK( _
				astNewASSIGN( astNewVAR( tmp ), n.l, AST_OPOPT_ISINI ), _
				astNewVAR( tmp ), _
				AST_LINK_RETURN_RIGHT )
		end if
	end if

	hBuildByrefArg( param, n )

end sub

private function hImplicitCtor _
	( _
		byref param as FBSYMBOL, _
		byref n as ASTNODE, _
		byval semantic_source_range as AST_SEMANTIC_SOURCE_RANGE ptr _
	) as integer

	static as integer rec_cnt = 0
	dim as ASTNODE ptr arg = any
	dim as FBSYMBOL ptr tmp = any
	dim as integer is_ctorcall = any

	if( symbHasCtor( @param ) = FALSE ) then
		return FALSE
	end if

	'' recursion? (astBuildImplicitCtorCallEx() will call astNewARG() with the same expr)
	if( rec_cnt <> 0 ) then
		return FALSE
	end if

	'' try calling any ctor with the expression
	rec_cnt += 1
	arg = astBuildImplicitCtorCallEx( @param, n.l, n.arg.mode, is_ctorcall )
	rec_cnt -= 1

	if( is_ctorcall = FALSE ) then
		'' No implicit construction possible, n->l is not changed
		return FALSE
	end if

	tmp = symbAddTempVar( symbGetFullType( @param ), symbGetSubtype( @param ) )
	astDtorListAdd( tmp )

	'' Using a CALLCTOR, to allow hUDTPassByval() to reuse this ctor call if possible
	'' (instead of making another temp copy)
	n.l = astNewCALLCTOR( astPatchCtorCall( arg, astNewVAR( tmp ) ), astNewVAR( tmp ) )

	if( symbGetParamMode( @param ) = FB_PARAMMODE_BYVAL ) then
		'' Trivial UDTs bypass the temporary-copy path in hUDTPassByval(),
		'' but this already-selected conversion still calls its constructor.
		if( symbCompIsTrivial( symbGetSubtype( @param ) ) ) then
			fbSemanticModelExportArgumentConstructor(@param, arg->sym, semantic_source_range)
		end if
		hUDTPassByval( param, n, semantic_source_range )
	else
		fbSemanticModelExportArgumentConstructor(@param, arg->sym, semantic_source_range)
		hBuildByrefArg( param, n )
	end if

	return TRUE
end function

'':::::
private function hCheckUDTParam _
	( _
		byref param as FBSYMBOL, _
		byref n as ASTNODE, _
		byval semantic_source_range as AST_SEMANTIC_SOURCE_RANGE ptr _
	) as integer

	dim as FBSYMBOL ptr tmp = any

	'' not another UDT?
	if( astGetDatatype( n.l ) <> FB_DATATYPE_STRUCT ) then
		if( hImplicitCtor( param, n, semantic_source_range ) = FALSE ) then
			errReport( FB_ERRMSG_PARAMTYPEMISMATCHAT )
			return FALSE
		end if
		return TRUE
	end if

	'' check for invalid UDT's (different subtypes)
	if( n.l->subtype <> symbGetSubtype( @param ) ) then
		'' param is not a base type of arg?
		if( symbGetUDTBaseLevel( n.l->subtype, symbGetSubtype( @param ) ) = 0 ) then
			'' no ctor in the param's type?
			if( hImplicitCtor( param, n, semantic_source_range ) = FALSE ) then
				'' no cast operator?
				n.l = astNewCONV( symbGetType( @param ), symbGetSubtype( @param ), n.l )
				if( n.l = NULL ) then
					errReport( FB_ERRMSG_PARAMTYPEMISMATCHAT )
					return FALSE
				end if
			else
				'' Found matching param.ctor to create param from arg
				return TRUE
			end if
		'' cast to the base type
		else
			n.l = astNewCONV( symbGetType( @param ), symbGetSubtype( @param ), n.l )
			if( n.l = NULL ) then
				errReport( FB_ERRMSG_PARAMTYPEMISMATCHAT )
				return FALSE
			end if
		end if
	end if

	select case symbGetParamMode( @param )
	'' byref param?
	case FB_PARAMMODE_BYREF
		n.l = astRemoveNoConvCAST( n.l )
		if( n.l = NULL ) then
			errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
			return FALSE
		end if

		if( astIsCALL( n.l ) ) then
			if( symbProcReturnsOnStack( n.l->sym ) = FALSE ) then
				assert( symbIsRef( n.l->sym ) = FALSE )

				'' Returning in registers, passed to a BYREF param
				'' Create a temp var and pass that
				tmp = symbAddTempVar( astGetDatatype( n.l ), n.l->subtype )

				'' No need to bother doing astDtorListAdd()
				assert( symbHasDtor( tmp ) = FALSE )

				n.l = astNewLINK( _
					astNewASSIGN( astBuildVarField( tmp ), n.l, AST_OPOPT_DONTCHKOPOVL or AST_OPOPT_ISINI ), _
					astNewADDROF( astBuildVarField( tmp ) ), _
					AST_LINK_RETURN_RIGHT )
				n.arg.mode = FB_PARAMMODE_BYVAL
				return TRUE
			end if
		end if

		hBuildByrefArg( param, n )

	'' set the length if it's being passed by value
	case FB_PARAMMODE_BYVAL
		hUDTPassByval( param, n, semantic_source_range )
		if( n.l = NULL ) then
			errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
			return FALSE
		end if
	case else
		'' UDT parameters cannot use descriptor or variadic modes here.
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return FALSE
	end select

	return TRUE
end function

'':::::
'' Parameter checking is one ordered pass over the language's calling rules.
''
private function hCheckParam _
	( _
		byval parent as ASTNODE ptr, _
		byval param as FBSYMBOL ptr, _
		byval n as ASTNODE ptr, _
		byval semantic_source_range as AST_SEMANTIC_SOURCE_RANGE ptr = NULL _
	) as integer

	dim as integer param_dtype = any, arg_dtype = any

	'' Error recovery must not pass an incomplete call or argument into the
	'' type-conversion path below.
	if( (parent = NULL) orelse (parent->sym = NULL) orelse _
	    (param = NULL) orelse (n = NULL) orelse (n->l = NULL) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit function
	end if

	'' string concatenation is delayed for optimization reasons..
	n->l = astUpdStrConcat( n->l )
	if( n->l = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return FALSE
	end if

	'' strip the non-type flags
	param_dtype = symbGetType( param )
	arg_dtype   = astGetDatatype( n->l )

	if( n->arg.mode = FB_PARAMMODE_BYVALARRAY ) then
		if( symbIsByvalArray( param ) = FALSE ) then
			errReport( FB_ERRMSG_PARAMTYPEMISMATCHAT )
			return FALSE
		end if
		n->arg.mode = FB_PARAMMODE_BYDESC
	elseif( symbGetParamMode( param ) = FB_PARAMMODE_BYVAL ) then
		'' Once selected, an explicit BYVAL uses the same conversions
		'' and copy construction as an unmarked value argument.
		if( n->arg.mode = FB_PARAMMODE_BYVAL ) then n->arg.mode = INVALID
	end if

	'' Diagnose the selected argument before conversions hide its original
	'' qualifiers. A value temporary has no caller-owned slot to alias; real
	'' BYREF results and variables retain their storage and the stricter check.
	if( symbGetSubtype(param) = astGetSubtype(n->l) ) then
		dim as FB_PARAMMODE qualification_mode = symbGetParamMode(param)
		if( n->arg.mode = FB_PARAMMODE_BYVAL ) then
			qualification_mode = FB_PARAMMODE_BYVAL
		elseif( qualification_mode = FB_PARAMMODE_BYREF ) then
			if( hByrefArgNeedsTemp(n->l) ) then qualification_mode = FB_PARAMMODE_BYVAL
		end if
		if( symbHasUnsafeConstAddition(symbGetFullType(param), astGetFullType(n->l), qualification_mode) ) then
			errReportWarn( FB_WARNINGMSG_UNSAFECONSTADDITION )
		end if
	end if

	'' An incomplete object can only cross a call boundary by reference.
	if( astTypeIsIncompleteValue( arg_dtype ) ) then
		if( (symbGetParamMode( param ) <> FB_PARAMMODE_BYREF) or _
		    (n->arg.mode = FB_PARAMMODE_BYVAL) ) then
			errReport( FB_ERRMSG_INCOMPLETETYPE )
			return FALSE
		end if
	end if

	select case symbGetParamMode( param )
	'' by descriptor?
	case FB_PARAMMODE_BYDESC
		if( hCheckByDescParam( *parent, *param, *n ) = FALSE ) then
			errReport( FB_ERRMSG_PARAMTYPEMISMATCHAT )
			return FALSE
		end if

		return TRUE

	'' vararg?
	case FB_PARAMMODE_VARARG
		return hCheckVarargParam( parent, *n )

	case FB_PARAMMODE_BYREF
		'' as any?
		if( (param_dtype = FB_DATATYPE_VOID) or symbParamWasDeclaredAsAny( param ) ) then
			hCheckVoidParam( parent, *param, *n )
			return TRUE
		end if

		'' passing a BYVAL ptr to an BYREF arg?
		if( n->arg.mode = FB_PARAMMODE_BYVAL ) then
			if( (typeGetClass( arg_dtype ) <> FB_DATACLASS_INTEGER) or _
				(typeGetSize( arg_dtype ) <> env.pointersize) ) then
				errReport( FB_ERRMSG_PARAMTYPEMISMATCHAT )
				return FALSE
			end if
			return TRUE
		end if

		'' Passing a bitfield arg to a byref param? Can't be allowed,
		'' @udt.bitfield isn't possible either...
		if( astIsBITFIELD( n->l ) ) then
			errReport( FB_ERRMSG_PARAMTYPEMISMATCHAT )
			return FALSE
		end if

	case FB_PARAMMODE_BYVAL
		'' Scalar BYVAL parameters are handled by the type checks below.
		exit select

	case else
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return FALSE
	end select

	'' UDT arg? convert to param type if possible (including strings)
	select case arg_dtype
	case FB_DATATYPE_STRUCT ', FB_DATATYPE_CLASS
		'' try implicit constructor and casting op overloading
		dim as integer err_num = any
		dim as FBSYMBOL ptr proc = any

		'' try constructor first - but only if byval parameter and not a pointer
		if( (symbGetParamMode( param ) = FB_PARAMMODE_BYVAL) andalso _
		    (typeIsPtr( symbGetType(param)) = FALSE) ) then
			proc = symbFindCtorOvlProc( symbGetSubtype( param ), n->l, symbGetParamMode( param ), _
			                            @err_num, FB_SYMBFINDOPT_NO_CAST )

			if( proc <> NULL ) then
				return hCheckUDTParam( *param, *n, semantic_source_range )
			end if
		end if

		'' try implicit casting op overloading
		proc = symbFindCastOvlProc( symbGetFullType( param ), symbGetSubtype( param ), _
		                            n->l, @err_num )

		if( proc <> NULL ) then
			static as integer rec_cnt = 0
			'' recursion? (astBuildCall() will call newARG with the same expr)
			if( rec_cnt = 0 ) then
				'' build a proc call
				rec_cnt += 1
				n->l = astBuildCall( proc, n->l )
				rec_cnt -= 1
				if( n->l = NULL ) then
					errReport( FB_ERRMSG_PARAMTYPEMISMATCHAT )
					return FALSE
				end if

				arg_dtype = astGetDatatype( n->l )
			end if
		end if
	end select

	assert( param_dtype <> FB_DATATYPE_FIXSTR )

	select case( param_dtype )
	'' string param?
	case FB_DATATYPE_STRING, FB_DATATYPE_USTRING
		return hCheckStrParam( parent, *param, *n )

	'' z/wstring param?
	case FB_DATATYPE_CHAR, FB_DATATYPE_WCHAR
		assert( symbGetParamMode( param ) = FB_PARAMMODE_BYREF )

		'' arg must be a string too (for z/wstring: it doesn't matter
		'' whether it's a DEREF or not, since DEREF can be handled as
		'' string just fine)
		select case( arg_dtype )
		case FB_DATATYPE_STRING, FB_DATATYPE_USTRING, FB_DATATYPE_FIXSTR, _
			FB_DATATYPE_CHAR, FB_DATATYPE_WCHAR
			'' Rest will be handled below
		case else
			errReport( FB_ERRMSG_PARAMTYPEMISMATCHAT )
			return FALSE
		end select

	'' UDT param? check if the same, can't convert
	case FB_DATATYPE_STRUCT
		return hCheckUDTParam( *param, *n, semantic_source_range )
	end select

	select case as const arg_dtype
	'' string arg? check z- and w-string ptr params
	case FB_DATATYPE_STRING, FB_DATATYPE_USTRING, FB_DATATYPE_FIXSTR, _
		FB_DATATYPE_CHAR, FB_DATATYPE_WCHAR

		select case param_dtype
		'' zstring ptr / zstring param?
		case typeAddrOf( FB_DATATYPE_CHAR ), FB_DATATYPE_CHAR
			select case arg_dtype
			case FB_DATATYPE_WCHAR
				'' if it's a wstring param, convert..
				if( parent->call.isrtl and (parent->sym->stats and FB_SYMBSTATS_UTF8ARGS) ) then
					n->l = rtlToUstr( n->l )
				else
					n->l = rtlToStr( n->l, FALSE )
				end if
			case FB_DATATYPE_FIXSTR
				'' if it's a fixed length string, make a copy
				'' because STRING*N is not guaranteed to have
				'' a null terminator
				n->l = hAllocTempString( parent, n->l, TRUE )
			end select

		'' wstring ptr / wstring?
		case typeAddrOf( FB_DATATYPE_WCHAR ), FB_DATATYPE_WCHAR
			'' if it's not a wstring param, convert..
			if( arg_dtype <> FB_DATATYPE_WCHAR ) then
				n->l = rtlToWstr( n->l, FALSE )
			end if

		case else
			errReport( FB_ERRMSG_PARAMTYPEMISMATCHAT )
			return FALSE
		end select

		if( n->l = NULL ) then
			errReport( FB_ERRMSG_PARAMTYPEMISMATCHAT )
			return FALSE
		end if

		hStrArgToStrPtrParam( parent, *n, TRUE )
		if( n->l = NULL ) then
			errReport( FB_ERRMSG_PARAMTYPEMISMATCHAT )
			return FALSE
		end if

		if( typeIsPtr( param_dtype ) = FALSE ) then
			n->l = astNewDEREF( n->l )
			if( n->l = NULL ) then
				errReport( FB_ERRMSG_PARAMTYPEMISMATCHAT )
				return FALSE
			end if
		end if

		arg_dtype = astGetDatatype( n->l )

	'' UDT? implicit casting failed, can't convert..
	case FB_DATATYPE_STRUCT ', FB_DATATYPE_CLASS
		errReport( FB_ERRMSG_PARAMTYPEMISMATCHAT )
		return FALSE
	end select

	'' enum args are only allowed to be passed to enum or int params
	if( (param_dtype = FB_DATATYPE_ENUM) orelse (arg_dtype = FB_DATATYPE_ENUM) ) then
		if( typeGetClass( param_dtype ) <> typeGetClass( arg_dtype ) ) then
			errReportWarn( FB_WARNINGMSG_IMPLICITCONVERSION )
		end if
	end if

	'' pointer checking
	if( typeIsPtr( param_dtype ) ) then
		if( astPtrCheck( param->typ, param->subtype, param->param.mode, n->l ) = FALSE ) then
			if( typeIsPtr( arg_dtype ) = FALSE ) then
				errReportWarn( FB_WARNINGMSG_PASSINGSCALARASPTR )
			else
				'' if both are UDT, a base arg can't be passed to a derived param
				if( typeGetDtOnly( param_dtype ) = FB_DATATYPE_STRUCT andalso typeGetDtOnly( arg_dtype ) = FB_DATATYPE_STRUCT ) then
					if( symbGetUDTBaseLevel( symbGetSubtype( param ), astGetSubType( n->l ) ) > 0 ) then
						errReport( FB_ERRMSG_INVALIDDATATYPES )
						return FALSE
					else
						errReportWarn( FB_WARNINGMSG_PASSINGDIFFPOINTERS )
					end if
				else
					errReportWarn( FB_WARNINGMSG_PASSINGDIFFPOINTERS )
				end if
			end if
		end if
	elseif( typeIsPtr( arg_dtype ) ) then
		errReportWarn( FB_WARNINGMSG_PASSINGPTRTOSCALAR )
	end if

	'' If types are still different, then try to convert the arg to the
	'' param's type. This is important for astLoadCALL() which determines
	'' the number of bytes to push/pop based on the ARG dtypes, and also
	'' helps the GCC/LLVM backends, which need to emit code with proper
	'' types to avoid errors/warnings from GCC/LLVM, unlike the ASM backend.
	if( (param_dtype <> arg_dtype) or (param->subtype <> n->l->subtype) ) then
		'' Cannot pass BYREF if different size/class, but we do allow
		'' passing INTEGER vars to BYREF AS UINTEGER params etc.
		if( (typeGetSize( param_dtype ) <> typeGetSize( arg_dtype )) or _
			(typeGetClass( param_dtype ) <> typeGetClass( arg_dtype ))    ) then
			if( symbGetParamMode( param ) = FB_PARAMMODE_BYREF ) then
				'' Different size/dclass; can't allow passing BYREF
				'' if it's a var because the pointer types are
				'' incompatible. But if it's not a var then it's ok
				'' because hCheckByrefParam() will copy the arg into
				'' a temp var of the proper type.
				if( astCanTakeAddrOf( astSkipNoConvCAST( n->l ) ) ) then
					errReport( FB_ERRMSG_PARAMTYPEMISMATCHAT )
					return FALSE
				end if
			end if
		end if

		n->l = astNewCONV( symbGetFullType( param ), symbGetSubtype( param ), n->l )
		if( n->l = NULL ) then
			errReport( FB_ERRMSG_INVALIDDATATYPES )
			return FALSE
		end if
		arg_dtype = astGetDatatype( n->l )
	end if

	'' byref arg? check if a temp param isn't needed
	if( symbGetParamMode( param ) = FB_PARAMMODE_BYREF ) then
		assert( symbIsProc( parent->sym ) )
		hCheckByrefParam( *param, *n, FALSE )
		'' it's an implicit pointer
	end if

	return TRUE

end function

private function hCreateOptArg( byval param as FBSYMBOL ptr ) as ASTNODE ptr
	dim as ASTNODE ptr tree = symbGetParamOptExpr( param )

	if( tree = NULL ) then
		return NULL
	end if

	'' make a clone
	'' Note: Cannot assume TYPEINI here, because of RTL functions with
	'' other initializer expressions
	if( astIsTYPEINI( tree ) ) then
		tree = astTypeIniClone( tree )

		'' Try to remove the TYPEINI if it was just used as a wrapper
		'' to handle temp vars
		tree = astTypeIniTryRemove( tree )
	else
		tree = astCloneTree( tree )
	end if

	return tree
end function

'':::::
function astAddOwnedArg _
	( _
		byval callnode as ASTNODE ptr, _
		byval expr as ASTNODE ptr, _
		byval dtype as integer, _
		byval mode as integer, _
		byval source_range as AST_SEMANTIC_SOURCE_RANGE ptr _
	) as boolean

	if( callnode = NULL ) then
		astDelTree( expr )
		return FALSE
	end if

	'' A rejected qualifier can fail before astNewARG links the expression.
	'' Once linked, the CALL owns it even if later conversion fails. Pascal
	'' appends to the tail while the other conventions prepend to the head.
	var first = callnode->r
	var last = callnode->call.argtail
	if( astNewARG( callnode, expr, dtype, mode, source_range ) <> NULL ) then return TRUE
	if( (callnode->r = first) andalso (callnode->call.argtail = last) ) then astDelTree( expr )
	return FALSE
end function

function astNewARG _
	( _
		byval parent as ASTNODE ptr, _
		byval arg as ASTNODE ptr, _
		byval dtype as integer, _
		byval mode as integer, _
		byval semantic_source_range as AST_SEMANTIC_SOURCE_RANGE ptr _
	) as ASTNODE ptr

	dim as ASTNODE ptr n = any
	dim as FBSYMBOL ptr sym = any, param = any
	dim as ulongint semantic_dtor_generation = ast.dtorlistgeneration
	dim as integer semantic_defaulted = (arg = NULL)
	dim as longint semantic_argument = 0
	if( arg <> NULL ) then
		semantic_argument = arg->semantic_expression
	end if

	if( parent = NULL ) then
		return NULL
	end if

	sym = parent->sym
	if( sym = NULL ) then
		return NULL
	end if

	if( parent->call.args >= sym->proc.params ) then
		param = symbGetProcTailParam( sym )
	else
		param = parent->call.currarg
	end if
	'' Extra arguments can reach this helper during error recovery.
	if( param = NULL ) then
		return NULL
	end if

	'' optional/default?
	if( arg = NULL ) then
		arg = hCreateOptArg( param )

		'' still NULL? then hCreateOptArg() failed
		if( arg = NULL ) then
			return NULL
		end if
	end if

	if( dtype = FB_DATATYPE_INVALID ) then
		dtype = astGetFullType( arg )
	end if
	if( (semantic_defaulted = FALSE) andalso (semantic_source_range <> NULL) ) then
		if( (symbGetParamMode(param) = FB_PARAMMODE_BYREF) or _
		    ((symbGetParamMode(param) = FB_PARAMMODE_BYDESC) andalso (symbIsByvalArray(param) = FALSE)) ) then
			fbSemanticModelSetAccess(arg, "byref")
		end if
	end if

	'' Complain about const arg passed to non-const non-byval param,
	'' unless it's a RTL function or the instance arg of a ctor/dtor call.
	'' (ctors/dtors should be able to operate even on const objects, because
	'' a ctor that can't initialize the object would be useless, and after
	'' dtors run the object is dead anyways, so modifications made by the
	'' dtor don't matter)
	if( ((not symbIsInstanceParam( param )) or _
		((sym->pattrib and FB_PROCATTRIB_NOTHISCONSTNESS) = 0)) ) then
		dim as FB_PARAMMODE qualification_mode = symbGetParamMode( param )
		if( symbIsByvalArray( param ) ) then qualification_mode = FB_PARAMMODE_BYVAL
		if( symbCheckConstAssignTopLevel( symbGetFullType( param ), dtype, qualification_mode ) = FALSE ) then
			if( symbIsInstanceParam( param ) ) then
				errReportParam( parent->sym, 0, NULL, FB_ERRMSG_CONSTUDTTONONCONSTMETHOD )
			else
				errReportParam( parent->sym, parent->call.args+1, NULL, FB_ERRMSG_ILLEGALASSIGNMENT )
			end if
			return NULL
		end if
	end if

	'' alloc new node
	n = astNewNode( AST_NODECLASS_ARG, FB_DATATYPE_INVALID )

	n->sym = param
	n->l = arg
	n->arg.mode = mode
	n->arg.lgt = 0
	n->arg.semantic_defaulted = semantic_defaulted

	'' Add ARGs to the CALL in the order they'll be pushed
	if( symbGetProcMode( sym ) = FB_FUNCMODE_PASCAL ) then
		'' Pascal, push as-is, this ARG is added to the end of the list
		if( parent->r = NULL ) then
			parent->r = n
		else
			parent->call.argtail->r = n
		end if
		parent->call.argtail = n
		n->r = NULL
	else
		'' Non-pascal, push in reverse order,
		'' this ARG is added to the front of the list
		if( parent->r = NULL ) then
			parent->call.argtail = n
		end if
		n->r = parent->r
		parent->r = n
	end if

	errPushParamLocation( parent->sym, -1, parent->call.args+1, NULL )

	''
	if( hCheckParam( parent, param, n, semantic_source_range ) = FALSE ) then
		errPopParamLocation( )
		return NULL
	end if

	errPopParamLocation( )
	'' Retain the selected caller expression before conversion and subsequent
	'' optimization replace its AST. The argument owns only an observation ID;
	'' its expression tree continues through the existing ownership rules.
	fbSemanticModelAttachExpression(n, semantic_argument)
	'' Argument conversion can create temporaries after cExpression() has
	'' already returned, especially for statement calls. Retain their actual
	'' expression range before astAdd() flushes the destruction list.
	if( semantic_source_range <> NULL ) then
		fbSemanticModelAssociateTemporaryDestructorsForRange(semantic_dtor_generation, semantic_source_range)
	end if

	''
	parent->call.args += 1

	if( parent->call.args < sym->proc.params ) then
		parent->call.currarg = symbGetParamNext( parent->call.currarg )
	end if
	return n

end function

sub astReplaceInstanceArg _
	( _
		byval parent as ASTNODE ptr, _
		byval expr as ASTNODE ptr, _
		byval mode as integer _
	)

	dim as FBSYMBOL ptr sym = any, param = any
	dim as ASTNODE ptr n = any

	'' The replacement belongs to this call. Validate the instance slot
	'' before disconnecting the old expression, even during error recovery.
	if( (parent = NULL) orelse (astIsCALL( parent ) = FALSE) orelse _
	    (parent->sym = NULL) orelse (expr = NULL) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		astDelTree( expr )
		exit sub
	end if
	sym = parent->sym

	'' For PASCAL procs, THIS will be the first ARG;
	'' for others, it will be the last
	if( symbGetProcMode( sym ) = FB_FUNCMODE_PASCAL ) then
		n = parent->r
	else
		n = parent->call.argtail
	end if

	param = symbGetProcHeadParam( sym )
	if( (n = NULL) orelse (param = NULL) orelse _
	    (symbIsInstanceParam( param ) = FALSE) orelse (n->sym <> param) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		astDelTree( expr )
		exit sub
	end if

	'' Delete the old argument expression
	astDelTree( n->l )

	n->l = expr
	n->arg.mode = mode
	n->arg.lgt = 0

	hCheckParam( parent, param, n )
end sub

'' end of ast/nodes/ast-node-arg.bas
