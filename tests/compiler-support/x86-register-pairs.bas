'' Project: FreeBASIC compiler x86 regression tests
'' File: x86-register-pairs.bas
'' Feed intersecting operands to the production LONGINT copy callback.
'' Render register numbers as names so the runner can check the emitted
'' instructions without relying on the host assembler or calling convention.

#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "backend/x86/emit.bi"
#include once "backend/x86/emit-private.bi"

'' An indexed read needs the original address until both dwords are loaded.
sub hPrepOperand64( byval vreg as IRVREG ptr, byref lo as string, byref hi as string )
	if( irIsREG( vreg ) ) then
		lo = str( vreg->reg )
		hi = str( vreg->vaux->reg )
	else
		lo = "low"
		hi = "high"
	end if
end sub

sub outp( byval instruction as const zstring ptr )
	print *instruction; "|";
end sub

sub errReportEx _
	( _
		byval errnum as integer, _
		byval msgex as const zstring ptr, _
		byval linenum as integer, _
		byval options as FB_ERRMSGOPT, _
		byval customText as const zstring ptr _
	)
	end 1
end sub

' @PRODUCTION_CALLBACK@

dim as IRVREG dst, dsthi, src, srchi, idx
dst.typ = IR_VREGTYPE_REG
dst.vaux = @dsthi
for a as integer = EMIT_REG_EDX to EMIT_REG_EAX
	for b as integer = EMIT_REG_EDX to EMIT_REG_EAX
		if( a = b ) then continue for
		dst.reg = a
		dsthi.reg = b
		for c as integer = EMIT_REG_EDX to EMIT_REG_EAX
			src.typ = IR_VREGTYPE_REG
			src.vidx = NULL
			src.vaux = @srchi
			src.reg = c
			for d as integer = EMIT_REG_EDX to EMIT_REG_EAX
				if( c = d ) then continue for
				srchi.reg = d
				_emitLOADL2L( @dst, @src )
				print
			next

			idx.reg = c
			src.typ = IR_VREGTYPE_PTR
			src.vidx = @idx
			src.vaux = NULL
			_emitLOADL2L( @dst, @src )
			print
		next
	next
next

'' end of x86-register-pairs.bas
