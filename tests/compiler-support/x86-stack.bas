'' Project: FreeBASIC x86 emitter regression tests
'' File: x86-stack.bas
'' Purpose: Exercise frame offsets without relying on the host register allocator.
'' Responsibilities: Supply register availability and collect emitted assembly.
'' This file intentionally does NOT implement the emitter or execute target code.

'' The emitter asks about three integer registers and one floating temporary.
'' The mask lets the test force every combination, even on a non-x86 host.
enum
	EMIT_REG_EAX
	EMIT_REG_ECX
	EMIT_REG_EDX
	EMIT_REG_FP0
end enum
const INVALID = -1
const IR_REG_FPU_STACK = 1
const COMMA = ", "
const FB_CPUTYPE_686 = 1

type IRVREG
	regFamily as integer
end type
type VarData
	align as integer
end type
type FBSYMBOL
	var_ as VarData
end type
type Options
	cputype as integer
end type
type TestEnv
	clopt as Options
end type
dim shared as TestEnv env
dim shared as FBSYMBOL literal
dim shared as IRVREG operand
dim shared as integer available

'' The operands themselves are immaterial to frame layout. Use fixed names
'' so the observer can distinguish integer saves from scalar SSE saves.
#define hIsRegFree(dt, r) ((available and (1 shl (r))) <> 0)
#define hFindFreeReg(dt) iif(hIsRegFree(dt, EMIT_REG_FP0), EMIT_REG_FP0, INVALID)
#define hGetRegName(dt, r) iif((r) = EMIT_REG_FP0, @"xmm0", @"eax")
#define symbAllocIntConst(v, dt) (@literal)
#define irAllocVRVAR(dt, subtype, sym, ofs) (@operand)
#define hPrepOperand(v, dst, args...) dst = "xmm1"
#define EMIT_REGISUSED(dt, r) TRUE
#define symbUniqueLabel() @"clear"
#define hLABEL(label)
#define hPUSH(reg)
#define hPOP(reg)
private sub outp(byref text as const string)
	print text
end sub

#include "x86-stack-helpers.bi"

for available = 0 to (1 shl (EMIT_REG_FP0 + 1)) - 1
	for family as integer = 0 to IR_REG_FPU_STACK
		operand.regFamily = family
		print "SSE"; available; family
		hSINCOS_FAST_SSE(@operand, FALSE)
		print "SSE"; available; family
		hSINCOS_FAST_SSE(@operand, TRUE)
	next
next

'' Sweep across both unrolling thresholds and include nonzero frame offsets.
for cpu as integer = 0 to FB_CPUTYPE_686
	env.clopt.cputype = cpu
	for baseofs as integer = 0 to 12 step 12
		for size as integer = 0 to 80 step X86_DWORD_BYTES
			print "CLEAR"; baseofs; size
			hClearLocals(size, baseofs)
		next
	next
next

'' end of x86-stack.bas
