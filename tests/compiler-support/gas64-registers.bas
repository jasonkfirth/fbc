'' Project: FreeBASIC compiler GAS64 optimizer
'' File: gas64-registers.bas
'' Purpose: Check the register lifetimes inferred from emitted operands.
'' Responsibilities: Exercise missing, direct and indexed registers with bounds checks.
'' This file intentionally does NOT contain a second operand decoder.

#include once "crt/mem.bi"

type BranchState
	jmpreg as integer
	jmpvreg as integer
	jmppass as integer
end type

dim shared as BranchState ctx
#include "gas64-decoder.bi"

'' A qualified memory operand or an immediate need not name a register.
'' Neither may release a slot or replace the saved comparison.
for slot as integer = lbound(reghandle) to ubound(reghandle)
	reghandle(slot) = slot
next
reg_freeable("cmp QWORD PTR [rbp-8], 0")
reg_freeable("idiv QWORD PTR [rbp-16]")
reg_freeable("cmp , 0")
reg_freeable("cmp rbp, 0")
reg_freeable("cmp rsp, 0")
reg_freeable("cmp esp, 0")
reg_freeable("cmp rip, 0")
reg_freeable("cmp eip, 0")
reg_freeable("cmp ra, 0")
reg_freeable("mov")
reg_freeable("cv")
reg_freeable("")
reg_freeable("push 123")
reg_freeable("call rax_label")
reg_freeable("jmp local_label")
reg_freeable("jmp QWORD PTR [rip+4]")
assert(ctx.jmppass = 0)
for slot as integer = lbound(reghandle) to ubound(reghandle)
	assert(reghandle(slot) = slot)
next

reg_freeable("cmp r11, 0")
assert(ctx.jmpreg = KREG_R11)
assert(ctx.jmpvreg = KREG_R11)
assert(reghandle(KREG_R11) = KREGFREE)
reg_freeable("idiv r8")
assert(reghandle(KREG_R8) = KREGFREE)
reg_freeable("mov rax, [r9+r10*4]")
assert(reghandle(KREG_RAX) = KREG_RAX)
assert(reghandle(KREG_R9) = KREGFREE)
assert(reghandle(KREG_R10) = KREGFREE)

reg_freeable("mov rax,ecx")
assert(reghandle(KREG_RAX) = KREG_RAX)
assert(reghandle(KREG_RCX) = KREGFREE)
reg_freeable("cmp edi, 0")
assert(ctx.jmpreg = KREG_RDI)
assert(reghandle(KREG_RDI) = KREGFREE)

'' An indirect jump consumes its destination. A floating comparison also
'' consumes the register used to address its memory operand.
reg_freeable("jmp r12")
assert(reghandle(KREG_R12) = KREGFREE)
reg_freeable("jmp QWORD PTR [r13]")
assert(reghandle(KREG_R13) = KREGFREE)
reg_freeable("ucomiss xmm0, DWORD PTR [r14]")
assert(reghandle(KREG_R14) = KREGFREE)
reg_freeable("ucomisd xmm1, QWORD PTR 8[r15]")
assert(reghandle(KREG_R15) = KREGFREE)

'' A jump to a label must not release a register with the same prefix.
reg_freeable("jmp rax_label")
assert(reghandle(KREG_RAX) = KREG_RAX)

'' Both base and index expire, unless a register also holds the result.
reg_freeable("add eax, DWORD PTR [rbx+rsi*4]")
assert(reghandle(KREG_RBX) = KREGFREE)
assert(reghandle(KREG_RSI) = KREGFREE)
reghandle(KREG_R12) = KREG_R12
reg_freeable("sub QWORD PTR [rdx+r12], 1")
assert(reghandle(KREG_RDX) = KREGFREE)
assert(reghandle(KREG_R12) = KREGFREE)
reghandle(KREG_R8) = KREG_R8
reg_freeable("add rax, QWORD PTR [rax+r8]")
assert(reghandle(KREG_RAX) = KREG_RAX)
assert(reghandle(KREG_R8) = KREGFREE)

print "GAS64 register lifetimes passed"

'' end of gas64-registers.bas
