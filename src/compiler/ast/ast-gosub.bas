'' Project: FreeBASIC compiler - typed syntax tree core
'' -----------------------------------------
''
'' File: ast/ast-gosub.bas
''
'' Purpose:
''
''     Build AST control flow for GOSUB and RETURN implementations.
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

'' ast support for GOSUB/RETURN (for asm and setjmp/longjmp implementations)
''
'' chng: apr/2008 written [jeffm]

#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "ast/ast.bi"
#include once "lexer/lex.bi"
#include once "runtime/rtl.bi"
#include once "tooling/semantic-procedure-state.bi"

''
'' GOSUB/RETURN support
''

'' -gen option is used to select the GOSUB implementation:
''     - GAS backend will use CALL/RET
''     - C backends use a local return-target stack
''     - LLVM retains setjmp/longjmp
'' The setjmp/longjmp implementation also works with the GAS backend,
'' but since it is like 1000 times slower than CALL/RET, it isn't.  To explicitly
'' select setjmp/longjmp implementation with ASM backend, use "-z gosub-setjmp"
'' on the command line (jeffm)
''
#define AsmBackend() _
	( ( (env.clopt.backend = FB_BACKEND_GAS) or (env.clopt.backend = FB_BACKEND_GAS64) )and _
	  (env.clopt.gosubsetjmp = FALSE) )

'' C uses the same local CALL/RET operations, with runtime-owned return
'' identifiers instead of setjmp. The assembly landing-pad choice stays separate.
#define CBackend() _
	( (env.clopt.backend = FB_BACKEND_GCC) or (env.clopt.backend = FB_BACKEND_CLANG) )
#define DirectBackend() (AsmBackend() or CBackend())

'' Both direct and computed dispatches enter the same native landing pad.
'' Keeping this selection here also respects -z gosub-setjmp, which
'' must not acquire the assembly backend's extra stack frame at its labels.
sub astGosubMarkTarget( byval label as FBSYMBOL ptr )
	if( (label <> NULL) andalso AsmBackend() ) then label->lbl.gosub = TRUE
end sub

sub astGosubAddInit( byval proc as FBSYMBOL ptr )
	dim as FBSYMBOL ptr sym = any
	dim as ASTNODE ptr var_decl = any
	dim as integer dtype = any

	if( proc = NULL ) then exit sub

	symbProcAllocExt( proc )

	if( symbGetProcStatGosub( proc ) ) then
		exit sub
	end if

	if( AsmBackend() ) then
		'' create a local counter for depth of gosub calls
		'' this is needed for the error checks

		'' DIM "{gosubctx}" as integer = 0
		dtype = FB_DATATYPE_INTEGER
	else

		'' create a local pointer to the gosub stack
		'' Note: on the rtlib side, GOSUBCTX contains one pointer field only
		'' so this cheap trick using an any ptr will work.

		'' DIM "{gosubctx}" as GOSUBCTX = NULL
		dtype = typeAddrOf( FB_DATATYPE_VOID )
	end if

	sym = symbAddImplicitVar( dtype, NULL, FB_SYMBOPT_UNSCOPE )

	var_decl = astNewDECL( sym, TRUE )

	symbSetIsDeclared( sym )

	astAddUnscoped( var_decl )

	symbSetProcGosubSym( proc, sym )
	symbSetProcStatGosub( proc )
	fbSemanticModelProcedureState(proc, "gosub-allocated", iif(DirectBackend(), "call-ret", "setjmp"))
end sub

sub astGosubAddJmp _
	( _
		byval proc as FBSYMBOL ptr, _
		byval l as FBSYMBOL ptr _
	)

	dim as FBSYMBOL ptr label = any

	if( proc = NULL ) then exit sub

	'' make sure gosub-ctx var is declared
	astGosubAddInit( proc )

	if( CBackend() ) then
		astAdd( astNewBRANCH( AST_OP_CALL, l ) )
	elseif( AsmBackend() ) then
		'' ctx += 1
		astAdd( astBuildVarInc( symbGetProcGosubSym( proc ), 1 ) )

		astAdd( astNewBRANCH( AST_OP_CALL, l ) )
		astGosubMarkTarget( l )
	else

		'' build the call to setjmp()
		'' on mingw-w64, setjmp() takes 2 parameters
		'' no need to check target here, rtlSetJmp() will take care of the call.
		'' see rtl-gosub.bas:rtlSetJmp()
		''
		'' if ( setjmp( fb_GosubPush( @ctx ) ) ) = 0 ) then
		'' if ( setjmp( fb_GosubPush( @ctx ), 0 ) = 0 ) then

		label = symbAddLabel( NULL )

		astAdd( astBuildBranch( _
				astNewBOP( AST_OP_EQ, _
					rtlSetJmp( rtlGosubPush( _
						astNewADDROF( astNewVAR( symbGetProcGosubSym( proc ) ) ) _
					) ), _
					astNewCONSTi( 0 ) ), _
			  label, _
			  FALSE ) )

		'' goto label
		astAdd( astNewBRANCH( AST_OP_JMP, l ) )

		'' end if
		astAdd( astNewLABEL( label ) )
	end if
	fbSemanticModelProcedureState(proc, "gosub-direct", iif(DirectBackend(), "call-ret", "setjmp"), NULL, l)

end sub

sub astGosubAddJumpPtr _
	( _
		byval proc as FBSYMBOL ptr, _
		byval jumptb as ASTNODE ptr, _
		byval exitlabel as FBSYMBOL ptr _
	)

	dim as FBSYMBOL ptr label = any

	if( proc = NULL ) then exit sub

	'' make sure gosub-ctx var is declared
	astGosubAddInit( proc )

	if( CBackend() ) then
		'' The parser checks the selector before this saved return site.
		'' A local dispatch label keeps computed GOSUB on the same CALL path.
		label = symbAddLabel(NULL)
		astAdd(astNewBRANCH(AST_OP_CALL, label))
		astAdd(astNewBRANCH(AST_OP_JMP, exitlabel))
		astAdd(astNewLABEL(label))
		astAdd(jumptb)
	elseif( AsmBackend() ) then
		'' ctx += 1
		astAdd( astBuildVarInc( symbGetProcGosubSym( proc ), 1 ) )

		astAdd( astNewSTACK( AST_OP_PUSH, _
				astNewADDROF( astNewVAR( exitlabel ) ) ) )

		'' goto table[expr]
		astAdd( jumptb )
	else
		'' make sure gosub-ctx var is declared
		astGosubAddInit( proc )

		'' if ( setjmp( fb_GosubPush( @ctx ) ) ) = 0 ) then
		'' if ( setjmp( fb_GosubPush( @ctx ), 0 ) ) = 0 ) then
		label = symbAddLabel( NULL )

		astAdd( astBuildBranch( _
				astNewBOP( AST_OP_EQ, _
					rtlSetJmp( rtlGosubPush( _
						astNewADDROF( astNewVAR( symbGetProcGosubSym( proc ) ) ) _
					) ), _
					astNewCONSTi( 0 ) ), _
			  label, _
			  FALSE ) )

		'' goto table[expr]
		astAdd( jumptb )

		'' end if
		astAdd( astNewLABEL( label ) )

		'' jump to exit label
		astAdd( astNewBRANCH( AST_OP_JMP, exitlabel ) )
	end if
	fbSemanticModelProcedureState(proc, "gosub-computed", iif(DirectBackend(), "call-ret", "setjmp"), NULL, exitlabel)

end sub

'':::::
function astGosubAddReturn _
	( _
		byval proc as FBSYMBOL ptr, _
		byval l as FBSYMBOL ptr _
	) as integer

	dim as FBSYMBOL ptr label = any

	if( proc = NULL ) then
		function = FALSE
		exit function
	end if

	'' make sure gosub-ctx var is declared
	astGosubAddInit( proc )

	if( AsmBackend() orelse (CBackend() andalso (l = NULL)) ) then

		'' if( ctx <> 0 ) then
		label = symbAddLabel( NULL )

		astAdd( astBuildBranch( _
				astNewBOP( AST_OP_NE, _
					astNewVAR( symbGetProcGosubSym( proc ) ), _
					astNewCONSTi( 0 ) ), _
			  label, _
			  FALSE ) )

		'' The C context is a pointer, maintained by the runtime target stack.
		if( AsmBackend() ) then
			astAdd( astBuildVarInc( symbGetProcGosubSym( proc ), -1 ) )
		end if

		'' RETURN
		if( l = NULL ) then
			astAdd( astNewBRANCH( AST_OP_RET, NULL ) )

		'' RETURN [label]
		else
			'' pop return address from the stack.  Uses "POP immed" which will be
			'' handled specially in emit_x86.bas::_emitPOPI()
			astAdd( astNewSTACK( AST_OP_POP, _
				astNewCONSTi( env.pointersize ) ) )

			'' GOTO label
			astAdd( astNewBRANCH( AST_OP_JMP, l ) )

		end if

		'' else
		astAdd( astNewLABEL( label ) )

		'' set/throw error
		rtlErrorSetNum( astNewCONSTi( FB_RTERROR_RETURNWITHOUTGOSUB ) )
		if( env.clopt.errorcheck ) then
			rtlErrorThrow( astNewCONSTi( FB_RTERROR_RETURNWITHOUTGOSUB ), _
								lexLineNum( ), env.inf.name )
		end if

		'' end if

		function = TRUE

	else

		'' RETURN
		if( l = NULL ) then

			'' fb_GosubReturn( @ctx )
			function = rtlGosubReturn( astNewADDROF( astNewVAR( symbGetProcGosubSym( proc ) ) ) )

		'' RETURN [label]
		else

			'' if( fb_GosubPop( @ctx ) = 0 ) then
			label = symbAddLabel( NULL )

			astAdd( astBuildBranch( _
					astNewBOP( AST_OP_EQ, _
						rtlGosubPop( _
							astNewADDROF( astNewVAR( symbGetProcGosubSym( proc ) ) ) _
						), _
						astNewCONSTi( 0 ) ), _
				  label, _
				  FALSE ) )

			'' goto label
			astAdd( astNewBRANCH( AST_OP_JMP, l ) )

			'' else
			astAdd( astNewLABEL( label ) )

			'' set/throw error
			rtlErrorSetNum( astNewCONSTi( FB_RTERROR_RETURNWITHOUTGOSUB ) )
			if( env.clopt.errorcheck ) then
				rtlErrorThrow( astNewCONSTi( FB_RTERROR_RETURNWITHOUTGOSUB ), _
									lexLineNum( ), env.inf.name )
			end if

			'' end if

			function = TRUE

		end if

	end if

	fbSemanticModelProcedureState(proc, "gosub-return", iif(DirectBackend(), "call-ret", "setjmp"), NULL, l)

end function

sub astGosubAddExit(byval proc as FBSYMBOL ptr)
	if( proc = NULL ) then exit sub

	if( symbGetProcStatGosub( proc ) ) then
		if( AsmBackend() = FALSE ) then
			astAdd( rtlGosubExit( astNewADDROF( astNewVAR( symbGetProcGosubSym( proc ) ) ) ) )
		end if
		fbSemanticModelProcedureState(proc, "gosub-exit", iif(DirectBackend(), "call-ret", "setjmp"))
	end if
end sub

'' end of ast/ast-gosub.bas
