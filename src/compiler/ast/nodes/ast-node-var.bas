'' Project: FreeBASIC compiler - typed syntax tree nodes
'' -----------------------------------------
''
'' File: ast/nodes/ast-node-var.bas
''
'' Purpose:
''
''     Build and lower AST variable access nodes.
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

'' AST variable access nodes

#include once "core/fbint.bi"
#include once "ast/ast.bi"
#include once "backend/ir.bi"
#include once "runtime/rtl.bi"

function astNewVAR _
	( _
		byval sym as FBSYMBOL ptr, _
		byval ofs as longint, _
		byval dtype as integer, _
		byval subtype as FBSYMBOL ptr, _
		byval no_thread_local as integer _
	) as ASTNODE ptr

	dim as ASTNODE ptr n = any

	'' astCheckASSIGNToType builds a variable without storage. Only an
	'' explicit type makes that possible, since there is no symbol to query.
	if( sym <> NULL ) then
		assert( symbIsField( sym ) = FALSE )
	end if

	if( dtype = FB_DATATYPE_INVALID ) then
		if( sym = NULL ) then return NULL
		select case( symbGetClass( sym ) )
		case FB_SYMBCLASS_LABEL
			dtype = FB_DATATYPE_VOID
			subtype = NULL
		case FB_SYMBCLASS_PROC
			dtype = FB_DATATYPE_FUNCTION
			if( symbGetIsFuncPtr( sym ) ) then
				subtype = sym
			else
				subtype = symbAddProcPtrFromFunction( sym )
			end if
		case else
			dtype = symbGetFullType( sym )
			subtype = symbGetSubtype( sym )
			if( symbIsParamVarByRef( sym ) orelse symbIsImport( sym ) orelse symbIsRef( sym ) ) then
				'' If it's a reference, then it's really a pointer
				'' (the caller is expected to do the implicit DEREF)
				dtype = typeAddrOf( dtype )
			end if
		end select
	end if

	'' DJGPP lacks native C TLS, Wii LWP threads don't install GCC TLS, and
	'' AROS's m68k GCC build disables native TLS. Those targets use pthread keys.
	var runtime_c_tls = (env.clopt.target = FB_COMPTARGET_DOS) orelse _
	                    (env.clopt.target = FB_COMPTARGET_WII) orelse _
	                    ((env.clopt.target = FB_COMPTARGET_AROS) andalso _
	                     (env.clopt.cputype = FB_CPUTYPE_M68K))
	if( (sym <> NULL) andalso symbIsThreadLocal( sym ) andalso (no_thread_local = FALSE) andalso _
	    ((env.clopt.backend = FB_BACKEND_GAS) orelse _
	     (env.clopt.backend = FB_BACKEND_GAS64) orelse _
	     ((env.clopt.backend = FB_BACKEND_GCC) andalso _
	      runtime_c_tls)) andalso _
	    (symbIsThreadLocalC( sym ) = FALSE orElse _
	     env.clopt.target <> FB_COMPTARGET_LINUX orElse _
	     fbGetOption( FB_COMPOPT_OUTTYPE ) = FB_OUTTYPE_DYNAMICLIB)) then
		'' Match the private static storage rule. Names identify
		'' public externs across modules, but cannot identify private objects
		'' with identical spellings in separately compiled modules.
		dim as integer private_tls_key = runtime_c_tls andalso _
			symbIsStatic( sym ) andalso _
			((symbGetAttrib( sym ) and (FB_SYMBATTRIB_COMMON or FB_SYMBATTRIB_PUBLIC or FB_SYMBATTRIB_EXTERN)) = 0)
		dim as ASTNODE ptr call_node
		dim as ASTNODE ptr key_expr
		if( private_tls_key ) then
			call_node = astNewCALL( rtlProcLookup( @FB_RTL_TLSGETVARKEY, FB_RTL_IDX_TLSGETVARKEY ) )
			key_expr = astNewADDROF( astNewVAR( sym, 0, FB_DATATYPE_INVALID, NULL, TRUE ) )
		else
			call_node = astNewCALL( rtlProcLookup( @FB_RTL_TLSGETVAR, FB_RTL_IDX_TLSGETVAR ) )
			key_expr = astNewCONSTstr( symbGetMangledName( sym ) )
		end if
		dim as integer pointer_integer_type = _
			iif( env.pointersize = sizeof( ulongint ), FB_DATATYPE_ULONGINT, FB_DATATYPE_ULONG )
		if( astNewARG( call_node, key_expr ) = NULL ) then
			astDelTREE( call_node )
			return NULL
		end if
		if( astNewARG( call_node, astNewCONSTi( symbGetRealSize( sym ), FB_DATATYPE_ULONG ) ) = NULL ) then
			astDelTREE( call_node )
			return NULL
		end if
		dim as integer align = sym->var_.align
		if( align = 0 ) then align = typeCalcNaturalAlign( symbGetFullType( sym ), symbGetSubtype( sym ) )
		if( align < 1 ) then align = 1
		if( astNewARG( call_node, astNewCONSTi( align, FB_DATATYPE_ULONG ) ) = NULL ) then
			astDelTREE( call_node )
			return NULL
		end if
		'' Runtime C TLS uses the same keys as assembly, with an ordinary
		'' initial-value template. BASIC externs can address that template.
		if( private_tls_key orElse _
		    (symbGetTypeIniTree( sym ) andalso (symbIsExtern( sym ) = FALSE)) orElse _
		    (runtime_c_tls andalso symbIsExtern( sym )) ) then
			dim as ASTNODE ptr initial_address = astNewADDROF( _
				astNewVAR( sym, 0, FB_DATATYPE_INVALID, NULL, TRUE ) )
			initial_address = astNewCONV( pointer_integer_type, NULL, initial_address )
			if( astNewARG( call_node, initial_address ) = NULL ) then
				astDelTREE( call_node )
				return NULL
			end if
		else
			if( astNewARG( call_node, astNewCONSTi( 0, pointer_integer_type ) ) = NULL ) then
				astDelTREE( call_node )
				return NULL
			end if
		end if
		return astNewDEREF( call_node, dtype, subtype, ofs )
	end if

	'' alloc new node
	n = astNewNode( AST_NODECLASS_VAR, dtype, subtype )

	if( sym <> NULL ) then
		if( symbIsVar( sym ) andalso symbIsTemp( sym ) ) then
			astDtorListAddRef( sym )
		end if
	end if

	n->sym = sym
	n->var_.ofs = ofs

	'' boolean? do conversion on load
	if( typeGetDtAndPtrOnly( dtype ) = FB_DATATYPE_BOOLEAN ) then
		n = astNewCONV( dtype, NULL, n )
	end if

	return n
end function

function astLoadVAR( byref n as ASTNODE ) as IRVREG ptr
	dim as FBSYMBOL ptr s = any
	dim as longint ofs = any
	dim as IRVREG ptr vr = NULL

	s = n.sym
	ofs = n.var_.ofs
	if( s <> NULL ) then
		symbSetIsAccessed( s )
		ofs += symbGetOfs( s )
	end if

	if( ast.doemit ) then
		vr = irAllocVRVAR( n.dtype, n.subtype, s, ofs )
		if( vr = NULL ) then
			errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
			return NULL
		end if
		vr->vector = n.vector
	end if

	return vr
end function

'' end of ast/nodes/ast-node-var.bas
