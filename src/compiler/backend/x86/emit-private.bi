'' Project: FreeBASIC compiler - x86 assembly backend
'' -----------------------------------------
''
'' File: backend/x86/emit-private.bi
''
'' Purpose:
''
''     Define private x86 emission node layouts and dispatch tables.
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

const COMMA   = ", "

'' Operand sizes belong to the 32-bit target, even on a 64-bit host.
const X86_WORD_BYTES = 2
const X86_DWORD_BYTES = 4
const X86_QWORD_BYTES = 8

'' The dispatch table also serves operations with implicit operands.
'' Check only the registers the selected callback needs, before it can
'' emit instructions or change the register and stack bookkeeping.
#macro EMIT_REQUIRE_OPERAND( v )
	if( (v) = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if
#endmacro

#macro EMIT_REQUIRE_OPERANDS( dst, src )
	if( ((dst) = NULL) orelse ((src) = NULL) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if
#endmacro

type EMITDATATYPE
	rnametb         as integer
	mname           as zstring * 11+1
end type

extern dtypeTB(0 to FB_DATATYPES-1) as EMITDATATYPE

const EMIT_MEMBLOCK_MAXLEN  = 16          '' when to use memblk clear/move (needed by AST)

const EMIT_MAXRNAMES  = REG_MAXREGS
const EMIT_MAXRTABLES   = 4               '' 8-bit, 16-bit, 32-bit, fpoint

const EMIT_LOCSTART     = 0
const EMIT_ARGSTART     = 4 + 4 '' skip return address + saved ebp

enum EMITREG_ENUM
	EMIT_REG_FP0    = 0
	EMIT_REG_FP1    = 1
	EMIT_REG_FP2    = 2
	EMIT_REG_FP3    = 3
	EMIT_REG_FP4    = 4
	EMIT_REG_FP5    = 5
	EMIT_REG_FP6    = 6
	EMIT_REG_FP7    = 7

	EMIT_REG_EDX    = EMIT_REG_FP0              '' aliased
	EMIT_REG_EDI    = EMIT_REG_FP1
	EMIT_REG_ESI    = EMIT_REG_FP2
	EMIT_REG_ECX    = EMIT_REG_FP3
	EMIT_REG_EBX    = EMIT_REG_FP4
	EMIT_REG_EAX    = EMIT_REG_FP5
	EMIT_REG_EBP    = EMIT_REG_FP6
	EMIT_REG_ESP    = EMIT_REG_FP7
end enum

declare sub hPrepOperand _
	( _
		byval vreg as IRVREG ptr, _
		byref operand as string, _
		byval dtype as FB_DATATYPE = FB_DATATYPE_INVALID, _
		byval ofs as integer = 0, _
		byval isaux as integer = FALSE, _
		byval addprefix as integer = TRUE _
	)

declare sub hPrepOperand64 _
	( _
		byval vreg as IRVREG ptr, _
		byref operand1 as string, _
		byref operand2 as string _
	)


declare sub hPUSH _
	( _
		byval rname as const zstring ptr _
	)

declare sub hPOP _
	( _
		byval rname as const zstring ptr _
	)


declare function hFindRegNotInVreg _
	( _
		byval vreg as IRVREG ptr, _
		byval noSIDI as integer = FALSE _
	) as integer

declare function hFindFreeReg( byval dclass as integer ) as integer

declare function hIsRegFree _
	( _
		byval dclass as integer, _
		byval reg as integer _
	) as integer

declare function hIsRegInVreg _
	( _
		byval vreg as IRVREG ptr, _
		byval reg as integer _
	) as integer

declare function hGetRegName _
	( _
		byval dtype as integer, _
		byval reg as integer _
	) as zstring ptr

declare sub outp _
	( _
		byval s as const zstring ptr _
	)

declare sub hLABEL _
	( _
		byval label as zstring ptr _
	)

declare sub hBRANCH _
	( _
		byval mnemonic as const zstring ptr, _
		byval label as const zstring ptr _
	)

declare sub hMOV _
	( _
		byval dname as const zstring ptr, _
		byval sname as const zstring ptr _
	)

'' SSE byte conversions use the original x87 handlers. Their identity
'' does not depend on the currently installed opcode table.
declare sub emitX86LoadB2F _
	( _
		byval dvreg as IRVREG ptr, _
		byval svreg as IRVREG ptr _
	)

declare sub emitX86LoadF2B _
	( _
		byval dvreg as IRVREG ptr, _
		byval svreg as IRVREG ptr _
	)

declare function _init_opFnTB_SSE _
	( _
		byval _opFnTB_SSE as EMIT_OPCB ptr _
	) as integer


'' float comparison

enum CMPF_OP
	CMPF_OP_EQ = 0
	CMPF_OP_NE
	CMPF_OP_GT
	CMPF_OP_LT
	CMPF_OP_GE
	CMPF_OP_LE

	CMPF_OP_COUNT
end enum

type CMPF_RECIPE
	op as CMPF_OP
	mnemonic as const zstring ptr             '' 'normal' comparison to use
	rev_mnemonic as const zstring ptr         '' swapped comparison
	parity_false as integer
	parity_true as integer
	swapregs as integer
	swapinit as integer
end type

declare sub hCMPF_jxx _
	( _
		byval recipe as CMPF_RECIPE ptr, _
		byref lname as string _
	)

declare sub hCMPF_set _
	( _
		byval rvreg as IRVREG ptr, _
		byval recipe as CMPF_RECIPE ptr, _
		byref lname as string _
	)

'' end of backend/x86/emit-private.bi
