'' Project: FreeBASIC compiler - compiler runtime call lowering
'' -----------------------------------------
''
'' File: runtime/rtl-gosub.bas
''
'' Purpose:
''
''     Declare and lower rtlib support for GOSUB/RETURN (using setjmp/longjmp).
''
'' Responsibilities:
''
''     - declare and select the runtime intrinsic family described below
''     - build typed AST calls and describe required argument conventions
''
'' This file intentionally does NOT contain:
''
''     - the runtime functions implemented under src/rtlib or graphics libraries
''

'' rtlib support for GOSUB/RETURN (using setjmp/longjmp)
''
'' chng: apr/2008 written [jeffm]

#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "ast/ast.bi"
#include once "lexer/lex.bi"
#include once "runtime/rtl.bi"

	dim shared as const FB_RTL_PROCDEF funcdata( 0 to ... ) = _
	{ _
		/' function fb_GosubPush( byval ctx as any ptr ptr ) as any ptr '/ _
		( _
			@FB_RTL_GOSUBPUSH, NULL, _
			typeAddrOf( FB_DATATYPE_VOID ), FB_FUNCMODE_FBCALL, _
			NULL, FB_RTL_OPT_NONE, _
			1, _
			{ _
				( typeMultAddrOf( FB_DATATYPE_VOID, 2 ), FB_PARAMMODE_BYVAL, FALSE ) _
			} _
		), _
		/' function fb_GosubPop( byval ctx as any ptr ptr ) as long '/ _
		( _
			@FB_RTL_GOSUBPOP, NULL, _
			FB_DATATYPE_LONG, FB_FUNCMODE_FBCALL, _
			NULL, FB_RTL_OPT_NONE, _
			1, _
			{ _
				( typeMultAddrOf( FB_DATATYPE_VOID, 2 ), FB_PARAMMODE_BYVAL, FALSE ) _
			} _
		), _
		/' function fb_GosubReturn( byval ctx as any ptr ptr ) as long '/ _
		( _
			@FB_RTL_GOSUBRETURN, NULL, _
			FB_DATATYPE_LONG, FB_FUNCMODE_FBCALL, _
			NULL, FB_RTL_OPT_NONE, _
			1, _
			{ _
				( typeMultAddrOf( FB_DATATYPE_VOID, 2 ), FB_PARAMMODE_BYVAL, FALSE ) _
			} _
		), _
		/' sub fb_GosubExit( byval ctx as any ptr ptr ) '/ _
		( _
			@FB_RTL_GOSUBEXIT, NULL, _
			FB_DATATYPE_VOID, FB_FUNCMODE_FBCALL, _
			NULL, FB_RTL_OPT_NONE, _
			1, _
			{ _
				( typeMultAddrOf( FB_DATATYPE_VOID, 2 ), FB_PARAMMODE_BYVAL, FALSE ) _
			} _
		), _
		/' EOL '/ _
		( _
			NULL _
		) _
	 }

	'' Win32 _setjmp()
	dim shared as const FB_RTL_PROCDEF funcdata1_win32( 0 to ... ) = _
	{ _
		/' function fb_SetJmp cdecl( byval buf as any ptr ) as long '/ _
		( _
			@FB_RTL_SETJMP, @"_setjmp", _
			FB_DATATYPE_LONG, FB_FUNCMODE_CDECL, _
			NULL, FB_RTL_OPT_NONE, _
			1, _
			{ _
				( typeAddrOf( FB_DATATYPE_VOID ), FB_PARAMMODE_BYVAL, FALSE ) _
			} _
		), _
		/' EOL '/ _
		( _
			NULL _
		) _
	 }

	'' Win64 _setjmp()
	dim shared as const FB_RTL_PROCDEF funcdata1_win64( 0 to ... ) = _
	{ _
		/' function fb_SetJmp cdecl( byval buf as any ptr ) as long '/ _
		( _
			@FB_RTL_SETJMP, @"_setjmp", _
			FB_DATATYPE_LONG, FB_FUNCMODE_CDECL, _
			NULL, FB_RTL_OPT_NONE, _
			2, _
			{ _
				( typeAddrOf( FB_DATATYPE_VOID ), FB_PARAMMODE_BYVAL, FALSE ), _
				( typeAddrOf( FB_DATATYPE_VOID ), FB_PARAMMODE_BYVAL, FALSE ) _
			} _
		), _
		/' EOL '/ _
		( _
			NULL _
		) _
	 }

	'' GCC/Clang builtin used as the second Win64 _setjmp() argument.
	dim shared as const FB_RTL_PROCDEF funcdata1_win64_frameaddress( 0 to ... ) = _
	{ _
		/' function fb_FrameAddress cdecl( byval level as ulong ) as any ptr '/ _
		( _
			@FB_RTL_FRAMEADDRESS, @"__builtin_frame_address", _
			typeAddrOf( FB_DATATYPE_VOID ), FB_FUNCMODE_CDECL, _
			NULL, FB_RTL_OPT_NONE, _
			1, _
			{ _
				( FB_DATATYPE_ULONG, FB_PARAMMODE_BYVAL, FALSE ) _
			} _
		), _
		/' EOL '/ _
		( _
			NULL _
		) _
	 }

	'' Win64 ARM64 __mingw_setjmp()
	dim shared as const FB_RTL_PROCDEF funcdata1_win64_arm( 0 to ... ) = _
	{ _
		/' function fb_SetJmp cdecl( byval buf as any ptr ) as long '/ _
		( _
			@FB_RTL_SETJMP, @"__mingw_setjmp", _
			FB_DATATYPE_LONG, FB_FUNCMODE_CDECL, _
			NULL, FB_RTL_OPT_NONE, _
			1, _
			{ _
				( typeAddrOf( FB_DATATYPE_VOID ), FB_PARAMMODE_BYVAL, FALSE ) _
			} _
		), _
		/' EOL '/ _
		( _
			NULL _
		) _
	 }

	'' Non-NetBSD setjmp()
	dim shared as const FB_RTL_PROCDEF funcdata2_common( 0 to ... ) = _
	{ _
		/' function fb_SetJmp cdecl( byval buf as any ptr ) as long '/ _
		( _
			@FB_RTL_SETJMP, @"setjmp", _
			FB_DATATYPE_LONG, FB_FUNCMODE_CDECL, _
			NULL, FB_RTL_OPT_NONE, _
			1, _
			{ _
				( typeAddrOf( FB_DATATYPE_VOID ), FB_PARAMMODE_BYVAL, FALSE ) _
			} _
		), _
		/' EOL '/ _
		( _
			NULL _
		) _
	}

	'' NetBSD setjmp()
	dim shared as const FB_RTL_PROCDEF funcdata2_netbsd( 0 to ... ) = _
	{ _
		/' function fb_SetJmp cdecl( byval buf as any ptr ) as long '/ _
		( _
			@FB_RTL_SETJMP, @"_setjmp", _
			FB_DATATYPE_LONG, FB_FUNCMODE_CDECL, _
			NULL, FB_RTL_OPT_NONE, _
			1, _
			{ _
				( typeAddrOf( FB_DATATYPE_VOID ), FB_PARAMMODE_BYVAL, FALSE ) _
			} _
		), _
		/' EOL '/ _
		( _
			NULL _
		) _
	}

'' Target identifiers are private to one C activation. Their public runtime
'' declarations preserve the existing opaque, one-pointer GOSUB context.
dim shared as const FB_RTL_PROCDEF targetdata(0 to ...) = _
{ _
	(@FB_RTL_GOSUBPUSHTARGET, NULL, FB_DATATYPE_LONG, FB_FUNCMODE_FBCALL, _
	 NULL, FB_RTL_OPT_NONE, 2, _
	 { (typeMultAddrOf(FB_DATATYPE_VOID, 2), FB_PARAMMODE_BYVAL, FALSE), _
	   (FB_DATATYPE_ULONG, FB_PARAMMODE_BYVAL, FALSE) }), _
	(@FB_RTL_GOSUBRETURNTARGET, NULL, FB_DATATYPE_ULONG, FB_FUNCMODE_FBCALL, _
	 NULL, FB_RTL_OPT_NONE, 1, _
	 { (typeMultAddrOf(FB_DATATYPE_VOID, 2), FB_PARAMMODE_BYVAL, FALSE) }), _
	(NULL) _
}

'':::::
	sub rtlGosubModInit( )

	'' Language GOSUB services follow the selected dialect.
	if( fbLangOptIsSet( FB_LANG_OPT_GOSUB ) ) then

		rtlAddIntrinsicProcs( @funcdata(0), FALSE, FALSE, FB_RTL_DOMAIN_GOSUB )
		if( env.clopt.backend = FB_BACKEND_GCC or env.clopt.backend = FB_BACKEND_CLANG ) then
			rtlAddIntrinsicProcs(@targetdata(0), FALSE, FALSE, FB_RTL_DOMAIN_GOSUB)
		end if

	end if

	'' C ERROR owners also need a native checkpoint when the source dialect
	'' has no GOSUB. Register the internal setjmp family without enabling the
	'' language's GOSUB services or syntax.
	if( fbLangOptIsSet(FB_LANG_OPT_GOSUB) orelse _
	    env.clopt.backend = FB_BACKEND_GCC orelse env.clopt.backend = FB_BACKEND_CLANG ) then
		if( env.clopt.target = FB_COMPTARGET_WIN32 ) then
			if( fbIs64bit() ) then
				if( fbGetCpuFamily( ) = FB_CPUFAMILY_AARCH64 ) then
					rtlAddIntrinsicProcs( @funcdata1_win64_arm(0), FALSE, FALSE, FB_RTL_DOMAIN_GOSUB )
				else
					rtlAddIntrinsicProcs( @funcdata1_win64(0), FALSE, FALSE, FB_RTL_DOMAIN_GOSUB )
					rtlAddIntrinsicProcs( @funcdata1_win64_frameaddress(0), FALSE, FALSE, FB_RTL_DOMAIN_GOSUB )
				end if
			else
				rtlAddIntrinsicProcs( @funcdata1_win32(0), FALSE, FALSE, FB_RTL_DOMAIN_GOSUB )
			end if
		elseif( env.clopt.target = FB_COMPTARGET_NETBSD ) then
			rtlAddIntrinsicProcs( @funcdata2_netbsd(0), FALSE, FALSE, FB_RTL_DOMAIN_GOSUB )
		else
			rtlAddIntrinsicProcs( @funcdata2_common(0), FALSE, FALSE, FB_RTL_DOMAIN_GOSUB )
		end if

	end if

end sub

'':::::
sub rtlGosubModEnd( )

	'' procs will be deleted when symbEnd is called

end sub

'':::::
function rtlGosubPush _
	( _
		byval ctx as ASTNODE ptr _
	) as ASTNODE ptr

	dim as ASTNODE ptr proc = any

	function = NULL

	proc = astNewCALL( PROCLOOKUP( GOSUBPUSH ) )

	'' byval ctx as any ptr ptr
	if( astNewARG( proc, ctx ) = NULL ) then
		exit function
	end if

	function = proc

end function

'':::::
function rtlGosubPop _
	( _
		byval ctx as ASTNODE ptr _
	) as ASTNODE ptr

	dim as ASTNODE ptr proc = any

	function = NULL

	proc = astNewCALL( PROCLOOKUP( GOSUBPOP ) )

	'' byval ctx as any ptr ptr
	if( astNewARG( proc, ctx ) = NULL ) then
		exit function
	end if

	function = proc

end function

function rtlGosubReturn( byval ctx as ASTNODE ptr ) as integer
	dim as ASTNODE ptr proc = any

	proc = astNewCALL( PROCLOOKUP( GOSUBRETURN ) )

	'' byval ctx as any ptr ptr
	if( astNewARG( proc, ctx ) = NULL ) then
		return FALSE
	end if

	astAdd( rtlErrorCheck( proc ) )
	return TRUE
end function

'':::::
function rtlGosubExit _
	( _
		byval ctx as ASTNODE ptr _
	) as ASTNODE ptr

	dim as ASTNODE ptr proc = any

	function = NULL

	proc = astNewCALL( PROCLOOKUP( GOSUBEXIT ) )

	'' byval ctx as any ptr ptr
	if( astNewARG( proc, ctx ) = NULL ) then
		exit function
	end if

	function = proc

end function

'':::::
function rtlSetJmp _
	( _
		byval ctx as ASTNODE ptr _
	) as ASTNODE ptr

	dim as ASTNODE ptr proc = any
	dim as ASTNODE ptr frame = any

	function = NULL

	proc = astNewCALL( PROCLOOKUP( SETJMP ) )

	'' byval ctx as any ptr ptr
	if( astNewARG( proc, ctx ) = NULL ) then
		exit function
	end if

	'' mingw 64bit x86_64 takes 2 arguments
	'' see also ast-gosub.bas:astGosubAddJump()
	''
	'' Current MinGW-w64 setjmp.h passes __builtin_frame_address(0), allowing
	'' SEH stack unwinding to find the caller frame.  Keep the NULL fallback for
	'' non-C backends where the C builtin is not available.

	if( env.clopt.target = FB_COMPTARGET_WIN32 ) then
		if( fbIs64bit() ) then
			if( fbGetCpuFamily( ) <> FB_CPUFAMILY_AARCH64 ) then
				select case( env.clopt.backend )
				case FB_BACKEND_GCC, FB_BACKEND_CLANG
					frame = astNewCALL( PROCLOOKUP( FRAMEADDRESS ) )
					if( astNewARG( frame, astNewCONSTi( 0, FB_DATATYPE_ULONG ) ) = NULL ) then
						exit function
					end if
					if( astNewARG( proc, frame ) = NULL ) then
						exit function
					end if
				case else
					if( astNewARG( proc, astNewCONSTi( 0 ) ) = NULL ) then
						exit function
					end if
				end select
			end if
		end if
	end if

	function = proc

end function

'' end of runtime/rtl-gosub.bas
