'' Project: FreeBASIC compiler - typed syntax tree nodes
'' -----------------------------------------
''
'' File: ast/nodes/ast-node-assign.bas
''
'' Purpose:
''
''     Build and lower AST assignment nodes.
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

'' AST assignment nodes
'' l = destine; r = source
''
'' chng: sep/2004 written [v1ctor]

#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "backend/ir.bi"
#include once "runtime/rtl.bi"
#include once "ast/ast.bi"
#include once "tooling/semantic-numeric-conversions.bi"

private function hCheckStringOps _
	( _
		byval l as ASTNODE ptr, _
		byval ldclass as FB_DATACLASS, _
		byval r as ASTNODE ptr _
	) as integer

	dim as ASTNODE ptr other = any

	function = FALSE

	'' Other operand must be a z/wstring then
	'' (since they're not both strings)
	if( ldclass = FB_DATACLASS_STRING ) then
		other = r
	else
		other = l
	end if

	select case( astGetDataType( other ) )
	case FB_DATATYPE_CHAR, FB_DATATYPE_WCHAR
		exit select

	case else
		exit function
	end select

	function = TRUE
end function

'':::::
private function hCheckUDTOps _
	( _
		byval l as ASTNODE ptr, _
		byref r as ASTNODE ptr, _
		byval no_upcast as integer _
	) as integer

	function = FALSE

	'' l node must be an UDT's,
	if( astGetDataType( l ) <> FB_DATATYPE_STRUCT ) then
		exit function
	else
		'' "udtfunct() = udt" is not allowed, l node must be a variable
		if( l->class = AST_NODECLASS_CALL ) then
			exit function
		end if
	end if

	'' is r an UDT?
	if( astGetDataType( r ) <> FB_DATATYPE_STRUCT ) then
		exit function
	end if

	'' different subtypes?
	if( l->subtype <> r->subtype ) then
		'' check if lhs is a base type of rhs
		if( symbGetUDTBaseLevel( r->subtype, l->subtype ) = 0 ) then
			exit function
		End If

		if( no_upcast ) then
			'' if checking only, assume we meant checking without conversion
			'' we need this so astCheckASSIGNToType() -> astCheckASSIGN()
			'' will fail initializers that cannot be precisely assigned but
			'' could be assigned with a upcasting.  This allows passing
			'' an initializer that could be assigned to a base by conversion
			'' to a parent that could be assigned exactly.
			exit function
		else
			'' cast to the base type
			r = astNewCONV( astGetDataType( l ), l->subtype, r )
		end if
	end if

	function = TRUE

end function

'':::::
private function hCheckWstringOps _
	( _
		byval l as ASTNODE ptr, _
		byref ldfull as integer, _
		byval r as ASTNODE ptr, _
		byref rdfull as integer, _
		byref is_zstr as integer _
	) as integer

	dim as integer ldtype = any, rdtype = any

	ldtype = typeGet( ldfull )
	rdtype = typeGet( rdfull )

	'' left?
	if( ldtype = FB_DATATYPE_WCHAR ) then
		'' is right a zstring? (fixed- or
		'' var-len strings won't reach here)
		is_zstr = (rdtype = FB_DATATYPE_CHAR)
	'' right?
	else
		'' is left a zstring?
		is_zstr = (ldtype = FB_DATATYPE_CHAR)
	end if

	if( is_zstr ) then
		return TRUE
	end if

	'' one is not a string, nor a udt, treat as
	'' numeric type, let emit convert them if needed..
	if( ldtype = FB_DATATYPE_WCHAR ) then
		'' don't allow, unless it's a pointer
		if( astIsDEREF( l ) = FALSE ) then
			return FALSE
		end if

		'' remap the type or the optimizer will
		'' assume it's a string assignment
		ldfull = typeJoin( ldfull, env.target.wchar )
	else
		'' same as above..
		if( astIsDEREF( r ) = FALSE ) then
			return FALSE
		end if

		rdfull = typeJoin( rdfull, env.target.wchar )
	end if

	return TRUE
end function

private function hCheckZstringOps _
	( _
		byval l as ASTNODE ptr, _
		byref ldfull as integer, _
		byval r as ASTNODE ptr, _
		byref rdfull as integer _
	) as integer

	function = FALSE

	'' same as for wstring's..
	if( typeGet( ldfull ) = FB_DATATYPE_CHAR ) then
		'' don't allow, unless it's a pointer
		if( astIsDEREF( l ) = FALSE ) then
			exit function
		end if

		ldfull = typeJoin( ldfull, FB_DATATYPE_UBYTE )
	else
		'' same as above..
		if( astIsDEREF( r ) = FALSE ) then
			exit function
		end if

		rdfull = typeJoin( rdfull, FB_DATATYPE_UBYTE )
	end if

	function = TRUE
end function

'':::::
private sub hCheckEnumOps _
	( _
		byval l as ASTNODE ptr, _
		byval ldclass as FB_DATACLASS, _
		byval r as ASTNODE ptr, _
		byval rdclass as FB_DATACLASS _
	)

	'' not the same?
	if( astGetDataType( l ) <> astGetDataType( r ) ) then
		if( (ldclass <> FB_DATACLASS_INTEGER) orelse _
			(rdclass <> FB_DATACLASS_INTEGER) ) then
			errReportWarn( FB_WARNINGMSG_IMPLICITCONVERSION )
		end if
	end if

end sub

private function hCheckConstAndPointerOps _
	( _
		byval l as ASTNODE ptr, _
		byval ldtype as FB_DATATYPE, _
		byval r as ASTNODE ptr, _
		byval rdtype as FB_DATATYPE _
	) as integer

	function = FALSE

	'' lhs marked CONST? disallow the assignment then.
	if( symbCheckConstAssignTopLevel( ldtype, rdtype ) = FALSE ) then
		errReport( FB_ERRMSG_ILLEGALASSIGNMENT, TRUE )
		exit function
	end if

	if( typeIsPtr( ldtype ) ) then
		'' Disallow ptr = float
		if( typeGetClass( rdtype ) = FB_DATACLASS_FPOINT ) then
			exit function
		end if

		if( astPtrCheck( ldtype, l->subtype, FB_PARAMMODE_BYVAL, r ) = FALSE ) then
			'' if both are UDT, a derived lhs can't be assigned from a base rhs
			if( typeGetDtOnly( ldtype ) = FB_DATATYPE_STRUCT andalso typeGetDtOnly( rdtype ) = FB_DATATYPE_STRUCT ) then
				if( symbGetUDTBaseLevel( astGetSubType( l ), astGetSubType( r ) ) > 0 ) then
					errReport( FB_ERRMSG_ILLEGALASSIGNMENT, TRUE )
					exit function
				end if
			end if

			'' Only show the warning if the coming astNewCONV() will probably succeed
			if( astCheckCONV( l->dtype, l->subtype, r ) ) then
				errReportWarn( FB_WARNINGMSG_SUSPICIOUSPTRASSIGN )
			end if
		end if

	'' r-side expr is a ptr?
	elseif( typeIsPtr( rdtype ) ) then
		'' Disallow float = ptr
		if( typeGetClass( ldtype ) = FB_DATACLASS_FPOINT ) then
			exit function
		end if
		errReportWarn( FB_WARNINGMSG_IMPLICITCONVERSION )
	end if

	function = TRUE
end function

'':::::
function astCheckASSIGN _
	( _
		byval l as ASTNODE ptr, _
		byval r as ASTNODE ptr, _
		byval no_upcast as integer _
	) as integer

	dim as FB_DATATYPE ldtype = any, rdtype = any, ldfull = any, rdfull = any
	dim as FB_DATACLASS ldclass = any, rdclass = any

	if( (l = NULL) orelse (r = NULL) ) then return FALSE

	if( l->class = AST_NODECLASS_USTRINDEX ) then
		'' SWAP checks both directions before building either assignment.
		'' Keep its trees intact: the indexed-write builder consumes them.
		if( astIsConstant( l->l ) ) then return FALSE
		if( astCanTakeAddrOf( l->l ) = FALSE ) then return FALSE
		if( astGetDataClass( r ) >= FB_DATACLASS_STRING ) then return FALSE
		return astCheckCONV( astGetFullType( l ), l->subtype, r )
	end if

	ldfull = astGetFullType( l )
	rdfull = astGetFullType( r )
	ldtype = typeGet( ldfull )
	rdtype = typeGet( rdfull )
	ldclass = typeGetClass( ldtype )
	rdclass = typeGetClass( rdtype )

	'' strings?
	if( (ldclass = FB_DATACLASS_STRING) orelse _
		(rdclass = FB_DATACLASS_STRING) ) then

		'' both not strings?
		if( ldclass <> rdclass ) then
			if( hCheckStringOps( l, ldclass, r) = FALSE ) then
				return FALSE
			end if
		end if

		return TRUE

	'' UDT's?
	elseif( (ldtype = FB_DATATYPE_STRUCT) orelse _
			(rdtype = FB_DATATYPE_STRUCT) ) then

		if( hCheckUDTOps( l, r, no_upcast ) = FALSE ) then
			return FALSE
		end if

		return TRUE

	'' wstrings?
	elseif( (ldtype = FB_DATATYPE_WCHAR) orelse _
			(rdtype = FB_DATATYPE_WCHAR) ) then

		'' both = wstrings?
		if( ldtype <> rdtype ) then
			dim as integer is_zstr
			if( hCheckWstringOps( l, ldfull, r, rdfull, is_zstr ) = FALSE ) then
				return FALSE
			end if

			if( is_zstr ) then
				return TRUE
			end if

			'' hCheckWstringOps() may have remapped the types
			ldclass = typeGetClass( ldfull )
			rdclass = typeGetClass( rdfull )
			ldtype = typeGet( ldfull )
			rdtype = typeGet( rdfull )
		end if

	'' zstrings?
	elseif( (ldtype = FB_DATATYPE_CHAR) orelse _
			(rdtype = FB_DATATYPE_CHAR) ) then

		'' both zstrings?
		if( ldtype = rdtype ) then
			return TRUE
		end if

		if( hCheckZstringOps( l, ldfull, r, rdfull ) = FALSE ) then
			return FALSE
		end if

		'' hCheckZstringOps() may have remapped the types
		ldclass = typeGetClass( ldfull )
		rdclass = typeGetClass( rdfull )
		ldtype = typeGet( ldfull )
		rdtype = typeGet( rdfull )

	'' enums?
	elseif( (ldtype = FB_DATATYPE_ENUM) orelse _
			(rdtype = FB_DATATYPE_ENUM) ) then
		hCheckEnumOps( l, ldclass, r, rdclass )
	end if

	'' check pointers
	if( hCheckConstAndPointerOps( l, ldfull, r, rdfull ) = FALSE ) then
		return FALSE
	end if

	'' convert types if needed
	if( (ldtype <> rdtype) or (l->subtype <> r->subtype) ) then
		'' don't convert strings
		if( rdclass <> FB_DATACLASS_STRING ) then
			'' constant?
			if( astIsCONST( r ) ) then
				r = astNewCONV( ldfull, l->subtype, r )
				if( r = NULL ) then
					return FALSE
				end if
			end if

			if( astCheckCONV( ldfull, l->subtype, r ) = FALSE ) then
				return FALSE
			end if
		end if
	end if

	return TRUE
end function

function astCheckASSIGNToType _
	( _
		byval ldtype as integer, _
		byval lsubtype as FBSYMBOL ptr, _
		byval r as ASTNODE ptr, _
		byval no_upcast as integer _
	) as integer

	dim as ASTNODE ptr l = any

	l = astNewVAR( NULL, 0, ldtype, lsubtype )
	if( l = NULL ) then return FALSE

	var allowed = astCheckASSIGN( l, r, no_upcast )

	astDelTree( l )
	return allowed
end function

'' Check whether it's ok to assign
''   l = r
'' where l is a reference.
function astCheckByrefAssign _
	( _
		byval ldtype as integer, _
		byval lsubtype as FBSYMBOL ptr, _
		byval r as ASTNODE ptr _
	) as integer
	if( r = NULL ) then return FALSE
	return (typeCalcMatch( ldtype, lsubtype, FB_PARAMMODE_BYREF, r->dtype, r->subtype ) > FB_OVLPROC_NO_MATCH)
end function

private function hShallowCopy _
	( _
		byval l as ASTNODE ptr, _
		byval r as ASTNODE ptr _
	) as ASTNODE ptr

	dim as ASTNODE ptr t = any
	dim as longint bytestocopy = any
	dim as integer has_vptr = any

	assert( astGetDataType( l ) = FB_DATATYPE_STRUCT )
	assert( astGetDataType( r ) = FB_DATATYPE_STRUCT )

	'' hCheckUDTOps() should have ensured this, but anyways:
	'' rhs must be >= lhs, i.e. either they must be the same UDT, or the
	'' rhs must be derived from the lhs.
	assert( (l->subtype = r->subtype) or (symbGetUDTBaseLevel( r->subtype, l->subtype ) > 0) )

	'' How much to copy must depend on the possibly-casted lhs, since that's
	'' what we're writing into, and we don't want a buffer overflow.
	bytestocopy = symbGetSizeOf( l->subtype )
	has_vptr = symbGetHasRTTI( l->subtype )

	'' Need to remove casts before doing ADDROF or passing to astNewMEM().
	l = astRemoveNoConvCAST( l )
	r = astRemoveNoConvCAST( r )

	if( has_vptr ) then
		'' Don't overwrite the vptr when copying class UDTs without a
		'' Let overload, because the lhs object doesn't change its type
		'' or size, so its vptr must stay the same.
		''
		'' This also means that if this is a copy construction, we must
		'' initialize the lhs' vptr here. (normally it'd be done by a
		'' constructor call, but as long as we allow copy construction
		'' by shallow copy, we have to handle it here too). Luckily this
		'' never happens in practice because OBJECT has a copy
		'' constructor that is supposed to be used instead, and that
		'' should cause all derived types to have one too.
		assert( bytestocopy >= env.pointersize )
		bytestocopy -= env.pointersize

		'' If it was just OBJECT, then there's nothing left to copy.
		if( bytestocopy = 0 ) then
			'' Nothing to do, so l/r can be deleted - unless they
			'' have side-effects; then we use astRemSideFx() and
			'' delete the side-effect-free reference it produced.
			t = NULL
			if( astHasSideFx( l ) ) then
				t = astNewLINK( t, astRemSideFx( l ), AST_LINK_RETURN_NONE )
			end if
			if( astHasSideFx( r ) ) then
				t = astNewLINK( t, astRemSideFx( r ), AST_LINK_RETURN_NONE )
			end if
			astDelTree( l )
			astDelTree( r )

			'' Can't just return NULL from astNewASSIGN() because
			'' that would be misinterpreted as an error.
			if( t = NULL ) then
				t = astNewNOP( )
			end if

			return t
		end if

		'' Skip the vptr on both sides.
		'' Casting to byte (could be another generic type aswell) for
		'' consistency, because after adding the offset, l/r no longer
		'' point to the original UDT.
		l = astBuildDerefAddrOf( l, env.pointersize, FB_DATATYPE_BYTE, NULL )
		r = astBuildDerefAddrOf( r, env.pointersize, FB_DATATYPE_BYTE, NULL )
	end if

	return astNewMEM( AST_OP_MEMMOVE, l, r, bytestocopy )
end function

'':::::
private function hTryAssignOvl _
	( _
		byref l as ASTNODE, _
		byref r as ASTNODE, _
		byval options as AST_OPOPT, _
		byref result as ASTNODE ptr _
	) as integer

	dim as FBSYMBOL ptr proc = any
	dim as FB_ERRMSG err_num = FB_ERRMSG_OK
	dim as integer check_letop = TRUE
	function = FALSE

	if( options and AST_OPOPT_DONTCHKOPOVL ) then
		exit function
	end if

	'' Do not invoke LET for a shallow copy of an already constructed UDT.
	select case as const astGetDataType( @l )
	case FB_DATATYPE_STRUCT ', FB_DATATYPE_CLASS
		if( astGetDataType( @l ) = astGetDataType( @r ) ) then
			if( l.subtype = r.subtype ) then
				if( (options and AST_OPOPT_ISINI) = 0 ) then
					check_letop = symbCompHasCopyLetOps( l.subtype )
				else
					check_letop = FALSE
				end if
			end if
		end if
	end select

	if( check_letop ) then
		proc = symbFindSelfBopOvlProc( AST_OP_ASSIGN, @l, @r, @err_num )
		if( proc <> NULL ) then
			'' A variable initialized by LET must start in a defined state,
			'' because the overload may choose not to initialize every field.
			if( options and AST_OPOPT_ISINI ) then
				if( symbGetCompDefCtor( l.subtype ) <> NULL ) then
					result = astBuildCtorCall( l.subtype, astCloneTree( @l ) )
				else
					result = astNewMEM( AST_OP_MEMFILL, _
						astCloneTree( @l ), _
						astNewCONSTi( symbGetSizeOf( l.subtype ) ) )
				end if
			else
				result = NULL
			end if

			result = astNewLINK( result, astBuildCall( proc, @l, @r ), AST_LINK_RETURN_NONE )
			function = TRUE
			exit function
		end if

		if( err_num <> FB_ERRMSG_OK ) then
			result = NULL
			function = TRUE
		end if
	end if

end function

'':::::
private function hTryAssignCastOvl _
	( _
		byval ldfull as FB_DATATYPE, _
		byval lsubtype as FBSYMBOL ptr, _
		byref r as ASTNODE ptr, _
		byval options as AST_OPOPT _
	) as integer

	dim as FBSYMBOL ptr proc = any
	dim as FB_ERRMSG err_num = FB_ERRMSG_OK
	function = TRUE

	if( options and AST_OPOPT_DONTCHKOPOVL ) then
		exit function
	end if

	proc = symbFindCastOvlProc( ldfull, lsubtype, r, @err_num )
	if( proc <> NULL ) then
		'' parser-decl-symb-init.bas::hDoAssign() has already converted
		'' initializer expressions, so a successful cast falls through to
		'' the shallow-copy or LET handling below.
		r = astBuildCall( proc, r )
	elseif( err_num <> FB_ERRMSG_OK ) then
		function = FALSE
	end if

end function

'':::::
private function hNewAssignNode _
	( _
		byval l as ASTNODE ptr, _
		byval r as ASTNODE ptr, _
		byval dtype as FB_DATATYPE, _
		byval subtype as FBSYMBOL ptr, _
		byval options as AST_OPOPT _
	) as ASTNODE ptr

	dim as ASTNODE ptr n = astNewNode( AST_NODECLASS_ASSIGN, dtype, subtype )
	'' Assignment checks use these options before the node is built. Retain
	'' the selected flags as well, so observers can distinguish initialization
	'' and pointer/coercion policies after those checks have finished.
	n->op.op = AST_OP_ASSIGN
	n->op.options = options
	n->op.ex = NULL

	n->l = l
	n->r = r

	function = n

end function

function astNewASSIGN _
	( _
		byval l as ASTNODE ptr, _
		byval r as ASTNODE ptr, _
		byval options as AST_OPOPT _
	) as ASTNODE ptr

	dim as ASTNODE ptr n = any, tr = any
	dim as FB_DATATYPE ldtype = any, rdtype = any, ldfull = any, rdfull = any
	dim as FB_DATACLASS ldclass = any, rdclass = any
	dim as FBSYMBOL ptr lsubtype = any

	if( (l = NULL) orelse (r = NULL) ) then
		return NULL
	end if

	'' An incomplete object can be named and addressed, but its value has no
	'' known size or layout to copy.
	if( astTypeIsIncompleteValue( astGetFullType( l ) ) or _
	    astTypeIsIncompleteValue( astGetFullType( r ) ) ) then
		errReport( FB_ERRMSG_INCOMPLETETYPE )
		return NULL
	end if

	if( l->class = AST_NODECLASS_USTRINDEX ) then
		if( astIsConstant( l->l ) ) then return NULL
		return astBuildUstrIndexAssign( l, r )
	end if

	ldfull = astGetFullType( l )
	ldtype = typeGet( ldfull )
	ldclass = typeGetClass( ldtype )
	lsubtype = l->subtype

	rdfull = astGetFullType( r )
	rdtype = typeGet( rdfull )
	rdclass = typeGetClass( rdtype )

	'' 1st) check assign op overloading (unless the types are the same and
	''      there's no clone function: just do a shallow copy)
	if( hTryAssignOvl( *l, *r, options, n ) ) then
		return n
	end if

	'' 2nd) implicit casting op overloading
	if( hTryAssignCastOvl( ldfull, lsubtype, r, options ) = FALSE ) then
		return NULL
	end if

	rdfull = astGetFullType( r )
	rdtype = typeGet( rdfull )
	rdclass = typeGetClass( rdtype )

	'' strings?
	if( (ldclass = FB_DATACLASS_STRING) orelse _
		(rdclass = FB_DATACLASS_STRING) ) then

		'' both not strings?
		if( ldclass <> rdclass ) then
			if( hCheckStringOps( l, ldclass, r) = FALSE ) then
				return NULL
			end if

			return rtlStrAssign( l, r, (options and AST_OPOPT_ISINI) <> 0 )
		end if

		'' otherwise, don't do any assignment by now to allow optimizations..
		if( (options and AST_OPOPT_ISINI) <> 0 ) then
			'' unless it's an initialization
			return rtlStrAssign( l, r, TRUE )
		end if

	'' UDT's?
	elseif( (ldtype = FB_DATATYPE_STRUCT) orelse _
			(rdtype = FB_DATATYPE_STRUCT) ) then

		if( hCheckUDTOps( l, r, FALSE ) = FALSE ) then
			return NULL
		end if

		'' No Let overload found above; so do a shallow copy

		'' type ini tree?
		if( astIsTYPEINI( r ) ) then
			'' Initialize the lhs with the TYPEINI directly,
			'' instead of using a temp var and then copying that,
			'' unless there are ctors/dtors (let/cast overloads were
			'' already handled above).
			if( (typeHasCtor( l->dtype, l->subtype ) or typeHasDtor( l->dtype, l->subtype )) = FALSE ) then
				return astTypeIniFlush( astRemoveNoConvCAST( l ), r, TRUE, options and AST_OPOPT_ISINI )
			end if
		end if

		tr = astSkipNoConvCAST( r )

		if( astIsCALL( tr ) = FALSE ) then
			'' Not a CALL, it must be an UDT in memory, copy from that
			assert( (symbGetHasRTTI(l->subtype) = FALSE) or ((options and AST_OPOPT_ISINI) = 0) )
			return hShallowCopy( l, r )
		end if

		if( symbProcReturnsOnStack( tr->sym ) orElse _
		    symbIsGAS32CLongDoubleCAbiResult( tr->sym ) ) then
			'' Copy from the caller-owned result slot, preserving the local
			'' shallow-copy contract and its initialization invariant.
			assert( (symbGetHasRTTI(l->subtype) = FALSE) or ((options and AST_OPOPT_ISINI) = 0) )
			return hShallowCopy( l, astBuildCallResultVar( astRemoveNoConvCAST( r ) ) )
		end if

		'' Returning in registers, patch the types to integer and then
		'' do a normal integer ASSIGN. (can't do a shallow copy from
		'' memory because the UDT is in registers... would have to copy
		'' to a temp var first)
		l = astRemoveNoConvCAST( l )
		r = astRemoveNoConvCAST( r )
		assert( astIsCALL( r ) )
		assert( symbIsRef( r->sym ) = FALSE )

		ldfull = symbGetProcRealType( r->sym )
		ldtype = typeGet( ldfull )
		lsubtype = symbGetProcRealSubtype( r->sym )
		ldclass = typeGetClass( ldtype )
		astSetType( l, ldfull, lsubtype )

		rdfull = ldfull
		rdtype = ldtype
		rdclass = ldclass
		astSetType( r, rdfull, lsubtype )

	'' wstrings?
	elseif( (ldtype = FB_DATATYPE_WCHAR) orelse _
			(rdtype = FB_DATATYPE_WCHAR) ) then

		'' If both are wstrings, delay assignment until astOptimizeTree(),
		'' unless it's an initialization, then we can't do optimizations anyways.
		'' (see also STRING handling above)
		if( ldtype = rdtype ) then
			if( (options and AST_OPOPT_ISINI) <> 0 ) then
				return rtlWstrAssign( l, r, TRUE )
			end if
		else
			dim as integer is_zstr
			if( hCheckWstringOps( l, ldfull, r, rdfull, is_zstr ) = FALSE ) then
				return NULL
			end if

			'' one of them is an ascii string, just assign
			if( is_zstr ) then
				return rtlWstrAssign( l, r, (options and AST_OPOPT_ISINI) <> 0 )
			end if

			'' hCheckWstringOps() may have remapped the types
			ldclass = typeGetClass( ldfull )
			rdclass = typeGetClass( rdfull )
			ldtype = typeGet( ldfull )
			rdtype = typeGet( rdfull )
		end if

	'' zstrings?
	elseif( (ldtype = FB_DATATYPE_CHAR) orelse _
			(rdtype = FB_DATATYPE_CHAR) ) then

		'' both the same? assign as string..
		if( ldtype = rdtype ) then
			return rtlStrAssign( l, r )
		end if

		if( hCheckZstringOps( l, ldfull, r, rdfull ) = FALSE ) then
			return NULL
		end if

		'' hCheckZstringOps() may have remapped the types
		ldclass = typeGetClass( ldfull )
		rdclass = typeGetClass( rdfull )
		ldtype = typeGet( ldfull )
		rdtype = typeGet( rdfull )

	'' enums?
	elseif( (ldtype = FB_DATATYPE_ENUM) orelse _
			(rdtype = FB_DATATYPE_ENUM) ) then
		hCheckEnumOps( l, ldclass, r, rdclass )
	end if

	'' check pointers
	if( (options and AST_OPOPT_DONTCHKPTR) = 0 ) then
		if( hCheckConstAndPointerOps( l, ldfull, r, rdfull ) = FALSE ) then
			return NULL
		end if
		'' Check only a committed assignment, not astCheckASSIGN() probes
		'' used while choosing constructors or overloads.
		if( l->subtype = r->subtype andalso symbHasUnsafeConstAddition(ldfull, rdfull) ) then
			errReportWarn( FB_WARNINGMSG_UNSAFECONSTADDITION )
		end if
	end if

	'' arrays can't be converted, so don't allow if it wasn't already
	'' handled as a UDT let operation
	if( astIsNIDXARRAY( r ) ) then
		return NULL
	end if

	'' convert types if needed
	if( (ldtype <> rdtype) or (l->subtype <> r->subtype) ) then
		'' don't convert strings
		if( rdclass <> FB_DATACLASS_STRING ) then
			'' constant?
			if( astIsCONST( r ) ) then
				r = astNewCONV( ldfull, lsubtype, r, _
					iif( options and AST_OPOPT_DONTCHKPTR, AST_CONVOPT_DONTCHKPTR, 0 ) )
				if( r = NULL ) then
					return NULL
				end if
			end if

			'' let the fpu do the conversion if any operand
			'' is a float (unless a special case must be handled)
			dim as integer doconv = TRUE
			if( env.clopt.backend = FB_BACKEND_GAS ) then
				if( (ldclass = FB_DATACLASS_FPOINT) orelse (rdclass = FB_DATACLASS_FPOINT) ) then
					'' Wide integers need their runtime conversion before the
					'' assignment; the x87 cannot convert a 128-bit operand.
					if( (ldtype <> FB_DATATYPE_ULONGINT) andalso _
					    (typeIsInteger128Scalar( ldfull ) = FALSE) andalso _
					    (typeIsInteger128Scalar( rdfull ) = FALSE) ) then
						doconv = irGetOption( IR_OPT_FPUCONV )
					end if
				end if
			end if

			if( doconv ) then
				r = astNewCONV( ldfull, l->subtype, r, _
					iif( options and AST_OPOPT_DONTCHKPTR, AST_CONVOPT_DONTCHKPTR, 0 ) )
				if( r = NULL ) then
					return NULL
				end if
			elseif( astGetFullType( r ) <> ldfull ) then
				'' The x87 can convert while storing without a CONV node.
				'' Observe the same numeric boundary before that backend shortcut.
				'' A preceding constant conversion already has its own observation.
				fbSemanticModelNumericConversion(r, ldfull, l->subtype, 0)
			end if
		end if
	end if

	if( ((env.clopt.backend = FB_BACKEND_GAS) orelse _
	     (env.clopt.backend = FB_BACKEND_GAS64)) andalso _
	    typeIsInteger128Scalar( ldfull ) ) then
		if( (env.clopt.backend = FB_BACKEND_GAS64) andalso _
		    ((env.target.options and FB_TARGETOPT_GAS64_SYSV_ABI) <> 0) andalso _
		    astIsCALL( astSkipNoConvCAST( r ) ) ) then
			return hNewAssignNode( l, r, ldfull, lsubtype, options )
		end if
		return astBuildNativeInt128Copy( l, r )
	end if

	return hNewAssignNode( l, r, ldfull, lsubtype, options )

end function

function astLoadASSIGN( byref n as ASTNODE ) as IRVREG ptr
	dim as ASTNODE ptr l = any, r = any
	dim as IRVREG ptr vs = any, vr = any

	l = n.l
	r = n.r
	if( (l = NULL) orelse (r = NULL) ) then
		return NULL
	end if

	if( r->class = AST_NODECLASS_CONV ) then
		astUpdateCONVFD2FS( r, l->dtype, FALSE )
	end if

	vs = astLoad( r )
	vr = astLoad( l )

	if( ast.doemit ) then
		irEmitSTORE( vr, vs )
	end if

	astDelNode( l )
	astDelNode( r )

	return vr
end function

'' end of ast/nodes/ast-node-assign.bas
