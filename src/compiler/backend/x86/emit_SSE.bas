'' Project: FreeBASIC compiler - x86 assembly backend
'' -----------------------------------------
''
'' File: backend/x86/emit_SSE.bas
''
'' Purpose:
''
''     Encode x86 SSE operations and conversions between SSE and x87 values.
''
'' Responsibilities:
''
''     - lower three-address IR and allocate x86 register classes
''     - emit x86 or SSE instructions through the assembly interface
''
'' This file intentionally does NOT contain:
''
''     - BASIC grammar or external assembler execution
''

'' code generation for x86 Streaming SIMD Extensions, GNU assembler (GAS/Intel arch)
''
'' chng: june/2008 written [bryan]

#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "backend/x86/reg.bi"
#include once "backend/ir.bi"
#include once "runtime/rtl.bi"
#include once "backend/x86/emit.bi"
#include once "backend/debug/emitdbg.bi"
#include once "support/containers/hash.bi"
#include once "symbols/symb.bi"
#include once "backend/x86/emit-private.bi"

const SSE_XMM_ALIGNMENT = 16
const SSE_VECTOR_WIDTH_2 = 2
const SSE_VECTOR_WIDTH_3 = 3
const SSE_VECTOR_WIDTH_4 = 4

'' These constants are the IEEE bit patterns consumed by the target.
'' Use integer literals to preserve every bit on either host word size.
const SSE_F64_SIGN_BIT = &h8000000000000000
const SSE_F32_SIGN_BIT = &h80000000
const SSE_F64_MAGNITUDE = &h7FFFFFFFFFFFFFFF
const SSE_F32_MAGNITUDE = &h7FFFFFFF
const SSE_F64_NEGATIVE_ONE = &hBFF0000000000000
const SSE_F32_NEGATIVE_ONE = &hBF800000
const SSE_F64_65536 = &h40F0000000000000
const SSE_F32_65536 = &h47800000

private sub hULONG2DBL _
	( _
		byval svreg as IRVREG ptr _
	) static

	ASSERT_PROC_DECL( EMIT_UOPCB )

	dim as string label, aux, ostr

	label = *symbUniqueLabel( )

	hPrepOperand( svreg, aux, FB_DATATYPE_INTEGER, 0, TRUE )
	ostr = "cmp " + aux + ", 0"

	outp ostr
	ostr = "jns " + label
	outp ostr
	hPUSH( "0x403f" )
	hPUSH( "0x80000000" )
	hPUSH( "0" )
	outp "fldt [esp]"
	outp "add esp, 12"
	outp "faddp"
	hLABEL( label )

end sub

private sub _emitLOADB2F_SSE( byval dvreg as IRVREG ptr, byval svreg as IRVREG ptr )

	ASSERT_PROC_DECL( EMIT_BOPCB )
	EMIT_REQUIRE_OPERAND( dvreg )

	dim as string dst
	dim as integer ddsize = any

	'' load source to ST(0)
	emitX86LoadB2F( dvreg, svreg )

	hPrepOperand( dvreg, dst )
	ddsize = typeGetSize( dvreg->dtype )

	'' pop from FPU STACK and load to SSE register
	outp "sub esp" + COMMA + str( ddsize )
	if( ddsize > X86_DWORD_BYTES ) then
		outp "fstp qword ptr [esp]"
		outp "movlpd " + dst + COMMA + "qword ptr [esp]"
	else
		outp "fstp dword ptr [esp]"
		outp "movss " + dst + COMMA + "dword ptr [esp]"
	end if
	outp "add esp" + COMMA + str( ddsize )

end sub

private sub hMoveSSEREGToFPUSTACK _
	( _
		byval svreg as IRVREG ptr _
	)

	EMIT_REQUIRE_OPERAND( svreg )
	dim as string src
	dim as integer sdsize

	'' use stack to move from SSE register to FPU STACK
	'' This is just  to get some cbool(expression) stuff
	'' working for the test-suite.  It should probably
	'' have it's own implementation.

	'' load SSE register and push to FPU STACK
	sdsize = typeGetSize( svreg->dtype )
	outp "sub esp" + COMMA + str( sdsize )

	hPrepOperand( svreg, src )

	if( sdsize > X86_DWORD_BYTES ) then
		outp "movlpd qword ptr [esp]" + COMMA + src
		outp "fld qword ptr [esp]"
	else
		outp "movss dword ptr [esp]" + COMMA + src
		outp "fld dword ptr [esp]"
	end if

	outp "add esp" + COMMA + str( sdsize )

end sub

private sub _emitLOADF2B_SSE( byval dvreg as IRVREG ptr, byval svreg as IRVREG ptr )

	ASSERT_PROC_DECL( EMIT_BOPCB )
	EMIT_REQUIRE_OPERAND( svreg )

	if( svreg->regFamily = IR_REG_SSE ) then
		if( svreg->typ = IR_VREGTYPE_REG ) then
			hMoveSSEREGToFPUSTACK( svreg )
		end if
	end if

	'' let x86 LOADF2B handle it from the FPU STACK to destine
	emitX86LoadF2B( dvreg, svreg )

end sub


'':::::
private sub _emitSTORF2L_SSE _
	( _
		byval dvreg as IRVREG ptr, _
		byval svreg as IRVREG ptr _
	) static

	ASSERT_PROC_DECL( EMIT_BOPCB )
	EMIT_REQUIRE_OPERANDS( dvreg, svreg )

	dim as string dst

	'' signed?
	if( typeIsSigned( dvreg->dtype ) = 0) then exit sub

	if( svreg->regFamily = IR_REG_SSE ) then
		hMoveSSEREGToFPUSTACK( svreg )
	end if

	hPrepOperand( dvreg, dst )
	outp "fistp " + dst

end sub

'':::::
private sub _emitSTORF2I_SSE _
	( _
		byval dvreg as IRVREG ptr, _
		byval svreg as IRVREG ptr _
	) static

	ASSERT_PROC_DECL( EMIT_BOPCB )
	EMIT_REQUIRE_OPERANDS( dvreg, svreg )

	dim as string dst, src
	dim as integer sdsize, ddsize
	dim as string ostr
	dim as string aux, aux8, aux16
	dim as integer isfree, reg, wasreg
	hPrepOperand( dvreg, dst )
	hPrepOperand( svreg, src )

	sdsize = typeGetSize( svreg->dtype )
	ddsize = typeGetSize( dvreg->dtype )

	'' special case if the dst is uinteger
	if( (ddsize = X86_DWORD_BYTES) and (typeIsSigned( dvreg->dtype ) = 0) ) then
		outp "sub esp, 8"
		if( svreg->typ <> IR_VREGTYPE_REG ) then
			outp "fld " + src
		elseif( svreg->regFamily = IR_REG_SSE ) then
			if( sdsize > X86_DWORD_BYTES ) then
				outp "movlpd qword ptr [esp], " + src
				outp "fld qword ptr [esp]"
			else
				outp "movss dword ptr [esp], " + src
				outp "fld dword ptr [esp]"
			end if
		end if
		outp "fistp qword ptr [esp]"
		hPOP dst
		outp "add esp, 4"
		exit sub
	end if

	'' special case if the dst is signed short
	if( ddsize = X86_WORD_BYTES ) and ( typeIsSigned( dvreg->dtype ) ) then
		outp "sub esp, 8"
		if( svreg->typ <> IR_VREGTYPE_REG ) then
			outp "fld " + src
		elseif( svreg->regFamily = IR_REG_SSE ) then
			if( sdsize > X86_DWORD_BYTES ) then
				outp "movlpd qword ptr [esp], " + src
				outp "fld qword ptr [esp]"
			else
				outp "movss dword ptr [esp], " + src
				outp "fld dword ptr [esp]"
			end if
		end if
		outp "fistp " + dst
		outp "add esp, 8"
		exit sub
	end if

	if( (dvreg->typ = IR_VREGTYPE_REG) andalso (ddsize = X86_DWORD_BYTES) ) then
		'' dst is 32-bit register
		isfree = TRUE
		aux = dst
		wasreg = TRUE
	else
		'' dst is not 32-bit register
		wasreg = FALSE
		'' find a register
		reg = hFindRegNotInVreg( svreg )

		aux = *hGetRegName( FB_DATATYPE_INTEGER, reg )

		isfree = hIsRegFree( FB_DATACLASS_INTEGER, reg )
		if( isfree = FALSE ) then
			hPUSH aux
		end if
	end if

	if( svreg->regFamily = IR_REG_FPU_STACK ) then
		outp "sub esp, 4"
		outp "fistp dword ptr [esp]"
		outp "mov " + aux + COMMA + "dword ptr [esp]"
		outp "add esp, 4"
	else
		if( sdsize > X86_DWORD_BYTES ) then
			outp "cvtsd2si " + aux + COMMA + src
		else
			outp "cvtss2si " + aux + COMMA + src
		end if
	end if

	if( wasreg = FALSE ) Then
		if( ddsize = 1 ) then
			aux8 = *hGetRegName( FB_DATATYPE_BYTE, reg )
			outp "mov " + dst + COMMA + aux8
		elseif( ddsize = X86_WORD_BYTES ) then
			aux16 = *hGetRegName( FB_DATATYPE_SHORT, reg )
			outp "mov " + dst + COMMA + aux16
		else
			outp "mov " + dst + COMMA + aux
		end if
		if( isfree = FALSE ) then
			hPOP aux
		end if
	end if

end sub



'' NOTE:    this is identical to the FPU code, which is probably
''      faster than any SSE implementation
'':::::
private sub _emitSTORL2F_SSE _
	( _
		byval dvreg as IRVREG ptr, _
		byval svreg as IRVREG ptr _
	) static

	ASSERT_PROC_DECL( EMIT_BOPCB )
	EMIT_REQUIRE_OPERAND( svreg )

	dim as string dst, src, aux
	dim as string ostr

	hPrepOperand( dvreg, dst )
	hPrepOperand( svreg, src )

	if( (svreg->typ = IR_VREGTYPE_REG) or (svreg->typ = IR_VREGTYPE_IMM) ) then

		'' signed?
		if( typeIsSigned( svreg->dtype ) ) then

			hPrepOperand64( svreg, src, aux )

			hPUSH( aux )
			hPUSH( src )

			ostr = "fild " + dtypeTB(svreg->dtype).mname + " [esp]"
			outp ostr

			outp "add esp, 8"

		'' unsigned..
		else
			hPrepOperand64( svreg, src, aux )
			hPUSH aux
			hPUSH src
			outp "fild qword ptr [esp]"
			outp "add esp, 8"
			hULONG2DBL( svreg )

		end if

	'' not a reg or imm
	else
		'' signed?
		if( typeIsSigned( svreg->dtype ) ) then
			ostr = "fild " + src
			outp ostr

		'' unsigned, try a bigger type..
		else
			ostr = "fild " + src
			outp ostr
			hULONG2DBL( svreg )

		end if
	end if

	ostr = "fstp " + dst
	outp ostr

end sub

'':::::
private sub _emitSTORI2F_SSE _
	( _
		byval dvreg as IRVREG ptr, _
		byval svreg as IRVREG ptr _
	) static

	ASSERT_PROC_DECL( EMIT_BOPCB )
	EMIT_REQUIRE_OPERANDS( dvreg, svreg )

	dim as string dst, src, aux
	dim as integer ddsize, sdsize, reg, isfree
	dim as string ostr

	hPrepOperand( dvreg, dst )
	hPrepOperand( svreg, src )

	ddsize = typeGetSize( dvreg->dtype )
	sdsize = typeGetSize( svreg->dtype )

	'' special case for unsigned integers
	if( (typeIsSigned( svreg->dtype ) = 0) andalso (sdsize = X86_DWORD_BYTES) ) then
		hPUSH "0"
		hPUSH src
		outp "fild qword ptr [esp]"
		outp "add esp, 8"
		outp "fstp " + dst
		exit sub
	end if

	if( (svreg->typ <> IR_VREGTYPE_IMM) andalso (sdsize = X86_DWORD_BYTES) ) then
		'' src is 32-bit reg or 32-bit mem
		aux = src
		isFree = TRUE
	else
		'' src is not 32-bit or it is immediate number
		'' find a register
		reg = hFindRegNotInVreg( svreg )
		aux = *hGetRegName( FB_DATATYPE_INTEGER, reg )

		isfree = hIsRegFree( FB_DATACLASS_INTEGER, reg )
		if( isfree = FALSE ) then
			hPUSH aux
		end if

		'' put the src into aux
		if( svreg->typ = IR_VREGTYPE_IMM ) then
			outp "mov " + aux + COMMA + src
		else
			if( typeIsSigned( svreg->dtype ) ) then
				ostr = "movsx "
			else
				ostr = "movzx "
			end if
			outp ostr + aux + COMMA + src
		end if
	end if

	if( ddsize > X86_DWORD_BYTES ) then
		outp "cvtsi2sd xmm7" + COMMA + aux
		outp "movlpd " + dst + COMMA + "xmm7"
	else
		outp "cvtsi2ss xmm7" + COMMA + aux
		outp "movss " + dst + COMMA + "xmm7"
	end if

	if( isfree = FALSE ) then
		hPOP aux
	end if
end sub

private sub hEmitStoreFreg2F_SSE _
	( _
		byval dvreg as IRVREG ptr, _
		byval svreg as IRVREG ptr _
	) static

	ASSERT_PROC_DECL( EMIT_BOPCB )
	EMIT_REQUIRE_OPERANDS( dvreg, svreg )

	dim as string dst, src
	dim as integer ddsize

	hPrepOperand( dvreg, dst, , , , FALSE )
	hPrepOperand( svreg, src, , , , FALSE )

	ddsize = typeGetSize( dvreg->dtype )

	if( ( svreg->vector = SSE_VECTOR_WIDTH_2 ) andalso ( ddsize > X86_DWORD_BYTES ) ) then
		outp "movupd " + dst + COMMA + src
		exit sub
	end if

	if( svreg->vector = SSE_VECTOR_WIDTH_2 ) then
		outp "movlps " + dst + COMMA + src
	elseif( svreg->vector = SSE_VECTOR_WIDTH_3 ) then
		outp "movhlps xmm7" + COMMA + src
		outp "movlps " + dst + COMMA + src
		hPrepOperand( dvreg, dst, , X86_QWORD_BYTES, FALSE )
		outp "movss " + dst + COMMA + "xmm7"
	elseif( svreg->vector = SSE_VECTOR_WIDTH_4 ) then
		outp "movups " + dst + COMMA + src
	end if

end sub

'':::::
private sub _emitSTORF2F_SSE _
	( _
		byval dvreg as IRVREG ptr, _
		byval svreg as IRVREG ptr _
	) static

	ASSERT_PROC_DECL( EMIT_BOPCB )
	EMIT_REQUIRE_OPERANDS( dvreg, svreg )

	dim as string dst, src
	dim as integer ddsize, sdsize, src_vec
	dim as string ostr

	hPrepOperand( dvreg, dst, , , , FALSE )
	hPrepOperand( svreg, src, , , , FALSE )

	ddsize = typeGetSize( dvreg->dtype )
	sdsize = typeGetSize( svreg->dtype )

	src_vec = ( svreg->vector > 0 )

	if( svreg->typ = IR_VREGTYPE_REG ) then
		'' if the src was returned from a function, it is in st(0)
		if( svreg->regFamily = IR_REG_FPU_STACK ) then
			hPrepOperand( dvreg, dst )
			outp "fstp " + dst
			exit sub
		end if

		if( src_vec ) then
			hEmitStoreFreg2F_SSE dvreg, svreg
			exit sub
		end if

		if( ddsize > X86_DWORD_BYTES ) then
			if( sdsize <= X86_DWORD_BYTES ) then
				'' convert src to double, then move
				outp "cvtss2sd " + src + COMMA + src
			endif

			outp "movlpd " + dst + COMMA + src
		else
			'' dst is single
			'' if src is double, convert it to single first
			if( sdsize > X86_DWORD_BYTES ) then
				outp "cvtsd2ss " + src + COMMA + src
			end if
			outp "movss " + dst + COMMA + src
		endif
	else
		'' same size? just copy..
		if( sdsize = ddsize ) then
			if( src_vec ) then
				hPrepOperand( dvreg, dst, , , , FALSE )
				hPrepOperand( svreg, src, , , , FALSE )
				if( ddsize > X86_DWORD_BYTES ) then
					outp "movupd xmm7" + COMMA + src
					outp "movupd " + dst + COMMA + "xmm7"
				else
					if( svreg->vector = SSE_VECTOR_WIDTH_2 ) then
						outp "movlps xmm7" + COMMA + src
						outp "movlps " + dst + COMMA + "xmm7"
					elseif( svreg->vector = SSE_VECTOR_WIDTH_3 ) then
						outp "movups xmm7" + COMMA + src
						outp "movlps " + dst + COMMA + "xmm7"
						outp "unpckhps xmm7, xmm7"
						hPrepOperand( dvreg, dst, , 8, FALSE )
						outp "movss " + dst + COMMA + "xmm7"
					elseif( svreg->vector = SSE_VECTOR_WIDTH_4 ) then
						outp "movups xmm7" + COMMA + src
						outp "movups " + dst + COMMA + "xmm7"
					end if
				end if
				exit sub
			end if

			if( ddsize > X86_DWORD_BYTES ) then
				outp "movlpd xmm7" + COMMA + src
				outp "movlpd " + dst + COMMA + "xmm7"
			else
				outp "movss xmm7" + COMMA + src
				outp "movss " + dst + COMMA + "xmm7"
			end if
		'' diff sizes, convert..
		else
			if( sdsize > X86_DWORD_BYTES ) then
				'' load as double, store as single
				if( src_vec ) then
					outp "cvtpd2ps xmm7" + COMMA + src
					outp "movlps " + dst + COMMA + "xmm7"
				else
					outp "cvtsd2ss xmm7" + COMMA + src
					outp "movss " + dst + COMMA + "xmm7"
				end if
			else
				'' load as single, store as double
				if( src_vec ) then
					outp "cvtps2pd xmm7" + COMMA + src
					outp "movupd " + dst + COMMA + "xmm7"
				else
					outp "cvtss2sd xmm7" + COMMA + src
					outp "movlpd " + dst + COMMA + "xmm7"
				end if
			end if
		end if
	end if
end sub


'':::::
private sub _emitLOADF2L_SSE _
	( _
		byval dvreg as IRVREG ptr, _
		byval svreg as IRVREG ptr _
	) static

	ASSERT_PROC_DECL( EMIT_BOPCB )
	EMIT_REQUIRE_OPERANDS( dvreg, svreg )

	dim as string dst, src, aux
	dim as string ostr
	dim as integer ddsize, sdsize

	hPrepOperand( dvreg, dst )
	hPrepOperand( svreg, src )

	sdsize = typeGetSize( svreg->dtype )

	if( svreg->regFamily = IR_REG_SSE ) then
		'' move float onto FPU stack
		if( svreg->typ = IR_VREGTYPE_REG ) then
			outp "sub esp, 8"
			if( sdsize > X86_DWORD_BYTES ) then
				outp "movlpd qword ptr [esp]" + COMMA + src
				outp "fld qword ptr [esp]"
			else
				outp "movss dword ptr [esp]" + COMMA + src
				outp "fld dword ptr [esp]"
			end if
			outp "add esp, 8"
		else
			outp "fld " + src
		end if
	end if

	hPrepOperand64( dvreg, dst, aux )

	'' signed?
	'' (handle ULONGINT here too - workaround for #2082801)
	if( typeIsSigned( dvreg->dtype ) orelse (dvreg->dtype = FB_DATATYPE_ULONGINT) ) then

		outp "sub esp, 8"

		ostr = "fistp " + dtypeTB(dvreg->dtype).mname + " [esp]"
		outp ostr

	'' unsigned.. try a bigger type
	else
		outp "fld st(0)"
		'' UWtype hi = (UWtype)(a / Wtype_MAXp1_F)
		outp "push 0x4f800000"
		outp "fdiv dword ptr [esp]"
		outp "fistp dword ptr [esp]"
		'' UWtype lo = (UWtype)(a - ((DFtype)hi) * Wtype_MAXp1_F)
		outp "fild dword ptr [esp]"
		outp "push 0x4f800000"
		outp "fmul dword ptr [esp]"
		outp "fsubp"
		outp "fistp dword ptr [esp]"
		'' ((UDWtype) hi << W_TYPE_SIZE) | lo
	end if

	hPOP( dst )
	hPOP( aux )

end sub


'':::::
private sub _emitLOADF2I_SSE _
	( _
		byval dvreg as IRVREG ptr, _
		byval svreg as IRVREG ptr _
	) static

	ASSERT_PROC_DECL( EMIT_BOPCB )
	EMIT_REQUIRE_OPERANDS( dvreg, svreg )

	dim as string dst, src, suffix
	dim as string aux, aux8_16
	dim as integer sdsize, ddsize
	dim as integer isFree, reg, wasReg
	const FLOAT64_CONVERSION_SUFFIX = asc( "d" )
	const FLOAT32_CONVERSION_SUFFIX = asc( "s" )

	dim as FBSYMBOL ptr sym
	dim as IRVREG ptr tempVreg

	hPrepOperand( dvreg, dst )
	hPrepOperand( svreg, src )

	sdsize = typeGetSize( svreg->dtype )
	ddsize = typeGetSize( dvreg->dtype )

	'' special case unsigned integer
	if( ( typeIsSigned( dvreg->dtype ) = FALSE ) andalso ( ddsize = X86_DWORD_BYTES ) ) then
		outp "sub esp, 8"
		if( svreg->typ <> IR_VREGTYPE_REG ) then
			outp "fld " + src
		elseif( svreg->regFamily = IR_REG_SSE ) then
			if( sdsize > X86_DWORD_BYTES ) then
				outp "movlpd qword ptr [esp]" + COMMA + src
				outp "fld qword ptr [esp]"
			else
				outp "movss dword ptr [esp]" + COMMA + src
				outp "fld dword ptr [esp]"
			end if
		end if
		outp "fistp qword ptr [esp]"
		hPOP dst
		outp "add esp, 4"
		exit sub
	end if

	if( dvreg->typ = IR_VREGTYPE_REG ) Then
		'' dst is a register
		isfree = TRUE
		'' not an integer? make it
		if( ddsize < X86_DWORD_BYTES ) then
			dst = *hGetRegName( FB_DATATYPE_INTEGER, dvreg->reg )
		end if

		aux = dst
		wasreg = TRUE
	else
		'' dst is not a register
		wasReg = FALSE
		'' find a register
		reg = hFindRegNotInVreg( svreg )

		aux = *hGetRegName( FB_DATATYPE_INTEGER, reg )
		aux8_16 = *hGetRegName( dvreg->dtype, reg )

		isFree = hIsRegFree( FB_DATACLASS_INTEGER, reg )
		if( isFree = FALSE ) then
			hPUSH aux
		end if
	end if

	if( svreg->regFamily = IR_REG_FPU_STACK ) then
		outp "sub esp, 4"
		if( ddsize = X86_WORD_BYTES ) then
			outp "fistp word ptr [esp]"
		else
			outp "fistp dword ptr [esp]"
		end if
		hPOP aux
	else
		suffix = chr( iif( sdsize > X86_DWORD_BYTES, FLOAT64_CONVERSION_SUFFIX, FLOAT32_CONVERSION_SUFFIX ) )
		if( typeIsSigned( dvreg->dtype ) and ( ddsize = X86_WORD_BYTES ) ) then
			if( svreg->typ <> IR_VREGTYPE_REG ) then
				if( sdsize > X86_DWORD_BYTES ) then
					outp "movlpd xmm7" + COMMA + src
				else
					outp "movss xmm7" + COMMA + src
				end if
				src = "xmm7"
			end if
			outp "cvtp" + suffix + "2dq xmm7" + COMMA + src
			outp "packssdw xmm7, xmm7"
			outp "movd " + aux + COMMA + "xmm7"
		else
			'' GAS doesn't like 32-bit dst and 64-bit src here... leave off the prefix
			hPrepOperand( svreg, src, , , , FALSE )
			outp "cvts" + suffix + "2si " + aux + COMMA + src
		end if
	end if

	if( wasReg = FALSE ) then
		if( ddsize = X86_DWORD_BYTES ) then
			outp "mov " + dst + COMMA + aux
		else
			outp "mov " + dst + COMMA + aux8_16
		endif
		if( isFree = FALSE ) then
			hPOP aux
		end if
	end if
end sub

'':::::
private sub _emitLOADL2F_SSE _
	( _
		byval dvreg as IRVREG ptr, _
		byval svreg as IRVREG ptr _
	) static

	ASSERT_PROC_DECL( EMIT_BOPCB )
	EMIT_REQUIRE_OPERANDS( dvreg, svreg )

	dim as string dst, src, aux
	dim as string ostr
	dim as integer ddsize

	hPrepOperand( dvreg, dst )
	hPrepOperand( svreg, src )

	if( (svreg->typ = IR_VREGTYPE_REG) or (svreg->typ = IR_VREGTYPE_IMM) ) then

		'' signed?
		if( typeIsSigned( svreg->dtype ) ) then

			hPrepOperand64( svreg, src, aux )

			hPUSH( aux )
			hPUSH( src )

			ostr = "fild " + dtypeTB(svreg->dtype).mname + " [esp]"
			outp ostr

			outp "add esp, 8"

		'' unsigned, try a bigger type..
		else

			hPrepOperand64( svreg, src, aux )
			hPUSH aux
			hPUSH src
			outp "fild qword ptr [esp]"
			outp "add esp, 8"
			hULONG2DBL( svreg )

		end if

	'' not a reg or imm
	else

		'' signed?
		if( typeIsSigned( svreg->dtype ) ) then
			ostr = "fild " + src
			outp ostr

		'' unsigned, try a bigger type..
		else
			ostr = "fild " + src
			outp ostr
			hULONG2DBL( svreg )
		end if

	end if

	ddsize = typeGetSize( dvreg->dtype )

	outp "sub esp" + COMMA + str( ddsize )
	if( ddsize > X86_DWORD_BYTES ) then
		outp "fstp qword ptr [esp]"
		outp "movlpd " + dst + COMMA + "qword ptr [esp]"
	else
		outp "fstp dword ptr [esp]"
		outp "movss " + dst + COMMA + "dword ptr [esp]"
	end if
	outp "add esp" + COMMA + str( ddsize )
end sub


'':::::
private sub _emitLOADI2F_SSE _
	( _
		byval dvreg as IRVREG ptr, _
		byval svreg as IRVREG ptr _
	) static

	ASSERT_PROC_DECL( EMIT_BOPCB )
	EMIT_REQUIRE_OPERANDS( dvreg, svreg )

	dim as string dst, src
	dim as integer sdsize, ddsize
	dim as string suffix
	dim as string aux
	dim as integer isfree, reg
	dim as FBSYMBOL ptr sym
	dim as IRVREG ptr tempVreg

	hPrepOperand( dvreg, dst )
	hPrepOperand( svreg, src )

	sdsize = typeGetSize( svreg->dtype )
	ddsize = typeGetSize( dvreg->dtype )

	'' special case for unsigned integers
	if( (typeIsSigned( svreg->dtype ) = 0) andalso (sdsize = X86_DWORD_BYTES) ) then
		'' find a register
		reg = hFindRegNotInVreg( svreg )
		aux = *hGetRegName( FB_DATATYPE_INTEGER, reg )

		isfree = hIsRegFree( FB_DATACLASS_INTEGER, reg )
		if( isfree = FALSE ) then
			hPUSH aux
		end if

		if( ddsize > X86_DWORD_BYTES ) then
			sym = symbAllocIntConst( SSE_F64_65536, FB_DATATYPE_ULONGINT )
			tempVreg = irAllocVRVAR( FB_DATATYPE_ULONGINT, NULL, sym, symbGetOfs( sym ) )
			suffix = "sd "
		else
			sym = symbAllocIntConst( SSE_F32_65536, FB_DATATYPE_UINT )
			tempVreg = irAllocVRVAR( FB_DATATYPE_UINT, NULL, sym, symbGetOfs( sym ) )
			suffix = "ss "
		end if

		sym->var_.align = SSE_XMM_ALIGNMENT

		outp "mov " + aux + COMMA + src
		outp "and " + aux + COMMA + "0xFFFF"
		outp "cvtsi2" + suffix + dst + COMMA + aux

		outp "mov " + aux + COMMA + src
		outp "shr " + aux + COMMA + "16"
		outp "cvtsi2" + suffix + "xmm7" + COMMA + aux

		hPrepOperand( tempVreg, src )
		outp "mul" + suffix + "xmm7" + COMMA + src
		outp "add" + suffix + dst + COMMA + "xmm7"
		if( isfree = FALSE ) then
			hPOP aux
		end if
		exit sub
	end if

	if( (svreg->typ <> IR_VREGTYPE_IMM) andalso (sdsize = X86_DWORD_BYTES) ) then
		'' src is 32-bit mem or register
		isfree = TRUE
		aux = src           '' just use it
	else
		'' src is not 32-bit mem or register
		'' find a register
		reg = hFindRegNotInVreg( svreg )

		aux = *hGetRegName( FB_DATATYPE_INTEGER, reg )

		isfree = hIsRegFree( FB_DATACLASS_INTEGER, reg )
		if( isfree = FALSE ) then
			hPUSH aux
		end if

		if( (svreg->typ = IR_VREGTYPE_IMM) orelse (sdsize = X86_DWORD_BYTES) ) then
			outp "mov " + aux + COMMA + src
		else
			if( typeIsSigned( svreg->dtype ) ) then
				outp "movsx " + aux + COMMA + src
			else
				outp "movzx " + aux + COMMA + src
			end if
		end if
	end if

	if( ddsize > X86_DWORD_BYTES ) then
		outp "cvtsi2sd " + dst + COMMA + aux
	else
		outp "cvtsi2ss " + dst + COMMA + aux
	end if
	if( isfree = FALSE ) then
		hPOP aux
	end if

	if( dvreg->regFamily = IR_REG_SSE ) then exit sub

	outp "sub esp" + COMMA + str( ddsize )
	if( ddsize > X86_DWORD_BYTES ) then
		outp "movlpd [esp]" + COMMA + dst
		outp "fld qword ptr [esp]"
	else
		outp "movss [esp]" + COMMA + dst
		outp "fld dword ptr [esp]"
	end if
	outp "add esp" + COMMA + str( ddsize )

end sub


'':::::
private sub _emitLOADF2F_SSE _
	( _
		byval dvreg as IRVREG ptr, _
		byval svreg as IRVREG ptr _
	) static

	ASSERT_PROC_DECL( EMIT_BOPCB )
	EMIT_REQUIRE_OPERANDS( dvreg, svreg )

	dim as string src, dst
	dim as integer sdsize, ddsize

	hPrepOperand( dvreg, dst, , , , FALSE )

	if( dvreg->regFamily = IR_REG_FPU_STACK ) then
		hPrepOperand( svreg, src )
		outp "fld " + src
		exit sub
	end if

	hPrepOperand( svreg, src, , , , FALSE )

	sdsize = typeGetSize( svreg->dtype )
	ddsize = typeGetSize( dvreg->dtype )

	if( sdsize = ddsize ) then
		if( svreg->vector ) then
			hPrepOperand( svreg, src, , , , FALSE )
			if( ddsize > X86_DWORD_BYTES ) then
				outp "movupd " + dst + COMMA + src
			else
				if( svreg->vector = SSE_VECTOR_WIDTH_2 ) then
					outp "movlps " + dst + COMMA + src
				else
					outp "movups " + dst + COMMA + src
				end if
			end if
			exit sub
		end if

		if( ddsize > X86_DWORD_BYTES ) then
			outp "movlpd " + dst + COMMA + src
		else
			outp "movss " + dst + COMMA + src
		end if
	elseif( sdsize > X86_DWORD_BYTES ) then
		'' source is a double, dst is single
		if( svreg->vector ) then
			outp "cvtpd2ps " + dst + COMMA + src
		else
			outp "cvtsd2ss " + dst + COMMA + src
		end if
	else
		'' source is a single, dst is double
		if( svreg->vector ) then
			outp "cvtps2pd " + dst + COMMA + src
		else
			outp "cvtss2sd " + dst + COMMA + src
		end if
	end if
end sub

'':::::
private sub _emitMOVF_SSE _
	( _
		byval dvreg as IRVREG ptr, _
		byval svreg as IRVREG ptr _
	) static

	ASSERT_PROC_DECL( EMIT_BOPCB )
	EMIT_REQUIRE_OPERANDS( dvreg, svreg )

	dim as string dst, src
	dim as integer sdsize, ddsize

	hPrepOperand( dvreg, dst, , , , FALSE )
	hPrepOperand( svreg, src, , , , FALSE )

	sdsize = typeGetSize( svreg->dtype )
	ddsize = typeGetSize( dvreg->dtype )

	if( sdsize > X86_DWORD_BYTES ) andalso ( ddsize <= X86_DWORD_BYTES ) then
		'' source is a double
		if( svreg->vector ) then
			outp "cvtpd2ps " + dst + COMMA + src
		else
			outp "cvtsd2ss " + dst + COMMA + src
		end if
	elseif( ddsize > X86_DWORD_BYTES ) andalso ( sdsize <= X86_DWORD_BYTES ) then
		'' source is a single
		if( svreg->vector ) then
			outp "cvtps2pd " + dst + COMMA + src
		else
			outp "cvtss2sd " + dst + COMMA + src
		end if
	else
		outp "movaps " + dst + COMMA + src
	end if

end sub

'':::::
'' replicate the scalar operand
private sub _emitSWZREPF_SSE _
	( _
		byval dvreg as IRVREG ptr _
	) static

	ASSERT_PROC_DECL( EMIT_UOPCB )
	EMIT_REQUIRE_OPERAND( dvreg )

	dim as string dst
	dim as integer ddsize

	ddsize = typeGetSize( dvreg->dtype )

	hPrepOperand( dvreg, dst )

	if( ddsize > X86_DWORD_BYTES ) then
		outp "unpcklpd " + dst + COMMA + dst
	else
		if( dvreg->vector = SSE_VECTOR_WIDTH_2 ) then
			outp "unpcklps " + dst + COMMA + dst
		else
			outp "shufps " + dst + COMMA + dst + COMMA + "0x0"
		end if
	end if

end sub

'':::::
'' Scalar and packed arithmetic use the same register conventions. The
'' callback identifies the operation and the operands select the suffix.
private sub hEmitArithmetic_SSE _
	( _
		byval dvreg as IRVREG ptr, _
		byval svreg as IRVREG ptr, _
		byref opcode as const string _
	) static

	EMIT_REQUIRE_OPERANDS( dvreg, svreg )
	'' IR_OPT_FPUCONV must already have converted any integer input.
	if( typeGetClass( svreg->dtype ) <> FB_DATACLASS_FPOINT ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	dim as string dst, src, ostr
	dim As integer sdsize, ddsize, returnSize

	hPrepOperand( dvreg, dst )
	hPrepOperand( svreg, src )

	sdsize = typeGetSize( svreg->dtype )
	ddsize = typeGetSize( dvreg->dtype )

	'' if either operand is returned from a function, grab it from st(0)
	returnSize = 0
	if( dvreg->regFamily = IR_REG_FPU_STACK ) then
		ostr = dst
		returnSize = ddsize
	elseif( svreg->regFamily = IR_REG_FPU_STACK ) then
		ostr = src
		returnSize = sdsize
	end if

	if( returnSize ) then
		outp "sub esp" + COMMA + str( returnSize )
	end if
	if( returnSize = X86_QWORD_BYTES ) then
		outp "fstp qword ptr [esp]"
		outp "movlpd " + ostr + COMMA + "qword ptr [esp]"
	elseif( returnSize = X86_DWORD_BYTES) then
		outp "fstp dword ptr [esp]"
		outp "movss " + ostr + COMMA + "dword ptr [esp]"
	end if
	if( returnSize ) then
		outp "add esp" + COMMA + str( returnSize )
	end if

	'' XMM7 is reserved for packed memory operands and format changes.
	'' Keep the original sized spelling for a conversion even if the packed
	'' load needs an operand without a size qualifier.
	dim as string operand
	operand = src
	if( svreg->vector ) then
		ostr = opcode + "p"
		if( svreg->typ <> IR_VREGTYPE_REG ) then
			hPrepOperand( svreg, operand, , , , FALSE )
			if( sdsize > X86_DWORD_BYTES ) then
				outp "movupd xmm7" + COMMA + operand
			elseif( svreg->vector = SSE_VECTOR_WIDTH_2 ) then
				outp "movlps xmm7" + COMMA + operand
			else
				outp "movups xmm7" + COMMA + operand
			end if
			operand = "xmm7"
		end if
	else
		ostr = opcode + "s"
	end if

	if( ddsize > X86_DWORD_BYTES ) then
		if( sdsize = X86_DWORD_BYTES ) then
			if( svreg->vector ) then
				outp "cvtps2pd xmm7" + COMMA + src
			else
				outp "cvtss2sd xmm7" + COMMA + src
			end if
			operand = "xmm7"
		end if
		outp ostr + "d " + dst + COMMA + operand
	else
		if( sdsize > X86_DWORD_BYTES ) then
			if( svreg->vector ) then
				outp "cvtpd2ps xmm7" + COMMA + src
			else
				outp "cvtsd2ss xmm7" + COMMA + src
			end if
			operand = "xmm7"
		end if
		outp ostr + "s " + dst + COMMA + operand
	end if
end sub

private sub _emitADDF_SSE( byval dvreg as IRVREG ptr, byval svreg as IRVREG ptr )
	ASSERT_PROC_DECL( EMIT_BOPCB )
	hEmitArithmetic_SSE( dvreg, svreg, "add" )
end sub

private sub _emitSUBF_SSE( byval dvreg as IRVREG ptr, byval svreg as IRVREG ptr )
	ASSERT_PROC_DECL( EMIT_BOPCB )
	hEmitArithmetic_SSE( dvreg, svreg, "sub" )
end sub

private sub _emitMULF_SSE( byval dvreg as IRVREG ptr, byval svreg as IRVREG ptr )
	ASSERT_PROC_DECL( EMIT_BOPCB )
	hEmitArithmetic_SSE( dvreg, svreg, "mul" )
end sub

private sub _emitDIVF_SSE( byval dvreg as IRVREG ptr, byval svreg as IRVREG ptr )
	ASSERT_PROC_DECL( EMIT_BOPCB )
	hEmitArithmetic_SSE( dvreg, svreg, "div" )
end sub

'':::::
private sub _emitATN2_SSE _
	( _
		byval dvreg as IRVREG ptr, _
		byval svreg as IRVREG ptr _
	) static

	ASSERT_PROC_DECL( EMIT_BOPCB )
	EMIT_REQUIRE_OPERANDS( dvreg, svreg )

	dim as string src, dst, ostr
	dim as integer sdsize, ddsize
	dim as integer adjustStack

	hPrepOperand( svreg, src )
	hPrepOperand( dvreg, dst )

	sdsize = typeGetSize( svreg->dtype )
	ddsize = typeGetSize( dvreg->dtype )

	adjustStack = FALSE
	if( dvreg->typ = IR_VREGTYPE_REG ) then
		outp "sub esp, 8"
		adjustStack = TRUE
		if( ddsize > X86_DWORD_BYTES ) then
			outp "movlpd qword ptr [esp]" + COMMA + dst
			outp "fld qword ptr [esp]"
		else
			outp "movss dword ptr [esp]" + COMMA + dst
			outp "fld dword ptr [esp]"
		end if
	else
		outp "fld " + dst
	end if

	if( svreg->typ = IR_VREGTYPE_REG ) then
		if( adjustStack = FALSE ) then
			outp "sub esp, 8"
			adjustStack = TRUE
		end if
		if( sdsize > X86_DWORD_BYTES ) then
			outp "movlpd qword ptr [esp]" + COMMA + src
			outp "fld qword ptr [esp]"
		else
			outp "movss dword ptr [esp]" + COMMA + src
			outp "fld dword ptr [esp]"
		end if
	else
		outp "fld " + src
	end if
	outp "fpatan"

	if( ddsize > X86_DWORD_BYTES ) then
		outp "fstp qword ptr [esp]"
		outp "movlpd " + dst + COMMA + "qword ptr [esp]"
	else
		outp "fstp dword ptr [esp]"
		outp "movss " + dst + COMMA + "dword ptr [esp]"
	end if
	if( adjustStack ) then
		outp "add esp, 8"
	end if
end sub

'':::::
private sub _emitPOW_SSE _
	( _
		byval dvreg as IRVREG ptr, _
		byval svreg as IRVREG ptr _
	) static

	ASSERT_PROC_DECL( EMIT_BOPCB )
	EMIT_REQUIRE_OPERANDS( dvreg, svreg )

	dim as string src, dst, ostr
	dim as integer sdsize, ddsize
	dim as integer adjustStack

	hPrepOperand( svreg, src )
	hPrepOperand( dvreg, dst )

	adjustStack = FALSE
	if( dvreg->typ = IR_VREGTYPE_REG ) then
		outp "sub esp, 8"
		adjustStack = TRUE
		if (ddsize > X86_DWORD_BYTES) then
			outp "movlpd qword ptr [esp]" + COMMA + dst
			outp "fld qword ptr [esp]"
		else
			outp "movss dword ptr [esp]" + COMMA + dst
			outp "fld dword ptr [esp]"
		end if
	else
		outp "fld " + dst
	end if

	if( svreg->typ = IR_VREGTYPE_REG ) then
		if( adjustStack = FALSE ) then
			outp "sub esp, 8"
			adjustStack = TRUE
		end if
		if (sdsize > X86_DWORD_BYTES) then
			outp "movlpd qword ptr [esp]" + COMMA + src
			outp "fld qword ptr [esp]"
		else
			outp "movss dword ptr [esp]" + COMMA + src
			outp "fld dword ptr [esp]"
		end if
	else
		outp "fld " + src
	end if

	outp "fabs"
	outp "fyl2x"
	outp "fld st(0)"
	outp "frndint"
	outp "fsub st(1), st(0)"
	outp "fxch"
	outp "f2xm1"
	outp "fld1"
	outp "faddp"
	outp "fscale"
	outp "fstp st(1)"

	if( ddsize > X86_DWORD_BYTES ) then
		outp "fstp qword ptr [esp]"
		outp "movlpd " + dst + COMMA + "qword ptr [esp]"
	else
		outp "fstp dword ptr [esp]"
		outp "movss " + dst + COMMA + "dword ptr [esp]"
	end if
	if( adjustStack ) then
		outp "add esp, 8"
	end if

end sub


''::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::
'' relational
''::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::

private function hCMPF_get_recipe _
	( _
		byval op as CMPF_OP, _
		byval options as IR_EMITOPT, _
		byval label as FBSYMBOL ptr _
	) as CMPF_RECIPE ptr

	assert( op >= 0 and op <= CMPF_OP_COUNT )
	const CMPF_RECIPE_INVERSE_OFFSET = 6
	const CMPF_RECIPE_LABEL_OFFSET = CMPF_RECIPE_INVERSE_OFFSET * 2

	'' These recipes work for x86 (non-SSE) comparisons too.
	'' The difference is that we don't use any swapregs, it seems less
	'' expensive to just do the parity flags check when needed.

	static recipe( 0 to 23 ) as CMPF_RECIPE = _
		{ _
			/' op          Jcc    reverse Jcc  parity parity swap   swap '/ _
			/'                              false  true   regs   init '/ _
			/' Result = ( a op b ) '/ _
			( CMPF_OP_EQ, @"e" , @""  , FALSE, TRUE , FALSE, FALSE ), _
			( CMPF_OP_NE, @"ne", @""  , TRUE , FALSE, FALSE, FALSE ), _
			( CMPF_OP_GT, @"a" , @""  , FALSE, FALSE, FALSE, FALSE ), _
			( CMPF_OP_LT, @"b" , @""  , FALSE, TRUE , FALSE, FALSE ), _
			( CMPF_OP_GE, @"ae", @""  , FALSE, FALSE, FALSE, FALSE ), _
			( CMPF_OP_LE, @"be", @""  , FALSE, TRUE , FALSE, FALSE ), _
			/' Result = !( a op b ) '/ _
			( CMPF_OP_EQ, @"ne", @""  , TRUE , FALSE, FALSE, FALSE ), _
			( CMPF_OP_NE, @"e" , @""  , FALSE, TRUE , FALSE, FALSE ), _
			( CMPF_OP_GT, @"be", @""  , FALSE, FALSE, FALSE, FALSE ), _
			( CMPF_OP_LT, @"ae", @""  , TRUE , FALSE, FALSE, FALSE ), _
			( CMPF_OP_GE, @"b" , @""  , FALSE, FALSE, FALSE, FALSE ), _
			( CMPF_OP_LE, @"a" , @""  , TRUE , FALSE, FALSE, FALSE ), _
			/' if !( a op b ) then goto exit label '/ _
			( CMPF_OP_EQ, @"e" , @""  , FALSE, TRUE , FALSE, FALSE ), _
			( CMPF_OP_NE, @"ne", @""  , TRUE , FALSE, FALSE, FALSE ), _
			( CMPF_OP_GT, @"a" , @""  , FALSE, FALSE, FALSE, FALSE ), _
			( CMPF_OP_LT, @"b" , @""  , FALSE, TRUE , FALSE, FALSE ), _
			( CMPF_OP_GE, @"ae", @""  , FALSE, FALSE, FALSE, FALSE ), _
			( CMPF_OP_LE, @"be", @""  , FALSE, TRUE , FALSE, FALSE ), _
			/' if ( a op b ) then goto exit label '/ _
			( CMPF_OP_EQ, @"ne", @""  , TRUE , FALSE, FALSE, FALSE ), _
			( CMPF_OP_NE, @"e" , @""  , FALSE, TRUE , FALSE, FALSE ), _
			( CMPF_OP_GT, @"be", @""  , FALSE, FALSE, FALSE, FALSE ), _
			( CMPF_OP_LT, @"ae", @""  , TRUE , FALSE, FALSE, FALSE ), _
			( CMPF_OP_GE, @"b" , @""  , FALSE, FALSE, FALSE, FALSE ), _
			( CMPF_OP_LE, @"a" , @""  , TRUE , FALSE, FALSE, FALSE ) _
		}

	dim index as integer = op
	if( label ) then
		index += CMPF_RECIPE_LABEL_OFFSET
	end if
	if( (options and IR_EMITOPT_REL_DOINVERSE) <> 0 ) then
		index += CMPF_RECIPE_INVERSE_OFFSET
	end if

	return @recipe(index)
end function

private sub hCMPF_SSE _
	( _
		byval rvreg as IRVREG ptr, _
		byval label as FBSYMBOL ptr, _
		byval dvreg as IRVREG ptr, _
		byval svreg as IRVREG ptr, _
		byval recipe as CMPF_RECIPE ptr _
	) static

	if( (dvreg = NULL) orelse (svreg = NULL) orelse (recipe = NULL) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if
	dim as string rname, rname8, dst, src, ostr, lname, isnanlabel
	dim as integer iseaxfree, isedxfree
	dim as integer sdsize, ddsize, returnSize

	'' no implementation for swapping registers
	assert( recipe->swapregs = FALSE )

	ddsize = typeGetSize( dvreg->dtype )
	sdsize = typeGetSize( svreg->dtype )

	hPrepOperand( dvreg, dst )
	hPrepOperand( svreg, src )

	if( label = NULL ) then
		lname = *symbUniqueLabel( )
	else
		lname = *symbGetMangledName( label )
	end if

	'' if either operand is returned from a function, grab it from st(0)
	returnSize = 0
	if( dvreg->regFamily = IR_REG_FPU_STACK ) then
		ostr = dst
		returnSize = ddsize
	elseif( svreg->regFamily = IR_REG_FPU_STACK ) then
		ostr = src
		returnSize = sdsize
	end if

	if( returnSize ) then
		outp "sub esp" + COMMA + str( returnSize )
	end if
	if( returnSize = X86_QWORD_BYTES ) then
		outp "fstp qword ptr [esp]"
		outp "movlpd " + ostr + COMMA + "qword ptr [esp]"
	elseif( returnSize = X86_DWORD_BYTES) then
		outp "fstp dword ptr [esp]"
		outp "movss " + ostr + COMMA + "dword ptr [esp]"
	end if
	if( returnSize ) then
		outp "add esp" + COMMA + str( returnSize )
	end if

	'' src is either mem or a reg... dst is always a reg?

	'' this is set up to convert a single to a double, unless both are singles
	if( ddsize > X86_DWORD_BYTES ) then
		if( sdsize > X86_DWORD_BYTES ) then
			outp "comisd " + dst + COMMA + src
		else
			outp "cvtss2sd xmm7" + COMMA + src
			outp "comisd " + dst + COMMA + "xmm7"
		end if
	else
		if( sdsize > X86_DWORD_BYTES ) then
			outp "cvtss2sd xmm7" + COMMA + dst
			outp "comisd xmm7" + COMMA + src
		else
			outp "comiss " + dst + COMMA + src
		end if
	end if

	'' no result to be set? just branch
	if( rvreg = NULL ) then
		hCMPF_jxx( recipe, lname )
		exit sub
	end if

	'' set result
	hCMPF_set( rvreg, recipe, lname )

end sub

'':::::
private sub _emitCGTF_SSE _
	( _
		byval rvreg as IRVREG ptr, _
		byval label as FBSYMBOL ptr, _
		byval dvreg as IRVREG ptr, _
		byval svreg as IRVREG ptr, _
		byval options as IR_EMITOPT _
	) static

	ASSERT_PROC_DECL( EMIT_RELCB )

	hCMPF_SSE( rvreg, label, dvreg, svreg, hCMPF_get_recipe( CMPF_OP_GT, options, label ) )

end sub

'':::::
private sub _emitCLTF_SSE _
	( _
		byval rvreg as IRVREG ptr, _
		byval label as FBSYMBOL ptr, _
		byval dvreg as IRVREG ptr, _
		byval svreg as IRVREG ptr, _
		byval options as IR_EMITOPT _
	) static

	ASSERT_PROC_DECL( EMIT_RELCB )

	hCMPF_SSE( rvreg, label, dvreg, svreg, hCMPF_get_recipe( CMPF_OP_LT, options, label ) )

end sub

'':::::
private sub _emitCEQF_SSE _
	( _
		byval rvreg as IRVREG ptr, _
		byval label as FBSYMBOL ptr, _
		byval dvreg as IRVREG ptr, _
		byval svreg as IRVREG ptr, _
		byval options as IR_EMITOPT _
	) static

	ASSERT_PROC_DECL( EMIT_RELCB )

	hCMPF_SSE( rvreg, label, dvreg, svreg, hCMPF_get_recipe( CMPF_OP_EQ, options, label ) )

end sub

'':::::
private sub _emitCNEF_SSE _
	( _
		byval rvreg as IRVREG ptr, _
		byval label as FBSYMBOL ptr, _
		byval dvreg as IRVREG ptr, _
		byval svreg as IRVREG ptr, _
		byval options as IR_EMITOPT _
	) static

	ASSERT_PROC_DECL( EMIT_RELCB )

	hCMPF_SSE( rvreg, label, dvreg, svreg, hCMPF_get_recipe( CMPF_OP_NE, options, label ) )

end sub

'':::::
private sub _emitCLEF_SSE _
	( _
		byval rvreg as IRVREG ptr, _
		byval label as FBSYMBOL ptr, _
		byval dvreg as IRVREG ptr, _
		byval svreg as IRVREG ptr, _
		byval options as IR_EMITOPT _
	) static

	ASSERT_PROC_DECL( EMIT_RELCB )

	hCMPF_SSE( rvreg, label, dvreg, svreg, hCMPF_get_recipe( CMPF_OP_LE, options, label ) )

end sub

'':::::
private sub _emitCGEF_SSE _
	( _
		byval rvreg as IRVREG ptr, _
		byval label as FBSYMBOL ptr, _
		byval dvreg as IRVREG ptr, _
		byval svreg as IRVREG ptr, _
		byval options as IR_EMITOPT _
	) static

	ASSERT_PROC_DECL( EMIT_RELCB )

	hCMPF_SSE( rvreg, label, dvreg, svreg, hCMPF_get_recipe( CMPF_OP_GE, options, label ) )

end sub

'':::::
private sub _emitNEGF_SSE _
	( _
		byval dvreg as IRVREG ptr _
	) static

	ASSERT_PROC_DECL( EMIT_UOPCB )
	EMIT_REQUIRE_OPERAND( dvreg )

	dim as string dst, src
	dim as integer ddsize
	dim as FBSYMBOL ptr sym
	dim as IRVREG ptr tempVreg

	ddsize = typeGetSize( dvreg->dtype )
	hPrepOperand( dvreg, dst )

	if( dvreg->regFamily = IR_REG_FPU_STACK ) then
		outp "sub esp" + COMMA + str( ddsize )
		if( ddsize > X86_DWORD_BYTES ) then
			outp "fstp qword ptr [esp]"
			outp "movlpd " + dst + COMMA + "qword ptr [esp]"
		else
			outp "fstp dword ptr [esp]"
			outp "movss " + dst + COMMA + "dword ptr [esp]"
		end if
		outp "add esp" + COMMA + str( ddsize )
	end if

	if( ddsize > X86_DWORD_BYTES ) then
		sym = symbAllocIntConst(SSE_F64_SIGN_BIT, FB_DATATYPE_ULONGINT)
		tempVreg = irAllocVRVAR( FB_DATATYPE_ULONGINT, NULL, sym, symbGetOfs( sym ) )
	else
		sym = symbAllocIntConst(SSE_F32_SIGN_BIT, FB_DATATYPE_UINT)
		tempVreg = irAllocVRVAR( FB_DATATYPE_UINT, NULL, sym, symbGetOfs( sym ) )
	end if
	sym->var_.align = SSE_XMM_ALIGNMENT

	hPrepOperand( tempVreg, src, FB_DATATYPE_XMMWORD )

	if( ddsize > X86_DWORD_BYTES ) then
		outp "xorpd " + dst + COMMA + src
	else
		outp "xorps " + dst + COMMA + src
	end if

end sub

'':::::
private sub _emitHADDF_SSE _
	( _
		byval dvreg as IRVREG ptr _
	) static

	ASSERT_PROC_DECL( EMIT_UOPCB )
	EMIT_REQUIRE_OPERAND( dvreg )

	dim dst as string

	hPrepOperand( dvreg, dst )

	if( typeGetSize( dvreg->dtype ) > X86_DWORD_BYTES ) then
		outp "movhlps xmm7" + COMMA + dst
		outp "addsd " + dst + COMMA + "xmm7"
	else
		if( dvreg->vector = SSE_VECTOR_WIDTH_2 ) then
			outp "pshufd xmm7" + COMMA + dst + COMMA + "0x01"
			outp "addss " + dst + COMMA + "xmm7"
		elseif( dvreg->vector = SSE_VECTOR_WIDTH_3 ) then
			outp "pshufd xmm7" + COMMA + dst + COMMA + "0x01"
			outp "addss " + dst + COMMA + "xmm7"
			outp "movhlps xmm7" + COMMA + dst
			outp "addss " + dst + COMMA + "xmm7"
		elseif( dvreg->vector = SSE_VECTOR_WIDTH_4 ) then
			outp "movhlps xmm7" + COMMA + dst
			outp "addps " + dst + COMMA + "xmm7"
			outp "pshufd xmm7" + COMMA + dst + COMMA + "0x01"
			outp "addss " + dst + COMMA + "xmm7"
		else
			errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		end if
	end if

end sub

'':::::
private sub _emitABSF_SSE _
	( _
		byval dvreg as IRVREG ptr _
	) static

	ASSERT_PROC_DECL( EMIT_UOPCB )
	EMIT_REQUIRE_OPERAND( dvreg )

	dim as string dst, src
	dim as integer ddsize
	dim as FBSYMBOL ptr sym
	dim as IRVREG ptr tempVreg

	ddsize = typeGetSize( dvreg->dtype )
	hPrepOperand( dvreg, dst )

	if( dvreg->regFamily = IR_REG_FPU_STACK ) then
		outp "sub esp" + COMMA + str( ddsize )
		if( ddsize > X86_DWORD_BYTES ) then
			outp "fstp qword ptr [esp]"
			outp "movlpd " + dst + COMMA + "qword ptr [esp]"
		else
			outp "fstp dword ptr [esp]"
			outp "movss " + dst + COMMA + "dword ptr [esp]"
		end if
		outp "add esp" + COMMA + str( ddsize )
	end if

	if( ddsize > X86_DWORD_BYTES ) then
		sym = symbAllocIntConst(SSE_F64_MAGNITUDE, FB_DATATYPE_ULONGINT)
		tempVreg = irAllocVRVAR( FB_DATATYPE_ULONGINT, NULL, sym, symbGetOfs( sym ) )
	else
		sym = symbAllocIntConst(SSE_F32_MAGNITUDE, FB_DATATYPE_UINT)
		tempVreg = irAllocVRVAR( FB_DATATYPE_UINT, NULL, sym, symbGetOfs( sym ) )
	end if
	sym->var_.align = SSE_XMM_ALIGNMENT

	hPrepOperand( tempVreg, src, FB_DATATYPE_XMMWORD )

	if( ddsize > X86_DWORD_BYTES ) then
		outp "andpd " + dst + COMMA + src
	else
		outp "andps " + dst + COMMA + src
	end if

end sub

'':::::
private sub _emitSGNF_SSE _
	( _
		byval dvreg as IRVREG ptr _
	) static

	ASSERT_PROC_DECL( EMIT_UOPCB )
	EMIT_REQUIRE_OPERAND( dvreg )

	dim as string dst, src
	dim as FBSYMBOL ptr sym
	dim as IRVREG ptr tempVreg
	dim as integer ddsize

	ddsize = typeGetSize( dvreg->dtype )
	hPrepOperand( dvreg, dst )

	if( dvreg->regFamily = IR_REG_FPU_STACK ) then
		outp "sub esp" + COMMA + str( ddsize )
		if( ddsize > X86_DWORD_BYTES ) then
			outp "fstp qword ptr [esp]"
			outp "movlpd " + dst + COMMA + "qword ptr [esp]"
		else
			outp "fstp dword ptr [esp]"
			outp "movss " + dst + COMMA + "dword ptr [esp]"
		end if
		outp "add esp" + COMMA + str( ddsize )
	end if

	if( ddsize > X86_DWORD_BYTES ) then
		outp "xorpd xmm7, xmm7"
		outp "cmpneqsd xmm7" + COMMA + dst

		sym = symbAllocIntConst(SSE_F64_MAGNITUDE, FB_DATATYPE_ULONGINT)
		sym->var_.align = SSE_XMM_ALIGNMENT
		tempVreg = irAllocVRVAR( FB_DATATYPE_ULONGINT, NULL, sym, symbGetOfs( sym ) )
		hPrepOperand( tempVreg, src, FB_DATATYPE_XMMWORD )
		outp "orpd " + dst + COMMA + src

		sym = symbAllocIntConst(SSE_F64_NEGATIVE_ONE, FB_DATATYPE_ULONGINT)
		sym->var_.align = SSE_XMM_ALIGNMENT
		tempVreg = irAllocVRVAR( FB_DATATYPE_ULONGINT, NULL, sym, symbGetOfs( sym ) )
		hPrepOperand( tempVreg, src, FB_DATATYPE_XMMWORD )
		outp "andpd xmm7" + COMMA + src

		outp "andpd " + dst + COMMA + "xmm7"
	else
		outp "xorps xmm7, xmm7"
		outp "cmpneqss xmm7" + COMMA + dst

		sym = symbAllocIntConst(SSE_F32_MAGNITUDE, FB_DATATYPE_UINT)
		sym->var_.align = SSE_XMM_ALIGNMENT
		tempVreg = irAllocVRVAR( FB_DATATYPE_UINT, NULL, sym, symbGetOfs( sym ) )
		hPrepOperand( tempVreg, src, FB_DATATYPE_XMMWORD )
		outp "orps " + dst + COMMA + src        '' set bits 31-0, sign is unchanged"

		sym = symbAllocIntConst(SSE_F32_NEGATIVE_ONE, FB_DATATYPE_UINT)
		sym->var_.align = SSE_XMM_ALIGNMENT
		tempVreg = irAllocVRVAR( FB_DATATYPE_UINT, NULL, sym, symbGetOfs( sym ) )
		hPrepOperand( tempVreg, src, FB_DATATYPE_XMMWORD )
		outp "andps xmm7" + COMMA + src         '' load -1.0f, kill if == 0.0f"

		outp "andps " + dst + COMMA + "xmm7"    '' get +/-1.0f or 0.0f"
	end if
end sub

'':::::
private sub hSINCOS_FAST_SSE _
	( _
		byval dvreg as IRVREG ptr, _
		byval iscos as integer _
	) static

	EMIT_REQUIRE_OPERAND( dvreg )
	'' Two integer temporaries precede the scalar floating-point register.
	const SINCOS_XMM = 2

	'' Single-precision range reduction and the odd sine polynomial.
	'' The linear coefficient shares the bit pattern of pi/2.
	const SINCOS_PI_OVER_TWO = &h3FC90FDB
	const SINCOS_TWO_OVER_PI = &h3F22F983
	const SINCOS_ONE = &h3F800000
	const SINCOS_SIN_C1 = &hBF255DE7
	const SINCOS_SIN_C2 = &h3DA335E3
	const SINCOS_SIN_C3 = &hBB996966

	dim as integer reg(0 to SINCOS_XMM), isFree(0 to SINCOS_XMM), stackSize, i, stackPointer
	dim as string dst, src, regName(0 to SINCOS_XMM)
	dim as FBSYMBOL ptr sym_invSignBitMask, sym_one, sym_piOverTwo, sym_twoOverPI
	dim as FBSYMBOL ptr sym_sin_c0, sym_sin_c1, sym_sin_c2, sym_sin_c3
	dim as IRVREG ptr vReg_invSignBitMask, vReg_one, vReg_piOverTwo, vReg_twoOverPI
	dim as IRVREG ptr vReg_sin_c0, vReg_sin_c1, vReg_sin_c2, vReg_sin_c3

	'' Offset zero holds the input sign. If the argument arrives on the
	'' x87 stack, the transfer into the XMM register uses this slot first.
	stackSize = X86_DWORD_BYTES

	'' find a register
	reg(0) = EMIT_REG_ECX
	isFree(0) = FALSE

	reg(1) = EMIT_REG_EAX
	isFree(1) = FALSE
	if( hIsRegFree( FB_DATACLASS_INTEGER, EMIT_REG_ECX ) ) then
		reg(0) = EMIT_REG_ECX
		isFree(0) = TRUE
		if( hIsRegFree( FB_DATACLASS_INTEGER, EMIT_REG_EDX ) ) then
			reg(1) = EMIT_REG_EDX
			isFree(1) = TRUE
		elseif( hIsRegFree( FB_DATACLASS_INTEGER, EMIT_REG_EAX ) ) then
			reg(1) = EMIT_REG_EAX
			isFree(1) = TRUE
		end if
	elseif( hIsRegFree( FB_DATACLASS_INTEGER, EMIT_REG_EDX ) ) then
		reg(0) = EMIT_REG_EDX
		isFree(0) = TRUE
		if( hIsRegFree( FB_DATACLASS_INTEGER, EMIT_REG_EAX ) ) then
			reg(1) = EMIT_REG_EAX
			isFree(1) = TRUE
		end if
	else
		if( hIsRegFree( FB_DATACLASS_INTEGER, EMIT_REG_EAX ) ) then
			reg(1) = EMIT_REG_EAX
			isFree(1) = TRUE
		end if
	end if

	reg(SINCOS_XMM) = hFindFreeReg( FB_DATACLASS_FPOINT )
	if( reg(SINCOS_XMM) = INVALID ) then
		reg(SINCOS_XMM) = EMIT_REG_FP0
		isFree(SINCOS_XMM) = FALSE
	else
		isFree(SINCOS_XMM) = TRUE
	end if

	'' Only live registers need to be saved. Match the spill and reload
	'' loops below, including the low dword of the scalar XMM temporary.
	for i = 0 to SINCOS_XMM
		if( isFree(i) = FALSE ) then stackSize += X86_DWORD_BYTES
	next

	regName(0) = *hGetRegName( FB_DATATYPE_INTEGER, reg(0) )
	regName(1) = *hGetRegName( FB_DATATYPE_INTEGER, reg(1) )
	regName(SINCOS_XMM) = *hGetRegName( FB_DATATYPE_SINGLE, reg(SINCOS_XMM) )

	sym_invSignBitMask = symbAllocIntConst(SSE_F32_MAGNITUDE, FB_DATATYPE_UINT)
	sym_invSignBitMask->var_.align = SSE_XMM_ALIGNMENT
	vReg_invSignBitMask = irAllocVRVAR( FB_DATATYPE_UINT, NULL, sym_invSignBitMask, symbGetOfs( sym_invSignBitMask ) )

	sym_piOverTwo = symbAllocIntConst(SINCOS_PI_OVER_TWO, FB_DATATYPE_UINT)
	sym_piOverTwo->var_.align = SSE_XMM_ALIGNMENT
	vReg_piOverTwo = irAllocVRVAR( FB_DATATYPE_UINT, NULL, sym_piOverTwo, symbGetOfs( sym_piOverTwo ) )

	sym_twoOverPI = symbAllocIntConst(SINCOS_TWO_OVER_PI, FB_DATATYPE_UINT)
	sym_twoOverPI->var_.align = SSE_XMM_ALIGNMENT
	vReg_twoOverPI = irAllocVRVAR( FB_DATATYPE_UINT, NULL, sym_twoOverPI, symbGetOfs( sym_twoOverPI ) )

	sym_one = symbAllocIntConst(SINCOS_ONE, FB_DATATYPE_UINT)
	sym_one->var_.align = SSE_XMM_ALIGNMENT
	vReg_one = irAllocVRVAR( FB_DATATYPE_UINT, NULL, sym_one, symbGetOfs( sym_one ) )

	sym_sin_c0 = symbAllocIntConst(SINCOS_PI_OVER_TWO, FB_DATATYPE_UINT)
	sym_sin_c0->var_.align = SSE_XMM_ALIGNMENT
	vReg_sin_c0 = irAllocVRVAR( FB_DATATYPE_UINT, NULL, sym_sin_c0, symbGetOfs( sym_sin_c0 ) )

	sym_sin_c1 = symbAllocIntConst(SINCOS_SIN_C1, FB_DATATYPE_UINT)
	sym_sin_c1->var_.align = SSE_XMM_ALIGNMENT
	vReg_sin_c1 = irAllocVRVAR( FB_DATATYPE_UINT, NULL, sym_sin_c1, symbGetOfs( sym_sin_c1 ) )

	sym_sin_c2 = symbAllocIntConst(SINCOS_SIN_C2, FB_DATATYPE_UINT)
	sym_sin_c2->var_.align = SSE_XMM_ALIGNMENT
	vReg_sin_c2 = irAllocVRVAR( FB_DATATYPE_UINT, NULL, sym_sin_c2, symbGetOfs( sym_sin_c2 ) )

	sym_sin_c3 = symbAllocIntConst(SINCOS_SIN_C3, FB_DATATYPE_UINT)
	sym_sin_c3->var_.align = SSE_XMM_ALIGNMENT
	vReg_sin_c3 = irAllocVRVAR( FB_DATATYPE_UINT, NULL, sym_sin_c3, symbGetOfs( sym_sin_c3 ) )

	hPrepOperand( dvreg, dst )

	outp "sub esp" + COMMA + str( stackSize )

	if( dvreg->regFamily = IR_REG_FPU_STACK ) then
		outp "fstp dword ptr [esp]"
		outp "movss " + dst + COMMA + "dword ptr [esp]"
	end if

	stackPointer = X86_DWORD_BYTES
	for i = 0 to SINCOS_XMM
		if( isFree(i) = FALSE ) then
			if( i < SINCOS_XMM ) then
				outp "mov [esp+" + str(stackPointer) + "]" + COMMA + regName(i)
			else
				outp "movss [esp+" + str(stackPointer) + "]" + COMMA + regName(i)
			end if
			stackPointer += X86_DWORD_BYTES
		end if
	next i

if( iscos = FALSE ) then
	outp "movss [esp]" + COMMA + dst

	hPrepOperand( vReg_twoOverPI, src )
	outp "mulss " + dst + COMMA + src

	outp "and       dword ptr [esp], 0x80000000"
end if

	hPrepOperand( vReg_invSignBitMask, src, FB_DATATYPE_XMMWORD )
	outp "andps " + dst + COMMA + src

if( iscos = TRUE ) then
	hPrepOperand( vReg_piOverTwo, src )
	outp "addss " + dst + COMMA + src

	hPrepOperand( vReg_twoOverPI, src )
	outp "mulss " + dst + COMMA + src
end if

	outp "cvttss2si " + regName(0) + COMMA + dst

	hPrepOperand( vReg_one, src )
	outp "movss xmm7" + COMMA + src
	outp "mov       " + regName(1) + COMMA + regName(0)
	outp "cvtsi2ss  " + regName(SINCOS_XMM) + COMMA + regName(0)
	outp "shl       " + regName(1) + COMMA + "30"
	outp "not       " + regName(0)
	outp "and       " + regName(1) + COMMA + "0x80000000"
	outp "and       " + regName(0) + COMMA + "0x1"
	outp "subss " + dst + COMMA + regName(SINCOS_XMM)
	outp "dec       " + regName(0)
	outp "minss " + dst + COMMA + "xmm7"
	outp "movd      " + regName(SINCOS_XMM) + COMMA + regName(0)
	outp "subss xmm7" + COMMA + dst
	outp "andps xmm7" + COMMA + regName(SINCOS_XMM)
	outp "andnps    " + regName(SINCOS_XMM) + COMMA + dst
	outp "orps      xmm7" + COMMA + regName(SINCOS_XMM)
if( iscos = FALSE ) then
	outp "xor       " + regName(1) + COMMA + "[esp]"
end if
	outp "movd      " + regName(0) + COMMA + "xmm7"

	outp "mulss xmm7, xmm7"

	outp "or        " + regName(1) + COMMA + regName(0)

	outp "movss " + regName(SINCOS_XMM) + COMMA + "xmm7"

	hPrepOperand( vReg_sin_c3, src )
	outp "mulss xmm7" + COMMA + src

	hPrepOperand( vReg_sin_c2, src )
	outp "addss xmm7" + COMMA + src
	outp "mulss xmm7" + COMMA + regName(SINCOS_XMM)

	outp "movd      " + dst + COMMA + regName(1)

	hPrepOperand( vReg_sin_c1, src )
	outp "addss xmm7" + COMMA + src
	outp "mulss xmm7" + COMMA + regName(SINCOS_XMM)

	hPrepOperand( vReg_sin_c0, src )
	outp "addss xmm7" + COMMA + src
	outp "mulss " + dst + COMMA + "xmm7"

	stackPointer = X86_DWORD_BYTES
	for i = 0 to SINCOS_XMM
		if( isFree(i) = FALSE ) then
			if( i < SINCOS_XMM ) then
				outp "mov " + regName(i) + COMMA + "[esp+" + str(stackPointer) + "]"
			else
				outp "movss " + regName(i) + COMMA + "[esp+" + str(stackPointer) + "]"
			end if
			stackPointer += X86_DWORD_BYTES
		end if
	next i

	outp "add esp" + COMMA + str( stackSize )
end sub

'':::::
private sub _emitSIN_SSE _
	( _
		byval dvreg as IRVREG ptr _
	) static

	ASSERT_PROC_DECL( EMIT_UOPCB )
	EMIT_REQUIRE_OPERAND( dvreg )

	dim as string dst
	dim as integer ddsize

	ddsize = typeGetSize( dvreg->dtype )

	if( ( ddsize = X86_DWORD_BYTES ) and ( env.clopt.fpmode = FB_FPMODE_FAST ) ) then
		hSINCOS_FAST_SSE dvreg, FALSE
		exit sub
	end if

	hPrepOperand( dvreg, dst )

	if( dvreg->regFamily = IR_REG_SSE ) then
		outp "sub esp" + COMMA + str( ddsize )
		if( ddsize > X86_DWORD_BYTES ) then
			outp "movlpd qword ptr [esp]" + COMMA + dst
			outp "fld qword ptr [esp]"
		else
			outp "movss dword ptr [esp]" + COMMA + dst
			outp "fld dword ptr [esp]"
		end if
	end if

	outp "fsin"

	if( dvreg->regFamily = IR_REG_FPU_STACK ) then
		outp "sub esp" + COMMA + str( ddsize )
	end if

	if( ddsize > X86_DWORD_BYTES ) then
		outp "fstp qword ptr [esp]"
		outp "movlpd " + dst + COMMA + "qword ptr [esp]"
	else
		outp "fstp dword ptr [esp]"
		outp "movss " + dst + COMMA + "dword ptr [esp]"
	end if
	outp "add esp" + COMMA + str( ddsize )

end sub

'':::::
private sub _emitASIN_SSE _
	( _
		byval dvreg as IRVREG ptr _
	) static

	ASSERT_PROC_DECL( EMIT_UOPCB )
	EMIT_REQUIRE_OPERAND( dvreg )

	dim as string dst
	dim as integer ddsize

	ddsize = typeGetSize( dvreg->dtype )
	hPrepOperand( dvreg, dst )

	if( dvreg->regFamily = IR_REG_SSE ) then
		outp "sub esp" + COMMA + str( ddsize )
		if( ddsize > X86_DWORD_BYTES ) then
			outp "movlpd qword ptr [esp]" + COMMA + dst
			outp "fld qword ptr [esp]"
		else
			outp "movss dword ptr [esp]" + COMMA + dst
			outp "fld dword ptr [esp]"
		end if
	end if

	'' asin( x ) = atn( sqr( (x*x) / (1-x*x) ) )
	outp "fld st(0)"
	outp "fmul st(0), st(0)"
	outp "fld1"
	outp "fsubrp"
	outp "fsqrt"
	outp "fpatan"

	if( dvreg->regFamily = IR_REG_FPU_STACK ) then
		outp "sub esp" + COMMA + str( ddsize )
	end if

	if( ddsize > X86_DWORD_BYTES ) then
		outp "fstp qword ptr [esp]"
		outp "movlpd " + dst + COMMA + "qword ptr [esp]"
	else
		outp "fstp dword ptr [esp]"
		outp "movss " + dst + COMMA + "dword ptr [esp]"
	end if
	outp "add esp" + COMMA + str( ddsize )

end sub

'':::::
private sub _emitCOS_SSE _
	( _
		byval dvreg as IRVREG ptr _
	) static

	ASSERT_PROC_DECL( EMIT_UOPCB )
	EMIT_REQUIRE_OPERAND( dvreg )

	dim as string dst
	dim as integer ddsize

	ddsize = typeGetSize( dvreg->dtype )

	if( ( ddsize = X86_DWORD_BYTES ) and ( env.clopt.fpmode = FB_FPMODE_FAST ) ) then
		hSINCOS_FAST_SSE dvreg, TRUE
		exit sub
	end if

	hPrepOperand( dvreg, dst )

	if( dvreg->regFamily = IR_REG_SSE ) then
		outp "sub esp" + COMMA + str( ddsize )
		if( ddsize > X86_DWORD_BYTES ) then
			outp "movlpd qword ptr [esp]" + COMMA + dst
			outp "fld qword ptr [esp]"
		else
			outp "movss dword ptr [esp]" + COMMA + dst
			outp "fld dword ptr [esp]"
		end if
	end if

	outp "fcos"

	if( dvreg->regFamily = IR_REG_FPU_STACK ) then
		outp "sub esp" + COMMA + str( ddsize )
	end if

	if( ddsize > X86_DWORD_BYTES ) then
		outp "fstp qword ptr [esp]"
		outp "movlpd " + dst + COMMA + "qword ptr [esp]"
	else
		outp "fstp dword ptr [esp]"
		outp "movss " + dst + COMMA + "dword ptr [esp]"
	end if
	outp "add esp" + COMMA + str( ddsize )

end sub

'':::::
private sub _emitACOS_SSE _
	( _
		byval dvreg as IRVREG ptr _
	) static

	ASSERT_PROC_DECL( EMIT_UOPCB )
	EMIT_REQUIRE_OPERAND( dvreg )

	dim as string dst
	dim as integer ddsize

	ddsize = typeGetSize( dvreg->dtype )
	hPrepOperand( dvreg, dst )

	if( dvreg->regFamily = IR_REG_SSE ) then
		outp "sub esp" + COMMA + str( ddsize )
		if( ddsize > X86_DWORD_BYTES ) then
			outp "movlpd qword ptr [esp]" + COMMA + dst
			outp "fld qword ptr [esp]"
		else
			outp "movss dword ptr [esp]" + COMMA + dst
			outp "fld dword ptr [esp]"
		end if
	end if

	'' acos( x ) = atn( sqr( (1-x*x) / (x*x) ) )
	outp "fld st(0)"
	outp "fmul st(0), st(0)"
	outp "fld1"
	outp "fsubrp"
	outp "fsqrt"
	outp "fxch"
	outp "fpatan"

	if( dvreg->regFamily = IR_REG_FPU_STACK ) then
		outp "sub esp" + COMMA + str( ddsize )
	end if

	if( ddsize > X86_DWORD_BYTES ) then
		outp "fstp qword ptr [esp]"
		outp "movlpd " + dst + COMMA + "qword ptr [esp]"
	else
		outp "fstp dword ptr [esp]"
		outp "movss " + dst + COMMA + "dword ptr [esp]"
	end if
	outp "add esp" + COMMA + str( ddsize )

end sub

'':::::
private sub _emitTAN_SSE _
	( _
		byval dvreg as IRVREG ptr _
	) static

	ASSERT_PROC_DECL( EMIT_UOPCB )
	EMIT_REQUIRE_OPERAND( dvreg )

	dim as string dst
	dim as integer ddsize

	ddsize = typeGetSize( dvreg->dtype )
	hPrepOperand( dvreg, dst )

	if( dvreg->regFamily = IR_REG_SSE ) then
		outp "sub esp" + COMMA + str( ddsize )
		if( ddsize > X86_DWORD_BYTES ) then
			outp "movlpd qword ptr [esp]" + COMMA + dst
			outp "fld qword ptr [esp]"
		else
			outp "movss dword ptr [esp]" + COMMA + dst
			outp "fld dword ptr [esp]"
		end if
	end if

	outp "fptan"
	outp "fstp st(0)"

	if( dvreg->regFamily = IR_REG_FPU_STACK ) then
		outp "sub esp" + COMMA + str( ddsize )
	end if

	if( ddsize > X86_DWORD_BYTES ) then
		outp "fstp qword ptr [esp]"
		outp "movlpd " + dst + COMMA + "qword ptr [esp]"
	else
		outp "fstp dword ptr [esp]"
		outp "movss " + dst + COMMA + "dword ptr [esp]"
	end if
	outp "add esp" + COMMA + str( ddsize )

end sub

'':::::
private sub _emitATAN_SSE _
	( _
		byval dvreg as IRVREG ptr _
	) static

	ASSERT_PROC_DECL( EMIT_UOPCB )
	EMIT_REQUIRE_OPERAND( dvreg )

	dim as string dst
	dim as integer ddsize

	ddsize = typeGetSize( dvreg->dtype )
	hPrepOperand( dvreg, dst )

	if( dvreg->regFamily = IR_REG_SSE ) then
		outp "sub esp" + COMMA + str( ddsize )
		if( ddsize > X86_DWORD_BYTES ) then
			outp "movlpd qword ptr [esp]" + COMMA + dst
			outp "fld qword ptr [esp]"
		else
			outp "movss dword ptr [esp]" + COMMA + dst
			outp "fld dword ptr [esp]"
		end if
	end if

	outp "fld1"
	outp "fpatan"

	if( dvreg->regFamily = IR_REG_FPU_STACK ) then
		outp "sub esp" + COMMA + str( ddsize )
	end if

	if( ddsize > X86_DWORD_BYTES ) then
		outp "fstp qword ptr [esp]"
		outp "movlpd " + dst + COMMA + "qword ptr [esp]"
	else
		outp "fstp dword ptr [esp]"
		outp "movss " + dst + COMMA + "dword ptr [esp]"
	end if
	outp "add esp" + COMMA + str( ddsize )

end sub

'':::::
private sub _emitSQRT_SSE _
	( _
		byval dvreg as IRVREG ptr _
	) static

	ASSERT_PROC_DECL( EMIT_UOPCB )
	EMIT_REQUIRE_OPERAND( dvreg )

	dim as string dst
	dim as integer ddsize

	hPrepOperand( dvreg, dst )
	ddsize = typeGetSize( dvreg->dtype )

	if( dvreg->regFamily = IR_REG_FPU_STACK ) then
		outp "sub esp" + COMMA + str( ddsize )
		if( ddsize > X86_DWORD_BYTES ) then
			outp "fstp qword ptr [esp]"
			outp "movlpd " + dst + COMMA + "qword ptr [esp]"
		else
			outp "fstp dword ptr [esp]"
			outp "movss " + dst + COMMA + "dword ptr [esp]"
		end if
	end if

	if( ddsize > X86_DWORD_BYTES ) then
		outp "sqrtsd " + dst + COMMA + dst
	else
		outp "sqrtss " + dst + COMMA + dst
	end if

	if( dvreg->regFamily = IR_REG_FPU_STACK ) then
		outp "add esp" + COMMA + str( ddsize )
	end if

end sub

'':::::
private sub _emitRSQRT_SSE _
	( _
		byval dvreg as IRVREG ptr _
	) static

	ASSERT_PROC_DECL( EMIT_UOPCB )
	EMIT_REQUIRE_OPERAND( dvreg )

	dim as string dst
	dim as integer ddsize

	hPrepOperand( dvreg, dst )
	ddsize = typeGetSize( dvreg->dtype )

	if( dvreg->regFamily = IR_REG_FPU_STACK ) then
		outp "sub esp" + COMMA + str( ddsize )
		if( ddsize > X86_DWORD_BYTES ) then
			outp "fstp qword ptr [esp]"
			outp "movlpd " + dst + COMMA + "qword ptr [esp]"
		else
			outp "fstp dword ptr [esp]"
			outp "movss " + dst + COMMA + "dword ptr [esp]"
		end if
	end if

	if( ddsize > X86_DWORD_BYTES ) then
		outp "rsqrtsd " + dst + COMMA + dst
	else
		outp "rsqrtss " + dst + COMMA + dst
	end if

	if( dvreg->regFamily = IR_REG_FPU_STACK ) then
		outp "add esp" + COMMA + str( ddsize )
	end if

end sub

'':::::
private sub _emitRCP_SSE _
	( _
		byval dvreg as IRVREG ptr _
	) static

	ASSERT_PROC_DECL( EMIT_UOPCB )
	EMIT_REQUIRE_OPERAND( dvreg )

	dim as string dst
	dim as integer ddsize

	hPrepOperand( dvreg, dst )
	ddsize = typeGetSize( dvreg->dtype )

	if( dvreg->regFamily = IR_REG_FPU_STACK ) then
		outp "sub esp" + COMMA + str( ddsize )
		if( ddsize > X86_DWORD_BYTES ) then
			outp "fstp qword ptr [esp]"
			outp "movlpd " + dst + COMMA + "qword ptr [esp]"
		else
			outp "fstp dword ptr [esp]"
			outp "movss " + dst + COMMA + "dword ptr [esp]"
		end if
	end if

	if( ddsize > X86_DWORD_BYTES ) then
		outp "rcpsd " + dst + COMMA + dst
	else
		outp "rcpss " + dst + COMMA + dst
	end if

	if( dvreg->regFamily = IR_REG_FPU_STACK ) then
		outp "add esp" + COMMA + str( ddsize )
	end if

end sub

'':::::
private sub _emitLOG_SSE _
	( _
		byval dvreg as IRVREG ptr _
	) static

	ASSERT_PROC_DECL( EMIT_UOPCB )
	EMIT_REQUIRE_OPERAND( dvreg )

	'' log( x ) = log2( x ) / log2( e ).

	dim as string dst
	dim as integer ddsize

	ddsize = typeGetSize( dvreg->dtype )
	hPrepOperand( dvreg, dst )

	if( dvreg->regFamily = IR_REG_SSE ) then
		outp "sub esp" + COMMA + str( ddsize )
		if( ddsize > X86_DWORD_BYTES ) then
			outp "movlpd qword ptr [esp]" + COMMA + dst
			outp "fld qword ptr [esp]"
		else
			outp "movss dword ptr [esp]" + COMMA + dst
			outp "fld dword ptr [esp]"
		end if
	end if


	outp "fldln2"
	outp "fxch"
	outp "fyl2x"

	if( dvreg->regFamily = IR_REG_FPU_STACK ) then
		outp "sub esp" + COMMA + str( ddsize )
	end if

	if( ddsize > X86_DWORD_BYTES ) then
		outp "fstp qword ptr [esp]"
		outp "movlpd " + dst + COMMA + "qword ptr [esp]"
	else
		outp "fstp dword ptr [esp]"
		outp "movss " + dst + COMMA + "dword ptr [esp]"
	end if
	outp "add esp" + COMMA + str( ddsize )

end sub

'':::::
private sub _emitEXP_SSE _
	( _
		byval dvreg as IRVREG ptr _
	) static

	ASSERT_PROC_DECL( EMIT_UOPCB )
	EMIT_REQUIRE_OPERAND( dvreg )

	dim as string dst
	dim as integer ddsize

	ddsize = typeGetSize( dvreg->dtype )
	hPrepOperand( dvreg, dst )

	if( dvreg->regFamily = IR_REG_SSE ) then
		outp "sub esp" + COMMA + str( ddsize )
		if( ddsize > X86_DWORD_BYTES ) then
			outp "movlpd qword ptr [esp]" + COMMA + dst
			outp "fld qword ptr [esp]"
		else
			outp "movss dword ptr [esp]" + COMMA + dst
			outp "fld dword ptr [esp]"
		end if
	end if

	outp "fldl2e"
	outp "fmulp st(1), st"
	outp "fld st"
	outp "frndint"
	outp "fsub st(1), st"
	outp "fxch"
	outp "f2xm1"
	'' can't use fld1 because max 2 fp regs can be used
	hPUSH( "0x3f800000" )
	outp "fadd dword ptr [esp]"
	outp "add esp, 4"
	outp "fscale"
	outp "fstp st(1)"


	if( dvreg->regFamily = IR_REG_FPU_STACK ) then
		outp "sub esp" + COMMA + str( ddsize )
	end if

	if( ddsize > X86_DWORD_BYTES ) then
		outp "fstp qword ptr [esp]"
		outp "movlpd " + dst + COMMA + "qword ptr [esp]"
	else
		outp "fstp dword ptr [esp]"
		outp "movss " + dst + COMMA + "dword ptr [esp]"
	end if
	outp "add esp" + COMMA + str( ddsize )

end sub

'':::::
private sub _emitFLOOR_SSE _
	( _
		byval dvreg as IRVREG ptr _
	) static

	ASSERT_PROC_DECL( EMIT_UOPCB )
	EMIT_REQUIRE_OPERAND( dvreg )

	dim as string dst, neg1, suffix
	dim as integer ddsize
	dim as FBSYMBOL ptr sym
	dim as IRVREG ptr vreg

	ddsize = typeGetSize( dvreg->dtype )
	if( ddsize > X86_DWORD_BYTES ) then
		sym = symbAllocIntConst(SSE_F64_NEGATIVE_ONE, FB_DATATYPE_ULONGINT)
		vreg = irAllocVRVAR( FB_DATATYPE_ULONGINT, NULL, sym, symbGetOfs( sym ) )
		suffix = "d "
	else
		sym = symbAllocIntConst(SSE_F32_NEGATIVE_ONE, FB_DATATYPE_UINT)
		vreg = irAllocVRVAR( FB_DATATYPE_UINT, NULL, sym, symbGetOfs( sym ) )
		suffix = "s "
	end if
	sym->var_.align = SSE_XMM_ALIGNMENT

	hPrepOperand( dvreg, dst )
	hPrepOperand( vreg, neg1, FB_DATATYPE_XMMWORD )

	outp "sub esp, 8"

	if( dvreg->regFamily = IR_REG_SSE ) then
		if( ddsize > X86_DWORD_BYTES ) then
			outp "movlpd qword ptr [esp]" + COMMA + dst
			outp "fld qword ptr [esp]"
		else
			outp "movss dword ptr [esp]" + COMMA + dst
			outp "fld dword ptr [esp]"
		end if
		outp "movap" + suffix + "xmm7" + COMMA + dst
	else
		if( ddsize > X86_DWORD_BYTES ) then
			outp "fst qword ptr [esp]"
			outp "movlpd xmm7, qword ptr [esp]"
		else
			outp "fst dword ptr [esp]"
			outp "movss xmm7, dword ptr [esp]"
		end if
	end if

	outp "fistp qword ptr [esp]"
	outp "fild qword ptr [esp]"
	outp "fstp " + dtypeTB(dvreg->dtype).mname + " [esp]"   '' round(f)
	outp "xorp" + suffix + dst + COMMA + dst
	outp "subs" + suffix + "xmm7" + COMMA + "[esp]" '' f - round(f)
	outp "cmpnles" + suffix + dst + COMMA + "xmm7"  '' 0 > f - round(f) ? 1 : 0
	outp "andp" + suffix + dst + COMMA + neg1       '' F > I ? -1.0 : 0.0
	outp "adds" + suffix + dst + COMMA + "[esp]"

	outp "add esp, 8"

end sub

'':::::
private sub _emitFIX_SSE _
	( _
		byval dvreg as IRVREG ptr _
	) static

	ASSERT_PROC_DECL( EMIT_UOPCB )
	EMIT_REQUIRE_OPERAND( dvreg )

	'' dst = floor( abs( dst ) ) * sng( dst )

	dim as string dst, suffix, absval, neg1
	dim as integer ddsize
	dim as FBSYMBOL ptr neg1_sym, absval_sym
	dim as IRVREG ptr neg1_vreg, absval_vreg

	ddsize = typeGetSize( dvreg->dtype )
	if( ddsize > X86_DWORD_BYTES ) then
		neg1_sym = symbAllocIntConst(SSE_F64_NEGATIVE_ONE, FB_DATATYPE_ULONGINT)
		neg1_vreg = irAllocVRVAR( FB_DATATYPE_ULONGINT, NULL, neg1_sym, symbGetOfs( neg1_sym ) )

		absval_sym = symbAllocIntConst(SSE_F64_SIGN_BIT, FB_DATATYPE_ULONGINT)
		absval_vreg = irAllocVRVAR( FB_DATATYPE_ULONGINT, NULL, absval_sym, symbGetOfs( absval_sym ) )

		suffix = "d "
	else
		neg1_sym = symbAllocIntConst(SSE_F32_NEGATIVE_ONE, FB_DATATYPE_UINT)
		neg1_vreg = irAllocVRVAR( FB_DATATYPE_UINT, NULL, neg1_sym, symbGetOfs( neg1_sym ) )

		absval_sym = symbAllocIntConst(SSE_F32_SIGN_BIT, FB_DATATYPE_UINT)
		absval_vreg = irAllocVRVAR( FB_DATATYPE_UINT, NULL, absval_sym, symbGetOfs( absval_sym ) )

		suffix = "s "
	end if

	neg1_sym->var_.align = SSE_XMM_ALIGNMENT
	absval_sym->var_.align = SSE_XMM_ALIGNMENT

	hPrepOperand( dvreg, dst )
	hPrepOperand( neg1_vreg, neg1, FB_DATATYPE_XMMWORD )
	hPrepOperand( absval_vreg, absval, FB_DATATYPE_XMMWORD )

	outp "sub esp" + COMMA + str( ddsize + X86_QWORD_BYTES )

	if( dvreg->regFamily = IR_REG_SSE ) then
		if( ddsize > X86_DWORD_BYTES ) then
			outp "movlpd qword ptr [esp]" + COMMA + dst
			outp "fld qword ptr [esp]"
		else
			outp "movss dword ptr [esp]" + COMMA + dst
			outp "fld dword ptr [esp]"
		end if
	else
		if( ddsize > X86_DWORD_BYTES ) then
			outp "fst qword ptr [esp]"
			outp "movlpd " + dst + COMMA + "qword ptr [esp]"
		else
			outp "fst dword ptr [esp]"
			outp "movss " + dst + COMMA + "dword ptr [esp]"
		end if
	end if

	outp "xorp" + suffix + "xmm7, xmm7"
	if( ddsize > X86_DWORD_BYTES ) then
		outp "movlpd [esp+8], xmm7"                         '' 0.0
	else
		outp "movss [esp+8], xmm7"                          '' 0.0
	end if

	outp "fistp qword ptr [esp]"
	outp "cmpnles" + suffix + "xmm7" + COMMA + dst          '' f < 0 ? 1 : 0
	outp "fild qword ptr [esp]"
	outp "andp" + suffix + "xmm7" + COMMA + absval          '' f < 0 ? -/+ : 0
	outp "fstp " + dtypeTB(dvreg->dtype).mname + " [esp]"       '' round(f)
	outp "subs" + suffix + dst + COMMA + "[esp]"                '' difference = (f - round(f))
	outp "xorp" + suffix + dst + COMMA + "xmm7"             '' f < 0 ? -difference : difference
	outp "xorp" + suffix + "xmm7" + COMMA + neg1                '' f < 0 ? 1.0 : -1.0
	'' difference < 0 ? 1 : 0
	outp "cmplts" + suffix + dst + COMMA + "[esp+8]"
	outp "andp" + suffix + dst + COMMA + "xmm7"             '' difference < 0 ? +/- 1.0 : 0.0
	outp "adds" + suffix + dst + COMMA + "[esp]"                '' round(f) +/- 1
	outp "add esp" + COMMA + str( ddsize + X86_QWORD_BYTES )

end sub

'':::::
private sub _emitFRAC_SSE _
	( _
		byval dvreg as IRVREG ptr _
	) static

	ASSERT_PROC_DECL( EMIT_UOPCB )
	EMIT_REQUIRE_OPERAND( dvreg )

	'' dst = dst - fix( dst )

	dim as string dst, suffix, absval, neg1
	dim as integer ddsize
	dim as FBSYMBOL ptr neg1_sym, absval_sym
	dim as IRVREG ptr neg1_vreg, absval_vreg

	ddsize = typeGetSize( dvreg->dtype )
	if( ddsize > X86_DWORD_BYTES ) then
		neg1_sym = symbAllocIntConst(SSE_F64_NEGATIVE_ONE, FB_DATATYPE_ULONGINT)
		neg1_vreg = irAllocVRVAR( FB_DATATYPE_ULONGINT, NULL, neg1_sym, symbGetOfs( neg1_sym ) )

		absval_sym = symbAllocIntConst(SSE_F64_SIGN_BIT, FB_DATATYPE_ULONGINT)
		absval_vreg = irAllocVRVAR( FB_DATATYPE_ULONGINT, NULL, absval_sym, symbGetOfs( absval_sym ) )

		suffix = "d "
	else
		neg1_sym = symbAllocIntConst(SSE_F32_NEGATIVE_ONE, FB_DATATYPE_UINT)
		neg1_vreg = irAllocVRVAR( FB_DATATYPE_UINT, NULL, neg1_sym, symbGetOfs( neg1_sym ) )

		absval_sym = symbAllocIntConst(SSE_F32_SIGN_BIT, FB_DATATYPE_UINT)
		absval_vreg = irAllocVRVAR( FB_DATATYPE_UINT, NULL, absval_sym, symbGetOfs( absval_sym ) )

		suffix = "s "
	end if
	neg1_sym->var_.align = SSE_XMM_ALIGNMENT
	absval_sym->var_.align = SSE_XMM_ALIGNMENT

	hPrepOperand( dvreg, dst )
	hPrepOperand( neg1_vreg, neg1, FB_DATATYPE_XMMWORD )
	hPrepOperand( absval_vreg, absval, FB_DATATYPE_XMMWORD )

	outp "sub esp" + COMMA + str( ddsize+X86_QWORD_BYTES )

	if( dvreg->regFamily = IR_REG_SSE ) then
		if( ddsize > X86_DWORD_BYTES ) then
			outp "movlpd qword ptr [esp]" + COMMA + dst
			outp "fld qword ptr [esp]"
		else
			outp "movss dword ptr [esp]" + COMMA + dst
			outp "fld dword ptr [esp]"
		end if
	else
		if( ddsize > X86_DWORD_BYTES ) then
			outp "fst qword ptr [esp]"
			outp "movlpd " + dst + COMMA + "qword ptr [esp]"
		else
			outp "fst dword ptr [esp]"
			outp "movss " + dst + COMMA + "dword ptr [esp]"
		end if
	end if

	outp "xorp" + suffix + "xmm7, xmm7"
	if( ddsize > X86_DWORD_BYTES ) then
		outp "shufpd " + dst + COMMA + dst + COMMA + "0"
		outp "movlpd [esp+8], xmm7"                         '' 0.0
	else
		outp "movlhps " + dst + COMMA + dst
		outp "movss [esp+8], xmm7"                          '' 0.0
	end if

	outp "fistp qword ptr [esp]"
	outp "cmpnles" + suffix + "xmm7" + COMMA + dst          '' f < 0 ? 1 : 0
	outp "fild qword ptr [esp]"
	outp "andp" + suffix + "xmm7" + COMMA + absval          '' f < 0 ? - : +
	outp "fstp " + dtypeTB(dvreg->dtype).mname + " [esp]"   '' round(f)
	outp "subs" + suffix + dst + COMMA + "[esp]"            '' difference = (f - round(f))
	outp "xorp" + suffix + dst + COMMA + "xmm7"             '' f < 0 ? -difference : difference
	outp "xorp" + suffix + "xmm7" + COMMA + neg1            '' f < 0 ? 1.0 : -1.0
	'' difference < 0 ? 1 : 0
	outp "cmplts" + suffix + dst + COMMA + "[esp+8]"
	outp "andp" + suffix + "xmm7" + COMMA + dst             '' difference < 0 ? +/- 1.0 : 0.0
	if( ddsize > X86_DWORD_BYTES ) then
		outp "shufpd " + dst + COMMA + dst + COMMA + "1"    '' restore dst
	else
		outp "movhlps " + dst + COMMA + dst                 '' restore dst
	end if
	outp "adds" + suffix + "xmm7" + COMMA + "[esp]"         '' round(f) +/- 1
	outp "subs" + suffix + dst + COMMA + "xmm7"             '' dst - fix(dst)
	outp "add esp" + COMMA + str( ddsize+X86_QWORD_BYTES )

end sub



''::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::
'' stack
''::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::

'':::::
private sub _emitPUSHF_SSE _
	( _
		byval svreg as IRVREG ptr, _
		byval unused as integer _
	) static

	ASSERT_PROC_DECL( EMIT_STKCB )
	EMIT_REQUIRE_OPERAND( svreg )

	dim src as string, sdsize as integer
	dim ostr as string

	hPrepOperand( svreg, src )

	sdsize = typeGetSize( svreg->dtype )

	if( svreg->typ <> IR_VREGTYPE_REG ) then
		if( svreg->dtype = FB_DATATYPE_SINGLE ) then
			ostr = "push " + src
			outp ostr
		else
			hPrepOperand( svreg, src, FB_DATATYPE_INTEGER, X86_DWORD_BYTES )
			ostr = "push " + src
			outp ostr

				hPrepOperand( svreg, src, FB_DATATYPE_INTEGER, 0 )
			ostr = "push " + src
			outp ostr
		end if
	else
		ostr = "sub esp" + COMMA + str( sdsize )
		outp ostr

		'' floats are returned in st(0)
		if( svreg->regFamily = IR_REG_FPU_STACK ) then
			ostr = "fstp " + dtypeTB(svreg->dtype).mname + " [esp]"
			outp ostr
			exit sub
		end if

		if( sdsize > X86_DWORD_BYTES ) then
			ostr = "movlpd "
		else
			ostr = "movss "
		end if
		outp ostr + "[esp]" + COMMA + src

	end if

end sub

'':::::
private sub _emitPOPF_SSE _
	( _
		byval dvreg as IRVREG ptr, _
		byval unused as integer _
	) static

	ASSERT_PROC_DECL( EMIT_STKCB )
	EMIT_REQUIRE_OPERAND( dvreg )

	dim as string dst, ostr
	dim as integer dsize

	hPrepOperand( dvreg, dst )

	dsize = typeGetSize( dvreg->dtype )

	if( dvreg->typ <> IR_VREGTYPE_REG ) then
		if( dvreg->dtype = FB_DATATYPE_SINGLE ) then
			ostr = "pop " + dst
			outp ostr
		else
			hPrepOperand( dvreg, dst, FB_DATATYPE_INTEGER, 0 )
			ostr = "pop " + dst
			outp ostr

			hPrepOperand( dvreg, dst, FB_DATATYPE_INTEGER, X86_DWORD_BYTES )
			ostr = "pop " + dst
			outp ostr
		end if
	else
		if( dsize > X86_DWORD_BYTES ) then
			ostr = "movlpd "
		else
			ostr = "movss "
		end if
		outp ostr + dst + COMMA + dtypeTB(dvreg->dtype).mname + " [esp]"

		outp "add esp, " + str( dsize )
	end if

end sub


''::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::
'' functions table
''::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::



function _init_opFnTB_SSE _
	( _
		byval _opFnTB_SSE as EMIT_OPCB ptr _
	) as integer

	if( _opFnTB_SSE = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return FALSE
	end if

	'' load
	_opFnTB_SSE[EMIT_OP_LOADF2I].bop = @_emitLOADF2I_SSE
	_opFnTB_SSE[EMIT_OP_LOADI2F].bop = @_emitLOADI2F_SSE
	_opFnTB_SSE[EMIT_OP_LOADF2L].bop = @_emitLOADF2L_SSE
	_opFnTB_SSE[EMIT_OP_LOADL2F].bop = @_emitLOADL2F_SSE
	_opFnTB_SSE[EMIT_OP_LOADF2F].bop = @_emitLOADF2F_SSE
	_opFnTB_SSE[EMIT_OP_LOADB2F].bop = @_emitLOADB2F_SSE
	_opFnTB_SSE[EMIT_OP_LOADF2B].bop = @_emitLOADF2B_SSE

	'' store
	_opFnTB_SSE[EMIT_OP_STORF2I].bop = @_emitSTORF2I_SSE
	_opFnTB_SSE[EMIT_OP_STORI2F].bop = @_emitSTORI2F_SSE
	_opFnTB_SSE[EMIT_OP_STORF2L].bop = @_emitSTORF2L_SSE
	_opFnTB_SSE[EMIT_OP_STORL2F].bop = @_emitSTORL2F_SSE
	_opFnTB_SSE[EMIT_OP_STORF2F].bop = @_emitSTORF2F_SSE

	'' binary ops
	_opFnTB_SSE[EMIT_OP_MOVF].bop = @_emitMOVF_SSE
	_opFnTB_SSE[EMIT_OP_ADDF].bop = @_emitADDF_SSE
	_opFnTB_SSE[EMIT_OP_SUBF].bop = @_emitSUBF_SSE
	_opFnTB_SSE[EMIT_OP_MULF].bop = @_emitMULF_SSE
	_opFnTB_SSE[EMIT_OP_DIVF].bop = @_emitDIVF_SSE

	_opFnTB_SSE[EMIT_OP_ATN2].bop = @_emitATN2_SSE
	_opFnTB_SSE[EMIT_OP_POW].bop = @_emitPOW_SSE

	'' relational
	_opFnTB_SSE[EMIT_OP_CGTF].rel = @_emitCGTF_SSE
	_opFnTB_SSE[EMIT_OP_CLTF].rel = @_emitCLTF_SSE
	_opFnTB_SSE[EMIT_OP_CEQF].rel = @_emitCEQF_SSE
	_opFnTB_SSE[EMIT_OP_CNEF].rel = @_emitCNEF_SSE
	_opFnTB_SSE[EMIT_OP_CGEF].rel = @_emitCGEF_SSE
	_opFnTB_SSE[EMIT_OP_CLEF].rel = @_emitCLEF_SSE

	'' unary ops
	_opFnTB_SSE[EMIT_OP_NEGF].uop = @_emitNEGF_SSE
	_opFnTB_SSE[EMIT_OP_HADDF].uop = @_emitHADDF_SSE
	_opFnTB_SSE[EMIT_OP_ABSF].uop = @_emitABSF_SSE
	_opFnTB_SSE[EMIT_OP_SGNF].uop = @_emitSGNF_SSE

	_opFnTB_SSE[EMIT_OP_FIX].uop = @_emitFIX_SSE
	_opFnTB_SSE[EMIT_OP_FRAC].uop = @_emitFRAC_SSE

	_opFnTB_SSE[EMIT_OP_SIN].uop = @_emitSIN_SSE
	_opFnTB_SSE[EMIT_OP_ASIN].uop = @_emitASIN_SSE
	_opFnTB_SSE[EMIT_OP_COS].uop = @_emitCOS_SSE
	_opFnTB_SSE[EMIT_OP_ACOS].uop = @_emitACOS_SSE
	_opFnTB_SSE[EMIT_OP_TAN].uop = @_emitTAN_SSE
	_opFnTB_SSE[EMIT_OP_ATAN].uop = @_emitATAN_SSE

	_opFnTB_SSE[EMIT_OP_SQRT].uop = @_emitSQRT_SSE
	_opFnTB_SSE[EMIT_OP_RSQRT].uop = @_emitRSQRT_SSE
	_opFnTB_SSE[EMIT_OP_RCP].uop = @_emitRCP_SSE

	_opFnTB_SSE[EMIT_OP_LOG].uop = @_emitLOG_SSE
	_opFnTB_SSE[EMIT_OP_EXP].uop = @_emitEXP_SSE

	_opFnTB_SSE[EMIT_OP_FLOOR].uop = @_emitFLOOR_SSE
	_opFnTB_SSE[EMIT_OP_SWZREP].uop = @_emitSWZREPF_SSE

	_opFnTB_SSE[EMIT_OP_PUSHF].stk = @_emitPUSHF_SSE
	_opFnTB_SSE[EMIT_OP_POPF].stk = @_emitPOPF_SSE

	return TRUE
end function

'' end of backend/x86/emit_SSE.bas
