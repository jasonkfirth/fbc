'' Project: FreeBASIC compiler - typed syntax tree nodes
'' -----------------------------------------
''
'' File: ast/nodes/ast-node-call.bas
''
'' Purpose:
''
''     Build and lower AST function call nodes.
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

'' AST function call nodes
'' l = pointer node if any; r = first arg to be pushed
''
'' chng: sep/2004 written [v1ctor]


#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "support/containers/list.bi"
#include once "backend/ir.bi"
#include once "runtime/rtl.bi"
#include once "ast/ast.bi"
#include once "tooling/semantic-loads.bi"
#include once "tooling/semantic-call-abi.bi"

sub astCallInit
	listInit( @ast.call.tmpstrlist, 32, len( AST_TMPSTRLIST_ITEM ), LIST_FLAGS_NOCLEAR )
end sub

sub astCallEnd
	listEnd( @ast.call.tmpstrlist )
end sub

'':::::
function astNewCALL _
	( _
		byval sym as FBSYMBOL ptr, _
		byval ptrexpr as ASTNODE ptr, _
		byval canprofile as integer _
	) as ASTNODE ptr

	dim as ASTNODE ptr n = any
	dim as FBRTLCALLBACK callback = any
	dim as integer dtype = any
	dim as FBSYMBOL ptr subtype = any
	dim as FBSYMBOL ptr semantic_target = NULL

	'' sym might be null if user undefined a builtin rtl proc
	'' and it was undefined. rtlLookUpProc() already reports the error,
	'' so return before inspecting the missing symbol.
	if( sym = NULL ) then
		return NULL
	end if

	'' sym might not be a proc if builtin rtl proc was redefined to
	'' something else
	assert( symbIsProc( sym ) )

	''
	'' If calling a procedure pointer, ensure to use the procedure pointer's
	'' subtype procedure symbol, not the procedure symbol for which the
	'' procedure pointer was created; it may be more "precise".
	''
	'' This can happen with bydesc parameter's real subtypes, the descriptor
	'' types. The procedure may use different descriptor types than the
	'' procedure pointer, if they're from different scopes (also see
	'' symbAddArrayDescriptorType()). Then it's better to use the actual
	'' type we're calling - i.e. the procedure pointer. This matters for the
	'' C/LLVM backends due to their type checking, but not for the ASM
	'' backend.
	''
	'' The same can happen with procedure pointer types themselves which are
	'' also scoped (also see symbAddProcPtr()), in case the called procedure
	'' [pointer] has any procedure pointer parameters. However it's not as
	'' big of a problem because the C/LLVM backends will treat different
	'' procedure pointer typedefs as equal as long as the signature matches.
	'' That's not the case for the array descriptor structures.
	''
	if( ptrexpr ) then
		'' Error recovery can leave a function-pointer expression without a
		'' procedure subtype. Symbol helpers below require a valid symbol.
		if( ptrexpr->subtype = NULL ) then
			return NULL
		end if

		if( symbIsVirtual(sym) and (symbGetIsFuncPtr(sym) = FALSE) ) then semantic_target = sym
		assert( astGetDataType( ptrexpr ) = typeAddrOf( FB_DATATYPE_FUNCTION ) )
		assert( (ptrexpr->subtype = sym) or (symbCalcProcMatch( ptrexpr->subtype, sym, 0 ) > FB_OVLPROC_NO_MATCH) )
		sym = ptrexpr->subtype
	end if

	''
	dtype = symbGetFullType( sym )
	subtype = symbGetSubType( sym )
	''
	symbSetIsAccessed( sym )

	'' alloc new node
	n = astNewNode( AST_NODECLASS_CALL, dtype, subtype )

	n->sym = sym
	n->l = ptrexpr
	n->call.args = 0
	n->call.semantic_target = semantic_target

	n->call.currarg = symbGetProcHeadParam( sym )
	n->call.isrtl = symbGetIsRTL( sym )

	callback = symbGetProcCallback( sym )
	if( callback <> NULL ) then
		callback( sym )
	end if

	n->call.argtail = NULL
	n->call.strtail = NULL

	'' Allocate temp result storage for stack-returned values and the i386
	'' CLongDouble ABI, which returns through x87 rather than a hidden pointer.
	if( symbProcReturnsOnStack( sym ) orElse _
	    symbIsGAS32CLongDoubleCAbiResult( sym ) ) then
		'' The C long-double prototype's full type may already be its ABI
		'' pointer form, but the temporary must hold the declared value.
		if( symbIsGAS32CLongDoubleCAbiResult( sym ) ) then
			n->call.tmpres = symbAddTempVar( symbGetType( sym ), _
			                                 symbGetSubType( sym ) )
		else
			'' The result slot may be a structure or an extended scalar.
			n->call.tmpres = symbAddTempVar( symbGetFullType( sym ), _
			                                 symbGetSubtype( sym ) )
		end if
		astDtorListAdd( n->call.tmpres )
	else
		n->call.tmpres = NULL
	end if

	'' function profiling for proc calls
	n->call.profbegin = NULL
	n->call.profend = NULL
	if( env.opt.procprofile ) then
		if( canprofile ) then
			if( fbGetOption( FB_COMPOPT_PROFILE ) = FB_PROFILE_OPT_CALLS ) then
				n->call.profbegin = rtlProfileBeginCall( sym )
				if( n->call.profbegin <> NULL ) then
					n->call.profend = rtlProfileEndCall( )
				end if
			end if
		end if
	end if
	return n
end function

'':::::
function astNewCALLCTOR _
	( _
		byval procexpr as ASTNODE ptr, _
		byval instptr as ASTNODE ptr _
	) as ASTNODE ptr

	dim as ASTNODE ptr n = any

	if( instptr = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return NULL
	end if
	n = astNewNode( AST_NODECLASS_CALLCTOR, _
					astGetFullType( instptr ), _
					astGetSubtype( instptr ) )

	n->l = procexpr
	n->r = instptr

	return n
end function

'' Copy-back any fixed-length strings that were passed to BYREF parameters
private sub hCopyStringsBack( byref f as ASTNODE )
	dim as ASTNODE ptr t = any
	dim as AST_TMPSTRLIST_ITEM ptr n = any, p = any

	n = f.call.strtail
	do while( n <> NULL )

		t = rtlStrAssign( n->srctree, astNewVAR( n->sym ) )
		astLoad( t )
		astDelNode( t )

		p = n->prev
		listDelNode( @ast.call.tmpstrlist, n )
		n = p
	loop
end sub

declare function irhlcErrorUDTCallBegin( byval call_node as ASTNODE ptr ) as integer
declare sub irhlcErrorUDTCallComplete( byval index as integer, byval is_dtor as integer )

'' hSetupProcRegisterParameters numbers THISCALL and FASTCALL slots
'' starting at one. Hold each argument across nested calls until we
'' can load the two registers immediately before the call instruction.
private type AST_REGARG
	param as FBSYMBOL ptr
	value as IRVREG ptr
	target as IRVREG ptr
	lgt as longint
end type

private sub hSaveRegisterArg _
	( _
		slots() as AST_REGARG, _
		byref arg as ASTNODE, _
		byref expr as ASTNODE, _
		byval value as IRVREG ptr _
	)

	'' Check the ordinal before indexing, even in release builds.
	var regnum = arg.sym->param.regnum
	if( (regnum < lbound( slots )) orelse (regnum > ubound( slots )) orelse _
	    (slots(regnum).param <> NULL) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	var target = irAllocVREG( typeGetDtAndPtrOnly( expr.dtype ), expr.subtype )
	if( target = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if
	'' Retain the qualifiers after allocating the underlying type.
	target->dtype = expr.dtype
	slots(regnum) = type( arg.sym, value, target, arg.arg.lgt )
end sub

function astLoadCALL( byref n as ASTNODE ) as IRVREG ptr
	static as integer reclevel = 0
	'' totalstackbytes is the sum of all args and padding currently on the stack
	'' for function calls. (Assumes recursive calls can happen only while
	'' generating IR for nested function calls, all in the same stack frame.)
	static as integer totalstackbytes = 0
	dim as ASTNODE ptr arg = any, nextarg = any, l = any
	dim as FBSYMBOL ptr proc = any
	dim as integer bytestopop = any, bytestoalign = any, argbytes = any
	dim as integer prev_totalstackbytes = totalstackbytes
	dim as IRVREG ptr vr = NULL, v1 = any, pcvr = NULL
	const ARG_ECX = 1, ARG_EDX = 2
	dim as AST_REGARG regarg(ARG_ECX to ARG_EDX)

	'' ARGs can contain CALLs themselves, then astLoadCALL() will recurse
	proc = n.sym
	if( proc = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return NULL
	end if

	reclevel += 1

	dim as integer c_owner_resource = -1
	if( ast.doemit and (env.clopt.backend = FB_BACKEND_GCC or env.clopt.backend = FB_BACKEND_CLANG) ) then
		c_owner_resource = irhlcErrorUDTCallBegin(@n)
	end if

	if( (env.clopt.backend = FB_BACKEND_GAS) andalso _
	    ((env.target.options and FB_TARGETOPT_STACKALIGN16) <> 0) ) then
		'' Add extra stack alignment to ensure the stack pointer will be
		'' aligned to a multiple of 16 after the arguments were pushed,
		'' assuming the current stack pointer was already aligned that way
		'' before the first (non-recursive) call to astLoadCALL.
		argbytes = 0
		arg = n.r
		while( arg )
			l = arg->l
			if( arg->sym->param.regnum = 0 ) then
				argbytes += symbCalcArgLen( l->dtype, l->subtype, arg->arg.mode )
			end if
			arg = arg->r
		wend

		'' Include the size of the hidden result pointer.
		'' (We don't care who pops it)
		if( symbProcReturnsOnStack( proc ) ) then
			argbytes += env.pointersize
		end if

		bytestoalign = (16 - ((totalstackbytes + argbytes) and (16-1))) and (16-1)
		if( bytestoalign > 0 ) then
			if( ast.doemit ) then
				irEmitSTACKALIGN( bytestoalign )
			end if
			totalstackbytes += bytestoalign
		end if
	else
		bytestoalign = 0
	end if

	'' Count up the size for the caller's stack clean up (after the call)
	bytestopop = bytestoalign

	'' THISCALL and FASTCALL argument expressions are evaluated in the normal
	'' order, but their ECX/EDX loads are deferred until all argument, hidden
	'' result and profiling expressions have been evaluated. This prevents a
	'' nested call or integer operation from clobbering an earlier register
	'' argument.

	'' Push each argument
	arg = n.r
	while( arg )
		nextarg = arg->r
		l = arg->l

		'' cdecl: pushed arguments must be popped by caller
		'' pascal/stdcall: callee does it instead
		'' thiscall: callee does it in gcc 32-bit win32
		'' fastcall: callee does it in gcc 32-bit win32
		'' don't add bytes if argument is passed in a register
		if( arg->sym->param.regnum <> 0 ) then
			argbytes = 0
		else
			argbytes = symbCalcArgLen( l->dtype, l->subtype, arg->arg.mode )
			if( symbGetProcMode( proc ) = FB_FUNCMODE_CDECL ) then
				bytestopop += argbytes
			end if
		end if

		if( l->class = AST_NODECLASS_CONV ) then
			astUpdateCONVFD2FS( l, arg->dtype, FALSE )
		end if

		'' flush the arg expression
		v1 = astLoad( l )

		if( ast.doemit ) then
			if( arg->sym->param.regnum <> 0 ) then
				hSaveRegisterArg( regarg(), *arg, *l, v1 )

				'' The deferred ECX/EDX load keeps this value live while
				'' later arguments are evaluated.  Spill it now so those
				'' expressions cannot reuse its physical register.
				irEmitSPILLREGS( )
			else
				irEmitPUSHARG( arg->sym, v1, arg->arg.lgt, reclevel, NULL )
			end if
		end if
		'' Register arguments still need the expression's type above.
		astDelNode( l )
		totalstackbytes += argbytes

		astDelNode( arg )
		arg = nextarg
	wend

	'' Hidden param for functions returning values through a result slot.
	if( symbProcReturnsOnStack( proc ) ) then
		'' Pop hidden ptr if cdecl/thiscall/fastcall and target doesn't
		'' want the callee to do it, despite it being cdecl/thiscall/fastcall.
		select case symbGetProcMode( proc )
		case FB_FUNCMODE_CDECL, FB_FUNCMODE_THISCALL, FB_FUNCMODE_FASTCALL
			if( (env.target.options and FB_TARGETOPT_CALLEEPOPSHIDDENPTR) = 0) then
				bytestopop += env.pointersize
			end if
		case else
			'' The callee pops the hidden result pointer for other conventions.
			exit select
		end select
		if( ast.doemit ) then
			'' Clear a structure result so assignments to its fields start from
			'' a defined state. Scalar result slots are written by the callee.
			if( (symbGetType( proc ) = FB_DATATYPE_STRUCT) andalso _
			    (symbHasCtor( n.call.tmpres ) = FALSE) ) then
				astLoad( astBuildTempVarClear( n.call.tmpres ) )
			end if

			'' Pass the address of the temp result slot.
			l = astNewVAR( n.call.tmpres )
			l = astNewADDROF( l )
			v1 = astLoad( l )
			'' (passing NULL param, because the hidden result parameter has
			'' no source-level PARAM symbol)
			irEmitPUSHARG( NULL, v1, 0, reclevel, NULL )
		end if
		totalstackbytes += env.pointersize
	end if

	if( ast.doemit ) then
		'' SUB or function result ignored?
		if( astGetDataType( @n ) = FB_DATATYPE_VOID ) then
			vr = NULL
		else

			'' The emitter handles va_list. Other BYREF results must
			'' already have been remapped by astBuildByrefResultDeref().
			assert( (typeGetMangleDt( n.dtype ) = FB_DATATYPE_VA_LIST) orelse _
			        (symbIsReturnByRef( proc ) = FALSE) orelse _
			        (typeGetDtPtrAndMangleDtOnly( n.dtype ) = _
			         typeGetDtPtrAndMangleDtOnly( symbGetProcRealType( proc ) )) )

			if( symbIsGAS32CLongDoubleCAbiResult( proc ) orelse _
			    (symbProcReturnsOnStack( proc ) andalso typeIsInteger128Scalar( symbGetFullType( proc ) )) ) then
				'' Neither result needs a new register. GAS32 stores ST(0)
				'' via backend metadata and the 128-bit scalar already has
				'' a hidden result slot.
				vr = NULL
			else
				vr = irAllocVREG( symbGetProcRealType( proc ), _
								symbGetProcRealSubtype( proc ) )
			end if

			if( vr andalso (proc->proc.returnMethod <> FB_RETURN_SSE) ) then
				vr->regFamily = IR_REG_FPU_STACK
			end if
		end if
	end if

	'' signal function start for profiling
	if( n.call.profbegin <> NULL ) then
		pcvr = astLoad( n.call.profbegin )
		astDelNode( n.call.profbegin )
		n.call.profbegin = NULL
	end if

	'' Evaluate a function-pointer expression before loading register
	'' arguments because it may contain a call of its own.
	l = n.l
	var is_indirect = (l <> NULL)
	dim as IRVREG ptr call_target = NULL
	if( is_indirect ) then
		call_target = astLoad( l )
		astDelNode( l )
	end if

	if( ast.doemit ) then
		if( symbIsGAS32CLongDoubleCAbiResult( proc ) ) then
			l = astNewVAR( n.call.tmpres )
			l = astNewADDROF( l )
			vr = astLoad( l )
			astDelNode( l )
		end if

		if( (regarg(ARG_ECX).param <> NULL) or (regarg(ARG_EDX).param <> NULL) ) then
			'' Profiling and function-pointer evaluation happen after the
			'' arguments.  Preserve any values they leave live before ECX and
			'' EDX are assigned for the call.
			irEmitSPILLREGS( )
		end if

		'' Load EDX first and ECX last. The register loads are adjacent to the
		'' call, so no intervening expression can overwrite either argument.
		for regnum as integer = ARG_EDX to ARG_ECX step -1
			with regarg(regnum)
				if( .param <> NULL ) then
					irEmitPUSHARG( .param, .value, .lgt, reclevel, .target )
				end if
			end with
		next

		'' Copy only carried identities after recursive argument/target loading.
		'' The backend consumes them during this immediate dispatch. Profiling
		'' and deferred string copyback calls must not inherit this source call.
		dim as FBSYMBOL ptr semantic_caller = NULL
		if( astGetProc( ) <> NULL ) then semantic_caller = astGetProc( )->sym
		fbSemanticModelCallAbiContext(@n, semantic_caller)
		fbSemanticModelLoadCall(proc, is_indirect, "call")
		if( is_indirect ) then
			irEmitCALLPTR( proc, call_target, vr, bytestopop, reclevel )
		else
			irEmitCALLFUNCT( proc, bytestopop, vr, reclevel )
		end if
		fbSemanticModelCallAbiContext(NULL, NULL)

		if( symbIsGAS32CLongDoubleCAbiResult( proc ) ) then
			'' The parser exposes the caller-owned slot through
			'' astBuildCallResultVar(), as it does for stack-returned UDTs.
			vr = NULL
		elseif( symbProcReturnsOnStack( proc ) andalso _
		    typeIsInteger128Scalar( symbGetFullType( proc ) ) ) then
			'' Expose the caller-owned result slot as the scalar expression value.
			l = astNewVAR( n.call.tmpres )
			vr = astLoad( l )
			astDelNode( l )
		end if
	end if

	totalstackbytes = prev_totalstackbytes

	'' signal function end for profiling
	if( n.call.profend <> NULL ) then
		if( pcvr ) then
			if( ast.doemit ) then
				irEmitPUSHARG( NULL, pcvr, 0, reclevel, NULL )
				fbSemanticModelLoadCall(n.call.profend->sym, FALSE, "profile-end")
				irEmitCALLFUNCT( n.call.profend->sym, 0, NULL, reclevel )
			end if
		end if
		astDelTree( n.call.profend )
		n.call.profend = NULL
	end if

	hCopyStringsBack( n )

	'' A guarded destructor call also guards profiling and deferred argument
	'' work. Close its owner transition after the complete call sequence.
	if( c_owner_resource >= 0 ) then irhlcErrorUDTCallComplete(c_owner_resource, symbIsDestructor1(proc))

	reclevel -= 1

	return vr
end function

function astLoadCALLCTOR( byref n as ASTNODE ) as IRVREG ptr
	dim as IRVREG ptr vr = any

	'' flush the ctor CALL to initialize the temp var
	astLoad( n.l )
	astDelNode( n.l )

	'' return the VAR access to the temp var
	vr = astLoad( n.r )
	astDelNode( n.r )

	return vr
end function

'':::::
sub astCloneCALL _
	( _
		byval n as ASTNODE ptr, _
		byval c as ASTNODE ptr _
	)

	if( (n = NULL) orelse (c = NULL) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if
	'' The profiling calls are children outside the regular argument list.
	scope
		dim as ASTNODE ptr t = any

		t = n->call.profbegin
		if( t <> NULL ) then
			c->call.profbegin = astCloneTree( t )
			c->call.profend = astCloneTree( n->call.profend )
		end if
	end scope

	'' copy-back list
	scope
		dim as AST_TMPSTRLIST_ITEM ptr sn = any, sc = any

		c->call.strtail = NULL
		sn = n->call.strtail
		do while( sn <> NULL )
			sc = listNewNode( @ast.call.tmpstrlist )

			sc->sym = sn->sym
			sc->srctree = astCloneTree( sn->srctree )
			sc->prev = c->call.strtail

			c->call.strtail = sc

			sn = sn->prev
		loop
	end scope

	'' The cloned list belongs to c, including its final ARG node.
	c->call.argtail = c->r
	while( c->call.argtail <> NULL )
		if( c->call.argtail->r = NULL ) then exit while
		c->call.argtail = c->call.argtail->r
	wend

end sub

'':::::
sub astDelCALL _
	( _
		byval n as ASTNODE ptr _
	)

	if( n = NULL ) then exit sub

	if( n->call.profbegin <> NULL ) then
		astDelTree( n->call.profbegin )
		astDelTree( n->call.profend )
	end if

	'' copy-back list
	scope
	    dim as AST_TMPSTRLIST_ITEM ptr s = any, p = any
		s = n->call.strtail
		do while( s <> NULL )
			p = s->prev

			astDelTree( s->srctree )

			listDelNode( @ast.call.tmpstrlist, s )
			s = p
		loop
	end scope

end sub

'':::::
sub astReplaceSymbolOnCALL _
	( _
		byval n as ASTNODE ptr, _
		byval old_sym as FBSYMBOL ptr, _
		byval new_sym as FBSYMBOL ptr _
	)

	if( n = NULL ) then exit sub

	if( n->call.profbegin <> NULL ) then
		astReplaceSymbolOnTree( n->call.profbegin, old_sym, new_sym )
		astReplaceSymbolOnTree( n->call.profend, old_sym, new_sym )
	end if

	'' check temp res
	if( n->call.tmpres = old_sym ) then
		n->call.tmpres = new_sym
	end if

	'' copy-back list
	scope
		dim as AST_TMPSTRLIST_ITEM ptr s = any
		s = n->call.strtail
		do while( s <> NULL )
			if( s->sym = old_sym ) then
				s->sym = new_sym
			end if

			astReplaceSymbolOnTree( s->srctree, old_sym, new_sym )

			s = s->prev
		loop
	end scope

end sub

'' For accessing the temp result var allocated by CALLs that return on stack
function astBuildCallResultVar( byval expr as ASTNODE ptr ) as ASTNODE ptr
	assert( astIsCALL( expr ) )
	assert( symbProcReturnsOnStack( expr->sym ) orElse _
	        symbIsGAS32CLongDoubleCAbiResult( expr->sym ) )

	'' CALL first, but return the VAR
	function = astNewLINK( expr, _
		astNewVAR( expr->call.tmpres, 0, astGetFullType( expr ), astGetSubtype( expr ) ), _
		AST_LINK_RETURN_RIGHT )
end function

'' For storing UDT CALL results into a temp var and accessing it
function astBuildCallResultUdt( byval expr as ASTNODE ptr ) as ASTNODE ptr
	dim as FBSYMBOL ptr tmp = any

	assert( astIsCALL( expr ) )
	assert( astGetDataType( expr ) = FB_DATATYPE_STRUCT )
	assert( symbIsReturnByRef( expr->sym ) = FALSE )

	if( symbProcReturnsOnStack( expr->sym ) orElse _
	    symbIsGAS32CLongDoubleCAbiResult( expr->sym ) ) then
		'' UDT returned in temp var already, just access that one
		function = astBuildCallResultVar( expr )
	else
		'' UDT returned in registers, copy to a temp var to allow field accesses etc.
		tmp = symbAddTempVar( FB_DATATYPE_STRUCT, expr->subtype )

		'' No need to bother doing astDtorListAdd()
		'' (UDTs with dtor are never returned in registers)
		assert( symbHasDtor( tmp ) = FALSE )

		expr = astNewASSIGN( astBuildVarField( tmp ), expr, AST_OPOPT_DONTCHKOPOVL or AST_OPOPT_ISINI )

		'' ASSIGN first, but return the field access
		function = astNewLINK( expr, _
			astBuildVarField( tmp ), _
			AST_LINK_RETURN_RIGHT )
	end if
end function

function astBuildByrefResultDeref( byval expr as ASTNODE ptr ) as ASTNODE ptr
	dim as integer dtype = any
	dim as FBSYMBOL ptr subtype = any

	'' Only for CALLs; it could be a CONST( 0 ) after error recovery in
	'' cProcArgList()
	if( expr = NULL ) then return NULL
	if( astIsCALL( expr ) = FALSE ) then
		return expr
	end if

	'' And only if it actually has a BYREF result
	if( (expr->sym = NULL) orelse (symbIsReturnByref( expr->sym ) = FALSE) ) then
		return expr
	end if

	'' Do an implicit DEREF with the function's type, and remap the CALL
	'' node's type to the pointer, so the AST is consistent even if that
	'' DEREF gets optimized out.
	''
	'' If the function type is a forward reference, we must show an error.
	'' (essentially a function with BYREF AS FWDREF result cannot be
	'' called until the fwdref was implemented)

	dtype = symbGetProcRealType( expr->sym )
	subtype = symbGetProcRealSubtype( expr->sym )

	if( typeGetDtOnly( dtype ) = FB_DATATYPE_FWDREF ) then
		errReport( FB_ERRMSG_INCOMPLETETYPE )
		dtype = typeJoinDtOnly( dtype, FB_DATATYPE_INTEGER )
		subtype = NULL
	end if

	astSetType( expr, dtype, subtype )

	return astNewDEREF( expr )
end function

function astIsByrefResultDeref( byval expr as ASTNODE ptr ) as integer
	if( expr = NULL ) then return FALSE
	if( astIsDEREF( expr ) = FALSE ) then return FALSE
	var callnode = expr->l
	if( callnode = NULL ) then return FALSE
	if( astIsCALL( callnode ) = FALSE ) then return FALSE
	if( callnode->sym = NULL ) then return FALSE
	return symbIsReturnByref( callnode->sym )
end function

function astRemoveByrefResultDeref( byval expr as ASTNODE ptr ) as ASTNODE ptr
	assert( astIsByrefResultDeref( expr ) )
	function = expr->l
	astDelNode( expr )
end function

private function hCanIgnoreFunctionResult( byval dtype as integer ) as integer
	'' Only integers (excluding char/wchar) can be ignored
	if( typeGetClass( dtype ) = FB_DATACLASS_INTEGER ) then
		select case( dtype )
		case FB_DATATYPE_CHAR, FB_DATATYPE_WCHAR
			exit select

		case else
			return TRUE
		end select
	end if
	return FALSE
end function

function astIgnoreCallResult( byval n as ASTNODE ptr ) as ASTNODE ptr
	dim as integer dtype = any

	if( n = NULL ) then return NULL
	assert( astIsCALL( n ) )
	dtype = astGetDataType( n )

	'' If it's a SUB, there's no result to ignore
	if( dtype = FB_DATATYPE_VOID ) then
		return n
	end if

	'' Error checking? Then the result isn't ignored afterall.
	if( n->sym ) then
		if( symbGetIsThrowable( n->sym ) ) then
			return rtlErrorCheck( n )
		end if
	end if

	'' Returning string/wstring? Just do fb_hStrDelTemp/fb_WstrDelete to
	'' to delete the returned temp string, no temp var needed.
	'' (for wstrings, a temp var couldn't be used anyways, because there's
	'' no dynamic wstring type)
	select case( dtype )
	case FB_DATATYPE_STRING, FB_DATATYPE_USTRING, FB_DATATYPE_WCHAR
		'' This mustn't be done if returning BYREF, but in that case
		'' we shouldn't come here, since the CALL's dtype should be
		'' remapped already.
		assert( symbIsReturnByref( n->sym ) = FALSE )

		if( dtype = FB_DATATYPE_WCHAR ) then
			'' Actually returning a wstring ptr. Remap the type so the
			'' astNewARG()s done from rtlStrDelete() build the correct code.
			astSetType( n, typeAddrOf( FB_DATATYPE_WCHAR ), NULL )
		end if

		return rtlStrDelete( n )
	end select

	'' Tell astLoadCALL() to not allocate a result vreg. Works for
	'' - integers and small UDTs returned in registers,
	'' - and also UDTs returned on stack: the pointer that is returned in
	''   registers is ignored, and the temp var holding the result will
	''   automatically be destructed at the end of the statement, if needed.
	'' - also floats, because the ASM backend takes care to pop st(0) from
	''   the FPU stack as needed by the ABI
	astSetType( n, FB_DATATYPE_VOID, NULL )
	return n
end function

'' Build a fake CALL to the given procedure, to be used for error recovery.
function astBuildFakeCall( byval proc as FBSYMBOL ptr ) as ASTNODE ptr
	var c = astNewCALL( proc )
	if( c = NULL ) then return astNewNOP( )

	'' Build fake arg for each param (including the THIS param for methods)
	var param = symbGetProcHeadParam( proc )
	while( param )
		astNewARG( c, astNewCONSTz( symbGetType( param ), param->subtype ) )
		param = param->next
	wend

	return c
end function

'' end of ast/nodes/ast-node-call.bas
