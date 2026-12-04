'' Project: FreeBASIC compiler - AmigaOS C backend
'' -----------------------------------------------
''
'' File: backend/c/platforms/amiga/ir-hlc-platform.bi
''
'' Purpose:
''     Write floating point constants for the native GCC-Pack compiler.
''
'' Responsibilities:
''     - emit finite literals that GCC-Pack 2.95 can read
''
'' This file intentionally does NOT contain:
''     - cross compiler options or non-finite literal handling

#if defined(__FB_AMIGA__)
declare function irHlcAmigaSnprintf cdecl alias "snprintf" ( _
	byval buffer as zstring ptr, byval capacity as uinteger, _
	byval format as const zstring ptr, ... ) as long
#endif

private function irHlcAmigaEmitFiniteFloat( byval value as double, byref text as string ) as integer
	#if defined(__FB_AMIGA__)
		if( env.clopt.target <> FB_COMPTARGET_AMIGA ) then return FALSE

		'' GCC-Pack 2.95 aborts in real_hex on C99 hexadecimal literals.
		'' Scientific notation in the compiler's C locale preserves signed
		'' zero. Its 17 significant digits round-trip IEEE binary64, and
		'' also suffice for a widened single. Allow room for sign, exponent
		'' (up to three digits for binary64), and the terminating NUL.
		dim as zstring * 32 buffer
		dim as long length = irHlcAmigaSnprintf( @buffer, sizeof( buffer ), "%.16e", value )
		if( length <= 0 orelse length >= sizeof( buffer ) ) then
			errReport( FB_ERRMSG_INTERNAL )
			text = "0.0"
		else
			text = buffer
		end if
		return TRUE
	#else
		return FALSE
	#endif
end function

'' end of backend/c/platforms/amiga/ir-hlc-platform.bi
