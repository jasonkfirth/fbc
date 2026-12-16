'' Project: FreeBASIC compiler - x86-64 assembly backend
'' -----------------------------------------
''
'' File: backend/gas64/ir-gas64.bas
'' Ownership: The module owns the output file and spill list. Each procedure resets the list.
''
'' Purpose:
''
''     Emit x86-64 assembly, including ABI handling and register allocation.
''
'' Responsibilities:
''
''     - allocate registers and emit x86-64 instructions and data
''     - preserve the selected ABI and assembly output invariants
''
'' This file intentionally does NOT contain:
''
''     - BASIC grammar or external assembler execution
''

''-------------
''ir-gas64.bas
''-------------

'' asm 64bit backend
'' By SARG

/' ================== information ===============================

Windows ABI
-----------
params : rcx,rdx,r8,r9 + xmm0 to xmm3
Space for these registers also reserved on the stack to store them at the beginning of proc.

However if the first arg is an integer number (not a float) it is put in rcx and if the second one is a float it is put in xmm0. But if the third
one is an integer, r8 (not rdx) is used. And so on. So only four registers (rNN or xmmN) are used. Other parameters are put on the stack.

ex : integer, float,integer, float  ->  rcx,xmm1,r8,xmm3

rbp,rbx,rdi,rsi,r12,r13,r14,r15 belong to calling proc, if used by called need to be saved by called
rcx,rdx,r8,r9,rax,r10,r11       belong to called  proc, if used by calling need to be saved (before call)

Linux ABI
---------
params : rdi,rsi,rdx,rcx,r8,r9 + xmm0 to xmm7
Space for these registers also reserved on the stack to store them at the beginning of proc.

Differently from Windows ABI all the registers (rNN or xmmN) could be used for passing parameters. Other parameters are put on the stack.

rbx, r12 to r15  belong to calling proc, if used by called need to be saved by called
parameters + r10 r11 rax belong to called  proc, if used by calling need to be saved (before call)

Red zone : an area (128 bytes= 16 regs * 8) reserved on the stack, seems not often used



IR virtual-register representation
----------------------------------
IRVREGTYPE_ENUM
	IR_VREGTYPE_IMM 0
	 immediate value encoded in the IR node
	IR_VREGTYPE_VAR 1 '' VAR - var access
	 <varname> ofs static --> [rip+ofs]  / local --> ofs[rbp]
	IR_VREGTYPE_IDX 2 '' IDX - local array indexing
	 ofs1 vidx=<var <varname>ofs2    local
	 <varname> ofs vidx=<reg         local/static
	 ofs vidx=<reg
	 also several levels for vidx and could be VAR (local/global)
	IR_VREGTYPE_PTR 3 '' PTR - derefs
	 ofs vidx=reg
	IR_VREGTYPE_REG 4
	 physical or virtual register selected by the allocator
	IR_VREGTYPE_OFS 5 '' OFS - global symbol access
	 <varname> ofs static

WINDOWS stack organization
--------------------------
rbp+xx         param x
rbp+56         param 6
rbp+48         param 5 if more than 4 parameters and up
rbp+40         param 4 also in registers (rcx or xmm)
rbp+32         param 3
rbp+24         param 2
rbp+16         param 1   calling --> rsp + x / called --> rbp + 16, 24,.. to 8+x*8
			   return addr (after call)
rbp            old rbp
rbp-8          rbx  7 saved registers (space arbitrary reserved even not used) --> rbp -8 to -56
-16            rdi
-24            rsi
-32            r12
-40            r13
-48            r14
-56            r15
rbp-56-x -->  local vars

			   param x space is reversed using argcountmax, even with variadic
			   .......
rsp+32 -->     param 5 if more than 4 parameters and up
			   param 4 also in registers (rcx or xmm)
			   param 3
			   param 2
rsp -->        param 1

0[rsp)=16[rbp]

Linux stack organization (Linux/BSD)
------------------------
rbp+32         param 3
rbp+24         param 2
rbp+16         FIRST param 1 on stack (no param in register)  calling --> rsp + x / called --> rbp + 16, 24,.. to 8+x*8
			   return addr (after call)
rbp            old rbp
rbp-8          rbx  5 saved registers (space arbitrary reserved even not used) --> rbp -8 to -40
-16            r12
-24            r13
-32            r14
-40            r15

if variadic register save area, only for parameters not defined
-152 rdi 0
-112 rsi 8
...
-104 r9  40
-176 xmm0 48
...
-48 xmm7 104

rbp-x      saved param passed in register
rbp-y -->  local vars
'/

#include once "core/fbint.bi"
#include once "tooling/semantic-startup.bi"
#include once "support/containers/flist.bi"
#include once "lexer/lex.bi"
#include once "backend/ir-private.bi"
#include once "backend/debug/stabs.bi"
#include once "crt/mem.bi"

'' Optimizer debug annotations and normal rewrite markers advance the
'' generated-text cursor by fixed amounts before the replacement instruction.
const GAS64_DEBUG_WRITEPOS_ADJUSTMENT = 9
const GAS64_REWRITE_WRITEPOS_ADJUSTMENT = 3
const GAS64_BYTE_VALUE_MASK = &hFF
const GAS64_BYTE_BYTES = 1
const GAS64_WORD_BYTES = 2
const GAS64_DWORD_BYTES = 4
const GAS64_QWORD_BYTES = 8
const GAS64_INT128_BYTES = GAS64_QWORD_BYTES * 2
const GAS64_INT128_ALIGNMENT = GAS64_INT128_BYTES
const GAS64_HEX_DIGITS_PER_BYTE = 2
const GAS64_MAX_DATA_ALIGNMENT = 16
const GAS64_BYTE_BITS = 8
const GAS64_WORD_BITS = 16
const GAS64_DWORD_BITS = 32
'' Unroll up to eight unaligned SSE2 loads or stores per block.
const GAS64_XMM_BYTES = 16
const GAS64_INLINE_BLOCK_LIMIT = 8 * GAS64_XMM_BYTES
const GAS64_SYSTEMV_INTEGER_ARG_REGISTERS = 6
const GAS64_SYSTEMV_FLOAT_ARG_REGISTERS = 8
const GAS64_WINDOWS_ARG_REGISTERS = 4
const GAS64_CALL_SCRATCH_REGISTERS = 2
const GAS64_SYSTEMV_REGISTER_LIST_COUNT = GAS64_SYSTEMV_INTEGER_ARG_REGISTERS + GAS64_CALL_SCRATCH_REGISTERS
const GAS64_WINDOWS_REGISTER_LIST_COUNT = GAS64_WINDOWS_ARG_REGISTERS + GAS64_CALL_SCRATCH_REGISTERS
'' SIB encodes powers of two up to eight. LEA can also add the base.
const GAS64_MAX_INDEX_SCALE = 8
'' Use at most one extra ADD for the common doubled factors 6 and 10.
const GAS64_MUL_SMALL_IMMEDIATE_MAX = 10
const GAS64_SIGNED_DWORD_MIN = -2147483648LL
const GAS64_SIGNED_DWORD_MAX = 2147483647LL
const GAS64_SIGNED_DWORD_LIMIT = 2147483648LL
const GAS64_UNSIGNED_DWORD_MAX = 4294967295LL
const GAS64_UNSIGNED_DWORD_LIMIT = 4294967296LL
const GAS64_SIGN_EXTENDED_DWORD_MIN = 18446744071562067968ULL
const GAS64_STACK_ALIGNMENT = 16
'' The return address and the saved RBP precede the first argument.
'' Both frames save RBX and R12..R15. Win64 also saves RDI and RSI.
const GAS64_FIRST_STACK_ARG = 2 * GAS64_QWORD_BYTES
const GAS64_SYSTEMV_SAVED_BYTES = 5 * GAS64_QWORD_BYTES
const GAS64_WINDOWS_SAVED_BYTES = GAS64_SYSTEMV_SAVED_BYTES + 2 * GAS64_QWORD_BYTES
const GAS64_SYSTEMV_LONG_DOUBLE_BYTES = 16
const GAS64_REGISTER_PAIR = 2
const GAS64_REGISTER_PAIR_BYTES = GAS64_REGISTER_PAIR * GAS64_QWORD_BYTES
const GAS64_WINDOWS_SHADOW_SPACE_BYTES = 32
'' Keep the existing GOSUB landing pad's call area. Its 88 bytes plus the
'' saved eight-byte address make a 96-byte frame, preserving 16-byte alignment.
'' Both RET and RETURN label must release the same landing-pad space.
const GAS64_GOSUB_FRAME_BYTES = 88
const GAS64_SYSTEMV_INTEGER_SAVE_BASE = -216
const GAS64_SYSTEMV_FLOAT_SAVE_BASE = -168
'' SysV va_list begins with two unsigned int cursors. Its floating-point
'' save area reserves one full XMM slot for each argument register.
const GAS64_VA_GP_OFFSET = 0
const GAS64_VA_FP_OFFSET = GAS64_DWORD_BYTES
const GAS64_SYSTEMV_XMM_SLOT_BYTES = 16

'' comment to not get basic data
'#define basicdata

#define KDOALL   0
#define KNOALL   1
#define KNOFREE  2
#define KNOOPTIM 3

#define asm_code(s,opt...) hWriteasm64(s,opt)
#macro cfi_asm_code(s, opt...)
	if( env.clopt.unwindinfo = true ) then
		hWriteasm64(s,opt)
	end if
#endmacro
declare sub cfi_windows_asm_code(byval statement as string)

'' Define __GAS64_DEBUG__ if it wasn't explicitly disabled
'' by '-d DISABLE_GAS64_DEBUG' passed as compiler option when
'' compiling fbc itself (or in the makefile).
'' Defining __GAS64_DEBUG__ will enable debug information to
'' be written to the asm file.  Disabling __GAS64_DEBUG__ but still
'' allowing __FB_DEBUG__ allows building a debug version of fbc but
'' not have asm files grow to very large sizes.
''
#ifndef DISABLE_GAS64_DEBUG
	'' not disabled? OK turn on debugging information in asm
	'' files by default if this is a debug version of fbc
	#if (__FB_DEBUG__ <> 0) and not defined(__GAS64_DEBUG__)
		#define __GAS64_DEBUG__
	#endif
#endif

#ifdef __GAS64_DEBUG__
	#define asm_info(s) hWriteasm64("# "+s)
#else
	#define asm_info(s) rem
	#ifndef typeDumpToStr
		#define typeDumpToStr(a,b) (" " + str((a)))
	#endif
#endif

#define ASM_ERROR_FRAME_WIDTH 10

#macro asm_error(s)
	'' Error text can contain helper calls, so evaluate the macro argument once.
	scope
		dim as string error_message = s
		asm_info(String(len(error_message)+ASM_ERROR_FRAME_WIDTH,"*"))
		asm_info("* ERROR "+error_message+" *")
		asm_info(String(len(error_message)+ASM_ERROR_FRAME_WIDTH,"*"))
		hWriteasm64("#")
		asm_code("Report to Freebasic devs Internal Error in gas64 emitter : "+error_message)
		hWriteasm64("#")
	end scope
#endmacro

#ifdef __GAS64_DEBUG__
	#define NEWLINE2 (NEWLINE + "   ")
#else
	#define NEWLINE2 NEWLINE
#endif

#define KUSE_MOV 0
#define KUSE_LEA 1
#define KUSE_JMP 2

#define KREGFREE  (-2) ''register not free
#define KREGRSVD  (-3) ''register reserved
#define KREGLOCK  (-4) ''register locked (used as parameter)
#define KREGUPPER (15) ''registers 0 to 15 / 16=rip /17=dummy reg to avoid crash
#define KNOTFOUND (-1)
'' Keep ordinary calls from reallocating while allowing larger calls to grow.
#define GAS64_CALL_PUSH_INITIAL_CAPACITY 300
'' Allow large aggregate arguments while bounding temporary compiler memory.
#define GAS64_CALL_PUSH_MAXIMUM 65536

enum ASM64_REGROOM_STATUS
	KROOMUNINITIALIZED = 0  '' Before _emitBegin() marks the allocatable slots free.
	KROOMFREE = -1
	KROOMMARKED = -2
	KROOMUSED = -3
end enum

enum KREG
	KREG_RAX
	KREG_RBX
	KREG_RCX
	KREG_RDX
	KREG_RSI
	KREG_RDI
	KREG_RBP
	KREG_RSP
	KREG_R8
	KREG_R9
	KREG_R10
	KREG_R11
	KREG_R12
	KREG_R13
	KREG_R14
	KREG_R15
	KREG_RIP
	''17 corresponding string * XXX to generate an error when assembling
	KREG_XXX
end enum
''parameter type
enum
	KPARAMR1 = 0
	KPARAMX1 = 1
	KPARAMRR = 2
	KPARAMRX = 3
	KPARAMXR = 4
	KPARAMXX = 5
	KPARAMSK0 = 10
	KPARAMSK1 = 11
	KPARAMSK2 = 12
	KPARAMSK3 = 13
end enum

''offset for saving registers before a call
#define KRCX_OFST (-24)
#define KRDX_OFST (-32)
#define KRSI_OFST (-40)
#define KRDI_OFST (-48)
#define KR8_OFST  (-56)
#define KR9_OFST  (-64)
#define KR10_OFST (-72)
#define KR11_OFST (-80)

enum
	'' every thing outside proc, global declarations
	SECTION_HEAD
	'' procedure bodies
	SECTION_BODY
	'' every thing outside proc,  debugging meta data
	SECTION_FOOT
	'' for each procedure, will be add to the section_body
	SECTION_PROLOG
	'' instructions, etc between prolog and epilog .....
	SECTION_PROC
	SECTION_EPILOG
	'' data outside of proc
	SECTION_PROFILE_STRINGS
	SECTION_PROFILE_DATA
end enum

#define FB_PROFILE_SECT_DATA       "fb_profilecycledata"
#define FB_PROFILE_SECT_STRS       "fb_profilestrings"
#define FB_PROFILE_DARWIN_SECT_DATA "__DATA,fb_profcycdata"
#define FB_PROFILE_DARWIN_SECT_STRS "__TEXT,fb_profstrs"
#define FB_PROFILE_DATA_NAME       "Lfbprfdat$"
#define FB_PROFILE_PROC_NAME       "Lfbprfprc$"
#define FB_PROFILE_MODULE_NAME     "Lfbprfmod$"

'' if the format of this record changes, then rtlib
'' needs to change also
#define PROFILE_REC_DATA_SIZE      80
#define PROFILE_REC_DATA_ID        2
''      PROFILE_REC_SIZE           proflbl+"[rip+0]"
''      PROFILE_REC_ID             proflbl+"[rip+8]"
#define PROFILE_REC_MODULENAME(label)     ((label) + "[rip+16]")
#define PROFILE_REC_PROCNAME(label)       ((label) + "[rip+24]")
#define PROFILE_REC_INIT0(label)          ((label) + "[rip+32]")
#define PROFILE_REC_GRANT_TOTAL(label)    ((label) + "[rip+40]")
#define PROFILE_REC_REINIT(label)         ((label) + "[rip+48]")
#define PROFILE_REC_INTERNAL_TOTAL(label) ((label) + "[rip+56]")
#define PROFILE_REC_COUNT(label)          ((label) + "[rip+64]")
#define PROFILE_REC_RESERVED3(label)      ((label) + "[rip+72]")

'' type for tracking the spilled registers
type ASM64_SAVEDREG
	id as integer           '' unique id for debugging messages only
	sdvreg as integer       '' the id of the real register spilled??? KREGFREE = FREE
	sdoffset as integer     '' offset into the spilled registers for current stackframe
	spilbranch1 as integer  '' depends ctx.labelbranch2 for tracking spilled registers in second branch???
end type

type ASM64_CONTEXT
	'' current section to write to
	section      as integer
	asm_section_name as string  '' last assembler directive in this module
	head_txt     as string
	body_txt     as string
	foot_txt     as string
	prolog_txt   as string
	proc_txt     as string
	proc_used    as integer  '' valid prefix after peephole rewrites
	epilog_txt   as string
	profile_str  as string
	profile_dat  as string
	currproc     as FBSYMBOL ptr
	error_setter_label as string
	argcptmax    as integer
	arginteg     as integer
	argfloat     as integer
	ofs          as longint
	''stack necessary for each procedure,stkmax if structure passed byval
	''stkspil value stack at beginning of procedures to check no overflow for spilling
	''stkcopy stack pointer when copying byval parameter
	stk          as longint
	stkmax       as longint
	stkspil      as longint
	stkcopy      as longint
	usedreg      as integer
	''to save register and virtuel register to be used with jmp reg after a cmp where reg is unmarked
	''happens when -exx is set   check pointer not null --> cmp r11,0 / je LT_0001 / jmp [r11]
	jmpreg       as integer
	jmpvreg      as integer
	jmppass      as integer
	'ctors        as string  ''kept here if to be added
	'dtors        as string
	ctorcount    as integer
	dtorcount    as integer
	roundfloat   as boolean ''rounding float can use different ways
	''preparing arguments (hdocall)
	proccalling  as Boolean
	''for spilling registers
	spillvregs   as TFLIST  '' ASM64_SPILLVREG
	vreg_count   as integer    '' required because TFLIST doesn't count allocated items
	''to handle iif case
	labelbranch2 as FBSYMBOL ptr
	labeljump    as FBSYMBOL ptr
	''for variadic parameters
	variadic     as boolean
	''target linux or win32
	target       as FB_COMPTARGET
	systemv      as boolean   ' linux / BSD
	''handling of vreg after a call
	opereg    as integer
	opepass   as integer
	maxstack  as integer
	''profiling
	profprcnb as integer
end type

type DBGCTX
	typecnt   as uinteger
	lnum      as integer
	prevfilename as string
	linefilename as string
	proc      as FBSYMBOL ptr
	strnb     as integer
	strmax    as integer
	stabnb    as integer
	stabmax   as integer
	offst     as longint
end type

union ustab
	full as longint
	type
		offst as long
		cod as short
		desc as short
	end type
end union

''for strings used in debugging data to avoid duplicate
type tdbgstr
	offst as longint
	txt   as string
end type
type tdbgstab
	stab  as longint
	value as string
end type
''=================== declares ==============================================
declare sub _emitdbg(byval op as integer,byval proc as FBSYMBOL ptr,byval lnum as Integer,ByVal filename as zstring Ptr = 0)
declare sub check_optim(byref code as string)
declare sub _emitconvert( byval v1 as IRVREG ptr, byval v2 as IRVREG ptr )
declare function hgetdatatype_asm64 (byval sym as FBSYMBOL ptr,byval requesteddimtbelements as integer = 0) as string
declare sub hwriteasm64( byref ln as string,byval opt as integer=KDOALL)
declare sub _emitvarinipad( byval bytes as longint, byval fillchar as integer )
declare sub _emitvariniwstr(byval varlength as longint,byval literal as wstring ptr,byval litlength as longint)
declare sub _emitlabelnf(byval label as FBSYMBOL Ptr)
declare sub _emitMacro( byval op as integer,byval v1 as IRVREG ptr, byval v2 as IRVREG ptr, byval vr as IRVREG ptr )
declare sub save_call(byref func as string,byval vr as IRVREG ptr,byval vrreg as integer)
declare function hGetMagicStructNumber( byval sym as FBSYMBOL ptr ) as integer
declare function hIsNativeElfTlsSymbol( byval sym as FBSYMBOL ptr ) as integer
declare function hNativeElfTlsOperand( byval sym as FBSYMBOL ptr, byval ofs as longint ) as string
declare sub hLoadNativeElfTlsAddress( byval sym as FBSYMBOL ptr, byval regname as const zstring ptr, byval ofs as longint )
declare function hOffsetMemoryOperand( byval operand as string, byval byte_offset as integer ) as string
declare sub dbg_addstab(byref txt as string="",byval cod as ubyte,byval desc as short=0,byref value as string="0")
''===================== globals ===========================================
dim shared as DBGCTX        ctxdbg
dim shared as integer          reghandle(0 to KREGUPPER+2)

type ASM64_REGROOM
	status as ASM64_REGROOM_STATUS
	vreg as ASM64_SAVEDREG ptr   '' pointer to the spilled vreg
	savvreg as INTEGER           '' save vreg for KROOMMARKED case
end type

dim shared as ASM64_REGROOM regroom(0 to KREGUPPER+2)
dim shared as ASM64_CONTEXT ctx
redim shared as tdbgstr  dbgstr()
redim shared as tdbgstab dbgstab()

const DBG_STRING_TABLE_GROWTH = 1.3
const DBG_STAB_TABLE_GROWTH = 1.5
const DBG_TABLE_INITIAL_CAPACITY = 1000

'' same order as FB_DATATYPE
'' Mapping dtype => stabs type tag (t*) as declared in the strings in the stabsTb()
dim shared remapTB(0 to FB_DATATYPES-1) as integer = _
{ _
7, _                                    '' void
16, _                                   '' boolean
2, _                                   '' byte
3, _                                   '' ubyte
4, _                                   '' char
5, _                                   '' short
6, _                                   '' ushort
18, _                                   '' wchar
9, _                                   '' int
10, _                                  '' uint
9, _                                   '' enum
1, _                                   '' long
8, _                                   '' ulong
9, _                                   '' longint
10, _                                   '' ulongint
 0, _                                   '' integer128
 0, _                                   '' uinteger128
11, _                                   '' single
12, _                                   '' double
13, _                                   '' string
14, _                                   '' fix-len string
17  _                                   '' va_list
}

dim shared stabsTb(0 to ...) as const zstring ptr = _
{ _
@"integer:t1=-1", _
@"void:t7=-11", _
@"byte:t2=-6", _
@"ubyte:t3=-5", _
@"char:t4=-2", _
@"short:t5=-3", _
@"ushort:t6=-7", _
@"uinteger:t8=-8", _
@"longint:t9=-31", _
@"ulongint:t10=-32", _
@"single:t11=-12", _
@"double:t12=-13", _
@"string:t13=s12data:*2,0,64;len:1,64,64;size:1,128,64;;", _
@"fixstr:t14=-2", _
@"pchar:t15=*4;", _  '' used for the data ptr in the string:t13 declaration only
@"boolean:t16=@s8;-16", _
@"va_list:t17=-11", _
@"wchar:t18=-30" _
}

dim shared as const zstring ptr regstrq(0 to 17)=>{@"rax",@"rbx",@"rcx",@"rdx",@"rsi",@"rdi",@"rbp",@"rsp",@"r8",@"r9",@"r10",@"r11",@"r12",@"r13",@"r14",@"r15",@"rip",@"* X_Q"}
dim shared as const zstring ptr regstrd(0 to 17)={@"eax",@"ebx",@"ecx",@"edx",@"esi",@"edi",@"ebp",@"esp",@"r8d",@"r9d",@"r10d",@"r11d",@"r12d",@"r13d",@"r14d",@"r15d",@"",@"* X_D"}
dim shared as const zstring ptr regstrw(0 to 17)={@"ax",@"bx",@"cx",@"dx",@"si",@"di",@"bp",@"sp",@"r8w",@"r9w",@"r10w",@"r11w",@"r12w",@"r13w",@"r14w",@"r15w",@"",@"* X_W"}
dim shared as const zstring ptr regstrb(0 to 17)={@"al",@"bl",@"cl",@"dl",@"sil",@"dil",@"bpl",@"spl",@"r8b",@"r9b",@"r10b",@"r11b",@"r12b",@"r13b",@"r14b",@"r15b",@"",@"* X_B"}

''priority order (can easily be changed)
dim shared as const byte reg_prio(0 to ...)={KREG_R11,KREG_R10,KREG_R8,KREG_R9,KREG_RDX,KREG_RCX,KREG_R12,KREG_R13,KREG_R14,KREG_R15,KREG_RBX,KREG_RDI,KREG_RSI}
''registers used for parameters + R10/R11 for saving
dim shared as integer listreg(any)
'' ================== for optimization =========================================================
''see comment in reg_freeable about use of *<var ptr> for comparing string

'' The peephole optimizer compares each instruction with the immediately
'' preceding candidate. This state is reset at every procedure boundary.
dim shared as string prevpart1, prevpart2, previnstruc
dim shared as integer prevwpos, flag

'' Rewriting the previous instruction must not copy the entire procedure
'' or edit the runtime's STRING descriptor. Reuse the discarded suffix on
'' the next write, growing the buffer only for bytes beyond its old end.
private sub hOptimRewind( )
	if( (prevwpos < 1) orelse (prevwpos - 1 > ctx.proc_used) ) then
		errReportEx( FB_ERRMSG_INTERNAL, "invalid GAS64 instruction position" )
		exit sub
	end if
	ctx.proc_used = prevwpos - 1
end sub

private sub hAppendProcLine( byref ln as string )
	dim as integer unused = len( ctx.proc_txt ) - ctx.proc_used
	if( unused > 0 ) then
		mid( ctx.proc_txt, ctx.proc_used + 1 ) = ln
		if( len( ln ) > unused ) then
			ctx.proc_txt += mid( ln, unused + 1 )
		end if
	else
		ctx.proc_txt += ln
	end if
	ctx.proc_used += len( ln )
end sub

private sub hOptimResetState( )
	prevpart1 = ""
	prevpart2 = ""
	previnstruc = ""
	flag = KUSE_MOV
end sub

private function hOptimParseBinaryInstruction _
	( _
		byref code as string, _
		byref instruc as string, _
		byref part1 as string, _
		byref part2 as string, _
		byref writepos as integer _
	) as integer

	writepos = ctx.proc_used + 1
	dim as integer space_pos = instr( code, " " )
	dim as integer comma_pos = instr( code, "," )
	if( (space_pos = 0) orelse (comma_pos = 0) orelse _
	    (comma_pos <= space_pos) ) then
		return FALSE
	end if

	instruc = left( code, space_pos - 1 )
	part1 = trim( mid( code, space_pos + 1, comma_pos - space_pos - 1 ) )

	dim as integer end_pos = instr( code, "#" )
	if( end_pos = 0 ) then
		end_pos = len( code )
	else
		end_pos -= 2
	end if
	part2 = trim( mid( code, comma_pos + 1, end_pos - comma_pos ) )

	return TRUE
end function

private sub hOptimDiscardPrevious( )
#ifdef __GAS64_DEBUG__
	mid( ctx.proc_txt, prevwpos ) = "#09"
#else
	hOptimRewind( )
#endif
end sub

private sub hOptimHandlePendingJump _
	( _
		byref code as string _
	)

	const THREE_LETTER_MNEMONIC_LENGTH = 3

	if( instr( code, prevpart1 + ":" ) ) then
		'' A jump to the immediately following label is redundant.
		hOptimDiscardPrevious( )
	elseif( left( code, THREE_LETTER_MNEMONIC_LENGTH ) = "jmp" ) then
		'' Only the last of two adjacent unconditional jumps is reachable.
#ifdef __GAS64_DEBUG__
		code = "#09" + code
#else
		code = ""
#endif
	end if

	hOptimResetState( )
end sub

private sub hOptimRememberLea( byref code as string )
	dim as string instruc, part1, part2
	dim as integer writepos = any

	if( hOptimParseBinaryInstruction( code, instruc, part1, part2, _
	                                  writepos ) = FALSE ) then
		hOptimResetState( )
		exit sub
	end if

	if( instr( code, "   add " ) ) then
		'' STORE can emit an associated ADD on the same line. That pair is
		'' not a standalone LEA candidate for the following instruction.
		prevpart1 = ""
		prevpart2 = ""
		exit sub
	end if

	flag = KUSE_LEA
	prevpart1 = part1
	prevpart2 = part2
	prevwpos = writepos
end sub

private sub hOptimRememberJump _
	( _
		byref code as string _
	)

	dim as integer space_pos = instr( code, " " )
	if( space_pos = 0 ) then
		hOptimResetState( )
		exit sub
	end if

	dim as string operand = trim( mid( code, space_pos + 1 ) )
	dim as integer writepos = ctx.proc_used + 1

	if( operand = prevpart1 ) then
		'' Forward a jump through the source of the preceding MOV.
#ifdef __GAS64_DEBUG__
		mid( ctx.proc_txt, prevwpos ) = "#10"
		code = "#10" + code + newline + "   jmp " + prevpart2 + " #10"
#else
		hOptimRewind( )
		code = "jmp " + prevpart2
#endif
		hOptimResetState( )
	else
		prevpart1 = operand
		flag = KUSE_JMP
		prevwpos = writepos
	end if
end sub

private sub hOptimHandleCompare _
	( _
		byref code as string _
	)

	dim as string part1, part2, instruc
	dim as integer writepos = any
	if( hOptimParseBinaryInstruction( code, instruc, part1, part2, writepos ) = FALSE ) then
		hOptimResetState( )
		exit sub
	end if
	if len(prevpart1) then
		if flag<>KUSE_LEA then
			''mov r11, rax
			''cmp r11,xx    --> cmp rax, xx
			''or
			''mov r11, xx[rbp]
			''cmp r10, r11  --> cmp r10, xx[rbp]
			if part1[0]=asc("r") then
				if part1=prevpart1 and prevpart2[0]=asc("r") then

					if prevpart2="rax" and ctx.jmpreg<>KREG_RAX then
						asm_info(" Rax assigned to ctx.jmpreg instead "+*regstrq(ctx.jmpreg))
						ctx.jmpreg=KREG_RAX
					end if

					if part1[0]=asc("r") and part2="0" then
						''cmp reg, 0 --> test reg, reg
						#ifdef __GAS64_DEBUG__
							mid(ctx.proc_txt,prevwpos)="#17"
							code="#17"+code+newline+"   "+"test "+prevpart2+", "+prevpart2+" #17"
						#else
							hOptimRewind( )
							code="test "+prevpart2+", "+prevpart2
						#endif
					else
						#ifdef __GAS64_DEBUG__
							mid(ctx.proc_txt,prevwpos)="#13"
							code="#13"+code+newline+"   "+"cmp "+prevpart2+", "+part2+" #13"
						#else
							hOptimRewind( )
							code="cmp "+prevpart2+", "+part2
						#endif
					End If
				elseif( (part2 = prevpart1) andalso (instr( prevpart2, "[" ) > 0) ) then
					#ifdef __GAS64_DEBUG__
						mid(ctx.proc_txt,prevwpos)="#14"
						code="#14"+code+newline+"   "+"cmp "+part1+", "+prevpart2+" #14"
					#else
						hOptimRewind( )
						code="cmp "+part1+", "+prevpart2
					#endif
				else
					if part1[0]=asc("r") and part2="0" then
						#ifdef __GAS64_DEBUG__
							code="test "+part1+", "+part1+" #18"
						#else
							code="test "+part1+", "+part1
						#endif
						hOptimResetState( )
					End If
				end if
			end if
		end if
		hOptimResetState( )
	else
		''cmp reg, 0 --> test reg, reg
		if part1[0]=asc("r") and part2="0" then
			#ifdef __GAS64_DEBUG__
				code="test "+part1+", "+part1+" #18"
			#else
				code="test "+part1+", "+part1
			#endif
			hOptimResetState( )
		end if
	end if
	exit sub
end sub

private sub hOptimHandleScalarArithmetic _
	( _
		byref code as string _
	)

	dim as long opcode
	if( len( code ) < sizeof( opcode ) ) then
		hOptimResetState( )
		exit sub
	end if
	'' A host need not support unaligned loads from the instruction text.
	memcpy( @opcode, strptr( code ), sizeof( opcode ) )
	select case opcode
	case cvl("adds"), cvl("subs"), cvl("muls"), cvl("divs")
		dim as string instruc, part1, part2
		dim as integer writepos = any
		if( hOptimParseBinaryInstruction( code, instruc, part1, part2, _
		                                  writepos ) ) then
			if( (prevpart1 = part2) andalso instr( prevpart2, "[r" ) ) then
#ifdef __GAS64_DEBUG__
				mid( ctx.proc_txt, prevwpos ) = "#15"
				code = "#15" + code + newline + "   " + instruc + " " + _
				       part1 + ", " + prevpart2 + " #15"
#else
				hOptimRewind( )
				code = instruc + " " + part1 + ", " + prevpart2
#endif
			end if
		end if
	end select

	hOptimResetState( )
end sub

private sub hOptimHandlePreviousLea _
	( _
		byref code as string, _
		byref part1 as string, _
		byref part2 as string, _
		byref instruc as string, _
		byref writepos as integer _
	)

	dim as string newcode
	if instr(part1,"["+prevpart1+"]") then
		''check register or immediate
		dim as integer lastchar = asc( part2, len( part2 ) )
		if( (part2[0] = asc("r")) orelse (part2[0] = asc("e")) orelse _
		    ((lastchar >= CHAR_0) andalso (lastchar <= CHAR_9)) ) then
			'' Fold the store into the LEA address. In 8[reg] the 8
			'' belongs inside the address expression, after any existing
			'' displacement. Prefixing a symbol with it produces 8name[rip].
			var bracket = instr( part1, "[" )
			var qualifier = instrrev( part1, " ", bracket )
			var displacement = mid( part1, qualifier + 1, bracket - qualifier - 1 )
			dim as string address = prevpart2
			if( len( displacement ) > 0 ) then
				if( right( address, 1 ) <> "]" ) then
					hOptimResetState( )
					exit sub
				end if
				if( (displacement[0] <> asc("-")) andalso (displacement[0] <> asc("+")) ) then
					displacement = "+" + displacement
				end if
				address = left( address, len( address ) - 1 ) + displacement + "]"
			end if
			prevpart1 = left( part1, qualifier ) + address
			newcode = instruc + " " + prevpart1 + ", " + part2
			#ifdef __GAS64_DEBUG__
				'' The #04 annotation shifts the generated instruction's source
				'' position by the debug marker and indentation adjustment.
				mid(ctx.proc_txt,prevwpos)="#04"
				writepos=ctx.proc_used+len(code)+GAS64_DEBUG_WRITEPOS_ADJUSTMENT
				code="#04"+code+newline+"   "+newcode+" #04"
			#else
				hOptimRewind( )
				code=newcode
			#EndIf
			prevpart2=part2
			flag=KUSE_MOV
			prevwpos=writepos
			exit sub
		end if
	else
		if part2=prevpart1 and part1[0]=asc("r") then
			'#05lea r11, -104[rbp]
			'#05mov rcx, r11
			'lea rcx, -104[rbp] #05
			newcode="lea "+part1+", "+prevpart2
			#ifdef __GAS64_DEBUG__
				mid(ctx.proc_txt,prevwpos)="#05"
				'writepos=ctx.proc_used+len(code)+9
				code="#05"+code+newline+"   "+newcode+" #05"
			#else
				hOptimRewind( )
				code=newcode
			#endif
		else
			if part1[0]=asc("r") andalso part2="["+prevpart1+"]" then
				''OPTIMIZATION 7 (lea)
				newcode=instruc+" "+part1+", "+prevpart2
				#ifdef __GAS64_DEBUG__
					mid(ctx.proc_txt,prevwpos)="#07"
					code="#07"+code+newline+"   "+newcode+" #07"
				#else
					hOptimRewind( )
					code=newcode
				#endif
			else
				prevpart1=part1
				prevpart2=part2
				previnstruc=instruc
				prevwpos=writepos ''A VERIFIER SI VALEUR CORRECTE
				flag=KUSE_MOV
				exit sub
			end if
		end if
	end if
	prevpart1="":prevpart2=""
	flag=KUSE_MOV
	exit sub
end sub

private sub hOptimRewriteFromGeneralReg _
	( _
		byref code as string, _
		byref part1 as string, _
		byref part2 as string, _
		byref instruc as string, _
		byref writepos as integer _
	)
			if instr(prevpart1,"[")<>0 then
				''OPTIMIZATION 2-1   with [] so keep the line
				if part1[0]=asc("x") then
					if instruc="movss" then
						previnstruc="movd"
					else
						previnstruc="movq"
					end if
				end if
			else
				''OPTIMIZATION 2-2   without []
				#ifdef __GAS64_DEBUG__
					mid(ctx.proc_txt,prevwpos)="#02"
				#else
					hOptimRewind( )
					writepos=prevwpos
				#endif
				if( (instruc = "movq") orelse (instruc = "movd") orelse (instruc = "movsx") ) then
					previnstruc=instruc
				end if
			end if
			#ifdef __GAS64_DEBUG__
				writepos=ctx.proc_used+len(code)+GAS64_DEBUG_WRITEPOS_ADJUSTMENT
				code="#02"+code+newline+"   "+previnstruc+" "+part1+", "+prevpart2+" #02"
			#else
				'writepos=ctx.proc_used+len(code)+3
				code=previnstruc+" "+part1+", "+prevpart2
			#endif
			part2=prevpart2
		''xmm register ?
end sub

private sub hOptimRewriteFromXmm _
	( _
		byref code as string, _
		byref part1 as string, _
		byref part2 as string, _
		byref instruc as string, _
		byref writepos as integer _
	)
			if instr(prevpart1,"[")<>0 then
				''OPTIMIZATION 3-1
				if part1[0]=asc("x") then
					'' MOVD has no XMM-to-XMM form. Keep the scalar width in
					'' the replacement opcode: OPTIMIZATION 3-2 uses MOVQ to
					'' retain all 64 bits when another copy follows this one.
					if previnstruc="movss" orelse previnstruc="movd" then
						instruc="movss"
					else
						instruc="movq"
					end if
				elseif previnstruc="movss" orelse part1[0]=asc("e") orelse asc(part1,len(part1))=asc("d") then
					instruc="movd"
				else
					instruc="movq"
				end if
			else
				''OPTIMIZATION 3-2
				#ifdef __GAS64_DEBUG__
					mid(ctx.proc_txt,prevwpos)="#03"
				#else
					hOptimRewind( )
					writepos=prevwpos
				#endif
				if previnstruc="movq" then
					if instr(part2,"[") then
						instruc="movsd"
					else
						instruc="movq"
					end if
				elseif part1[0]=asc("r") or part1[0]=asc("e") then
					instruc="movd"
				else
					instruc="movss"
				end if
			end if
			#ifdef __GAS64_DEBUG__
				writepos=ctx.proc_used+len(code)+GAS64_DEBUG_WRITEPOS_ADJUSTMENT
				code="#03"+code+newline+"   "+instruc+" "+part1+", "+prevpart2+" #03"
			#else
				code=instruc+" "+part1+", "+prevpart2
			#endif
			part2=prevpart2
end sub

private sub hOptimRewriteMoveChain _
	( _
		byref code as string, _
		byref part1 as string, _
		byref part2 as string, _
		byref instruc as string, _
		byref writepos as integer _
	)

	if part2=prevpart1 then
		if part1=prevpart2 then
			if instr(part2,"[")<>0 andalso (asc(part1,len(part1))=asc("d") orelse part1[0]=asc("e")) then
				''to avoid issue if after 64bit register is used with xmm
				#ifdef __GAS64_DEBUG__
					writepos=ctx.proc_used+len(code)+GAS64_DEBUG_WRITEPOS_ADJUSTMENT
					code="#01"+code+newline+"   "+"and "+part1+", 0xFFFFFFFF"
				#else
					writepos=ctx.proc_used+len(code)+GAS64_REWRITE_WRITEPOS_ADJUSTMENT
					code="and "+part1+", 0xFFFFFFFF"
				#endif
			else
				#ifdef __GAS64_DEBUG__ ''otherwise no output code
					code="#01 "+code
				#else
					code=""
				#endif
			End If
		else
			''direct simple register ?
			if prevpart2[0]=asc("r") andalso asc(part1,len(part1))<>asc("d") andalso part1[0]<>asc("e") then
				hOptimRewriteFromGeneralReg( code, part1, part2, _
				                             instruc, writepos )
			elseif prevpart2[0]=asc("x") then
				hOptimRewriteFromXmm( code, part1, part2, instruc, _
				                      writepos )
			elseif ( part1[0]=asc("r") orelse part1[0]=asc("e") ) andalso prevpart1=part2 andalso instr(prevpart1,"[")=0 then
				''OPTIMIZATION 6
				if prevpart2[0]<>asc("x") then
					previnstruc="mov"
				End If
				#ifdef __GAS64_DEBUG__
					mid(ctx.proc_txt,prevwpos)="#06"
					writepos=ctx.proc_used+len(code)+GAS64_DEBUG_WRITEPOS_ADJUSTMENT
					code="#06"+code+newline+"   "+previnstruc+" "+part1+", "+prevpart2+" #06"
				#else
					hOptimRewind( )
					writepos=prevwpos
					code=previnstruc+" "+part1+", "+prevpart2
				#endif
				part2=prevpart2
			elseif ( prevpart2[0]=asc("r") orelse prevpart2[0]=asc("e") ) andalso prevpart1=part2 then 'and instr(part1,"[")=0
				''OPTIMIZATION 16
				if instr(prevpart1,"[")=0 then
					#ifdef __GAS64_DEBUG__
						mid(ctx.proc_txt,prevwpos)="#16"
						writepos=ctx.proc_used+len(code)+GAS64_DEBUG_WRITEPOS_ADJUSTMENT
					#else
						hOptimRewind( )
						writepos=prevwpos
					#endif
				end if
				if part1[0]=asc("x") then
					if prevpart2[0]=asc("e") then '32bit -->xmmN
						instruc="movd"
					else
						instruc="movq"
					EndIf
				End If

				if part1[0]=asc("e") orelse asc(part1,len(part1))=asc("d") then
					''dest 32bit register
					if prevpart2[0]<>asc("e") andalso asc(prevpart2,len(prevpart2))<>asc("d") then
						''source 64bit (else keep prevpart2 as it)
						if asc(prevpart2,len(prevpart2))>=asc("a") then
							''rax to rdi --> eax to edi
							prevpart2="e"+right(prevpart2,2)
						else
							''r8 to R15 --> r8d to r15d
							prevpart2=prevpart2+"d"
						end if
					end if
				End If

				#ifdef __GAS64_DEBUG__
					code="#16"+code+newline+"   "+instruc+" "+part1+", "+prevpart2+" #16"
				#else
					code=instruc+" "+part1+", "+prevpart2
				#endif
				part2=prevpart2

			elseif prevpart2[0]>=asc("0") andalso prevpart2[0]<=asc("9") andalso instr(prevpart1,"[") andalso part1[0]<>asc("x") then
				''mov -40[rbp], 89
				''mov r11, -40[rbp] --> mov r11, 89 (no memory access) and if value is zero changed by xor r11, r11
				#ifdef __GAS64_DEBUG__
					writepos=ctx.proc_used+len(code)+GAS64_DEBUG_WRITEPOS_ADJUSTMENT
				#else
					''nothing to do
				#endif
				if prevpart2[0]=asc("0") and len(prevpart2)=1 then
					#ifdef __GAS64_DEBUG__
						code="#20"+code+newline+"   "+"xor "+part1+", "+part1+" #20"
					#else
						code="xor "+part1+", "+part1
					#endif
				else
					#ifdef __GAS64_DEBUG__
						code="#19"+code+newline+"   "+instruc+" "+part1+", "+prevpart2+" #19"
					#else
						code=instruc+" "+part1+", "+prevpart2
					#endif
					part2=prevpart2
				end if
			end if
		end if
	end if

end sub

'' Peephole patterns share ordering and look-behind state in this one pass.
''
private sub check_optim(byref code as string)

	dim as string part1, part2, instruc
	dim as integer writepos = any
	const THREE_LETTER_MNEMONIC_LENGTH = 3

	if len(code)=0 then
		hOptimResetState( )
		exit sub
	end if

	if flag=KUSE_JMP then
		hOptimHandlePendingJump( code )
		exit sub
	end if

	if( left( code, THREE_LETTER_MNEMONIC_LENGTH ) = "mov" ) then
		if( hOptimParseBinaryInstruction( code, instruc, part1, part2, _
		                                  writepos ) = FALSE ) then
			hOptimResetState( )
			exit sub
		end if
		''cancel mov regx, regx
		if part1=part2 then
			#ifdef __GAS64_DEBUG__
				code="#00"+code
			#else
				code=""
			#endif
			hOptimResetState( )
			exit sub
		end if
	elseif( left( code, len( "lea " ) ) = "lea " ) then
		hOptimRememberLea( code )
		exit sub
	elseif( left( code, len( "jmp " ) ) = "jmp " ) then
		hOptimRememberJump( code )
		exit sub
	elseif( left( code, len( "cmp " ) ) = "cmp " ) then
		hOptimHandleCompare( code )
		exit sub
	else
		hOptimHandleScalarArithmetic( code )
		exit sub
	end if
	''for now limited to mov if in use exclude if dest not a register
	if instruc="movsxd" then hOptimResetState( ) :exit sub
	if instruc="movsx"  then hOptimResetState( ) :exit sub
	if instruc="movzx"  then hOptimResetState( ) :exit sub

	if flag=KUSE_LEA then
		hOptimHandlePreviousLea( code, part1, part2, instruc, _
		                         writepos )
		exit sub
	end if
	hOptimRewriteMoveChain( code, part1, part2, instruc, _
	                        writepos )
	prevpart1=part1
	prevpart2=part2
	previnstruc=instruc
	prevwpos=writepos
end sub

#macro search(schar)
	ichar=0
	while 1
		if schptrb[ichar] = 0 then
			ichar=-1
			exit while
		end if
		if schptrb[ichar] = schar then
			exit while
		End If
		ichar+=1
	wend
#EndMacro

#define KMOV 1
#define KLEA 2
#define KCMP 3
#define KDIV 4
#define KADD 5
#define KCALL 6
#define KPUSH 7
#define KJMP 8

const SHORT_OPCODE_LENGTH = 3
const STANDARD_OPCODE_LENGTH = 4
const LONG_OPCODE_LENGTH = 5
const CV_OPCODE_LENGTH = 8
const CV_OPCODE_WITH_SPACE_LENGTH = CV_OPCODE_LENGTH + 1
const MOV_OPCODE_LENGTH = SHORT_OPCODE_LENGTH
const NOOPTIM_SUFFIX_LENGTH = len("#NO")

private function hFindAsmChar _
	( _
		byval text as const ubyte ptr, _
		byval wanted as ubyte _
	) as integer

	if( text = NULL ) then return KNOTFOUND
	dim as integer offset = 0
	while( text[offset] <> 0 )
		if( text[offset] = wanted ) then
			return offset
		end if
		'' Each call decodes one operand. A bracket or scale in the source
		'' operand must not be mistaken for part of the destination.
		if( text[offset] = asc(",") ) then exit while
		offset += 1
	wend

	return KNOTFOUND
end function

'' The stack, frame and instruction pointers and the XMM registers
'' never own an allocatable integer slot. Report them like an immediate.
private function hDecodeLongRegister( byval second as ubyte, byval third as ubyte ) as integer
	'' Only general registers have a tracked lifetime. Check the whole
	'' name here so that rsp, rbp, rip and truncated names stay unknown.
	select case third
	case asc("x")
		select case second
		case asc("a")
			return KREG_RAX
		case asc("b")
			return KREG_RBX
		case asc("c")
			return KREG_RCX
		case asc("d")
			return KREG_RDX
		end select
	case asc("i")
		select case second
		case asc("d")
			return KREG_RDI
		case asc("s")
			return KREG_RSI
		end select
	end select
	return KNOTFOUND
end function

private function hDecodeRRegister( byval second as ubyte, byval third as ubyte ) as integer
	select case second
	case asc("8")
		return KREG_R8
	case asc("9")
		return KREG_R9
	case asc("1")
		select case third
		case asc("0")
			return KREG_R10
		case asc("1")
			return KREG_R11
		case asc("2")
			return KREG_R12
		case asc("3")
			return KREG_R13
		case asc("4")
			return KREG_R14
		case asc("5")
			return KREG_R15
		end select
	case else
		return hDecodeLongRegister( second, third )
	end select

	return KNOTFOUND
end function

private function hDecodeShortRegister( byval first as ubyte, byval second as ubyte ) as integer
	select case second
	case asc("x"), asc("l")
		select case first
		case asc("a")
			return KREG_RAX
		case asc("b")
			return KREG_RBX
		case asc("c")
			return KREG_RCX
		case asc("d")
			return KREG_RDX
		end select
	case asc("i")
		select case first
		case asc("d")
			return KREG_RDI
		case asc("s")
			return KREG_RSI
		end select
	end select

	return KNOTFOUND
end function

private function hDecodeAsmRegister( byval text as ubyte ptr ) as integer
	if( text = NULL ) then return KNOTFOUND
	'' Only read a third byte after proving that the two-byte prefix
	'' lies before the terminating zero.
	if( (text[0] = 0) orelse (text[1] = 0) ) then return KNOTFOUND
	select case text[0]
	case asc("r")
		return hDecodeRRegister( text[1], text[2] )
	case asc("e")
		return hDecodeLongRegister( text[1], text[2] )
	case asc("x")
		return KNOTFOUND
	case else
		return hDecodeShortRegister( text[0], text[1] )
	end select
end function

private function hClassifyRegisterInstruction _
	( _
		byref instruction as const string, _
		byref instruc as integer, _
		byref linstruc as integer _
	) as integer

	'' Match the opcode without allocating substrings. The host may
	'' require aligned loads, even though the target is x86-64.
	if( len(instruction) < STANDARD_OPCODE_LENGTH ) then return FALSE
	dim as const ubyte ptr text = strptr(instruction)
	if( text = NULL ) then return FALSE
	dim as long opcode
	dim as short prefix
	memcpy(@opcode, text, sizeof(opcode))
	memcpy(@prefix, text, sizeof(prefix))

	instruc = KMOV
	linstruc = STANDARD_OPCODE_LENGTH

	if( prefix = cvshort("mo") ) then
		linstruc = instr( MOV_OPCODE_LENGTH + 1, instruction, " " )
		if( linstruc = 0 ) then return FALSE
		return TRUE
	elseif( prefix = cvshort("cv") ) then
		if( len(instruction) <= CV_OPCODE_LENGTH ) then return FALSE
		if( text[CV_OPCODE_LENGTH] = asc(" ") ) then
			linstruc = CV_OPCODE_WITH_SPACE_LENGTH
		else
			linstruc = CV_OPCODE_LENGTH
		end if
		return TRUE
	end if

	select case opcode
	case cvl("lea ")
		instruc = KLEA
	case cvl("cmp ")
		instruc = KCMP
	case cvl("jmp ")
		instruc = KJMP
	case cvl("ucom")
		'' The first operand is an XMM register. The second can use
		'' a general register to address the value being compared.
		linstruc = len("ucomiss ")
		if( len(instruction) <= linstruc ) then return FALSE
		memcpy( @opcode, text + len("ucom"), sizeof(opcode) )
		if( (opcode <> cvl("iss ")) andalso (opcode <> cvl("isd ")) ) then return FALSE
	case cvl("inc "), cvl("dec "), cvl("not "), cvl("neg ")
		'' A register destination remains live, while an address register
		'' used through memory can be released after this instruction.
		if( hFindAsmChar( text, asc("[") ) = KNOTFOUND ) then
			return FALSE
		end if
	case cvl("add ")
		instruc = KADD
	case cvl("imul"), cvl("test"), cvl("adds"), cvl("subs"), cvl("muls"), cvl("divs")
		linstruc = LONG_OPCODE_LENGTH
	case cvl("idiv")
		instruc = KDIV
		linstruc = LONG_OPCODE_LENGTH
	case cvl("call")
		instruc = KCALL
		linstruc = LONG_OPCODE_LENGTH
	case cvl("push")
		instruc = KPUSH
		linstruc = LONG_OPCODE_LENGTH
	case cvl("sub "), cvl("div "), cvl("shl "), cvl("shr "), _
	     cvl("sar "), cvl("and "), cvl("xor ")
		return TRUE
	case else
		if( prefix <> cvshort("or") ) then return FALSE
		linstruc = SHORT_OPCODE_LENGTH
	end select

	return TRUE
end function

private sub hDecodeAsmOperand _
	( _
		byval text as ubyte ptr, _
		byref memory_reg as integer, _
		byref direct_reg as integer, _
		byref index_reg as integer _
	)

	if( text = NULL ) then exit sub
	'' Either operand can carry a base and a scaled index. The scanner
	'' stops at the comma so a source cannot be read as a destination.
	var bracket = hFindAsmChar( text, asc("[") )
	if( bracket = KNOTFOUND ) then
		direct_reg = hDecodeAsmRegister( text )
		exit sub
	end if

	var address = text + bracket + 1
	memory_reg = hDecodeAsmRegister( address )
	var plus = hFindAsmChar( address, asc("+") )
	if( plus <> KNOTFOUND ) then
		index_reg = hDecodeAsmRegister( address + plus + 1 )
	end if
end sub

'======================================================
'' Register liveness is decoded from the complete set of emitted instruction forms.
''
private sub reg_freeable(byref lineasm as string)

	dim as integer linstruc = any, instruc = any
	dim as integer regfound11 = KNOTFOUND
	dim as integer regfound12 = KNOTFOUND
	dim as integer regfound21 = KNOTFOUND
	dim as integer regfound22 = KNOTFOUND
	dim as integer regfound3 = KNOTFOUND

	if( hClassifyRegisterInstruction( lineasm, instruc, linstruc ) = FALSE ) then exit sub
	if( linstruc >= len(lineasm) ) then exit sub

	'' The instruction length includes the separating space, so operand
	'' decoding must begin after the mnemonic.
	dim as ubyte ptr first_operand = strptr( lineasm ) + linstruc
	if( first_operand = NULL ) then exit sub
	hDecodeAsmOperand( first_operand, regfound11, regfound12, regfound3 )

	'' Decode the second operand when the instruction has one.
	dim as integer comma_offset = hFindAsmChar( first_operand, asc(",") )
	if( comma_offset <> KNOTFOUND ) then
		var second_offset = comma_offset + 1
		if( first_operand[second_offset] = asc(" ") ) then second_offset += 1
		dim as ubyte ptr second_operand = first_operand + second_offset
		hDecodeAsmOperand( second_operand, regfound21, regfound22, regfound3 )
	end if

	'' A qualified memory operand can go unrecognized. KNOTFOUND must
	'' never become a register index or replace the saved comparison.
	if( regfound11 <> KNOTFOUND ) then
		reghandle(regfound11) = KREGFREE
	elseif( regfound12 <> KNOTFOUND ) then
		select case instruc
		case KCMP
			'' The following jump may need this register for a null check.
			ctx.jmpreg = regfound12
			ctx.jmpvreg = reghandle(regfound12)
			ctx.jmppass = 2
			reghandle(regfound12) = KREGFREE
		case KDIV
			reghandle(regfound12) = KREGFREE
		case KPUSH, KCALL, KJMP
			'' A label can start with a register name. Only consume
			'' a register when it is the whole operand.
			if( *cptr( zstring ptr, first_operand ) = *regstrq(regfound12) ) then
				reghandle(regfound12) = KREGFREE
			end if
		case else
			'' The multiply optimization doubles its operand with ADD.
			if( (regfound12 = regfound22) andalso (instruc <> KADD) ) then
				reghandle(regfound12) = KREGFREE
			end if
		end select
	end if

	if( regfound21 <> KNOTFOUND ) then
		if( regfound21 <> regfound12 ) then reghandle(regfound21) = KREGFREE
	elseif( (regfound22 <> KNOTFOUND) andalso (regfound22 <> regfound12) ) then
		reghandle(regfound22) = KREGFREE
	end if
	if( (regfound3 <> KNOTFOUND) andalso (regfound3 <> regfound12) ) then
		reghandle(regfound3) = KREGFREE
	end if

end sub
''============== end of optim ====================================================
'' The assembler needs a power of two for the alignment operand.
'' Stop at the ABI limit before the next doubling, even for large arrays.
private function hDataAlignment( byval requested as integer ) as integer
	dim as integer alignment = 1
	do while( (alignment < requested) andalso (alignment < GAS64_MAX_DATA_ALIGNMENT) )
		alignment shl= 1
	loop
	return alignment
end function

private sub asm_section(byref section as string)
	if ctx.asm_section_name<>section then
		asm_code(".section "+section)
		ctx.asm_section_name=section
	end if
end sub

private sub emitop3_op4(byref op as string)
	if right(op,NOOPTIM_SUFFIX_LENGTH)="#NO" then
		asm_code(op,KNOOPTIM)
	else
		asm_code(op)
	end if
end sub
sub dbg_filename(byref filename as string)
	if filename <> ctxdbg.prevfilename then
		dbg_addstab(filename,STAB_TYPE_SOL )
		ctxdbg.prevfilename = filename
	end if
end sub
private sub hwriteasm64( byref ln2 as string, byval opt as integer)
dim as string lname
dim as string ln=ln2
#ifdef __GAS64_DEBUG__
	if ln[0]=asc("#") then
		ln="           "+ln
	else
#endif
		if ctx.opereg then
			if ctx.opepass=1 then
				ctx.opepass=2
			else
				ctx.opereg=0
			end if
		end if

		if ctx.jmppass then
			ctx.jmppass-=1
			if ctx.jmppass=0 then
				ctx.jmpvreg=KREGFREE
			end if
		end if

		if( env.clopt.debuginfo = true ) then
			if ctxdbg.lnum<>-1 then
				dbg_filename(ctxdbg.linefilename)
				lname = *symbUniqueLabel( )
				dbg_addstab(,STAB_TYPE_SLINE ,ctxdbg.lnum,lname+"-"+*symbGetMangledName( ctxdbg.proc ))
				ctxdbg.lnum=-1
				asm_code(lname+":")
			end if
		end if

		if opt<>KNOFREE andalso opt<>KNOALL then
			if ln[0]>=asc("a") then ''skip '.' 'upper case' '_'
				reg_freeable(ln)
			end if
		End If
		if opt=KNOOPTIM orelse opt=KNOALL then
			''just reinit some variables
			check_optim("")
		else
			check_optim(ln)
		end if
#ifdef __GAS64_DEBUG__
		ln = "   " + ln
	end if
#endif
	''print ln ''used to display every line when compiler crashes....
	ln += NEWLINE

	'' Write it out to the current section
	select case as const( ctx.section )
		''body of procedure
		case SECTION_PROC
			hAppendProcLine( ln )
		case SECTION_PROLOG
			ctx.prolog_txt += ln
		case SECTION_EPILOG
			ctx.epilog_txt += ln
		case SECTION_HEAD
			ctx.head_txt += ln
		case SECTION_FOOT
			ctx.foot_txt += ln
		case SECTION_PROFILE_STRINGS
			ctx.profile_str += ln
		case SECTION_PROFILE_DATA
			ctx.profile_dat += ln
		case else
			''to avoid the lost of information if a section is not already selected
			ctx.head_txt += ln
	end select

end sub
private function hfloattohex_asm64(byval value as double,byval dtype as Integer,ByVal full as Byte=1) as string

	dim as string rawbytes = hFloatToHex( value, dtype )
	if( full ) then
		asm_info( "Float value = " + str( value ) )
		if( typeGet( dtype ) = FB_DATATYPE_DOUBLE ) then return ".quad " + rawbytes
		return ".long " + rawbytes
	end if
	return rawbytes
end function
''======================= for writing debug data ==========================================
private function dbg_addstr(byref strg as string,byval nosearch as integer =1) as integer
	dim as integer result

	if nosearch=0 then
		for istr as integer = 0 to ctxdbg.strnb
			if strg=dbgstr(istr).txt then
				return dbgstr(istr).offst
			end if
		next
	end if
	ctxdbg.strnb+=1
	if ctxdbg.strnb>ctxdbg.strmax then
		ctxdbg.strmax*=DBG_STRING_TABLE_GROWTH
		redim preserve dbgstr(0 to ctxdbg.strmax)
	end if
	result=ctxdbg.offst
	dbgstr(ctxdbg.strnb).txt=strg
	dbgstr(ctxdbg.strnb).offst=result
	ctxdbg.offst+=len(strg)+1
	return result
end function
private sub dbg_addstab(byref txt as string,byval cod as ubyte,byval desc as short,byref value as string)
	dim as longint offst
	dim as ustab stab
	if txt <>"" then
		if cod=STAB_TYPE_SO orelse cod=STAB_TYPE_SOL then ''could be duplicated
			offst=dbg_addstr(txt,0)
		else
			offst=dbg_addstr(txt)
		end if
	end if
	ctxdbg.stabnb+=1
	if ctxdbg.stabnb>ctxdbg.stabmax then
		ctxdbg.stabmax*=DBG_STAB_TABLE_GROWTH
		redim preserve dbgstab(0 to ctxdbg.stabmax)
	end if
	stab.offst=offst
	stab.cod=cod
	stab.desc=desc
	dbgstab(ctxdbg.stabnb).stab=stab.full
	dbgstab(ctxdbg.stabnb).value=value
end sub
private sub dbg_emitstr()
	if ctx.systemv then
		asm_section(".dbgstr,""a""")
	else
		asm_section(".dbgstr,""dr""")
	end if
	asm_code(".byte 0")
	for istr as integer = 0 to ctxdbg.strnb
		asm_code(".ascii """+hReplace( dbgstr(istr).txt, "\", $"\\" )+$"\0""")
	next
end sub
private sub dbg_emitstab()
	dim as ustab stab
	if ctx.systemv then
		'' These records contain native code addresses. The ELF loader must
		'' relocate them when a debug executable is linked as PIE, including
		'' OpenBSD's default links; the string-only section stays read-only.
		asm_section(".dbgdat,""aw""")
	else
		asm_section(".dbgdat,""dr""")
	end if

	for istab as integer = 0 to ctxdbg.stabnb
		stab.full=dbgstab(istab).stab
		asm_info("stabs="+str(stab.cod)+" "+str(stab.desc)+" "+str(stab.offst))
		asm_code(".quad 0x"+hex(dbgstab(istab).stab))
		asm_code(".quad "+dbgstab(istab).value)
	next
end sub
private sub edbgemitheader_asm64( byval filename as zstring ptr )
	dim as string lname

	ctxdbg.typecnt  = 1
	ctxdbg.strnb=-1
	ctxdbg.strmax=DBG_TABLE_INITIAL_CAPACITY
	redim dbgstr(0 to ctxdbg.strmax)
	ctxdbg.stabnb=-1
	ctxdbg.stabmax=DBG_TABLE_INITIAL_CAPACITY
	redim dbgstab(0 to ctxdbg.stabmax)
	ctxdbg.offst=1
	ctxdbg.lnum=-1

	'' emit source file name
	asm_code( ".file " + QUOTE + *hEscape( filename ) + QUOTE)
	lname = *symbUniqueLabel( )

	''Must always be the first stabs as skipped when loading debug data
	dbg_addstab ("DUMMY",0)

	''placeholder for information like compiler version, etc
	dbg_addstab (FB_SIGN,255)

	'' directory
	if( pathIsAbsolute( filename ) = FALSE ) then
		dbg_addstab (hCurDir( )+ FB_HOST_PATHDIV,STAB_TYPE_SO,,lname)
	end if

	'' file name
	dbg_addstab(*filename,STAB_TYPE_SO,,lname)
	asm_code(lname+":")

	'' (known) type definitions
	for i as integer = lbound( stabsTb ) to ubound( stabsTb )
		dim as string strg=*stabsTb(i) ''to be removed as useless ?
		dbg_addstab(strg,STAB_TYPE_LSYM)
		ctxdbg.typecnt += 1
	next

end sub
private sub edbgemitglobalvar_asm64 _
	( _
	byref sym as FBSYMBOL, _
	byval section as integer _
	)
	dim as integer t = any
	dim as string desc

	'' depends on section
	select case section
		case IR_SECTION_CONST
			t = STAB_TYPE_FUN
		case IR_SECTION_BSS
			t = STAB_TYPE_LCSYM
		case else
			assert( section = IR_SECTION_DATA )
			t = STAB_TYPE_STSYM
	end select

	desc = *symbGetDBGName( @sym )

	'' allocation type (static, global, etc)
	if( symbIsPublic( @sym ) or symbIsCommon( @sym ) ) then
		desc += ":G"
	elseif( symbIsStatic( @sym ) ) then
		desc += ":S"
	else
		desc += ":"
	end if

	'' data type
	desc += hGetDataType_asm64( @sym )
	dbg_addstab(desc,t,,*symbGetMangledName( @sym ))

end sub

private sub edbgemitlocalvar_asm64 _
	( _
	byref sym as FBSYMBOL, _
	byval isstatic as integer _
	)

	dim as integer t = any
	dim as string desc, value

	desc = *symbGetName( @sym )

	'' (no fake dynamic array symbols - the descriptor is emitted instead)
	assert( symbIsDynamic( @sym ) = FALSE )

	if( isstatic ) then
		'' never referenced?
		if( symbGetIsAccessed( @sym ) = FALSE ) then
			'' locals can't be public, don't check
			exit sub
		end if

		if( symbGetTypeIniTree( @sym ) ) then
			t = STAB_TYPE_STSYM
		else
			t = STAB_TYPE_LCSYM
		end if
		desc += ":V"

		value = *symbGetMangledName( @sym )
	else
		t = STAB_TYPE_LSYM
		desc += ":"
		value = str( symbGetOfs( @sym ) )
	end if

	'' data type
	desc += hGetDataType_asm64( @sym )
	dbg_addstab(desc,t,,value)

end sub
private sub edbgemitprocheader_asm64 _
	( _
	byref proc as FBSYMBOL _
	) static

	dim as string desc, procname
	static as string filename
	filename=env.inf.name

	#if defined( __FB_WIN32__ )
		filename=ucase(filename)
	#endif
	dbg_filename(filename)

	'' main?
	if( symbGetIsMainProc( @proc ) ) then
		'' main proc (the entry point)
		dbg_addstab(fbGetEntryPoint( ),STAB_TYPE_MAIN,1,*symbGetMangledName( @proc ))
		'' set the entry line
		''not usefull  ??  hEmitSTABD( STAB_TYPE_SLINE, 0, 1 )

		'' also correct the end and start lines
		proc.proc.ext->dbg.iniline = 1
		proc.proc.ext->dbg.endline = lexLineNum( )

		desc = fbGetEntryPoint( )
	else
		desc = *symbGetDBGName( @proc )
	end if

	''
	procname = *symbGetMangledName( @proc )
	ctxdbg.proc=@proc
	if( symbIsPublic( @proc ) ) then
		desc += ":F"
	else
		desc += ":f"
	end if

	desc += hGetDataType_asm64( @proc )
	dbg_addstab(desc,STAB_TYPE_FUN,proc.proc.ext->dbg.iniline,procname)
	dbg_addstab(,STAB_TYPE_SLINE,1)
end sub
private sub edbgemitprocarg_asm64( byref sym as FBSYMBOL )
	dim as string desc

	desc = *symbGetName( @sym ) + ":"

	if( symbIsParamVarByVal( @sym ) ) then
		desc += "p"
	else
		desc += "v"
	end if

	'' data type
	desc += hGetDataType_asm64( @sym )
	dbg_addstab(desc,STAB_TYPE_PSYM,,str( symbGetOfs( @sym )))

end sub
private function hdeclpointer_asm64 _
	( _
	byref dtype as integer _
	) as string static

	dim as DZSTRING desc

	DZstrZero( desc )
	do while( typeIsPtr( dtype ) )
		dtype = typeDeref( dtype )
		DZstrConcatAssign( desc, str( ctxdbg.typecnt ) + "=*" )
		ctxdbg.typecnt += 1
	loop

	if( desc.data <> NULL ) then
		function = *desc.data
	else
		function = ""
	end if
	DZstrAllocate( desc, 0 )

end function
private sub hdecludt_asm64 _
	( _
	byref sym as FBSYMBOL, _
	byval dimtbelements as integer _
	)

	dim as FBSYMBOL ptr fld = any
	dim as DZSTRING desc

	assert( symbIsStruct( @sym ) )
	DZstrZero( desc )

	sym.udt.dbg.typenum = ctxdbg.typecnt
	ctxdbg.typecnt += 1

	DZstrAssign( desc, symbGetDBGName( @sym ) )

	DZstrConcatAssign( desc, ":Tt" + str( sym.udt.dbg.typenum ) + "=s" + str( symbGetSizeOf( @sym ) ) )

	fld = symbUdtGetFirstField( @sym )
	while( fld )

		'' Skip fake dynamic array fields, only the descriptor is emitted
		if( symbIsDynamic( fld ) = FALSE ) then
			DZstrConcatAssign( desc, symbGetName( fld ) )
			DZstrConcatAssign( desc, ":" + hGetDataType_asm64( fld, dimtbelements ) )
			DZstrConcatAssign( desc, "," + str( symbGetFieldBitOffset( fld ) ) )
			DZstrConcatAssign( desc, "," + str( symbGetFieldBitLength( fld ) ) )
			DZstrConcatAssign( desc, ";" )
		end if

		fld = symbUdtGetnextField( fld )
	Wend

	DZstrConcatAssign( desc, ";" )
	dbg_addstab( *desc.data, STAB_TYPE_LSYM )
	DZstrAllocate( desc, 0 )

end sub

private sub hdeclenum_asm64 _
	( _
	byref sym as FBSYMBOL _
	)

	dim as FBSYMBOL ptr e
	dim as DZSTRING desc

	DZstrZero( desc )

	sym.enum_.dbg.typenum = ctxdbg.typecnt
	ctxdbg.typecnt += 1

	DZstrAssign( desc, symbGetDBGName( @sym ) )

	DZstrConcatAssign( desc, ":T" + str( sym.enum_.dbg.typenum ) + "=e" )

	e = symbGetENUMFirstElm( @sym )
	do while( e <> NULL )
		DZstrConcatAssign( desc, symbGetName( e ) )
		DZstrConcatAssign( desc, ":" )
		DZstrConcatAssign( desc, str( symbGetConstInt( e ) ) )
		DZstrConcatAssign( desc, "," )

		e = symbGetENUMnextElm( e )
	loop

	DZstrConcatAssign( desc, ";" )
	dbg_addstab( *desc.data, STAB_TYPE_LSYM )
	DZstrAllocate( desc, 0 )

end sub
private function hgetdatatype_asm64 _
	( _
	byval sym as FBSYMBOL ptr, _
	byval requesteddimtbelements as integer _
	) as string

	dim as integer dtype = any, dimtbelements = any
	dim as FBSYMBOL ptr subtype = any
	dim as string desc

	if( sym = NULL ) then
		return str( remapTB(FB_DATATYPE_VOID) )
	end if

	''
	'' Array descriptors include only the dimensions they use from FBARRAYDIM.
	'' The descriptor can hold more slots than the array needs.
	''
	'' This makes a difference (only) for arrays declared with unknown
	'' dimension count (array()), where the descriptor will have room for
	'' FB_MAXARRAYDIMS dimensions but not necessarily all of that are
	'' actually used.
	''
	'' However, we still emit the descriptor's full length in bytes - it's
	'' just that the memory at the end won't be visible as fields when
	'' inspecting with the debugger, just like padding bytes. Basically the
	'' whole unused part of the dimTB will be treated as padding, which is
	'' what it basically is, anyways.
	''
	dimtbelements = 0

	'' Shouldn't be a dynamic array - only the descriptor is emitted
	assert( symbIsDynamic( sym ) = FALSE )

	if( symbIsParamVarBydesc( sym ) ) then
		'' Bydesc parameter, need to emit as the real descriptor type
		'' (it's really a pointer/ref, but that's already handled by edbgEmitProcArg())
		dtype = FB_DATATYPE_STRUCT
		subtype = sym->var_.array.desctype
		dimtbelements = symbGetArrayDimensions( sym )
	else
		dtype = symbGetType( sym )
		subtype = symbGetSubtype( sym )

		'' BYREF functions return an address, not a value of their declared type.
		'' STABS has no separate reference-return encoding, so describe that ABI
		'' result as a pointer just like reference variables below.
		if( symbIsProc( sym ) andalso symbIsReturnByRef( sym ) ) then
			dtype = typeAddrOf( dtype )
		end if

		if( symbIsVar( sym ) or symbIsField( sym ) ) then
			'' Looks like reference vars need to be emitted as pointers;
			'' at least that's how g++ -gstabs seems to do it, and the gdb docs
			'' don't mention any way to encode references in STABS.
			'' Byref parameters on the other hand have a special "v" prefix,
			'' this is handled in edbgEmitProcArg().
			if( symbIsRef( sym ) ) then
				assert( symbIsParamVar( sym ) = FALSE )
				dtype = typeAddrOf( dtype )
			end if

			'' Fixed-size array?
			if( symbGetArrayDimensions( sym ) > 0 ) then
				desc += str( ctxdbg.typecnt ) + "="
				ctxdbg.typecnt += 1

				'' Normally we want to emit all fixed-size arrays with
				'' their proper dimensions & bounds - the only exception
				'' is the one-dimensional dimTB in array descriptor
				'' types (see the array descriptor dimension rule above).
				if( requesteddimtbelements > 0 ) then
					assert( symbGetArrayDimensions( sym ) = 1 )
					desc += "ar1;"
					desc += "0;"
					desc += str( requesteddimtbelements - 1 ) + ";"
				else
					dim as DZSTRING arraydesc
					DZstrZero( arraydesc )
					for i as integer = 0 to symbGetArrayDimensions( sym ) - 1
						DZstrConcatAssign( arraydesc, "ar1;" )
						DZstrConcatAssign( arraydesc, str( symbArrayLbound( sym, i ) ) + ";" )
						DZstrConcatAssign( arraydesc, str( symbArrayUbound( sym, i ) ) + ";" )
					next
					if( arraydesc.data <> NULL ) then
						desc += *arraydesc.data
					end if
					DZstrAllocate( arraydesc, 0 )
				end if
			end if
			if( symbIsDescriptor( sym ) ) then
				dimtbelements = symbGetArrayDimensions( sym->var_.desc.array )
			end if
		end if
	end if

	'' if array dimensions still unknown, assume 1
	if( dimtbelements < 0 ) then
		dimtbelements = 1
	end if

	'' pointer?
	if( typeIsPtr( dtype ) ) then
		desc += hDeclPointer_asm64( dtype )
	end if

	'' the const qualifier isn't taken into account
	dtype = typeUnsetIsConst( dtype )

	select case as const dtype
		'' UDT?
		case FB_DATATYPE_STRUCT
			if( (subtype = NULL) andalso symbIsStruct( sym ) ) then subtype = sym
			if( subtype = NULL ) then return desc + str( remapTB(FB_DATATYPE_VOID) )
			if( subtype->udt.dbg.typenum = INVALID ) then hDeclUDT_asm64( *subtype, dimtbelements )
			desc += str( subtype->udt.dbg.typenum )

		case FB_DATATYPE_ENUM
			if( (subtype = NULL) andalso symbIsEnum( sym ) ) then subtype = sym
			if( subtype = NULL ) then return desc + str( remapTB(FB_DATATYPE_VOID) )
			if( subtype->enum_.dbg.typenum = INVALID ) then
				hDeclENUM_asm64( *subtype )
			end if

			desc += str( subtype->enum_.dbg.typenum )

			'' function pointer?
		case FB_DATATYPE_FUNCTION
			desc += str( ctxdbg.typecnt ) + "=f"
			ctxdbg.typecnt += 1
			desc += hGetDataType_asm64( subtype )

		case FB_DATATYPE_CHAR, FB_DATATYPE_FIXSTR, FB_DATATYPE_WCHAR
			if( (symbGetSizeOf(sym) > 0) andalso (typeIsPtr(symbGetType(sym)) = FALSE) ) then
				desc += str( ctxdbg.typecnt ) + "="
				ctxdbg.typecnt += 1
				desc += "ar1;"
				desc += "0;"
				desc += str( symbGetSizeOf(sym) \ typeGetSize( dtype ) - 1) + ";"
			end if
			desc += str( remapTB(dtype) )

			'' forward reference?
		case FB_DATATYPE_FWDREF
			desc += str( remapTB(FB_DATATYPE_VOID) )

			'' ordinary type..
		case else
			desc += str( remapTB(dtype) )

	end select

	return desc

end function
private sub _emitdbg(byval op as integer,byval proc as FBSYMBOL ptr,byval lnum as Integer,byval filename as zstring Ptr)

	if( op = AST_OP_DBG_LINEINI ) then
		ctxdbg.linefilename=*filename
		ctxdbg.lnum=lnum
	elseif op <> AST_OP_DBG_LINEEND andalso _
	       op <> AST_OP_DBG_SCOPEINI andalso _
	       op <> AST_OP_DBG_SCOPEEND then
		asm_error("Other emitdbg not handled="+Str(op)+"for ref AST_OP_DBG_LINEEND="+ Str(AST_OP_DBG_LINEEND) )
	end if

end sub
''================= end of proc for debugging =====================
#ifdef __GAS64_DEBUG__
private function vregdumpfull( byval v as IRVREG ptr ) as string
	return vregDumpToStr(v)+iif(v<>0," symbdump="+symbdumpToStr(v->sym),"")
end function
private function vregpretty( byval v as IRVREG ptr ) as string
	dim s as string
	select case( v->typ )
		case IR_VREGTYPE_IMM
			if( typeGetClass( v->dtype ) = FB_DATACLASS_FPOINT ) then
				s = str( v->value.f )
			else
				s = str( v->value.i )
			end if

		case IR_VREGTYPE_REG
			if( v->sym ) then
				s = *symbGetMangledName( v->sym )
			else
				s = "vr" & v->reg
			end if

		case else
			if( v->sym ) then
				s = *symbGetMangledName( v->sym )
			end if
	end select

	if( v->vidx ) then
		if( len( s ) > 0 ) then
			s += "+"
		end if
		s += vregPretty( v->vidx )
	end if
	if( v->ofs ) then
		s += "+" & v->ofs
	end if
	if( v->mult ) then
		s += " (mult) *" & v->mult
	end if

	s += " " + typedumpToStr( v->dtype, v->subtype )

	function = s
end function
#endif
''=======================================
'' if branch (test) marks registers inuse
''=======================================
private sub reg_mark(byval labelptr as FBSYMBOL ptr)
	dim as boolean flagmark=false
	asm_info("new branch ? "+*symbGetMangledName( labelptr ))
	for ireg as integer= 1 to KREGUPPER
		if reghandle(ireg)<>KREGFREE and reghandle(ireg)<>KREGRSVD then ''excluding also rbp and rsp
			regroom(ireg).status=KROOMMARKED
			regroom(ireg).savvreg=reghandle(ireg)
			flagmark=true
		end if
	next
	if flagmark then ctx.labelbranch2=labelptr
end sub

''===========================
''spilling registers on stack
''===========================
private function asm64_spillREG( byval regspilled as integer ) as ASM64_SAVEDREG ptr

	dim as ASM64_SAVEDREG ptr v = any

	'' re-use an existing location?
	if( ctx.vreg_count > 0 ) then
		v = flistGetHead( @ctx.spillvregs )
		while( v <> NULL )
			if( v->sdvreg = KREGFREE ) then
				'' keep previous id
				'' keep previous sdoffset
				v->sdvreg = reghandle(regspilled)
				return v
			end if
			v = flistGetNext( v )
		wend
	end if

	'' store the spilled register to a new location
	ctx.stk+=GAS64_QWORD_BYTES
	asm_info("stk20="+Str(ctx.stk))
	if ctx.stkspil<>0 then
		if ctx.stk=ctx.stkspil then
			''should not happen
			asm_error("Spilling overflow when proc calling")
		end if
	end if

	'' allocate a new item on the spilled vregs list
	v = flistNewItem( @ctx.spillvregs )

	'' unique id is per procedure and is reset at the end of each proc
	ctx.vreg_count += 1
	v->id = ctx.vreg_count

	'' store location and vreg spilled,
	v->sdoffset = -ctx.stk
	v->sdvreg = reghandle(regspilled)

	return v

end function


private sub reg_spilling(byval regspilled as integer)

	dim as ASM64_SAVEDREG ptr v = asm64_spillREG( regspilled )
	assert( v )

	''store register
	asm_info("spilled register="+*regstrq(regspilled)+" saved vreg="+str(reghandle(regspilled))+" room="+str(v->id))
	asm_code("mov QWORD PTR "+str(v->sdoffset)+"[rbp], "+*regstrq(regspilled))
	reghandle(regspilled)=KREGFREE

	''need to keep a trace when handling second branch
	if( regroom(regspilled).status = KROOMMARKED ) then
		regroom(regspilled).vreg = v
		regroom(regspilled).status = KROOMUSED
	end if

	''track inside branch to restore registers later
	asm_info("spilled register spilbranch1 " & cbool(v->spilbranch1) )
	v->spilbranch1 = iif(ctx.labelbranch2,true,false)

end sub
''==============================================
''save calling registers before function calls
''==============================================
private sub reg_save
	dim as integer firstreg, lastreg

	'' listreg is Redim'ed for the active calling convention before this pass.
	if( ubound( listreg ) < lbound( listreg ) ) then
		exit sub
	end if

	firstreg = lbound( listreg )
	lastreg = ubound( listreg )

	for ireg as integer = firstreg to lastreg
		if reghandle(listreg(ireg))<>KREGFREE then
			reg_spilling(listreg(ireg))
		end if
	next
end sub
''====================================================
'' prevent the use of registers used as parameters
''====================================================
private sub reg_allowed(byval allowed as boolean)
	dim as integer firstreg, lastreg

	if( (ubound( listreg ) - GAS64_CALL_SCRATCH_REGISTERS) < lbound( listreg ) ) then
		exit sub
	end if

	firstreg = lbound( listreg )
	lastreg = ubound( listreg ) - GAS64_CALL_SCRATCH_REGISTERS

	if allowed=false then
		''don't allow other registers used as parameters
		for ireg as integer = firstreg to lastreg
			if reghandle(listreg(ireg))=KREGFREE then
				reghandle(listreg(ireg))=KREGLOCK
			end if
		next
	else
		''allow again registers
		for ireg as integer = firstreg to lastreg
			if reghandle(listreg(ireg))=KREGLOCK then
				reghandle(listreg(ireg))=KREGFREE
			end if
		next
	end if
end sub
''===================================================
''searching a free reg if none available spilling one
''===================================================
private function reg_findfree(byval vreg as integer,byval regparam as integer=-1) as integer
	dim as integer regfree=-1
	static as integer regspill=-1
	const REG_SPILL_ROTATION_COUNT = 6

	''to avoid registers potentially used as param
	if ctx.proccalling then reg_allowed(false)

	for ireg as integer =0 to ubound(reg_prio)
		if reghandle(reg_prio(ireg))=KREGFREE then regfree=reg_prio(ireg):exit for
	next

	if regfree=-1 then
		''take in the priority list
		if regparam=-1 then
			regspill+=1
			if regspill=REG_SPILL_ROTATION_COUNT then regspill=0
			''avoid spilling a param register
			while reghandle(reg_prio(regspill))=KREGLOCK
				regspill+=1
				if regspill=REG_SPILL_ROTATION_COUNT then regspill=0 ''use R11
			wend
			regfree=reg_prio(regspill)
		else
			''just spilling the register used for parameter but not free
			regfree=regparam
		end if
		asm_info("no free register so spilling one for vreg="+str(vreg))
		reg_spilling(regfree)
	end if
	if regparam<>regfree then
		reghandle(regfree)=vreg
		ctx.usedreg Or=(1 Shl regfree) ''used register
		asm_info("free register found="+*regstrq(regfree)+" vreg="+str(reghandle(regfree)))
	end if

	if ctx.proccalling then reg_allowed(true)

	return regfree
end function
''=============================================================
''allocate a unique vreg id for a backend-only scratch register
''=============================================================
private function reg_findtemp() as integer
	dim as IRVREG ptr vreg = irhlAllocVreg( FB_DATATYPE_INTEGER, NULL )

	assert( vreg <> NULL )
	return reg_findfree( vreg->reg )
end function
'' R8 and R9 are shorter than the other register names. Advance past
'' the old spelling even when the replacement happens to be shorter.
private sub hReplaceCallRegister _
	( _
		byref operand as string, _
		byval pos_ as integer, _
		byref oldname as const zstring, _
		byval newreg as integer _
	)

	var oldlen = len( oldname )
	if( oldlen = len( *regstrq( newreg ) ) ) then
		mid( operand, pos_, oldlen ) = *regstrq( newreg )
	else
		operand = left( operand, pos_ - 1 ) + *regstrq( newreg ) + mid( operand, pos_ + oldlen )
	end if
end sub

''=====================================================================
'' in case of callptr avoid potential register used as parameter
'' eg op1=-1520[rdx] --> op1=-1520[r10] and 'mov r10, rdx'

'' note : it swaps all the POTENTIAL registers not only those laterly used
'' op1=-1520[r8] --> op1=-1520[r10] and 'mov r10, r8'  even if r8 will be not be used as parameter
''=====================================================================
private sub reg_callptr(byref op1 as string,byref op3 as string)
	dim as integer regfree
	dim as integer p2=instr(op1,"[")
	dim as integer p
	dim as integer firstreg, lastreg
	if( (ubound( listreg ) - GAS64_CALL_SCRATCH_REGISTERS) < lbound( listreg ) ) then
		exit sub
	end if
	firstreg = lbound( listreg )
	lastreg = ubound( listreg ) - GAS64_CALL_SCRATCH_REGISTERS
	if p2=0 then
		p2=1
	End If
	for ireg as integer = firstreg to lastreg
		p=instr(p2,op1,*regstrq(listreg(ireg)))
		if p=0 then continue for
		asm_info("Transfering value for freeing register / case callptr to R10")
		regfree=KREG_R10
		if reghandle(KREG_R10)<>KREGFREE then
			reg_spilling(KREG_R10)
		End If
		''transfering so it can be used for storing the parameter
		reghandle(KREG_R10)=reghandle(listreg(ireg))
		asm_code("mov "+*regstrq(regfree)+", "+*regstrq(listreg(ireg)),KNOOPTIM)
		reghandle(listreg(ireg))=KREGLOCK

		hReplaceCallRegister( op1, p, *regstrq( listreg(ireg) ), regfree )
		exit for
	next
	if op3<>"" then
		for ireg as integer = firstreg to lastreg
			p=instr(op3,*regstrq(listreg(ireg)))
			if p=0 then continue for
			asm_info("Transfering value for freeing register / case callptr")
			regfree=reg_findfree(reghandle(listreg(ireg)))
			''transfering so it can be used for storing the parameter
			asm_code("mov "+*regstrq(regfree)+", "+*regstrq(listreg(ireg)),KNOOPTIM)
			reghandle(listreg(ireg))=KREGLOCK
			hReplaceCallRegister( op3, p, *regstrq( listreg(ireg) ), regfree )

		next
	end if

end sub
''=======================================================================
'' if begin of branch 2 spills registers as done in branch 1
'' if end of branch 2   restores spilled register not spilled in branch 1
''=======================================================================
private sub reg_branch(byval label as FBSYMBOL ptr )
	dim as integer regfree
	if label=ctx.labelbranch2 then
		''reaching the second branch
		'''''''ctx.labelbranch2=0
		asm_code(*symbGetMangledName( label )+":")
		''handling second branch after first one so spilling registers
		for ireg as integer = 1 to KREGUPPER
			if( regroom(ireg).status = KROOMUSED ) then
				''put in memory as in the branch 1
				asm_info("spilling register to mimic branch1="+*regstrq(ireg)+" already saved vreg="+str(regroom(ireg).vreg->sdvreg)+" from room="+str(regroom(ireg).vreg->id))
				asm_code("mov QWORD PTR "+str(regroom(ireg).vreg->sdoffset)+"[rbp], "+*regstrq(ireg))
				reghandle(ireg)=KREGFREE
				''marked to avoid an eventual restoring
				regroom(ireg).vreg->spilbranch1 = false
				regroom(ireg).status=KROOMFREE
				regroom(ireg).vreg = NULL
			end if
		next
		if ctx.labeljump=0 then
			''not a double branch so no need to do spilling below
			ctx.labelbranch2=0
		end if
	elseif label=ctx.labeljump then
		if( ctx.vreg_count > 0 ) then
			''restoring registers spilled in the second branch
			dim v as ASM64_SAVEDREG ptr = any
			v = flistGetHead( @ctx.spillvregs )
			while( v <> NULL )
				if( v->spilbranch1 ) then
					for ireg as integer =0 To KREGUPPER
						if regroom(ireg).status=KROOMUSED then
							if v->sdvreg=regroom(ireg).savvreg then
								if reghandle(ireg)<>KREGFREE then
									''freeing if necessary
									asm_info("Reg not free")
									regfree=reg_findfree(reghandle(ireg))
									asm_code("mov "+*regstrq(regfree)+", "+*regstrq(ireg))
								end if
								asm_info("SPILBRANCH 1-2 restoring saved vreg="+str(v->sdvreg)+" in register="+*regstrq(ireg))
								asm_code("mov "+*regstrq(ireg)+", QWORD PTR "+str(v->sdoffset)+"[rbp]")
								reghandle(ireg)=v->sdvreg
								v->sdvreg = KREGFREE
								regroom(ireg).status=KROOMFREE
								v = flistGetNext( v )
								continue while
							End If
						End If
					Next
					regfree=reg_findfree(v->sdvreg)
					asm_info("SPILBRANCH1 restoring saved vreg="+str(v->sdvreg)+" in register="+*regstrq(regfree))
					v->sdvreg = KREGFREE
					asm_code("mov "+*regstrq(regfree)+", QWORD PTR "+str(v->sdoffset)+"[rbp]")
				end if
				v = flistGetNext( v )
			wend
		end if

		for ireg as integer =0 To KREGUPPER
			'asm_info("Reseting ireg="+str(ireg)+" previous status="+str(regroom(ireg).status))
			regroom(ireg).status=KROOMFREE
		Next

		ctx.labeljump=0
		ctx.labelbranch2=0
		asm_code(*symbGetMangledName( label )+":")
	end if
end sub
function reg_findreal(byval vreg as integer) as integer
	dim as integer realreg
	for ireg as integer =0 To KREGUPPER
		if reghandle(ireg)=vreg then
			asm_info("virtual register ="+Str(vreg)+" real register="+*regstrq(ireg))
			return ireg
		end if
	next
	''searching in spilled register list
	'asm_info("virtual register not found extend to spilled register list")

	dim v as ASM64_SAVEDREG ptr = NULL
	if( ctx.vreg_count > 0 ) then
		v = flistGetHead( @ctx.spillvregs )
		while( v <> NULL )
			'asm_info("iroom="+str(v->id)+" "+str(v->sdvreg)+" "+str(vreg))
			if( v->sdvreg=vreg ) then
				exit while
			end if
			v = flistGetNext( v )
		wend
	end if
	if( v = NULL ) then
		''very annoying not found also in the list
		asm_error("virtual register="+Str(vreg)+" no real register corresponding, using KREG_XXX")
		return KREG_XXX
	end if
	''found so restoring in an available register
	realreg=reg_findfree(vreg)
	''restore the register value
	asm_info("virtual register not found extend to spilled register list="+str(vreg)+" "+str(v->id))
	asm_code("mov "+*regstrq(realreg)+", QWORD PTR "+str(v->sdoffset)+"[rbp]")
	v->sdvreg=KREGFREE
	return realreg
end function
''======================================
''return a register used temporary
''======================================
function reg_tempo() as const ZString Ptr
	return regstrq( reg_findtemp() )
end function
''=====================================================================
'' transfer in another register if already in use (parameter register)
''=====================================================================
private sub reg_transfer(byval regtrans as integer,byval regsource as integer)
	dim as integer regfree
	''not used or already transfered in reg_callptr so nothing to do
	if reghandle(regtrans)=KREGFREE or reghandle(regtrans)=KREGLOCK then exit sub
	''used in source of parameter
	if regtrans=regsource then
		''freeing the register
		asm_info("in reg_transfer release regtrans="+*regstrq(regtrans))
		reghandle(regtrans)=KREGFREE
		exit sub
	end if

	''find a free register for transfering or just spilling if no free register (returning same register)
	asm_info("Transfering register in other register otherwise spilling")
	regfree=reg_findfree(reghandle(regtrans),regtrans)
	if regfree<>regtrans then
		''transfering so it can be used for storing the parameter
		asm_code("mov "+*regstrq(regfree)+", "+*regstrq(regtrans),KNOOPTIM)
	end if

end sub

private sub reg_transferifused(byval regtrans as integer)
	'' Keep each argument register reserved until reg_allowed(TRUE).
	'' Otherwise a later transfer can reuse it and overwrite a live value.
	dim as integer vreg = reghandle(regtrans)
	reghandle(regtrans) = KREGLOCK
	if( (vreg = KREGFREE) orelse (vreg = KREGLOCK) ) then exit sub

	dim as integer tempreg = reg_findfree( vreg )
	'' Normal MOV decoding would release the source register again.
	asm_code( "mov " + *regstrq(tempreg) + ", " + *regstrq(regtrans), KNOALL )
end sub

''==============================================
'' Fixed-size memory operations
''==============================================
'' A record may occupy only part of the last eightbyte. Read or
'' write the largest whole piece that fits, then handle its high bytes.
'' Rounding the last piece up could access the next variable or page.
private function hArgPartBytes( byval remaining as integer ) as integer
	if( remaining >= GAS64_QWORD_BYTES ) then return GAS64_QWORD_BYTES
	if( remaining >= GAS64_DWORD_BYTES ) then return GAS64_DWORD_BYTES
	if( remaining >= GAS64_WORD_BYTES ) then return GAS64_WORD_BYTES
	return GAS64_BYTE_BYTES
end function

'' Only a whole register name denotes an existing address. RAX is
'' reserved for moving data, so copy it like any other operand.
private function hMemoryAddress( byref operand as string, byval mode as integer ) as integer
	if( left( operand, 1 ) = "r" ) then
		for i as integer = lbound(reg_prio) to ubound(reg_prio)
			if( operand = *regstrq(reg_prio(i)) ) then return reg_prio(i)
		next
	end if

	var reg = reg_findtemp( )
	if( mode = KUSE_LEA ) then
		asm_code( "lea " + *regstrq(reg) + ", " + operand, KNOOPTIM )
	else
		asm_code( "mov " + *regstrq(reg) + ", " + operand, KNOOPTIM )
	end if
	return reg
end function

'' The peephole optimizer may fold a LEA into a single store. Keep
'' both addresses intact until the last piece of a block has been used.
'' Copy each byte exactly once. The usual overlapping final vector is
'' safe for separate stores, but it can re-read a modified source byte
'' when two records share backing storage.
private sub hCopyBlockParts _
	( _
		byval bytes as integer, _
		byref src as const string, _
		byref dst as const string, _
		byval backwards as boolean _
	)
	dim as integer remaining = bytes
	while( remaining > 0 )
		dim as integer part = GAS64_XMM_BYTES
		if( remaining < part ) then part = hArgPartBytes( remaining )
		var ofs = iif( backwards, remaining - part, bytes - remaining )
		dim as string datareg, instruction = "mov "
		select case as const part
		case GAS64_XMM_BYTES
			datareg = iif( ctx.systemv, "xmm8", "xmm4" )
			instruction = "movdqu "
		case GAS64_QWORD_BYTES
			datareg = *regstrq(KREG_RAX)
		case GAS64_DWORD_BYTES
			datareg = *regstrd(KREG_RAX)
		case GAS64_WORD_BYTES
			datareg = *regstrw(KREG_RAX)
		case else
			datareg = *regstrb(KREG_RAX)
		end select
		asm_code( instruction + datareg + ", " + str(ofs) + "[" + src + "]", KNOALL )
		asm_code( instruction + str(ofs) + "[" + dst + "], " + datareg, KNOALL )
		remaining -= part
	wend
end sub

private sub hFillSmallBlock( byval bytes as integer, byref dst as const string, byval pattern as ulongint )
	dim as integer ofs = 0
	if( bytes >= GAS64_QWORD_BYTES ) then
		'' A memory immediate is sign-extended from 32 bits. Use RAX
		'' to keep all eight bytes of a nonzero fill pattern.
		if( pattern = 0 ) then
			asm_code( "mov QWORD PTR [" + dst + "], 0", KNOALL )
		else
			asm_code( "mov rax, " + str(pattern), KNOALL )
			asm_code( "mov QWORD PTR [" + dst + "], rax", KNOALL )
		end if
		ofs += GAS64_QWORD_BYTES
	end if
	if( bytes - ofs >= GAS64_DWORD_BYTES ) then
		asm_code( "mov DWORD PTR " + str(ofs) + "[" + dst + "], " + str(culng(pattern)), KNOALL )
		ofs += GAS64_DWORD_BYTES
	end if
	if( bytes - ofs >= GAS64_WORD_BYTES ) then
		asm_code( "mov WORD PTR " + str(ofs) + "[" + dst + "], " + str(cushort(pattern)), KNOALL )
		ofs += GAS64_WORD_BYTES
	end if
	if( bytes > ofs ) then
		asm_code( "mov BYTE PTR " + str(ofs) + "[" + dst + "], " + str(cubyte(pattern)), KNOALL )
	end if
end sub

'' An empty source selects a fill. XMM4/5 on Win64 and XMM8/9 on
'' System V are volatile and beyond the incoming argument registers.
'' BYVAL copies can run while the other arguments are still live.
private sub hEmitMemoryBlock( byval bytes as longint, byref dst as const string, _
                              byref src as const string, byval pattern as ulongint )
	dim as string xmm = iif( ctx.systemv, "xmm8", "xmm4" )
	var copying = (len(src) <> 0)

	if( bytes <= GAS64_INLINE_BLOCK_LIMIT ) then
		if( copying = FALSE ) then
			if( pattern = 0 ) then
				asm_code( "pxor " + xmm + ", " + xmm, KNOALL )
			else
				asm_code( "mov eax, " + str(culng(pattern)), KNOALL )
				asm_code( "movd " + xmm + ", eax", KNOALL )
				asm_code( "pshufd " + xmm + ", " + xmm + ", 0", KNOALL )
			end if
		end if

		'' End the last vector at the record boundary. It can overlap
		'' the preceding vector, but must never access the next record.
		dim as longint ofs = 0
		do
			if( copying ) then
				asm_code( "movdqu " + xmm + ", " + str(ofs) + "[" + src + "]", KNOALL )
			end if
			asm_code( "movdqu " + str(ofs) + "[" + dst + "], " + xmm, KNOALL )
			ofs += GAS64_XMM_BYTES
			if( ofs >= bytes ) then exit do
			if( ofs > bytes - GAS64_XMM_BYTES ) then ofs = bytes - GAS64_XMM_BYTES
		loop
		exit sub
	end if

	'' A library call here could destroy a partially prepared argument
	'' list. Save the implicit REP operands without changing RSP. Both
	'' ABIs enter with the direction flag clear. REP advances the pointers
	'' to the first byte of the tail, even for an unaligned destination.
	dim as string saved = iif( ctx.systemv, "xmm9", "xmm5" )
	asm_code( "movq " + xmm + ", rdi", KNOALL )
	if( copying ) then
		asm_code( "movq " + saved + ", rsi", KNOALL )
		asm_code( "mov rax, rcx", KNOALL )
		asm_code( "mov rdi, " + dst, KNOALL )
		if( src = "rdi" ) then
			asm_code( "movq rsi, " + xmm, KNOALL )
		else
			asm_code( "mov rsi, " + src, KNOALL )
		end if
	else
		asm_code( "movq " + saved + ", rcx", KNOALL )
		asm_code( "mov rdi, " + dst, KNOALL )
		asm_code( "mov rax, " + str(pattern), KNOALL )
	end if

	asm_code( "mov rcx, " + str(bytes \ GAS64_QWORD_BYTES), KNOALL )
	asm_code( iif( copying, "rep movsq", "rep stosq" ), KNOALL )
	var tail = bytes mod GAS64_QWORD_BYTES
	if( tail <> 0 ) then
		asm_code( "mov ecx, " + str(tail), KNOALL )
		asm_code( iif( copying, "rep movsb", "rep stosb" ), KNOALL )
	end if

	if( copying ) then
		asm_code( "mov rcx, rax", KNOALL )
		asm_code( "movq rsi, " + saved, KNOALL )
	else
		asm_code( "movq rcx, " + saved, KNOALL )
	end if
	asm_code( "movq rdi, " + xmm, KNOALL )
end sub

private sub memfill( byval bytes as longint, byref dst as string, byval dtyp as integer, byval fillchar as integer )
	if( bytes < 0 ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if
	if( bytes = 0 ) then exit sub

	'' Multiplying by a one in each byte broadcasts the low byte.
	dim as ulongint pattern = culngint( fillchar and GAS64_BYTE_VALUE_MASK ) * &h0101010101010101ull
	var rdst = hMemoryAddress( dst, dtyp )
	if( bytes < GAS64_XMM_BYTES ) then
		hFillSmallBlock( bytes, *regstrq(rdst), pattern )
	else
		hEmitMemoryBlock( bytes, *regstrq(rdst), "", pattern )
	end if
	if( reghandle(rdst) >= 0 ) then reghandle(rdst) = KREGFREE
end sub

'' The address registers are locked by memcopy(). RAX and the
'' backend's vector scratch register are available. A library call here
'' could clobber live parameters while building a nested call.
private sub hMoveRecord( byval bytes as longint, byref src as const string, byref dst as const string )
	if( dst = src ) then exit sub
	select case bytes
	case GAS64_BYTE_BYTES, GAS64_WORD_BYTES, GAS64_DWORD_BYTES, GAS64_QWORD_BYTES, GAS64_XMM_BYTES
		'' A single load completes before its matching store.
		hCopyBlockParts( cint(bytes), src, dst, FALSE )
		exit sub
	end select

	dim as string forwardcopy = *symbUniqueLabel( )
	dim as string done = *symbUniqueLabel( )
	if( bytes <= GAS64_SIGNED_DWORD_MAX ) then
		'' Unsigned subtraction sends disjoint and lower destinations
		'' down the usual forward path, including its large REP moves.
		asm_code( "mov rax, " + dst, KNOALL )
		asm_code( "sub rax, " + src, KNOALL )
		asm_code( "cmp rax, " + str(bytes), KNOALL )
		asm_code( "jae " + forwardcopy, KNOALL )
	else
		'' CMP sign-extends its immediate. Comparing the addresses
		'' directly is sufficient to choose a safe direction here.
		asm_code( "cmp " + dst + ", " + src, KNOALL )
		asm_code( "jbe " + forwardcopy, KNOALL )
	end if

	if( bytes <= GAS64_INLINE_BLOCK_LIMIT ) then
		hCopyBlockParts( cint(bytes), src, dst, TRUE )
	else
		'' Walk backwards without changing the ABI direction flag.
		'' An incomplete vector at the beginning uses exact scalar moves.
		dim as string repeatcopy = *symbUniqueLabel( )
		dim as string xmm = iif( ctx.systemv, "xmm8", "xmm4" )
		dim as string stride = str(GAS64_XMM_BYTES)
		asm_code( "mov rax, " + str(bytes), KNOALL )
		asm_code( repeatcopy + ":", KNOALL )
		asm_code( "sub rax, " + stride, KNOALL )
		asm_code( "movdqu " + xmm + ", [" + src + "+rax]", KNOALL )
		asm_code( "movdqu [" + dst + "+rax], " + xmm, KNOALL )
		asm_code( "cmp rax, " + stride, KNOALL )
		asm_code( "jae " + repeatcopy, KNOALL )
		hCopyBlockParts( cint(bytes mod GAS64_XMM_BYTES), src, dst, TRUE )
	end if
	asm_code( "jmp " + done, KNOALL )
	asm_code( forwardcopy + ":", KNOALL )
	if( bytes <= GAS64_INLINE_BLOCK_LIMIT ) then
		hCopyBlockParts( cint(bytes), src, dst, FALSE )
	else
		hEmitMemoryBlock( bytes, dst, src, 0 )
	end if
	asm_code( done + ":", KNOALL )
end sub

private sub memcopy( byval bytes as longint, byref src as string, byref dst as string, _
                     byval styp as integer = KUSE_MOV, byval dtyp as integer = KUSE_MOV, _
		byval mayoverlap as boolean = FALSE )
	if( bytes < 0 ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if
	if( bytes = 0 ) then exit sub

	var rsrc = hMemoryAddress( src, styp )
	'' Do not spill the source while materializing the destination.
	var previous = reghandle(rsrc)
	reghandle(rsrc) = KREGLOCK
	var rdst = hMemoryAddress( dst, dtyp )
	if( mayoverlap ) then
		hMoveRecord( bytes, *regstrq(rsrc), *regstrq(rdst) )
	elseif( bytes < GAS64_XMM_BYTES ) then
		hCopyBlockParts( cint(bytes), *regstrq(rsrc), *regstrq(rdst), FALSE )
	else
		hEmitMemoryBlock( bytes, *regstrq(rdst), *regstrq(rsrc), 0 )
	end if
	if( reghandle(rdst) >= 0 ) then reghandle(rdst) = KREGFREE
	reghandle(rsrc) = iif( previous = KREGLOCK, KREGLOCK, KREGFREE )
end sub

private sub _init( )

	'' allocate space for 256 spilled registers - the size
	'' will automatically grow if needed.  If there are many spilled
	'' registers, then either the procedure is extremely complex, or
	'' more likely there is an opportunity to optimize the AST so
	'' that results are not saved unecessarily.

	flistInit( @ctx.spillvregs, 256, sizeof( ASM64_SAVEDREG ) )

	irhlInit( )
	'' IR_OPT_CPUSELFBOPS disabled, to prevent AST from producing self-ops.
	irSetOption(IR_OPT_CPUBOPFLAGS or IR_OPT_MISSINGOPS or IR_OPT_CPUSELFBOPS or _
	            IR_OPT_ADDRCISC or IR_OPT_64BITCPUREGS or IR_OPT_32BITBOPS)'

	' dtypeName(FB_DATATYPE_INTEGER) = dtypeName(FB_DATATYPE_LONGINT)
	'dtypeName(FB_DATATYPE_UINT   ) = dtypeName(FB_DATATYPE_ULONGINT)

end sub

private sub _end( )
	asm_info("_end")
	irhlEnd( ) ''clear some lists

	flistEnd( @ctx.spillvregs )
end sub

#ifdef __GAS64_DEBUG__
	private function hemitprocheader(byval proc as FBSYMBOL ptr) as string

		dim as string ln
		dim as integer dtype = any
		dim as FBSYMBOL ptr subtype = Any



		'' function result type (is 'void' for subs)
		ln=typedumpToStr(typeGetDtAndPtrOnly( symbGetProcRealType( proc ) ), symbGetProcRealSubtype( proc ) )
		ln += " "+*symbGetMangledName( proc )

		'' Parameter list
		ln += " ( "

		'' if returning a struct, there's an extra parameter
		dim as FBSYMBOL ptr hidden = NULL
		if( symbProcreturnsOnStack( proc ) ) then
			hidden = proc->proc.ext->res
			asm_info("hidden")
			if hidden<>0 then
				ln+=" "+typedumpToStr( typeAddrOf( symbGetType( hidden ) ), symbGetSubtype( hidden ))
				ln += " " + *symbGetMangledName( hidden )
			end if

			if( symbGetProcParams( proc ) > 0 ) then
				ln += ", "
			end if
		end if

		dim as DZSTRING params
		DZstrZero( params )
		var param = symbGetProcLastParam( proc )
		while( param )
			if( symbGetParamMode( param ) = FB_PARAMMODE_VARARG ) then
				DZstrConcatAssign( params, "..." )
			else
				symbGetRealParamDtype( param, dtype, subtype )
				DZstrConcatAssign( params, typedumpToStr( dtype, subtype ) )
				''with naked no parameter name
				if symbIsNaked(proc)=false then
					if symbGetParamVar( param )<>0 then DZstrConcatAssign( params, " "+*symbGetMangledName(symbGetParamVar( param )) )
				end if
			end if

			param = symbGetProcPrevParam( proc, param )
			if( param ) then
				DZstrConcatAssign( params, ", " )
			end if

		wend
		if( params.data <> NULL ) then
			ln += *params.data
		end if
		DZstrAllocate( params, 0 )

		ln += " )"
		ln+=" "+symbdumpToStr(proc)

		if( symbIsExport( proc ) ) then
			ln += " / dllexport"
		elseif( symbIsPrivate( proc ) ) then
			ln += " / private"
		end if


		if symbGetIsFuncPtr( proc ) then ln+=" / Accessed by funcptr"
		if (Not symbGetIsAccessed( proc )) then ln+=" / Not accessed --> not used ??"
		if  symbIsNaked(proc) then ln+=" / Naked proc"

		function = ln
	end function
#endif

'' Round the new cursor, not the record size. For instance, a three-byte
'' parameter occupies one eightbyte. A larger explicit alignment still wins.
private function hReserveStackSlot( byref cursor as longint, byval bytes as longint, _
                                    byval alignment as integer = GAS64_QWORD_BYTES ) as integer
	if( alignment < GAS64_QWORD_BYTES ) then alignment = GAS64_QWORD_BYTES
	dim as longint mask = clngint( alignment ) - 1
	if( (bytes < 0) orelse (cursor < 0) orelse ((alignment and mask) <> 0) orelse _
	    (bytes > GAS64_SIGNED_DWORD_MAX - cursor - mask) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return FALSE
	end if
	cursor = (cursor + bytes + mask) and (not mask)
	return TRUE
end function

private sub hemitvariable( byval sym as FBSYMBOL ptr )
	dim as integer is_global = any, align = any
	dim as longint length = any
	dim as string strg
	if( sym = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	asm_info(*symbgetname(sym)+ " "+*symbGetMangledName(sym))
	asm_info("symbdump="+symbdumpToStr(sym))
	#ifdef __GAS64_DEBUG__
		if symbisarray(sym) then asm_info("Is an array")
	#endif

	'' literal?
	if( symbGetIsLiteral( sym ) ) then
		if( symbGetIsAccessed( sym ) = FALSE ) then
			asm_info("Not accessed")
			exit sub
		end if
		select case( symbGetType( sym ) )
			case FB_DATATYPE_CHAR, FB_DATATYPE_WCHAR
				asm_section(".data")
				asm_code(".align 8")
				if symbIsPublic( sym ) then
					asm_code(".globl "+*symbGetMangledName( sym ))
				end if
				asm_code(*symbGetMangledName( sym )+":")

				if( symbGetType( sym ) = FB_DATATYPE_WCHAR ) then
					strg=*hescapew(symbGetVarLitTextW( sym ))
					asm_code(".ascii """+strg+ left($"\0\0\0\0",typeGetSize( FB_DATATYPE_WCHAR )*2)+"""")
				else
					strg=*hescape(symbGetVarLitText( sym ))
					asm_code(".ascii """+strg+$"\0""")
				end if
		end select
		exit sub
	end if

	'' initialized? only if not local or local and static
	if( (symbGetTypeIniTree( sym ) <> NULL) andalso (symbIsLocal( sym ) = FALSE orelse symbIsStatic( sym )) ) then
		'' never referenced?
		'if( symbIsLocal( sym ) = FALSE ) then
		if( symbGetIsAccessed( sym ) = FALSE ) then
			asm_info("Not accessed")
			'' not public?
			if( symbIsPublic( sym ) = FALSE ) then
				exit sub
			end if
		end if
		'end if
		irhlFlushStaticInitializer( sym )
		exit sub
	end if
	'' dynamic? only the array descriptor is emitted
	if( symbGetIsDynamic( sym ) ) then
		exit sub
	end if

	is_global = symbGetAttrib( sym ) and _
		(FB_SYMBATTRIB_COMMON or FB_SYMBATTRIB_PUBLIC or _
		FB_SYMBATTRIB_EXTERN or FB_SYMBATTRIB_STATIC or _
		FB_SYMBATTRIB_SHARED)

	if( is_global ) then
		' asm_section(".data")
		if( symbIsExtern( sym ) or symbIsDynamic( sym ) ) then
			if symbIsExtern( sym ) then
				asm_info("Is extern")
				exit sub
			end if
		else
			if( env.clopt.debuginfo = true ) then
				'' only static attribute (no shared, etc)
				if is_global = FB_SYMBATTRIB_STATIC then
					edbgemitlocalvar_asm64( *sym, symbIsStatic( sym ) )
				else
					edbgemitglobalvar_asm64(*sym,IR_SECTION_BSS)
				end if
			End If
		end if

	else
		dim as integer lgt = iif( symbIsRef( sym ), env.pointersize, symbGetSizeOf( sym ) )

		asm_info("lgt="+Str(lgt)+" real="+Str(symbGetRealSize( sym )))

		select case( symbGetClass( sym ) )
			case FB_SYMBCLASS_VAR, FB_SYMBCLASS_FIELD
				'' The symbol already owns the checked element count. BYREF
				'' storage uses a target pointer regardless of the declared type.
				length = symbGetRealSize( sym )
				asm_info("var total size="+Str(length))
				asm_info("stk="+Str(ctx.stk))
				if  symbGetType( sym )=FB_DATATYPE_STRUCT then
					align=sym->subtype->udt.natalign
					if( sym->var_.align > align ) then align=sym->var_.align
					asm_info("length udt="+Str(sym->lgt)+" natalign="+Str(align)+" unpadlgt="+Str(sym->subtype->udt.unpadlgt))
					if( align < GAS64_DWORD_BYTES ) then
						align = GAS64_DWORD_BYTES
						asm_info( "Natalign= changed for " + str(align) )
					end if
				else
					align = hDataAlignment( lgt )
					if( sym->var_.align > align ) then align=sym->var_.align
				end if
				if( hReserveStackSlot( ctx.stk, length, align ) = FALSE ) then exit sub
				asm_info("stk1="+Str(ctx.stk))
				sym->ofs=-ctx.stk
		end select
		if( env.clopt.debuginfo = true ) then edbgemitlocalvar_asm64( *sym, symbIsStatic( sym ) )
	end if

	if( is_global ) then
		'' Globals without initializer are zeroed in FB
		ctx.section = SECTION_FOOT
		asm_section(".bss")
		length = symbGetRealSize( sym )
		if (symbgettype(sym) = FB_DATATYPE_STRUCT) then
			align=sym->subtype->udt.natalign
			asm_info(*symbGetMangledName(sym))
		else
			align=sym->lgt
		end if
		if( sym->var_.align > align ) then align=sym->var_.align
		asm_info("var total size="+Str(length)+"align="+str(align))
		align = hDataAlignment( align )
		'if symbIsPublic( sym ) then
		'    asm_info("Not for variable report please : .globl "+*symbGetMangledName( sym ))
		'end if
		if (symbIsCommon(sym)) or ( symbIsPublic( sym ) ) then
			asm_code(".comm "+*symbGetMangledName( sym )+","+Str(length)+","+Str(align))
		else
			if ctx.systemv then
				''lcomm without aligment in linux
				asm_code(".local "+*symbGetMangledName( sym ))
				asm_code(".comm "+*symbGetMangledName( sym )+","+Str(length)+","+Str(align))
			else
				asm_code(".lcomm "+*symbGetMangledName( sym )+","+Str(length)+","+Str(align))
			end if
		end if
		asm_info(">>"+typedumpToStr(symbGetType( sym ),sym->subtype) )
	end if
end sub

private sub hmaybeemitglobalvar( byval sym as FBSYMBOL ptr )
	'' Skip DATA descriptor arrays here, they're handled by irForEachDataStmt()
	asm_info("global var="+*symbGetMangledName(sym))
	if( symbIsDataDesc( sym ) = FALSE ) then
		hEmitVariable( sym )
	end if
end sub
private sub no_roundsd(byval size as const zstring ptr)
	''when the CPU doesn't provide roundsd/roundss (needs see41)
	asm_code("stmxcsr $mxcsr[rip]",KNOFREE)
	asm_code("push $mxcsr[rip]",KNOFREE)
	asm_code("and DWORD PTR $mxcsr[rip], 0xFFFF9FFF",KNOFREE)
	asm_code("ldmxcsr $mxcsr[rip]",KNOFREE)
	asm_code("cvts"+*size+"2si rax, xmm0",KNOFREE)
	asm_code("pop $mxcsr[rip]",KNOFREE)
	asm_code("ldmxcsr $mxcsr[rip]",KNOFREE)
end sub

''=================== profiling ==============================================

private sub hProfileEmitSections()
	dim as integer previous_section = ctx.section

	ctx.section = SECTION_PROFILE_STRINGS
	if ctx.target = FB_COMPTARGET_DARWIN then
		asm_code(".section "+FB_PROFILE_DARWIN_SECT_STRS)
	elseif ctx.systemv then
		asm_code(".section "+FB_PROFILE_SECT_STRS+",""a""")
	else
		asm_code(".section "+FB_PROFILE_SECT_STRS+",""dr""")
	end if
	asm_code(".align 16")

	ctx.section = SECTION_PROFILE_DATA
	if ctx.target = FB_COMPTARGET_DARWIN then
		asm_code(".section "+FB_PROFILE_DARWIN_SECT_DATA)
	elseif ctx.systemv then
		asm_code(".section "+FB_PROFILE_SECT_DATA+",""aw""")
	else
		asm_code(".section "+FB_PROFILE_SECT_DATA+",""dw""")
	end if
	asm_code(".align 16")

	ctx.section = previous_section
end sub

private sub hProfileEmitModuleName( byref filename as string )
	dim as integer previous_section = ctx.section
	dim as string modulelbl = FB_PROFILE_MODULE_NAME+"0"

	ctx.section = SECTION_PROFILE_STRINGS
	asm_code( modulelbl+":" )
	asm_code(".ascii """+*hEscape(filename)+$"\0""")

	ctx.section = previous_section
end sub

private sub hProfileProcProlog()
	dim as string proflbl = FB_PROFILE_DATA_NAME + str(ctx.profprcnb)

	asm_info("init time entering proc ---------------------------------------")
	asm_code("add QWORD PTR "+PROFILE_REC_COUNT(proflbl)+", 1",KNOFREE)
	asm_code("push rax",KNOFREE)
	asm_code("push rdx",KNOFREE)
	asm_code("rdtsc",KNOFREE)
	asm_code("shl rdx,32",KNOFREE)
	asm_code("or rdx,rax",KNOFREE)
	asm_code("mov QWORD PTR "+PROFILE_REC_INIT0(proflbl)+", rdx",KNOFREE) ''put in init0
	asm_code("mov QWORD PTR "+PROFILE_REC_REINIT(proflbl)+", rdx",KNOFREE) ''put in init
	asm_code("pop rdx",KNOFREE)
	asm_code("pop rax",KNOFREE)
	asm_info("---------------------------------------------------------------")
end sub

private sub hProfileProcEpilog()
	dim as string proflbl = FB_PROFILE_DATA_NAME + str(ctx.profprcnb)

	asm_info("Calculate final time for procedure ------------------------------------------------------")
	'' RAX/RDX may contain return values, and RCX is used for elapsed time.
	asm_code("push rax",KNOFREE)
	asm_code("push rdx",KNOFREE)
	asm_code("push rcx",KNOFREE)
	asm_code("rdtsc",KNOFREE)
	asm_code("shl rdx,32",KNOFREE)
	asm_code("or rdx,rax",KNOFREE)
	asm_code("mov rcx, rdx",KNOFREE)
	asm_code("mov rax, QWORD PTR "+PROFILE_REC_INIT0(proflbl),KNOFREE) ''init0
	asm_code("sub rcx, rax",KNOFREE)
	asm_code("add QWORD PTR "+PROFILE_REC_GRANT_TOTAL(proflbl)+", rcx",KNOFREE) ''grand total
	asm_code("mov rax, QWORD PTR "+PROFILE_REC_REINIT(proflbl),KNOFREE) ''reinit
	asm_code("sub rdx, rax",KNOFREE)
	asm_code("add QWORD PTR "+PROFILE_REC_INTERNAL_TOTAL(proflbl)+", rdx",KNOFREE) ''internal total
	asm_code("pop rcx",KNOFREE)
	asm_code("pop rdx",KNOFREE)
	asm_code("pop rax",KNOFREE)
	asm_info("---------------------------------------------------------------")

end sub

private sub hProfileDoCall( byref pname as const string )
	dim as string proflbl = FB_PROFILE_DATA_NAME + str(ctx.profprcnb)

	asm_info("Calculate split time for procedure ------------------------------------------------------")
	asm_code("push rax",KNOFREE)
	asm_code("push rdx",KNOFREE)
	asm_code("rdtsc",KNOFREE)
	asm_code("shl rdx,32",KNOFREE)
	asm_code("or rdx,rax",KNOFREE)
	asm_code("mov rax, QWORD PTR "+PROFILE_REC_REINIT(proflbl),KNOFREE) ''reinit
	asm_code("sub rdx, rax",KNOFREE)
	asm_code("add QWORD PTR "+PROFILE_REC_INTERNAL_TOTAL(proflbl)+", rdx",KNOFREE) ''internal total
	asm_code("pop rdx",KNOFREE)
	asm_code("pop rax",KNOFREE)
	asm_info("---------------------------------------------------------------")
	asm_code("call " +pname,KNOALL)
	asm_info("init time returning in proc ---------------------------------------")
	asm_code("push rax",KNOFREE)
	asm_code("push rdx",KNOFREE)
	asm_code("rdtsc",KNOFREE)
	asm_code("shl rdx,32",KNOFREE)
	asm_code("or rdx,rax",KNOFREE)
	asm_code("mov QWORD PTR "+PROFILE_REC_REINIT(proflbl)+", rdx",KNOFREE)''reinit
	asm_code("pop rdx",KNOFREE)
	asm_code("pop rax",KNOFREE)
	asm_info("---------------------------------------------------------------")
end sub

private sub hProfileProcEmitData( byval proc as FBSYMBOL ptr)
	dim as string proflbl = FB_PROFILE_DATA_NAME + str(ctx.profprcnb)
	dim as string proclbl = FB_PROFILE_PROC_NAME + str(ctx.profprcnb)
	dim as string modulelbl = FB_PROFILE_MODULE_NAME+"0"
	dim as integer previous_section = ctx.section

	ctx.section = SECTION_PROFILE_STRINGS
	asm_code( proclbl + ":" )
	asm_code(".ascii """+*symbGetMangledName( proc )+$"\0""")

	ctx.section = SECTION_PROFILE_DATA
	asm_code(proflbl+":")

	'' if the record size changes, this must change too
	asm_code( ".quad " + str(PROFILE_REC_DATA_SIZE) + ", " + str(PROFILE_REC_DATA_ID) )
	asm_code( ".quad " + modulelbl )
	asm_code( ".quad " + proclbl )
	asm_code( ".quad 0, 0, 0, 0, 0, 0" )

	ctx.section = previous_section

	ctx.profprcnb+=1
end sub

''============================================================================

private function _emitbegin( ) as integer

	if( hFileExists( env.outf.name ) ) then
		if( kill( env.outf.name ) <> 0 ) then
			return FALSE
		end if
	end if

	env.outf.num = freefile
	if( open( env.outf.name, for binary, access read write, as #env.outf.num ) <> 0 ) then
		return FALSE
	end if

	'' A single invocation can compile several files. Each assembler
	'' starts with no knowledge of the previous file's last section.
	ctx.asm_section_name = ""
	ctx.proc_txt = ""
	ctx.head_txt = ""
	ctx.body_txt = ""
	ctx.foot_txt = ""
	ctx.profile_str=""
	ctx.profile_dat=""
	ctx.section = SECTION_HEAD
	'ctx.ctors = "" ''kept if to be added
	'ctx.dtors = ""
	ctx.ctorcount = 0
	ctx.dtorcount = 0
	ctx.roundfloat=false
	ctx.target=fbgetoption(FB_COMPOPT_TARGET) ''linux or windows
	ctx.systemv = ((env.target.options and FB_TARGETOPT_GAS64_SYSV_ABI) <> 0)
	ctx.opereg=0

	for ireg as integer = 0 to KREGUPPER
		reghandle(ireg)=KREGFREE
		regroom(ireg).status=KROOMFREE
		regroom(ireg).vreg = NULL
	next

	reghandle(KREG_RBP)=KREGRSVD ''rbp ''reserved, don't use -1 as vreg could be = -1 when not a reg (var, idx, etc)
	reghandle(KREG_RSP)=KREGRSVD ''rsp

	'' reg_allowed() expects the two scratch registers after the ABI arguments.
	static as integer sysv_regs(1 to GAS64_SYSTEMV_REGISTER_LIST_COUNT) => { _
		KREG_RDI, KREG_RSI, KREG_RDX, KREG_RCX, KREG_R8, KREG_R9, KREG_R10, KREG_R11 }
	static as integer win_regs(1 to GAS64_WINDOWS_REGISTER_LIST_COUNT) => { _
		KREG_RCX, KREG_RDX, KREG_R8, KREG_R9, KREG_R10, KREG_R11 }

	if ctx.systemv then
		const DEFAULT_STACK_BYTES = 8 * 1024 * 1024
		ctx.maxstack = DEFAULT_STACK_BYTES
		redim listreg(1 to ubound(sysv_regs))
		for i as integer = lbound(sysv_regs) to ubound(sysv_regs)
			listreg(i) = sysv_regs(i)
		next
	else
		ctx.maxstack = env.clopt.stacksize
		redim listreg(1 to ubound(win_regs))
		for i as integer = lbound(win_regs) to ubound(win_regs)
			listreg(i) = win_regs(i)
		next
	end if

	if( env.clopt.debuginfo = true ) then
		edbgemitheader_asm64( env.inf.name )
	else
		'' just in case we get a #cmdline that affects debug info code gen
		'' go ahead and ctxdbg / dbgstr / dbgstab
		ctxdbg.typecnt  = 1
		ctxdbg.strnb=-1
		ctxdbg.strmax=4
		redim dbgstr(0 to ctxdbg.strmax)
		ctxdbg.stabnb=-1
		ctxdbg.stabmax=4
		redim dbgstab(0 to ctxdbg.stabmax)
		ctxdbg.offst=1
		ctxdbg.lnum=-1
	end if

	asm_code( ".intel_syntax noprefix")
	cfi_windows_asm_code( ".cfi_sections .debug_frame")
	asm_section(".text")

	if env.clopt.profile = FB_PROFILE_OPT_CYCLES then
		hProfileEmitSections()
	end if

	return TRUE
end function
private sub hAddGlobalCtorDtor( byval proc as FBSYMBOL ptr )
	if( proc = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if
	const CTOR_DTOR_PRIORITY_MAX = 65535
	dim as string semantic_placement, semantic_priority, semantic_name

	if( symbGetIsFuncPtr( proc ) ) then
		exit sub
	end if

	if( symbGetIsGlobalCtor( proc ) ) then
		if symbGetProcIsEmitted(proc) then
			ctx.ctorcount += 1
			asm_info("Constructor name/prio="+*symbGetMangledName( proc )+" / "+str( symbGetProcPriority( proc ) ))
			if ctx.systemv=true andalso fbGetOption( FB_COMPOPT_OUTTYPE ) = FB_OUTTYPE_DYNAMICLIB then
				semantic_placement = ".init_array"
			else
				if symbGetProcPriority( proc )=0 then
					semantic_placement = ".ctors"
				else
					semantic_priority = str(CTOR_DTOR_PRIORITY_MAX-symbGetProcPriority(proc))
					semantic_placement = ".ctors." + semantic_priority
				end if
			end if
			asm_section(semantic_placement)
			asm_code(".align 8")
			semantic_name = *symbGetMangledName(proc)
			asm_code(".quad "+semantic_name)
			fbSemanticModelStartupEmission(proc, "constructor", "gas64", "section-entry", _
				semantic_priority, semantic_placement, semantic_name)
			asm_section(".text")
		end if
	elseif( symbGetIsGlobalDtor( proc ) ) then
		ctx.dtorcount += 1
		asm_info("Destructor name/prio="+*symbGetMangledName( proc )+" / "+str( symbGetProcPriority( proc ) ))
		if( env.clopt.target = FB_COMPTARGET_NETBSD ) then
			'' NetBSD walks finalizer arrays forwards, so reverse the priority.
			dim as integer priority = symbGetProcPriority( proc )
			if( priority = 0 ) then priority = CTOR_DTOR_PRIORITY_MAX
			semantic_priority = right("00000" + str(CTOR_DTOR_PRIORITY_MAX - priority), 5)
			semantic_placement = ".fini_array." + semantic_priority + ",""aw"",@fini_array"
		elseif ctx.systemv=true andalso fbGetOption( FB_COMPOPT_OUTTYPE ) = FB_OUTTYPE_DYNAMICLIB then
			semantic_placement = ".fini_array"
		else
			if symbGetProcPriority( proc )=0 then
				semantic_placement = ".dtors"
				else
				semantic_priority = str(CTOR_DTOR_PRIORITY_MAX-symbGetProcPriority(proc))
				semantic_placement = ".dtors." + semantic_priority
			end if
		end if
		asm_section(semantic_placement)
		asm_code(".align 8")
		semantic_name = *symbGetMangledName(proc)
		asm_code(".quad "+semantic_name)
		fbSemanticModelStartupEmission(proc, "destructor", "gas64", "section-entry", _
			semantic_priority, semantic_placement, semantic_name)
		asm_section(".text")
	end if
end sub
private sub _emitend( )
	dim as integer output_error = FALSE

	ctx.section = SECTION_FOOT

	'' the variables
	symbForEachGlobal( FB_SYMBCLASS_VAR, @hMaybeEmitGlobalVar )
	'' DATA array initializers can reference globals by taking their address,
	'' so they must be emitted after the other global declarations.
	irForEachDataStmt( @hEmitVariable )
	'' Global arrays for global ctors/dtors
	symbForEachGlobal( FB_SYMBCLASS_PROC, @hAddGlobalCtorDtor )

	''if float rounding is used check sse4_1 for using roundsd/roundss
	if ctx.roundfloat=true then
		'ctx.section = SECTION_HEAD
		asm_section(".bss")
		''as float rounding is used needs global variables
		if ctx.systemv then
			asm_code(".local $mxcsr")
			asm_code(".comm $mxcsr,8,8")
			asm_code(".local $sse41")
			asm_code(".comm $sse41,4,8")
		else
			asm_code(".lcomm $mxcsr,8,8")
			asm_code(".lcomm $sse41,4,8")
		end if

		''must be executed before the constructors and main
		if ctx.systemv=true andalso fbGetOption( FB_COMPOPT_OUTTYPE ) = FB_OUTTYPE_DYNAMICLIB then
			asm_section(".init_array")
		else
			asm_section(".ctors")
		end if
		asm_code(".align 8")
		asm_code(".quad $sse41_test")

		asm_section(".text")
		''is the processor having SSE4_1 feature ?
		asm_code("$sse41_test:")
		asm_code("push rbx",KNOFREE)
		asm_code("push rcx",KNOFREE)
		asm_code("push rdx",KNOFREE)
		asm_code("mov  eax, 1",KNOFREE)
		asm_code("cpuid",KNOFREE)
		asm_code("and ecx, 0b10000000000000000000",KNOFREE)
		asm_code("mov $sse41[rip], ecx",KNOFREE)
		asm_code("pop rdx",KNOFREE)
		asm_code("pop rcx",KNOFREE)
		asm_code("pop rbx",KNOFREE)
		asm_code("ret",KNOALL)
	end if

	if( env.clopt.profile = FB_PROFILE_OPT_CYCLES ) then
		hProfileEmitModuleName( env.inf.name )
	end if

	''write dbg data
	if( env.clopt.debuginfo = true ) then
		dim as string lname = *symbUniqueLabel( )
		dbg_addstab(,STAB_TYPE_SO,,lname)
		asm_code(".text")
		asm_code(lname+":")
		dbg_emitstab()
		dbg_emitstr()
	end if

	'' An empty GNU-stack section without the execute flag tells the ELF
	'' linker that this object needs no executable stack. Older linkers
	'' can treat a missing section as a request for one.
	if( fbTargetSupportsELF( ) ) then
		asm_section( ".note.GNU-stack,"""",@progbits" )
	end if

	' flush all sections to file
	if( put( #env.outf.num, , ctx.head_txt ) <> 0 ) then
		output_error = TRUE
	end if
	if( put( #env.outf.num, , ctx.body_txt ) <> 0 ) then
		output_error = TRUE
	end if
	if( put( #env.outf.num, , ctx.profile_str ) <> 0 ) then
		output_error = TRUE
	end if
	if( put( #env.outf.num, , ctx.profile_dat ) <> 0 ) then
		output_error = TRUE
	end if
	if( put( #env.outf.num, , ctx.foot_txt ) <> 0 ) then
		output_error = TRUE
	end if

	if( close( #env.outf.num ) <> 0 ) then
		output_error = TRUE
	end if

	env.outf.num = 0
	if( output_error ) then
		errReportEx( FB_ERRMSG_FILEACCESSERROR, env.outf.name, -1 )
	end if
end sub

private function _getoptionvalue( byval opt as IR_OPTIONVALUE ) as integer
	select case opt
		case IR_OPTIONVALUE_MAXMEMBLOCKLEN
			return 0
		case else
			errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
	end select
end function

private function _supportsop(byval op as integer,byval dtype as Integer) as integer
	select case as const( op )
	case AST_OP_SGN
		return typeGetClass( dtype ) <> FB_DATACLASS_FPOINT
	case AST_OP_RSQRT, AST_OP_RCP
		return FALSE
	case else
		return TRUE
	end select
end function
private function param_analyze_sysv(byval dtype as FB_DATATYPE, _
	byval struc as FBSYMBOL ptr,byref cptarg as integer, _
	byref cptint as integer,byref cptfloat as integer) as integer
	if( typeIsInteger128Scalar( dtype ) ) then
		if( cptint <= GAS64_SYSTEMV_INTEGER_ARG_REGISTERS - GAS64_REGISTER_PAIR ) then
			cptint += GAS64_REGISTER_PAIR
			return KPARAMRR
		end if
		cptarg += 1
		return KPARAMSK0
	end if

	if dtype<>FB_DATATYPE_STRUCT then
		if typeGetClass( dtype ) = FB_DATACLASS_FPOINT then
			if cptfloat<GAS64_SYSTEMV_FLOAT_ARG_REGISTERS then
				cptfloat+=1
				return KPARAMX1
			else
				cptarg+=1
				return KPARAMSK0
			end if
		else
			if cptint<GAS64_SYSTEMV_INTEGER_ARG_REGISTERS then
				cptint+=1
				return KPARAMR1
			else
				cptarg+=1
				return KPARAMSK0
			end if
		end if
	end if

	if( struc = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return KPARAMSK0
	end if

	dim as longint lgt = struc->lgt
	asm_info("subtype/lgt="+*symbGetMangledName(struc)+" "+str(lgt))
	if( lgt <= GAS64_REGISTER_PAIR_BYTES ) then
		select case as const hGetMagicStructNumber( struc )
			case KSTRUCT_R
				if cptint <GAS64_SYSTEMV_INTEGER_ARG_REGISTERS then
					cptint+=1
					return KPARAMR1
				end if
			case KSTRUCT_X
				if cptfloat <GAS64_SYSTEMV_FLOAT_ARG_REGISTERS then
					cptfloat+=1
					return KPARAMX1
				end if
			case KSTRUCT_RR
				if cptint <(GAS64_SYSTEMV_INTEGER_ARG_REGISTERS-1) then
					cptint += GAS64_REGISTER_PAIR
					return KPARAMRR
				end if
			case KSTRUCT_RX
				if cptint <GAS64_SYSTEMV_INTEGER_ARG_REGISTERS and _
				   cptfloat <GAS64_SYSTEMV_FLOAT_ARG_REGISTERS then
					cptint+=1
					cptfloat+=1
					return KPARAMRX
				end if
			case KSTRUCT_XR
				if cptint <GAS64_SYSTEMV_INTEGER_ARG_REGISTERS and _
				   cptfloat <GAS64_SYSTEMV_FLOAT_ARG_REGISTERS then
					cptfloat+=1
					cptint+=1
					return KPARAMXR
				end if
			case KSTRUCT_XX
				if cptfloat <(GAS64_SYSTEMV_FLOAT_ARG_REGISTERS-1) then
					cptfloat += GAS64_REGISTER_PAIR
					return KPARAMXX
				end if
		end select
	end if

	'' Structures larger than 16 bytes, or without enough compatible
	'' registers, are copied to the stack.
	return KPARAMSK0
end function

private function hWin64PassByValue( byval bytes as longint ) as integer
	'' These records occupy one integer argument slot, even a record
	'' containing only a SINGLE or DOUBLE. Other sizes use a pointer.
	select case bytes
	case GAS64_BYTE_BYTES, GAS64_WORD_BYTES, GAS64_DWORD_BYTES, GAS64_QWORD_BYTES
		return TRUE
	end select
	return FALSE
end function

private function param_analyze_windows(byval dtype as FB_DATATYPE, _
	byval struc as FBSYMBOL ptr,byval cptarg as integer) as integer

	var onstack = (cptarg > GAS64_WINDOWS_ARG_REGISTERS)
	if( dtype = FB_DATATYPE_STRUCT ) then
		if( struc = NULL ) then
			errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
			return KPARAMSK0
		end if
		if( hWin64PassByValue( struc->lgt ) ) then
			return iif( onstack, KPARAMSK1, KPARAMR1 )
		end if
	elseif( typeIsInteger128Scalar( dtype ) = FALSE ) then
		if( onstack ) then return KPARAMSK0
		return iif( typeGetClass( dtype ) = FB_DATACLASS_FPOINT, KPARAMX1, KPARAMR1 )
	end if

	'' The caller makes an aligned copy of a large record or a 128-bit integer.
	return iif( onstack, KPARAMSK3, KPARAMSK2 )
end function

'' ABI parameter classification must apply the complete ordered rule set.
''
private function param_analyze(byval dtype as FB_DATATYPE,byval struc as FBSYMBOL ptr _
	,byref cptarg as integer=0,byref cptint as integer=0,byref cptfloat as integer=0) as integer
	''used in hdocall and also in procallocarg but here do not update cptarg/cptint/cptfloat.....

	if ctx.systemv then
		'' LNX =================================================================================
		return param_analyze_sysv(dtype,struc,cptarg,cptint,cptfloat)
	else
''WDS ========================================================================
		cptarg+=1
		''to have the same code for WDS/LNX
		cptint=cptarg:cptfloat=cptarg
		return param_analyze_windows(dtype,struc,cptarg)
	end if
end function

private function hIsCLongDoubleType _
	( byval dtype as FB_DATATYPE, byval subtype as FBSYMBOL ptr ) as integer

	if( typeGetDtAndPtrOnly( dtype ) <> FB_DATATYPE_STRUCT ) then return FALSE
	if( subtype = NULL ) then return FALSE
	'' The source alias resolves to its byte-backed UDT during ABI lowering.
	var subtype_name = ucase( *symbGetName( subtype ) )
	return (subtype_name = "CLONGDOUBLE") orElse _
	       (subtype_name = "__CLONGDOUBLE_STORAGE")
end function

private function hUsesSystemVCAbi _
	( byval proc as FBSYMBOL ptr ) as integer

	if( (proc = NULL) orElse (ctx.systemv = FALSE) ) then return FALSE
	return (symbGetProcMode( proc ) = FB_FUNCMODE_CDECL)
end function

private sub reg_fillm _
	( _
		byval ofs as longint, _
		byval argreg as integer, _
		byval lgt as integer, _
		byval offst as integer = 0 _
	)

	if( (offst < 0) orelse (lgt <= offst) orelse (lgt - offst > GAS64_QWORD_BYTES) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	while( offst < lgt )
		var bytes = hArgPartBytes( lgt - offst )
		dim as const zstring ptr source
		select case as const bytes
		case GAS64_QWORD_BYTES
			source = regstrq( argreg )
		case GAS64_DWORD_BYTES
			source = regstrd( argreg )
		case GAS64_WORD_BYTES
			source = regstrw( argreg )
		case else
			source = regstrb( argreg )
		end select
		asm_code( "mov " + str( ofs + offst ) + "[rbp], " + *source )
		offst += bytes
		if( offst < lgt ) then
			asm_code( "shr " + *regstrq( argreg ) + ", " + str( bytes * GAS64_BYTE_BITS ) )
		end if
	wend
end sub

private function hTryRbpOffset( byref operand as string, byref adjusted as string, byval delta as integer ) as integer
	dim as integer bracket = instr( operand, "[rbp]" )
	if( bracket <= 1 ) then return FALSE
	if( bracket + len( "[rbp]" ) - 1 <> len( operand ) ) then return FALSE

	'' Only a plain numeric RBP displacement can be adjusted directly.
	dim as integer first_digit = 0
	if( operand[0] = asc("-") orelse operand[0] = asc("+") ) then
		first_digit = 1
	end if
	if( first_digit >= bracket - 1 ) then return FALSE
	for i as integer = first_digit to bracket - 2
		if( (operand[i] < asc("0")) orelse _
		    (operand[i] > asc("9")) ) then
			return FALSE
		end if
	next

	'' VALINT stops at the bracket. Keep the adjusted displacement
	'' within the signed 32-bit field accepted by the assembler.
	dim as longint ofs = valint( operand )
	if( (ofs < GAS64_SIGNED_DWORD_MIN - delta) orelse (ofs > GAS64_SIGNED_DWORD_MAX - delta) ) then return FALSE
	adjusted = str( ofs + delta ) + "[rbp]"
	return TRUE
end function

private sub reg_fillr _
	( _
		byval lgt as integer, _
		byref src as string, _
		byval argreg as integer, _
		byval reg2 as integer _
	)

	if( (lgt <= 0) orelse (lgt > GAS64_REGISTER_PAIR_BYTES) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	if lgt>GAS64_QWORD_BYTES then
		lgt-=GAS64_QWORD_BYTES
		dim as string adjusted_src
		if len(src)>0 andalso src[0]=asc("-") andalso _
		   hTryRbpOffset( src, adjusted_src, GAS64_QWORD_BYTES ) then
			''shortcut for move at address -xxx[rbp] + 8
			src=adjusted_src
		else
			asm_code("lea rax, "+src)
			asm_code("add rax, 8")
			src="[rax]"
		end if
	end if

	var bytes = hArgPartBytes( lgt )
	dim as string regdst = *regstrq( argreg )
	dim as string regsrc
	if( bytes < lgt ) then regsrc = *reg_tempo( )
	reg_transfer( argreg, reg2 )

	'' Keep the original address live while EAX collects the high bytes.
	dim as string operand = src
	if( bytes < lgt ) then
		asm_code( "lea " + regsrc + ", " + src )
		operand = "[" + regsrc + "]"
	end if

	select case as const bytes
	case GAS64_QWORD_BYTES
		asm_code( "mov " + regdst + ", QWORD PTR " + operand )
	case GAS64_DWORD_BYTES
		asm_code( "mov " + *regstrd( argreg ) + ", DWORD PTR " + operand )
	case GAS64_WORD_BYTES
		asm_code( "movzx " + regdst + ", WORD PTR " + operand )
	case else
		asm_code( "movzx " + regdst + ", BYTE PTR " + operand )
	end select

	var offst = bytes
	while( offst < lgt )
		bytes = hArgPartBytes( lgt - offst )
		'' After the initial DWORD or WORD, at most three bytes remain.
		if( bytes = GAS64_WORD_BYTES ) then
			asm_code( "movzx eax, WORD PTR " + str( offst ) + operand )
		else
			asm_code( "movzx eax, BYTE PTR " + str( offst ) + operand )
		end if
		asm_code( "shl rax, " + str( offst * GAS64_BYTE_BITS ) )
		asm_code( "or " + regdst + ", rax" )
		offst += bytes
	wend
end sub

private sub reg_fillx(byval lgt as integer,byref src as string,byval cptfloat as integer)
	if lgt>GAS64_QWORD_BYTES then
		lgt-=GAS64_QWORD_BYTES
		dim as string adjusted_src
		if len(src)>0 andalso src[0]=asc("-") andalso _
		   hTryRbpOffset( src, adjusted_src, GAS64_QWORD_BYTES ) then
			''shortcut for move at address -xxx[rbp] + 8
			src=adjusted_src
		else
			asm_code("lea rax, "+src)
			asm_code("add rax, 8")
			src="[rax]"
		end if
	end if

	if lgt=GAS64_DWORD_BYTES then
		asm_code("movd xmm"+Str(cptfloat-1)+", "+src)
	else
		asm_code("movq xmm"+Str(cptfloat-1)+", "+src)
	end if
end sub

private sub procallocarg_sysv_struct(byval sym as FBSYMBOL ptr, _
	byval paramtype as integer)

	if( sym = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	if paramtype=KPARAMSK0 then
		''byval structure passed by copy
		asm_info("ctx.ofs="+Str(ctx.ofs))
		sym->ofs=ctx.ofs
		if( hReserveStackSlot( ctx.ofs, sym->lgt ) = FALSE ) then exit sub
		asm_info("Linux stack ctx.ofs="+Str(ctx.ofs))
		exit sub
	end if

	''byval structure passed directly in a register
	asm_info("Copying byval parameter directly from register")
	dim as integer lgt=symbGetSizeOf(sym)
	asm_info("stk="+Str(ctx.stk))
	if( hReserveStackSlot( ctx.stk, lgt ) = FALSE ) then exit sub
	asm_info("stk91="+Str(ctx.stk))
	sym->ofs=-ctx.stk

	select case as const paramtype
		case KPARAMR1
			reg_fillm( sym->ofs, listreg(ctx.arginteg), lgt )
		case KPARAMRR
			reg_fillm( sym->ofs, listreg(ctx.arginteg - 1), GAS64_QWORD_BYTES )
			reg_fillm( sym->ofs, listreg(ctx.arginteg), lgt, GAS64_QWORD_BYTES )
		case KPARAMRX
			reg_fillm( sym->ofs, listreg(ctx.arginteg), GAS64_QWORD_BYTES )
			if (lgt-GAS64_QWORD_BYTES)<=GAS64_DWORD_BYTES then
				asm_code("movd "+Str(sym->ofs+GAS64_QWORD_BYTES)+"[rbp], xmm"+str(ctx.argfloat-1))
			else
				asm_code("movq "+Str(sym->ofs+GAS64_QWORD_BYTES)+"[rbp], xmm"+str(ctx.argfloat-1))
			end if
		case KPARAMXR
			if lgt=GAS64_DWORD_BYTES then
				asm_code("movd "+Str(sym->ofs)+"[rbp], xmm"+str(ctx.argfloat-1))
			else
				asm_code("movq "+Str(sym->ofs)+"[rbp], xmm"+str(ctx.argfloat-1))
			end if
			reg_fillm( sym->ofs, listreg(ctx.arginteg), lgt, GAS64_QWORD_BYTES )
		case KPARAMX1
			if lgt=GAS64_DWORD_BYTES then
				asm_code("movd "+Str(sym->ofs)+"[rbp], xmm"+str(ctx.argfloat-1))
			else
				asm_code("movq "+Str(sym->ofs)+"[rbp], xmm"+str(ctx.argfloat-1))
			end if
		case KPARAMXX
			asm_code("movq "+Str(sym->ofs)+"[rbp], xmm"+str(ctx.argfloat-GAS64_REGISTER_PAIR))
			if (lgt-GAS64_QWORD_BYTES)<=GAS64_DWORD_BYTES then
				asm_code("movd "+Str(sym->ofs+GAS64_QWORD_BYTES)+"[rbp], xmm"+str(ctx.argfloat-1))
			else
				asm_code("movq "+Str(sym->ofs+GAS64_QWORD_BYTES)+"[rbp], xmm"+str(ctx.argfloat-1))
			end if
	end select
end sub

private function hCallReserveStackCopy _
	( _
		byref stack_copy as longint, _
		byval bytes as longint _
	) as integer

	'' RBP is aligned after the prologue pushes the previous frame.
	'' Win64 indirect arguments need a 16-byte aligned temporary, even
	'' for records whose size is not a power of two.  Round the new
	'' distance below RBP, leaving the cursor unchanged on failure.
	const MASK as longint = GAS64_STACK_ALIGNMENT - 1
	const MAX_OFFSET = &h7FFFFFFFFFFFFFFFLL
	if( (stack_copy < 0) orelse (bytes <= 0) ) then return FALSE
	if( bytes > MAX_OFFSET - MASK - stack_copy ) then return FALSE

	stack_copy = (stack_copy + bytes + MASK) and (not MASK)
	return TRUE
end function

private sub procallocarg_windows_struct(byval sym as FBSYMBOL ptr, _
	byval paramtype as integer)

	if( sym = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	select case as const paramtype
		case KPARAMSK2,KPARAMSK3
			''byval structure passed by pointer
			asm_info("copying byval parameter from pointer data")
			asm_info("stk="+Str(ctx.stk))
			'' Give the local copy the same alignment as the incoming one.
			if( hCallReserveStackCopy( ctx.stk, sym->lgt ) = FALSE ) then
				errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
				exit sub
			end if
			asm_info("stk3="+Str(ctx.stk))
			sym->ofs=-ctx.stk
			if paramtype=KPARAMSK2 then
				''byval structure passed by pointer in register
				dim as string regstr=*regstrq(listreg(ctx.arginteg))
				memcopy(symbGetRealSize(sym),regstr,Str(sym->ofs)+"[rbp]",KUSE_MOV,KUSE_LEA)
			else
				''byval structure passed by pointer in memory
				memcopy(symbGetRealSize(sym),Str(ctx.ofs)+"[rbp]",Str(sym->ofs)+"[rbp]",KUSE_MOV,KUSE_LEA)
			end if

		case KPARAMR1
			sym->ofs = ctx.ofs
			if( ctx.variadic = FALSE ) then
				'' The Win64 home slot always holds a full argument register.
				asm_code( "mov QWORD PTR " + str(ctx.ofs) + "[rbp], " + *regstrq(listreg(ctx.arginteg)) )
			end if

		case else
			sym->ofs=ctx.ofs
	end select
end sub

'' Argument allocation keeps ABI class, size, and register state in one pass.
''
private sub _procallocarg( byval proc as FBSYMBOL ptr, byval sym as FBSYMBOL ptr )

	dim as integer lgt
	dim as integer dtype,paramtype
	dim subtype as FBSYMBOL Ptr

	if( sym = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	symbGetRealType( sym, dtype, subtype )

	asm_info("paramvar="+*symbGetMangledName( sym )+" real typ="+ typedumpToStr( dtype, subtype )+" symbgetsizeof="+Str(symbGetSizeOf( sym )))
	asm_info(symbdumpToStr(sym))

	asm_info("lgt="+Str(sym->lgt)+" real="+Str(symbGetRealSize( sym )))

	if ctx.systemv then
	''===============================
	''=========== LINUX =============
	''===============================

		if typeisptr(dtype)=false andalso symbisvaliststructarray( dtype,subtype)then
			asm_info("Canceling byval and forcing byref for CVA_GCC")
			'' SysV va_list is an array. An already indirect parameter
			'' must stay indirect when the array decays to a pointer.
			sym->attrib and= not FB_SYMBATTRIB_PARAMVARBYVAL
			sym->attrib or= FB_SYMBATTRIB_PARAMVARBYREF
		end if

		If( symbIsParamVarByVal( sym ) ) then
			''byval
		'asm_info("dt="+str(dtype))
		'asm_info("dtonly="+str(typeGetDtOnly(dtype)))
		'asm_info("dtdtand ptr="+str(typeGetDtAndPtrOnly(dtype)))
			if typeGetDtAndPtrOnly(dtype)= FB_DATATYPE_STRUCT then
				''byval structure
				if( hUsesSystemVCAbi( proc ) andalso _
				    hIsCLongDoubleType( dtype, subtype ) andalso _
				    (subtype->lgt = GAS64_SYSTEMV_LONG_DOUBLE_BYTES) ) then
					'' SysV C long double parameters occupy a 16-byte stack slot.
					paramtype = KPARAMSK0
				else
					paramtype=param_analyze(FB_DATATYPE_STRUCT,sym->subtype,,ctx.arginteg,ctx.argfloat )
				end if
				asm_info("KPARAM="+str(paramtype))
				procallocarg_sysv_struct(sym,paramtype)
			elseif( typeIsInteger128Scalar( dtype ) ) then
				paramtype = param_analyze( dtype, NULL, , ctx.arginteg, ctx.argfloat )
				if( paramtype = KPARAMRR ) then
					ctx.stk = (GAS64_INT128_BYTES + ctx.stk + GAS64_INT128_ALIGNMENT - 1) And _
					          (Not(GAS64_INT128_ALIGNMENT - 1))
					sym->ofs = -ctx.stk
					reg_fillm( sym->ofs, listreg(ctx.arginteg - 1), GAS64_QWORD_BYTES )
					asm_code( "mov QWORD PTR " + str( sym->ofs + GAS64_QWORD_BYTES ) + _
						"[rbp], " + *regstrq( listreg( ctx.arginteg ) ) )
				elseif( paramtype = KPARAMSK0 ) then
					sym->ofs = ctx.ofs
					ctx.ofs += GAS64_INT128_BYTES
				else
					asm_error( "128-bit parameter classification failed" )
				end if
			else
				''byval simple datatype
				lgt = symbGetSizeOf( sym )
				if typegetclass(dtype)=FB_DATACLASS_FPOINT then
					ctx.argfloat+=1
					if ctx.argfloat<=GAS64_SYSTEMV_FLOAT_ARG_REGISTERS then
						''otherwise already in memory
						asm_info("stk="+Str(ctx.stk))
						if( hReserveStackSlot( ctx.stk, lgt ) = FALSE ) then exit sub
						asm_info("stk93="+Str(ctx.stk))
						sym->ofs=-ctx.stk
						if lgt=GAS64_DWORD_BYTES then
							asm_code("movd "+Str(sym->ofs)+"[rbp], xmm"+str(ctx.argfloat-1))
						else
							asm_code("movq "+Str(sym->ofs)+"[rbp], xmm"+str(ctx.argfloat-1))
						end if
					else
						asm_info("Linux stack ctx.ofs2="+Str(ctx.ofs))
						sym->ofs=ctx.ofs
						ctx.ofs+=GAS64_QWORD_BYTES
					end if
				else
					ctx.arginteg+=1
					if ctx.arginteg<=GAS64_SYSTEMV_INTEGER_ARG_REGISTERS then
						asm_info("stk="+Str(ctx.stk))
						if( hReserveStackSlot( ctx.stk, lgt ) = FALSE ) then exit sub
						asm_info("stk94="+Str(ctx.stk))
						sym->ofs=-ctx.stk
						select case as const lgt
							case GAS64_BYTE_BYTES
								asm_code("mov BYTE PTR "+Str(sym->ofs)+"[rbp], "+*regstrb(listreg(ctx.arginteg)))
							case GAS64_WORD_BYTES
								asm_code("mov WORD PTR "+Str(sym->ofs)+"[rbp], "+*regstrw(listreg(ctx.arginteg)))
							case GAS64_DWORD_BYTES
								asm_code("mov DWORD PTR "+Str(sym->ofs)+"[rbp], "+*regstrd(listreg(ctx.arginteg)))
							case GAS64_QWORD_BYTES
								asm_code("mov QWORD PTR "+Str(sym->ofs)+"[rbp], "+*regstrq(listreg(ctx.arginteg)))
						end select
					else
						asm_info("Linux stack ctx.ofs3="+Str(ctx.ofs))
						sym->ofs=ctx.ofs
						ctx.ofs+=GAS64_QWORD_BYTES
					end if
				end if
			end if
		else
			''byref
			ctx.arginteg+=1
			lgt=GAS64_QWORD_BYTES
			if ctx.arginteg<=GAS64_SYSTEMV_INTEGER_ARG_REGISTERS then
				asm_info("stk="+Str(ctx.stk))
				if( hReserveStackSlot( ctx.stk, lgt ) = FALSE ) then exit sub
				asm_info("stk95="+Str(ctx.stk))
				sym->ofs=-ctx.stk
				asm_code("mov QWORD PTR "+Str(sym->ofs)+"[rbp], "+*regstrq(listreg(ctx.arginteg)))
			else
				asm_info("Linux stack ctx.ofs4="+Str(ctx.ofs))
				sym->ofs=ctx.ofs
				ctx.ofs+=GAS64_QWORD_BYTES
			end if
		end if
	else
		''===============================
		''========= windows =============
		''===============================
		ctx.ofs+=GAS64_QWORD_BYTES
		if( symbIsParamVarByVal( sym ) ) then
			''byval
			if typeGetDtAndPtrOnly(dtype)= FB_DATATYPE_STRUCT then
				''byval structure
				paramtype=param_analyze(FB_DATATYPE_STRUCT,sym->subtype,ctx.arginteg)
				asm_info("KPARAM="+str(paramtype))
				procallocarg_windows_struct(sym,paramtype)
			elseif( typeIsInteger128Scalar( dtype ) ) then
				''The caller passes a pointer to its 16-byte argument copy.
				paramtype=param_analyze(dtype,NULL,ctx.arginteg)
				asm_info("KPARAM="+str(paramtype))
				procallocarg_windows_struct(sym,paramtype)
			else
				''byval simple datatype
				lgt = symbGetSizeOf( sym )
				sym->ofs=ctx.ofs
				ctx.arginteg+=1
				if ctx.arginteg<=GAS64_WINDOWS_ARG_REGISTERS and ctx.variadic=false then
					if typegetclass(dtype)=FB_DATACLASS_FPOINT then
						''otherwise already in memory
						if lgt=GAS64_DWORD_BYTES then
							asm_code("movd "+Str(ctx.ofs)+"[rbp], xmm"+str(ctx.arginteg-1))
						else
							asm_code("movq "+Str(ctx.ofs)+"[rbp], xmm"+str(ctx.arginteg-1))
						end if
					else
						select case as const lgt
							case GAS64_BYTE_BYTES
								asm_code("mov BYTE PTR "+Str(ctx.ofs)+"[rbp], "+*regstrb(listreg(ctx.arginteg)))
							case GAS64_WORD_BYTES
								asm_code("mov WORD PTR "+Str(ctx.ofs)+"[rbp], "+*regstrw(listreg(ctx.arginteg)))
							case GAS64_DWORD_BYTES
								asm_code("mov DWORD PTR "+Str(ctx.ofs)+"[rbp], "+*regstrd(listreg(ctx.arginteg)))
							case GAS64_QWORD_BYTES
								asm_code("mov QWORD PTR "+Str(ctx.ofs)+"[rbp], "+*regstrq(listreg(ctx.arginteg)))
						end select
					end if
				end if
			end if
		else
			''byref
			ctx.arginteg+=1
			sym->ofs = ctx.ofs
			if ctx.arginteg<=GAS64_WINDOWS_ARG_REGISTERS and ctx.variadic=false then
				asm_code("mov QWORD PTR "+Str(ctx.ofs)+"[rbp], "+*regstrq(listreg(ctx.arginteg)))
			end if
		end if
	end if

	if( env.clopt.debuginfo = true ) then edbgemitprocarg_asm64(*sym)

end sub

private sub _procalloclocal( byval proc as FBSYMBOL ptr, byval sym as FBSYMBOL ptr )
	asm_info( "localvar " + *symbGetMangledName( sym ) )
	hEmitVariable( sym )
end sub

private sub _procAllocStaticVars( byval sym as FBSYMBOL ptr )
	ctx.section=SECTION_FOOT
	while( sym )
		select case( symbGetClass( sym ) )
		'' scope block? recursion..
		case FB_SYMBCLASS_SCOPE
			_procallocstaticvars( symbGetScopeSymbTbHead( sym ) )
		case FB_SYMBCLASS_VAR
			''  variable static
			if( symbIsStatic( sym ) ) then
				hMaybeEmitGlobalVar(sym)
			end if
		end select

		sym = symbGetNext( sym )
	wend
	'ctx.section=SECTION_HEAD
end sub

''=================================================
''KEEP THIS PROCEDURE as IT'S USED TO CALL CONVERT
''=================================================
private sub _setvregdatatype(byval v as IRVREG ptr,byval dtype as integer,byval subtype as FBSYMBOL Ptr)
	if( v = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if


	asm_info("in _setVregDataType v="+vregdumpfull(v))
	asm_info("dtype/subtype="+typedumpToStr(dtype,subtype))
	asm_info("dtype/subtype="+typedumpToStr(v->dtype,v->subtype))
	if( (v->dtype <> dtype) or (v->subtype <> subtype) ) then
		var temp0 = irhlAllocVreg( dtype, subtype )
		if( temp0 = NULL ) then
			errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
			exit sub
		end if
		_EmitConvert( temp0, v )
		*v = *temp0
	end if

end sub

private sub _emitlabel( byval label as FBSYMBOL ptr )
	if( label = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	if ctx.labelbranch2=label or ctx.labeljump=label then
		reg_branch(label)
	else
		asm_code(*symbGetMangledName( label )+":")
	end if

	if label->lbl.gosub then
		asm_code("sub rsp, " + str(GAS64_GOSUB_FRAME_BYTES) + " #stack for gosub")
	end if
end sub
private function hIsIndexScale( byval factor as longint ) as integer
	'' One needs no scale in the printed operand.
	return (factor > 1) andalso (factor <= GAS64_MAX_INDEX_SCALE) andalso _
	       ((factor and (factor - 1)) = 0)
end function

private sub hEmitScaledAdd( byref operand as const string, byval scale as longint )
	asm_code( "lea " + operand + ", [" + operand + "+" + operand + "*" + str( scale ) + "]" )
end sub

private sub prepare_idx(byval v1 as IRVREG ptr, byref op1 as string)

	dim as string regtempo
	if( (v1 = NULL) orelse (v1->vidx = NULL) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if
	dim byref idx as IRVREG = *v1->vidx
	'' An indirect index has no register of its own.  Its child must
	'' supply the address for the load below.
	if( (idx.sym = NULL) andalso (idx.reg = INVALID) andalso _
	    ((v1->mult <> 0) orelse (v1->sym = NULL)) ) then
		if( (idx.vidx = NULL) orelse (idx.vidx->reg = INVALID) ) then
			errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
			exit sub
		end if
	end if

	if v1->mult<>0 then
		if idx.sym=0 then
			if idx.reg <> INVALID then
				regtempo=*regstrq(reg_findreal(idx.reg))
			else
				regtempo=*regstrq(reg_findreal(idx.vidx->reg))
				asm_code("mov "+regtempo+", "+"["+regtempo+"]")
			end if
		else
			regtempo=*reg_tempo()
			if symbIsStatic(idx.sym) Or symbisshared(idx.sym) then
				if idx.typ=IR_VREGTYPE_IDX then
					asm_code("lea "+regtempo+", "+*symbGetMangledName(idx.sym)+"[rip+"+Str(idx.ofs)+"]")
				elseif idx.typ=IR_VREGTYPE_VAR then
					asm_code("mov "+regtempo+", "+*symbGetMangledName(idx.sym)+"[rip+"+Str(idx.ofs)+"]")
				else
					asm_error("prepare_IDX case idx.typ not handled 00")
				end if
				if idx.vidx then
					asm_code("mov "+regtempo+", ["+regtempo+"+"+*regstrq(reg_findreal(idx.vidx->reg))+"]")
				end if
			else
				asm_code("mov "+regtempo+", "+Str(idx.ofs)+"[rbp]")
			end if
		end if

		'' hOptConstIdxMult() can use the index register as both base and
		'' scaled index. Form that sum before adding the array address.
		if( hIsIndexScale( v1->mult ) ) then
			regtempo += "*" + str( v1->mult )
		elseif( v1->mult > 1 ) then
			if( hIsIndexScale( v1->mult - 1 ) = FALSE ) then
				errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
				exit sub
			end if
			hEmitScaledAdd( regtempo, v1->mult - 1 )
		end if

		if v1->sym=0 then
			op1=str(v1->ofs)+"["+regtempo+"]"
		elseif hIsNativeElfTlsSymbol(v1->sym) then
			dim as string regtempo2 = *reg_tempo()
			hLoadNativeElfTlsAddress( v1->sym, strptr(regtempo2), v1->ofs )
			asm_code("lea "+regtempo2+", ["+regtempo2+"+"+regtempo+"]")
			op1="["+regtempo2+"]"
		elseif symbIsStatic(v1->sym) Or symbisshared(v1->sym) then
			dim as string regtempo2
			regtempo2=*reg_tempo()
			asm_code("lea "+regtempo2+", "+*symbGetMangledName(v1->sym)+"[rip+"+Str(v1->ofs)+"]")
			asm_code("lea "+regtempo2+", "+"["+regtempo2+"+"+regtempo+"]")
			op1="["+regtempo2+"]"
		else
			op1=Str(v1->ofs)+"[rbp+"+regtempo+"]"
		end if

		return
	end if


	if v1->sym=0 then
		 ''format  (ofs= )[datatype]  vidx=<reg>  /// vidx=<var varname ofs
		if idx.sym=0 then
			''with vidx=<reg>
			' asm_info("vidx->reg="+str(v1->vidx->reg))
			if idx.reg <> INVALID then
				op1=Str(v1->ofs)+"["+*regstrq(reg_findreal(idx.reg))+"]"
				return
			else
				''2 levels of deref
				regtempo=*regstrq(reg_findreal(idx.vidx->reg))
				asm_code("mov "+regtempo+", "+"["+regtempo+"]")
				op1=Str(v1->ofs)+"["+regtempo+"]"
				return
			end if
		else
			''with vidx=<var varname ofs
			regtempo=*reg_tempo()
			if symbIsStatic(idx.sym) Or symbisshared(idx.sym) then
				asm_code("lea "+regtempo+", "+*symbGetMangledName(idx.sym)+"[rip+"+Str(idx.ofs)+"]")
				asm_code("mov "+regtempo+", "+"["+regtempo+"]") ' #NO"
				op1=Str(v1->ofs)+"["+regtempo+"]"
				return
			else
				asm_code("mov "+regtempo+", "+Str(idx.ofs)+"[rbp]")
				op1=Str(v1->ofs)+"["+regtempo+"]"
				return
			end if
		end if

	else
		''format  varname ofs1= [dt] vidx=<reg>  /// vidx=<var varname ofs
		regtempo=*reg_tempo()
		if hIsNativeElfTlsSymbol(v1->sym) then
			hLoadNativeElfTlsAddress( v1->sym, strptr(regtempo), v1->ofs )
		elseif symbIsStatic(v1->sym) Or symbisshared(v1->sym) then
			asm_code("lea "+regtempo+", "+*symbGetMangledName(v1->sym)+"[rip+"+Str(v1->ofs)+"]")' #NO"
		else
			asm_code("lea "+regtempo+", "+Str(v1->ofs)+"[rbp]")
		end if
		if idx.typ=IR_VREGTYPE_REG then
			op1="["+regtempo+"+"+*regstrq(reg_findreal(idx.reg))+"]"
			return
		elseif idx.typ=IR_VREGTYPE_VAR then
			if( idx.sym = NULL ) then
				errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
				exit sub
			end if

			if symbIsStatic(idx.sym) Or symbisshared(idx.sym) then
				asm_code("add "+regtempo+", "+*symbGetMangledName(idx.sym)+"[rip+"+Str(idx.ofs)+"]")
			else
				asm_code("add "+regtempo+","+Str(idx.ofs)+"[rbp]")
			end if
			op1="["+regtempo+"]"
			return
		end if
	end if
	asm_error("prepare_IDX case not handled 01")
	if op1="" then op1="X X" '''to avoid crashes
end sub
private function hgetbopcode(byval op as Integer) as const zstring ptr

	select case as const( op )
		case AST_OP_ADD
			function = @"add"
		case AST_OP_SUB
			function = @"sub"
		case AST_OP_MUL
			function = @"mul"
		case AST_OP_DIV
			function = @"div"
		case AST_OP_INTDIV
			function = @"intdiv"
		case AST_OP_MOD
			function = @"mod"
		case AST_OP_SHL
			function = @"shl"
		case AST_OP_SHR
			function = @"ashr"
		case AST_OP_AND
			function = @"and"
		case AST_OP_OR
			function = @"or"
		case AST_OP_XOR
			function = @"xor"
		case AST_OP_EQ
			function = @"icmp eq"
		case AST_OP_NE
			function = @"icmp ne"
		case AST_OP_GT
			function = @"icmp sgt"
		case AST_OP_LT
			function = @"icmp slt"
		case AST_OP_GE
			function = @"icmp sge"
		case AST_OP_LE
			function = @"icmp sle"
		case AST_OP_EQV
			function = @"eqv"
		case AST_OP_IMP
			function = @"imp"
		case AST_OP_JMP
			function = @"jmp"
		case AST_OP_JEQ
			function = @"je"
		case AST_OP_JGT
			function = @"jgt"
		case AST_OP_JLT
			function = @"jlt"
		case AST_OP_JNE
			function = @"jne"
		case AST_OP_JGE
			function = @"jge"
		case AST_OP_JLE
			function = @"jle"
		case AST_OP_CALL
			function = @"call"
		case else
			function =@"bop unknown"
	end select

end function
private sub restore_vrreg(byval vr as IRVREG ptr, byval vrreg as integer)
	if( (vr = NULL) orelse (vrreg < 0) orelse (vrreg > KREGUPPER) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	ctx.opereg=vrreg
	ctx.opepass=1
	'' IR may reuse an operand's virtual ID for the result. Keep only the
	'' physical register containing the new value; an old mapping would make
	'' reg_findreal select stale data during the following store or call.
	for regnum as integer = 0 to KREGUPPER
		if (regnum <> vrreg) andalso (reghandle(regnum) = vr->reg) then
			reghandle(regnum) = KREGFREE
		end if
	next
	reghandle(vrreg)=vr->reg
end sub

private sub hGetFloatRelRecipe _
	( _
		byval op as integer, _
		byval label as FBSYMBOL ptr, _
		byval options as IR_EMITOPT, _
		byref lname1 as string, _
		byref lname2 as string, _
		byref parity as string, _
		byref jmpcode as const zstring ptr, _
		byref swapregs as integer, _
		byref swapinit as integer _
	)

	swapregs = FALSE
	swapinit = FALSE
	parity = ""

	if( label = NULL ) then
		lname1 = *symbUniqueLabel( )

		if( (options and IR_EMITOPT_REL_DOINVERSE) = 0 ) then
			'' Result = ( a op b )
			select case op
			case AST_OP_EQ
				if( env.clopt.fpmode <> FB_FPMODE_FAST ) then
					lname2 = *symbUniqueLabel( )
					parity = "jp "+lname2
				end if
				jmpcode=@"je "
			case AST_OP_NE
				if( env.clopt.fpmode <> FB_FPMODE_FAST ) then
					parity = "jp "+lname1
				end if
				jmpcode=@"jne "
			case AST_OP_GT
				jmpcode=@"ja "
			case AST_OP_LT
				swapregs = TRUE
				jmpcode=@"ja "
			case AST_OP_GE
				jmpcode=@"jae "
			case AST_OP_LE
				swapregs = TRUE
				jmpcode=@"jae "
			end select
		else
			'' Result = !( a op b )
			select case op
			case AST_OP_EQ
				if( env.clopt.fpmode <> FB_FPMODE_FAST ) then
					parity = "jp "+lname1
				end if
				jmpcode=@"jne "
			case AST_OP_NE
				if( env.clopt.fpmode <> FB_FPMODE_FAST ) then
					lname2 = *symbUniqueLabel( )
					parity = "jp "+lname2
				end if
				jmpcode=@"je "
			case AST_OP_GT
				swapinit = TRUE
				jmpcode=@"ja "
			case AST_OP_LT
				swapregs = TRUE
				swapinit = TRUE
				jmpcode=@"ja "
			case AST_OP_GE
				swapinit = TRUE
				jmpcode=@"jae "
			case AST_OP_LE
				swapregs = TRUE
				swapinit = TRUE
				jmpcode=@"jae "
			end select
		end if
	else
		if( (options and IR_EMITOPT_REL_DOINVERSE) <> 0 ) then
			'' if !( a op b ) then goto exit_label
			select case op
			case AST_OP_EQ
				if( env.clopt.fpmode <> FB_FPMODE_FAST ) then
					parity = "jp "+*symbGetMangledName( label )
				end if
				jmpcode=@"jne "
			case AST_OP_NE
				if( env.clopt.fpmode <> FB_FPMODE_FAST ) then
					lname2 = *symbUniqueLabel( )
					parity = "jp "+lname2
				end if
				jmpcode=@"je "
			case AST_OP_GT
				jmpcode=@"jbe "
			case AST_OP_LT
				swapregs = TRUE
				jmpcode=@"jbe "
			case AST_OP_GE
				jmpcode=@"jb "
			case AST_OP_LE
				swapregs = TRUE
				jmpcode=@"jb "
			end select
		else
			'' if ( a op b ) then goto exit_label
			select case op
			case AST_OP_EQ
				if( env.clopt.fpmode <> FB_FPMODE_FAST ) then
					lname2 = *symbUniqueLabel( )
					parity = "jp "+lname2
				end if
				jmpcode=@"je "
			case AST_OP_NE
				if( env.clopt.fpmode <> FB_FPMODE_FAST ) then
					parity = "jp "+*symbGetMangledName( label )
				end if
				jmpcode=@"jne "
			case AST_OP_GT
				jmpcode=@"ja "
			case AST_OP_LT
				swapregs = TRUE
				jmpcode=@"ja "
			case AST_OP_GE
				jmpcode=@"jae "
			case AST_OP_LE
				swapregs = TRUE
				jmpcode=@"jae "
			end select
		end if
	end if
end sub

private sub hEmitFloatRelational _
	( _
		byval op as integer, _
		byval vr as IRVREG ptr, _
		byval vrreg as integer, _
		byref source0 as string, _
		byref source1 as string, _
		byref movmem as string, _
		byref compreg as string, _
		byval label as FBSYMBOL ptr, _
		byval options as IR_EMITOPT _
	)

	dim as string lname1,lname2,parity
	dim as const zstring ptr jmpcode
	dim as integer swapregs,swapinit

	hGetFloatRelRecipe( op, label, options, lname1, lname2, parity, _
		jmpcode, swapregs, swapinit )

	'' Initialize default return value.
	if( label = NULL ) then
		if( swapinit ) then
			asm_code("mov "+*regstrq(vrreg)+", 0")
		else
			asm_code("mov "+*regstrq(vrreg)+", -1")
		end if
	end if

	if( swapregs ) then
		swap source0,source1
	end if

	if source0[0]<>asc("x") then
		'' ucomis[sd] requires its first operand in an XMM register.
		asm_code(movmem+"xmm2, "+source0)
		source0="xmm2"
	end if
	asm_code(compreg+source0+", "+source1)

	if( len(parity) > 0 ) then
		asm_code( parity )
	end if

	if label=NULL then
		asm_code(*jmpcode+lname1)
	else
		asm_code(*jmpcode+*symbGetMangledName( label ))
		reg_mark(label)
	end if

	'' Even in precise mode lname2 can be empty.
	if( len(lname2) > 0 ) then
		asm_code(lname2+":")
	end if

	if( label = NULL ) then
		if( swapinit ) then
			asm_code("mov "+*regstrq(vrreg)+", -1")
		else
			asm_code("xor "+*regstrq(vrreg)+", "+*regstrq(vrreg))
		end if
		restore_vrreg(vr,vrreg)
		asm_code(lname1+":")
	end if
end sub

'' Floating-point binary operations share register preparation and result handling.
''
private sub bop_float( _
	byval op as integer, _
	byref v1 as IRVREG, _
	byref v2 as IRVREG, _
	byval vr as IRVREG ptr, _
	byref op1 as string, _
	byref op2 as string, _
	byval label as FBSYMBOL ptr, _
	byval options as IR_EMITOPT _
	)

	dim as string movreg,movmem,compreg,immreg,opereg
	dim as string source0,source1
	dim as integer vrreg
	dim as FB_DATATYPE v1dtype

	if vr<>0 then
		vrreg=reg_findfree(vr->reg)
	end if
	v1dtype=typeGetDtAndPtrOnly( v1.dtype )
	if v1dtype=FB_DATATYPE_DOUBLE then
		movreg="movq ":movmem="movsd ":compreg="ucomisd ":immreg="rax"
		opereg="d "
	else
		movreg="movd ":movmem="movss ":compreg="ucomiss ":immreg="eax"
		opereg="s "
	end if

	if v1.typ=IR_VREGTYPE_REG then
		asm_code(movreg+"xmm0, "+op1)
		source0="xmm0"
	elseif v1.typ=IR_VREGTYPE_IMM then
		asm_code("mov "+immreg+", "+op1)
		asm_code(movreg+"xmm0, "+immreg)
		source0="xmm0"
	else
		source0=op1
	end if

	if v2.typ=IR_VREGTYPE_REG then
		asm_code(movreg+"xmm1, "+op2)
		source1="xmm1"
	elseif v2.typ=IR_VREGTYPE_IMM then
		asm_code("mov "+immreg+", "+op2)
		asm_code(movreg+"xmm1, "+immreg)
		source1="xmm1"
	else
		source1=op2
	end if

	select case op
		case AST_OP_FIRST_RELATIONAL to AST_OP_LAST_RELATIONAL
			hEmitFloatRelational( op, vr, vrreg, source0, source1, _
				movmem, compreg, label, options )

		case AST_OP_ADD,AST_OP_SUB,AST_OP_MUL,AST_OP_DIV,AST_OP_ATAN2
		'' Comparisons can branch directly. Arithmetic must have a result.
		if( vr = NULL ) then
			errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
			exit sub
		end if

			if source0[0]<>asc("x") then
				asm_code(movmem+"xmm0, "+source0)
			End If

			if op = AST_OP_ATAN2 then
				if source1[0]<>asc("x") then
					asm_code(movmem+"xmm1, "+source1)
				End If
				if v1dtype=FB_DATATYPE_DOUBLE then
					save_call("atan2",vr,vrreg)
					asm_code("movq "+*regstrq(vrreg)+", xmm0")
				else
					save_call("atan2f",vr,vrreg)
					asm_code("movd "+*regstrq(vrreg)+", xmm0")
				end if
			else
				select case op
					case AST_OP_ADD
						opereg="adds"+opereg
					case AST_OP_SUB
						opereg="subs"+opereg
					case AST_OP_MUL
						opereg="muls"+opereg
					case AST_OP_DIV
						opereg="divs"+opereg
				end select
				if v2.typ=IR_VREGTYPE_REG then
					asm_code(opereg+"xmm0, "+source1,KNOFREE)
				else
					asm_code(opereg+"xmm0, "+source1)
				end if

				if vr->dtype=FB_DATATYPE_DOUBLE then
					if v1dtype=FB_DATATYPE_SINGLE then
						asm_code("cvtss2sd xmm0, xmm0",KNOFREE)
					end if
					asm_code("movq "+*regstrq(vrreg)+", xmm0")
				else
					asm_code("movd "+*regstrd(vrreg)+", xmm0")
				end if
				restore_vrreg(vr,vrreg)
			end if
		case else
			asm_error("in bop float needs to be coded : "+ *hGetBopCode(op))
	end select

end sub
private sub optim_mult( byref op1 as string, byref op2 as string, byref v2 as const IRVREG )
	if( v2.typ <> IR_VREGTYPE_IMM ) then
		asm_code( "imul " + op1 + ", " + op2 )
		exit sub
	end if

	'' Test the full IR constant even when the compiler runs on a 32-bit host.
	dim as longint factor = v2.value.i
	select case factor
	case -1, -2
		asm_code( "neg " + op1 )
		if( factor <> -1 ) then asm_code( "shl " + op1 + ", 1" )
		exit sub
	case 1 to GAS64_MUL_SMALL_IMMEDIATE_MAX
		'' For even factors first try LEA for half the multiplier,
		'' then double the result. Other constants use IMUL directly.
		if( (factor and 1) = 0 ) then factor shr= 1
		if( hIsIndexScale( factor - 1 ) ) then
			hEmitScaledAdd( op1, factor - 1 )
			if( factor <> v2.value.i ) then asm_code( "add " + op1 + ", " + op1 )
			exit sub
		end if
	end select

	asm_code( "imul " + op1 + ", " + op2 )
end sub

private function hBopMemoryPrefix( byval dtype as FB_DATATYPE ) as string
	select case dtype
	case FB_DATATYPE_INTEGER, FB_DATATYPE_UINT, FB_DATATYPE_LONGINT, _
	     FB_DATATYPE_ULONGINT, FB_DATATYPE_ENUM, FB_DATATYPE_DOUBLE
		return "QWORD PTR "
	case FB_DATATYPE_LONG, FB_DATATYPE_ULONG, FB_DATATYPE_SINGLE
		return "DWORD PTR "
	case FB_DATATYPE_SHORT, FB_DATATYPE_USHORT
		return "WORD PTR "
	case FB_DATATYPE_BYTE, FB_DATATYPE_UBYTE, FB_DATATYPE_BOOLEAN, _
	     FB_DATATYPE_CHAR
		return "BYTE PTR "
	case else
		asm_error( "BOP datatype not handled: " + typedumpToStr( dtype, 0 ) )
		return ""
	end select
end function

private function hBopRegisterName _
	( _
		byval regnum as integer, _
		byval dtype as FB_DATATYPE _
	) as string

	select case dtype
	case FB_DATATYPE_INTEGER, FB_DATATYPE_UINT, FB_DATATYPE_LONGINT, _
	     FB_DATATYPE_ULONGINT, FB_DATATYPE_ENUM, FB_DATATYPE_DOUBLE
		return *regstrq( regnum )
	case FB_DATATYPE_LONG, FB_DATATYPE_ULONG, FB_DATATYPE_SINGLE
		return *regstrd( regnum )
	case FB_DATATYPE_SHORT, FB_DATATYPE_USHORT
		return *regstrw( regnum )
	case FB_DATATYPE_BYTE, FB_DATATYPE_UBYTE, FB_DATATYPE_BOOLEAN, _
	     FB_DATATYPE_CHAR
		return *regstrb( regnum )
	case else
		asm_error( "BOP register datatype not handled: " + _
		           typedumpToStr( dtype, 0 ) )
		return ""
	end select
end function

'' PTR operands can use an index register or a folded absolute address in ofs.
'' Scalar source formatters share this spelling so a folded address does not
'' require a fabricated register or a dereference of a missing vidx.
private function hPointerOperand(byval vreg as IRVREG ptr) as string
	if( vreg = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return ""
	end if
	if( vreg->vidx = NULL ) then return "[" + str(vreg->ofs) + "]"
	return str(vreg->ofs) + "[" + *regstrq(reg_findreal(vreg->vidx->reg)) + "]"
end function

private function hIsNativeElfTlsSymbol(byval sym as FBSYMBOL ptr) as integer
	function = FALSE
	if( sym = NULL ) then exit function
	function = symbIsThreadLocalC(sym) andalso _
	           (env.clopt.target = FB_COMPTARGET_LINUX) andalso (ctx.systemv <> 0)
	if( fbGetOption( FB_COMPOPT_OUTTYPE ) = FB_OUTTYPE_DYNAMICLIB ) then _
		function = FALSE
end function

private function hNativeElfTlsOperand _
	( _
		byval sym as FBSYMBOL ptr, _
		byval ofs as longint _
	) as string
	dim as string result = "fs:" + *symbGetMangledName(sym) + "@TPOFF"
	if( ofs > 0 ) then
		result += "+" + str(ofs)
	elseif( ofs < 0 ) then
		result += str(ofs)
	end if
	function = result
end function

private sub hLoadNativeElfTlsAddress _
	( _
		byval sym as FBSYMBOL ptr, _
		byval regname as const zstring ptr, _
		byval ofs as longint _
	)
	asm_code("mov " + *regname + ", OFFSET " + *symbGetMangledName(sym) + "@TPOFF")
	asm_code("add " + *regname + ", QWORD PTR fs:0")
	if( ofs <> 0 ) then asm_code("add " + *regname + ", " + str(ofs))
end sub

private sub hBopLoadOperand _
	( _
		byref vreg as IRVREG, _
		byval dtype as FB_DATATYPE, _
		byref operand as string, _
		byref prefix as string, _
		byref setup_code as string, _
		byref operand_reg as integer _
	)

	operand = ""
	setup_code = ""
	operand_reg = KNOTFOUND

	select case vreg.typ
	case IR_VREGTYPE_REG
		operand_reg = reg_findreal( vreg.reg )
		operand = hBopRegisterName( operand_reg, dtype )
		prefix = ""

	case IR_VREGTYPE_IDX
		prepare_idx( @vreg, operand)

	case IR_VREGTYPE_PTR
		operand = hPointerOperand(@vreg)

	case IR_VREGTYPE_OFS
		operand = *symbGetMangledName( vreg.sym ) + _
		          "[rip+" + str( vreg.ofs ) + "]"

	case IR_VREGTYPE_IMM
		if( typeGetClass( vreg.dtype ) = FB_DATACLASS_FPOINT ) then
			operand = hFloatToHex_asm64( vreg.value.f, vreg.dtype, 0 )
		else
			if( dtype = FB_DATATYPE_BOOLEAN ) then
				if( vreg.value.i <> 0 ) then
					vreg.value.i = 1
				end if
			end if
			operand = str( vreg.value.i )
		end if
		prefix = ""

	case IR_VREGTYPE_VAR
		if( vreg.sym = NULL ) then
			operand = str( vreg.ofs ) + "[rbp]"
		elseif( hIsNativeElfTlsSymbol( vreg.sym ) ) then
			operand = hNativeElfTlsOperand( vreg.sym, vreg.ofs )
		elseif( ctx.systemv andalso _
		    (fbGetOption( FB_COMPOPT_OUTTYPE ) = FB_OUTTYPE_DYNAMICLIB) andalso _
		    symbIsCommon( vreg.sym ) ) then
			dim as integer temp_reg = reg_findtemp( )
			dim as string reg_name = *regstrq( temp_reg )
			setup_code = "mov " + reg_name + ", " + _
			             *symbGetMangledName( vreg.sym ) + "@GOTPCREL[rip]"
			operand = "[" + reg_name + "]"
		elseif( symbIsStatic( vreg.sym ) or symbIsShared( vreg.sym ) ) then
			operand = *symbGetMangledName( vreg.sym ) + _
			          "[rip+" + str( vreg.ofs ) + "]"
		else
			operand = str( vreg.ofs ) + "[rbp]"
		end if

	case else
		asm_error( "BOP operand vreg type not handled" )
	end select
end sub

private sub hBopMaterializeOperand _
	( _
		byref vreg as IRVREG, _
		byval dtype as FB_DATATYPE, _
		byval regnum as integer, _
		byref operand as string _
	)

	if( vreg.typ = IR_VREGTYPE_OFS ) then
		dim as string reg_name = *regstrq( regnum )
		asm_code( "lea " + reg_name + ", " + operand )
		operand = reg_name
	else
		dim as string reg_name = hBopRegisterName( regnum, dtype )
		asm_code( "mov " + reg_name + ", " + operand )
		operand = reg_name
	end if
end sub

private sub hBopMaterializeLargeImmediate _
	( _
		byref v2 as const IRVREG, _
		byval dtype as FB_DATATYPE, _
		byref operand as string _
	)

	if( v2.typ <> IR_VREGTYPE_IMM ) then
		exit sub
	end if

	if( (v2.value.i >= GAS64_SIGNED_DWORD_MIN) andalso _
	    (v2.value.i < GAS64_SIGNED_DWORD_LIMIT) ) then
		exit sub
	end if

	if( (v2.value.i >= 0) andalso _
	    (v2.value.i < GAS64_UNSIGNED_DWORD_LIMIT) ) then
		asm_code( "mov eax, " + str( v2.value.i ) )
	else
		asm_code( "mov rax, " + str( v2.value.i ) )
	end if

	operand = hBopRegisterName( KREG_RAX, dtype )
end sub

private sub hBopPrepareIntegerOperands _
	( _
		byval op as integer, _
		byref v1 as IRVREG, _
		byref v2 as IRVREG, _
		byref vr as IRVREG ptr, _
		byval dtype as FB_DATATYPE, _
		byref op1 as string, _
		byref op2 as string, _
		byval prefix1 as string, _
		byval prefix2 as string, _
		byref op1prev as string, _
		byref vrreg as integer, _
		byref vrreg2 as integer, _
		byref vrtempo as IRVREG ptr _
	)

	op1 = prefix1 + op1
	op2 = prefix2 + op2

	if( vr <> NULL ) then
		if( v1.typ = IR_VREGTYPE_REG ) then
			vr->reg = v1.reg
		else
			vrreg = reg_findfree( vr->reg )
			hBopMaterializeOperand( v1, dtype, vrreg, op1 )
		end if

		if( v2.typ = IR_VREGTYPE_OFS ) then
			vrreg2 = reg_findtemp( )
			hBopMaterializeOperand( v2, dtype, vrreg2, op2 )
		end if
	elseif( v1.typ = IR_VREGTYPE_OFS ) then
		vrreg2 = reg_findtemp( )
		hBopMaterializeOperand( v1, dtype, vrreg2, op1 )
		if( v2.typ = IR_VREGTYPE_OFS ) then
			'' Both operands denote addresses. Leaving the right offset as
			'' memory would compare against the bytes stored at that address.
			var right_reg = reg_findtemp()
			hBopMaterializeOperand(v2, dtype, right_reg, op2)
		end if
	elseif( (op = AST_OP_MUL) andalso _
	        (v1.typ <> IR_VREGTYPE_REG) ) then
		vr = irhlAllocVreg( FB_DATATYPE_INTEGER, NULL )
		vrreg = reg_findfree( vr->reg )
		op1prev = op1
		hBopMaterializeOperand( v1, dtype, vrreg, op1 )
	elseif( (v2.typ <> IR_VREGTYPE_REG) andalso _
	        (v2.typ <> IR_VREGTYPE_IMM) ) then
		'' x86 does not allow both operands of this instruction to be memory.
		vrtempo = irhlAllocVreg( dtype, NULL )
		vrreg = reg_findfree( vrtempo->reg )
		hBopMaterializeOperand( v2, dtype, vrreg, op2 )
	end if

	'' Division puts the dividend in RAX and loads an immediate divisor
	'' into its own register, including values outside the DWORD range.
	if( (op <> AST_OP_INTDIV) andalso (op <> AST_OP_MOD) ) then
		hBopMaterializeLargeImmediate( v2, dtype, op2 )
	end if
end sub

private function hBopMoveToAccumulator _
	( _
		byval dtype as FB_DATATYPE, _
		byval operand as string _
	) as string

	dim as string result = hBopRegisterName( KREG_RAX, dtype )
	asm_code( "mov " + result + ", " + operand )
	function = result
end function

private sub hBopEmitSimple _
	( _
		byval op as integer, _
		byref v2 as const IRVREG, _
		byval vr as IRVREG ptr, _
		byval vrreg as integer, _
		byref op1 as string, _
		byval op2 as string, _
		byval op1prev as string _
	)

	select case as const( op )
	case AST_OP_ADD
		if( op2 = "1" ) then
			asm_code( "inc " + op1 )
		elseif( op2 = "-1" ) then
			asm_code( "dec " + op1 )
		else
			asm_code( "add " + op1 + ", " + op2 )
		end if
	case AST_OP_AND
		asm_code( "and " + op1 + ", " + op2 )
	case AST_OP_OR
		asm_code( "or " + op1 + ", " + op2 )
	case AST_OP_XOR
		asm_code( "xor " + op1 + ", " + op2 )
	case AST_OP_SUB
		if( op2 = "1" ) then
			asm_code( "dec " + op1 )
		elseif( op2 = "-1" ) then
			asm_code( "inc " + op1 )
		else
			asm_code( "sub " + op1 + ", " + op2 )
		end if
	case AST_OP_MUL
		optim_mult( op1, op2, v2 )
		if( op1prev <> "" ) then
			asm_code( "mov " + op1prev + ", " + op1 )
		end if
	end select

	if( (vr <> NULL) andalso _
		((op <> AST_OP_MUL) orelse (op1prev = "")) ) then
		'' A multiply whose first operand was materialized keeps its result
		'' in the allocated register.  Re-establish that mapping after the
		'' materializing move has released the register from the liveness map.
		restore_vrreg( vr, vrreg )
	end if
end sub

private sub hBopEmitImp _
	( _
		byval vr as IRVREG ptr, _
		byval dtype as FB_DATATYPE, _
		byref op1 as string, _
		byref op2 as string _
	)

	if( vr <> NULL ) then
		if( dtype = FB_DATATYPE_BOOLEAN ) then
			asm_code( "xor " + op1 + ", 1" )
		else
			asm_code( "not " + op1 )
		end if

		op2 = hBopMoveToAccumulator( dtype, op2 )
		asm_code( "or " + op1 + ", " + op2 )
	else
		dim as string result = hBopMoveToAccumulator( dtype, op1 )

		if( dtype = FB_DATATYPE_BOOLEAN ) then
			asm_code( "xor " + result + ", 1" )
		else
			asm_code( "not " + result )
		end if

		asm_code( "or " + result + ", " + op2 )
		asm_code( "mov " + op1 + ", " + result )
	end if
end sub

private sub hBopEmitEqv _
	( _
		byval dtype as FB_DATATYPE, _
		byval op1 as string, _
		byval op2 as string _
	)

	dim as string result = hBopMoveToAccumulator( dtype, op2 )
	asm_code( "xor " + result + ", " + op1 )

	if( dtype = FB_DATATYPE_BOOLEAN ) then
		asm_code( "xor " + result + ", 1" )
	else
		asm_code( "not " + result )
	end if

	asm_code( "mov " + op1 + ", " + result )
end sub

private function hBopCompareSuffix _
	( _
		byval op as integer, _
		byval is_unsigned as integer _
	) as string

	if( is_unsigned ) then
		select case as const( op )
		case AST_OP_LE
			return "be"
		case AST_OP_LT
			return "b"
		case AST_OP_NE
			return "ne"
		case AST_OP_GE
			return "nb"
		case AST_OP_GT
			return "a"
		case AST_OP_EQ
			return "e"
		end select
	else
		select case as const( op )
		case AST_OP_LE
			return "le"
		case AST_OP_LT
			return "l"
		case AST_OP_NE
			return "ne"
		case AST_OP_GE
			return "ge"
		case AST_OP_GT
			return "g"
		case AST_OP_EQ
			return "e"
		end select
	end if
	return ""
end function

private sub hBopEmitCompare _
	( _
		byval op as integer, _
		byref v1 as IRVREG, _
		byref v2 as IRVREG, _
		byval vr as IRVREG ptr, _
		byval label as FBSYMBOL ptr, _
		byval dtype as FB_DATATYPE, _
		byref op1 as string, _
		byval op2 as string, _
		byval vrreg as integer _
	)

	dim as integer is_unsigned
	is_unsigned = typeIsPtr(v1.dtype) or typeIsPtr(v2.dtype) or _
	              (v1.dtype = FB_DATATYPE_UINT) or _
	              (v1.dtype = FB_DATATYPE_ULONGINT) or _
	              (v2.dtype = FB_DATATYPE_UINT) or _
	              (v2.dtype = FB_DATATYPE_ULONGINT)
	dim as string suffix = hBopCompareSuffix( op, is_unsigned )

	if( v1.typ = IR_VREGTYPE_IMM ) then
		asm_code( "mov rax, " + op1 )
		op1 = "rax"
	end if
	asm_code( "cmp " + op1 + ", " + op2 )

	if( label = NULL ) then
		asm_code( "set" + suffix + " al", KNOFREE )
		asm_code( "movzx " + *regstrq( vrreg ) + ", al" )

		if( dtype <> FB_DATATYPE_BOOLEAN ) then
			asm_code( "neg " + *regstrq( vrreg ) )
		end if
		restore_vrreg( vr, vrreg )
	else
		asm_code( "j" + suffix + " " + *symbGetMangledName( label ) )
		reg_mark( label )
	end if
end sub

private sub hBopEmitShift _
	( _
		byval op as integer, _
		byref v2 as const IRVREG, _
		byval dtype as FB_DATATYPE, _
		byval op1 as string, _
		byref op2 as string, _
		byref vrreg as integer _
	)

	if( v2.typ <> IR_VREGTYPE_IMM ) then
		'' Variable shift counts are read from CL, regardless of the operand size.
		dim as integer op2_is_rcx = _
			(op2 = *regstrq( KREG_RCX )) or _
			(op2 = *regstrd( KREG_RCX )) or _
			(op2 = *regstrw( KREG_RCX )) or _
			(op2 = *regstrb( KREG_RCX ))

		if( op2_is_rcx = FALSE ) then
			if( reghandle( KREG_RCX ) <> KREGFREE ) then
				dim as integer tmpreg = reghandle( KREG_RCX )
				reg_findfree( tmpreg )
				reghandle( KREG_RCX ) = KREGFREE
				asm_info( "rcx used so transfer to other register" )
				asm_code( "mov " + *regstrq( reg_findreal( tmpreg ) ) + _
				          ", " + *regstrq( KREG_RCX ) )
				if( vrreg = KREG_RCX ) then
					vrreg = reg_findreal( tmpreg )
				end if
			else
				ctx.usedreg or= (1 shl KREG_RCX)
			end if

			asm_code( "mov " + hBopRegisterName( KREG_RCX, dtype ) + _
			          ", " + op2 )
		end if
		op2 = *regstrb( KREG_RCX )
	end if

	if( op = AST_OP_SHL ) then
		asm_code( "shl " + op1 + ", " + op2 )
	elseif( (dtype = FB_DATATYPE_INTEGER) orelse _
	        (dtype = FB_DATATYPE_LONGINT) ) then
		asm_code( "sar " + op1 + ", " + op2 )
	else
		asm_code( "shr " + op1 + ", " + op2 )
	end if
end sub

'' DIV and IDIV overwrite RDX:RAX. Load the two operands once, before
'' testing their range. In particular a memory divisor can use RDX as
'' its base, and has to be read before CDQ or CQO changes that address.
private function hBopDivisorRegister _
	( _
		byref operand as string, _
		byval dtype as FB_DATATYPE, _
		byref saved_rbx as integer _
	) as integer

	'' Only accept a complete register name. A RIP-relative symbol
	'' can start with the same letters.
	dim as integer base_reg = KNOTFOUND, direct_reg = KNOTFOUND, index_reg = KNOTFOUND
	hDecodeAsmOperand( strptr( operand ), base_reg, direct_reg, index_reg )
	if( (direct_reg >= KREG_RBX) andalso (direct_reg <= KREG_R15) andalso _
	    (direct_reg <> KREG_RDX) ) then
		if( operand = hBopRegisterName( direct_reg, dtype ) ) then return direct_reg
	end if

	if( (base_reg <> KREG_RBX) andalso (index_reg <> KREG_RBX) ) then
		saved_rbx = reghandle( KREG_RBX )
		if( saved_rbx <> KREGFREE ) then asm_code( "push rbx" )
	end if
	asm_code( "mov " + hBopRegisterName( KREG_RBX, dtype ) + ", " + operand, KNOOPTIM )
	ctx.usedreg or= (1 shl KREG_RBX)
	return KREG_RBX
end function

private sub hBopEmitSignedDwordFastPath _
	( _
		byval op as integer, _
		byval divisor as integer, _
		byref wide_label as string _
	)

	'' The quotient of LONG_MIN and -1 would overflow a signed DWORD,
	'' even for MOD. Leave that dividend to the full-width instruction.
	asm_code( "cmp rax, " + str( GAS64_SIGNED_DWORD_MAX ) )
	asm_code( "jg " + wide_label )
	asm_code( "cmp rax, " + str( -GAS64_SIGNED_DWORD_MAX ) )
	asm_code( "jl " + wide_label )
	asm_code( "cmp " + *regstrq( divisor ) + ", " + str( GAS64_SIGNED_DWORD_MAX ) )
	asm_code( "jg " + wide_label )
	asm_code( "cmp " + *regstrq( divisor ) + ", " + str( GAS64_SIGNED_DWORD_MIN ) )
	asm_code( "jl " + wide_label )

	asm_code( "cdq", KNOFREE )
	asm_code( "idiv " + *regstrd( divisor ) )
	if( op = AST_OP_MOD ) then
		asm_code( "movsxd rdx, edx" )
	else
		asm_code( "movsxd rax, eax" )
	end if
end sub

private sub hBopEmitUnsignedDwordFastPath _
	( _
		byval divisor as integer, _
		byref wide_label as string _
	)

	'' When both upper halves are zero the same test leaves EDX
	'' clear for DIV. RDX is already reserved for the remainder.
	asm_code( "mov rdx, rax", KNOFREE )
	asm_code( "or rdx, " + *regstrq( divisor ), KNOFREE )
	asm_code( "shr rdx, " + str( GAS64_DWORD_BITS ) )
	asm_code( "jnz " + wide_label )
	asm_code( "div " + *regstrd( divisor ) )
end sub

private sub hBopEmitQwordDiv _
	( _
		byval op as integer, _
		byval divisor as integer, _
		byval is_signed as integer _
	)

	dim as string wide_label = *symbUniqueLabel( )
	dim as string end_label = *symbUniqueLabel( )
	if( is_signed ) then
		hBopEmitSignedDwordFastPath( op, divisor, wide_label )
	else
		hBopEmitUnsignedDwordFastPath( divisor, wide_label )
	end if
	asm_code( "jmp " + end_label )
	asm_code( wide_label + ":" )
	if( is_signed ) then
		asm_code( "cqo", KNOFREE )
		asm_code( "idiv " + *regstrq( divisor ) )
	else
		asm_code( "mov edx, 0" )
		asm_code( "div " + *regstrq( divisor ) )
	end if
	asm_code( end_label + ":" )
end sub

private sub hBopEmitDivMod _
	( _
		byval op as integer, _
		byval vr as IRVREG ptr, _
		byval dtype as FB_DATATYPE, _
		byref op1 as string, _
		byref op2 as string, _
		byval vrreg as integer _
	)

	'' An in-place operation still needs the address in op1 for the
	'' final store. Keep its registers live while loading the dividend.
	dim as string accumulator = hBopRegisterName( KREG_RAX, dtype )
	asm_code( "mov " + accumulator + ", " + op1, iif( vr = NULL, KNOALL, KNOOPTIM ) )

	'' Save live registers outside both branches. No register allocator
	'' call can spill either operand between the range test and DIV.
	dim as integer saved_rbx = KREGFREE
	var divisor = hBopDivisorRegister( op2, dtype, saved_rbx )
	var saved_rdx = reghandle( KREG_RDX )
	if( saved_rdx <> KREGFREE ) then asm_code( "push rdx", KNOFREE )
	ctx.usedreg or= (1 shl KREG_RDX)

	if( typeGetSize( dtype ) = GAS64_DWORD_BYTES ) then
		if( typeIsSigned( dtype ) ) then
			asm_code( "cdq", KNOFREE )
			asm_code( "idiv " + *regstrd( divisor ) )
		else
			asm_code( "mov edx, 0" )
			asm_code( "div " + *regstrd( divisor ) )
		end if
	else
		hBopEmitQwordDiv( op, divisor, typeIsSigned( dtype ) )
	end if

	dim as string result = accumulator
	if( op = AST_OP_MOD ) then
		var remainder = hBopRegisterName( KREG_RDX, dtype )
		if( saved_rdx <> KREGFREE ) then
			asm_code( "mov " + accumulator + ", " + remainder, KNOFREE )
		else
			result = remainder
		end if
	end if
	if( saved_rdx <> KREGFREE ) then
		asm_code( "pop rdx", KNOFREE )
		reghandle( KREG_RDX ) = saved_rdx
	end if
	if( saved_rbx <> KREGFREE ) then
		asm_code( "pop rbx", KNOFREE )
		reghandle( KREG_RBX ) = saved_rbx
	end if

	if( vr = NULL ) then
		asm_code( "mov " + op1 + ", " + result )
	else
		asm_code( "mov " + hBopRegisterName( vrreg, dtype ) + ", " + result )
		restore_vrreg( vr, vrreg )
	end if
end sub

'' Operand loading and opcode selection share register ownership decisions.
''
private sub hloadoperandsandwritebop(byval op as integer,byref v1 as IRVREG,byref v2 as IRVREG,byval vr as IRVREG ptr,byval label as FBSYMBOL ptr =0,byval options as IR_EMITOPT)

	dim as string op1,op2,op3,op4,prefix1,prefix2,op1prev
	dim as FB_DATATYPE tempodtype
	dim as integer vrreg,vrreg2,tmpreg
	dim as IRVREG ptr vrtempo
	tempodtype = typeGetDtAndPtrOnly( v1.dtype )
	if( typeIsPtr( tempodtype ) ) then
		tempodtype = FB_DATATYPE_INTEGER
	end if

	prefix1 = hBopMemoryPrefix( tempodtype )
	prefix2 = prefix1
	hBopLoadOperand( v1, tempodtype, op1, prefix1, op3, vrreg )
	hBopLoadOperand( v2, tempodtype, op2, prefix2, op4, tmpreg )
	''================ WRITING CODE =============

	if op3<>"" then emitop3_op4(op3)
	if op4<>"" then emitop3_op4(op4)

	If( typeGetClass( v1.dtype ) = FB_DATACLASS_FPOINT) Or ( typeGetClass( v2.dtype ) = FB_DATACLASS_FPOINT) then
		asm_info("Bop with float")
		bop_float(op,v1,v2,vr,op1,op2,label,options)
		exit sub
	end if

	hBopPrepareIntegerOperands( op, v1, v2, vr, tempodtype, _
	                            op1, op2, prefix1, prefix2, op1prev, _
	                            vrreg, vrreg2, vrtempo )
	select case as const( op )
	case AST_OP_ADD, AST_OP_AND, AST_OP_OR, AST_OP_XOR, AST_OP_SUB, AST_OP_MUL
		hBopEmitSimple( op, v2, vr, vrreg, op1, op2, op1prev )

	case AST_OP_IMP
		hBopEmitImp( vr, tempodtype, op1, op2 )
		if( vr <> NULL ) then
			restore_vrreg( vr, vrreg )
		end if

	case AST_OP_EQV
		hBopEmitEqv( tempodtype, op1, op2 )
		if( vr <> NULL ) then
			restore_vrreg( vr, vrreg )
		end if

	case AST_OP_FIRST_RELATIONAL to AST_OP_LAST_RELATIONAL
		hBopEmitCompare( op, v1, v2, vr, label, tempodtype, _
		                 op1, op2, vrreg )

	case AST_OP_SHL, AST_OP_SHR
		hBopEmitShift( op, v2, tempodtype, op1, op2, vrreg )
	case AST_OP_MOD, AST_OP_INTDIV
		hBopEmitDivMod( op, vr, tempodtype, op1, op2, vrreg )
		case else
			asm_error("op int needs to be coded : "+ *hGetBopCode(op))
	end select

end sub
private sub _emitbop _
	( _
		byval op as integer, _
		byval v1 as IRVREG ptr, _
		byval v2 as IRVREG ptr, _
		byval vr as IRVREG ptr, _
		byval label as FBSYMBOL ptr, _
		byval options as IR_EMITOPT _
	)
	if( (v1 = NULL) orelse (v2 = NULL) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if
	dim as FB_DATATYPE dtype
	#ifdef __GAS64_DEBUG__
		var bopdump = vregPretty( v1 ) + " " + astdumpopToStr( op ) + " " + vregPretty( v2 )

	if( label ) then
		asm_info("branchbop " + bopdump +" "+*symbGetMangledName( label ))
	elseif( vr = NULL ) then
		asm_info("selfbop " + bopdump )
	else
		asm_info("bop " + bopdump )
	end if
	asm_info("v1="+vregdumpfull(v1))
	asm_info("v2="+vregdumpfull(v2))

	if vr=0 then
		asm_info("Vr=0 op =>"+*hGetBopCode(op))
	else
		asm_info("vr="+vregdumpfull(vr))
		asm_info("Vr<>0 op =>"+*hGetBopCode(op))
	end if
	#endif
	if( (v1->sym <> NULL) andalso (v1->dtype <> v1->sym->typ) andalso _
	    (typeGetClass( v1->sym->typ ) = FB_DATACLASS_INTEGER) andalso _
	    (typeGetSize( v1->dtype ) <> typeGetSize( v1->sym->typ )) ) then
		asm_info("STRANGE CASE v1->dtype <> v1->sym->typ")
		asm_info("v1 type="+str(v1->dtype)+" "+"v1 sym type="+str(v1->sym->typ))
		asm_info("size v1="+str(typeGetSize( v1->dtype ))+" size sym="+str( typeGetSize( v1->sym->typ ) ) )
		if( typeIsPtr( v1->dtype ) = FALSE ) then
			dtype = v1->dtype
			v1->dtype=v1->sym->typ
			_setvregdatatype(v1,dtype,0)
		end if
	end if
	hLoadOperandsAndWriteBop( op, *v1, *v2, vr, label, options )

end sub

private function hEmitIntegerUop _
	( _
		byval op as integer, _
		byref v1 as IRVREG, _
		byval vr as IRVREG ptr, _
		byref vrreg as integer, _
		byval dtype as FB_DATATYPE, _
		byref op1 as string _
	) as integer

	dim as integer tmpreg

	if op=AST_OP_NOT then
		if vr<>0 and v1.typ<>IR_VREGTYPE_REG then
			select case dtype
			case FB_DATATYPE_INTEGER,FB_DATATYPE_UINT,FB_DATATYPE_LONGINT,FB_DATATYPE_ULONGINT,FB_DATATYPE_ENUM
				asm_code("mov "+*regstrq(vrreg)+", "+op1)
				op1=*regstrq(vrreg)
			case FB_DATATYPE_LONG,FB_DATATYPE_ULONG
				asm_code("mov "+*regstrd(vrreg)+", "+op1)
				op1=*regstrd(vrreg)
			case FB_DATATYPE_SHORT,FB_DATATYPE_USHORT
				asm_code("mov "+*regstrw(vrreg)+", "+op1)
				op1=*regstrw(vrreg)
			case FB_DATATYPE_BYTE,FB_DATATYPE_UBYTE,FB_DATATYPE_BOOLEAN,FB_DATATYPE_CHAR
				asm_code("mov "+*regstrb(vrreg)+", "+op1)
				op1=*regstrb(vrreg)
			case else
				asm_error("UOP datatype not handled 011 ="+typedumpToStr(v1.dtype,0))
			end select
		end if

		if dtype=FB_DATATYPE_BOOLEAN then
			asm_code("test "+op1+", "+op1,KNOFREE)
			asm_code("sete "+op1,KNOFREE)
		else
			asm_code("not "+op1)
		end if
		return TRUE
	end if

	if dtype=FB_DATATYPE_SINGLE orelse dtype=FB_DATATYPE_DOUBLE then
		return FALSE
	end if

	select case op
	case AST_OP_ABS
		asm_code("mov rax, "+op1)

		if reghandle(KREG_RDX)<>KREGFREE then
			'' RDX is used by CQO, so preserve its virtual value elsewhere.
			tmpreg=reghandle(KREG_RDX)
			reg_findfree(tmpreg)
			reghandle(KREG_RDX)=KREGFREE
			asm_info("rdx used so transfer to other register")
			asm_code("mov "+*regstrq(reg_findreal(tmpreg))+", "+*regstrq(KREG_RDX))
			if vrreg=KREG_RDX then vrreg=reg_findreal(tmpreg)
		else
			ctx.usedreg Or=(1 Shl KREG_RDX)
		end if

		asm_code("cqo",KNOFREE)
		asm_code("xor rax, rdx")
		asm_code("sub rax, rdx")
		if vr=NULL then
			asm_code("mov "+op1+", rax")
		else
			asm_code("mov "+*regstrq(vrreg)+", rax")
			restore_vrreg(vr,vrreg)
		end if

	case AST_OP_NEG
		if vr<>NULL and v1.typ<>IR_VREGTYPE_REG then
			asm_code("mov "+*regstrq(vrreg)+", "+op1)
			op1=*regstrq(vrreg)
		end if

		asm_code("neg "+op1)
		if vr<>NULL then restore_vrreg(vr,vrreg)

	case AST_OP_SGN
		var lname = *symbUniqueLabel( )
		if v1.typ=IR_VREGTYPE_REG then
			asm_code("test "+op1+", "+op1)
			asm_code("je "+lname)
			asm_code("mov "+op1+", 1")
			asm_code("jg "+lname)
			asm_code("mov "+op1+", -1")
			asm_code(lname+":")
			restore_vrreg(vr,vrreg)
		else
			asm_code("mov rax, "+op1)
			asm_code("test rax, rax")
			asm_code("je "+lname)
			asm_code("mov eax, 1")
			asm_code("jg "+lname)
			asm_code("mov rax, -1")
			asm_code(lname+":")
			if vr=NULL then
				asm_code("mov "+op1+", rax")
			else
				asm_code("mov "+*regstrq(vrreg)+", rax")
			end if
		end if

	case else
		return FALSE
	end select

	return TRUE
end function

private sub hEmitSingleUop _
	( _
		byval op as integer, _
		byref v1 as IRVREG, _
		byval vr as IRVREG ptr, _
		byval vrreg as integer, _
		byref op1 as string _
	)

	if v1.typ=IR_VREGTYPE_REG then
		asm_code("movd xmm0, "+op1)
	elseif op<>AST_OP_SQRT then
		asm_code("movss xmm0, "+op1)
	end if

	select case op
	case AST_OP_COS
		save_call("cosf",vr,vrreg)
	case AST_OP_SIN
		save_call("sinf",vr,vrreg)
	case AST_OP_EXP
		save_call("expf",vr,vrreg)
	case AST_OP_LOG
		save_call("logf",vr,vrreg)
	case AST_OP_ACOS
		save_call("acosf",vr,vrreg)
	case AST_OP_ASIN
		save_call("asinf",vr,vrreg)
	case AST_OP_TAN
		save_call("tanf",vr,vrreg)
	case AST_OP_ATAN
		save_call("atanf",vr,vrreg)
	case AST_OP_SQRT
		if v1.typ=IR_VREGTYPE_REG then
			asm_code("sqrtss xmm0, xmm0",KNOFREE)
		else
			asm_code("sqrtss xmm0, "+op1,KNOFREE)
		end if
		restore_vrreg(vr,vrreg)
	case AST_OP_ABS
		asm_code("mov eax, 0x7FFFFFFF")
		asm_code("movd xmm1, eax")
		asm_code("andps xmm1, xmm0",KNOFREE)
		asm_code("movss xmm0, xmm1",KNOFREE)
		restore_vrreg(vr,vrreg)
	case AST_OP_SGN
		save_call("fb_SGNSingle",vr,vrreg)
	case AST_OP_FRAC
		save_call("fb_FRACf",vr,vrreg)
	case AST_OP_FIX
		save_call("fb_FIXSingle",vr,vrreg)
	case AST_OP_FLOOR
		save_call("floorf",vr,vrreg)
	case AST_OP_NEG
		'' IEEE-754 single-precision sign-bit mask
		asm_code("mov eax, 0x80000000")
		asm_code("movd xmm1, eax")
		asm_code("xorps xmm0, xmm1",KNOFREE)
		restore_vrreg(vr,vrreg)
	case else
		asm_error("in uop not handled for single")
	end select

	if op=AST_OP_SGN then
		asm_code("mov "+*regstrd(vrreg)+", eax")
	else
		asm_code("movd "+*regstrd(vrreg)+", xmm0")
	end if
end sub

private sub hEmitDoubleUop _
	( _
		byval op as integer, _
		byref v1 as IRVREG, _
		byval vr as IRVREG ptr, _
		byval vrreg as integer, _
		byref op1 as string _
	)

	if v1.typ=IR_VREGTYPE_REG then
		asm_code("movq xmm0, "+op1)
	elseif op<>AST_OP_SQRT then
		asm_code("movsd xmm0, "+op1)
	end if

	select case op
	case AST_OP_COS
		save_call("cos",vr,vrreg)
	case AST_OP_SIN
		save_call("sin",vr,vrreg)
	case AST_OP_EXP
		save_call("exp",vr,vrreg)
	case AST_OP_LOG
		save_call("log",vr,vrreg)
	case AST_OP_ACOS
		save_call("acos",vr,vrreg)
	case AST_OP_ASIN
		save_call("asin",vr,vrreg)
	case AST_OP_TAN
		save_call("tan",vr,vrreg)
	case AST_OP_ATAN
		save_call("atan",vr,vrreg)
	case AST_OP_ABS
		asm_code("mov rax, 0x7FFFFFFFFFFFFFFF")
		asm_code("movq xmm1, rax")
		asm_code("andpd xmm1, xmm0")
		asm_code("movq xmm0, xmm1")
		restore_vrreg(vr,vrreg)
	case AST_OP_SQRT
		if v1.typ=IR_VREGTYPE_REG then
			asm_code("sqrtsd xmm0, xmm0")
		else
			asm_code("sqrtsd xmm0, "+op1)
		end if
		restore_vrreg(vr,vrreg)
	case AST_OP_SGN
		save_call("fb_SGNDouble",vr,vrreg)
	case AST_OP_FRAC
		save_call("fb_FRACd",vr,vrreg)
	case AST_OP_FIX
		save_call("fb_FIXDouble",vr,vrreg)
	case AST_OP_FLOOR
		save_call("floor",vr,vrreg)
	case AST_OP_NEG
		'' IEEE-754 double-precision sign-bit mask
		asm_code("mov rax, 0x8000000000000000")
		asm_code("movq xmm1, rax")
		asm_code("xorpd xmm0, xmm1")
		restore_vrreg(vr,vrreg)
	case else
		asm_error("in uop not handled for double")
	end select

	if op=AST_OP_SGN then
		asm_code("movsxd "+*regstrq(vrreg)+", eax")
	else
		asm_code("movq "+*regstrq(vrreg)+", xmm0")
	end if
end sub

'' Unary opcode cases share conversion, register, and result conventions.
''
private sub _emituop(byval op as integer,byval v1 as IRVREG ptr,byval vr as IRVREG Ptr)
	dim as string op1,op3,prefix
	dim as integer vrreg
	dim as FB_DATATYPE tempodtype

	if( v1 = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	#ifdef __GAS64_DEBUG__
		var uopdump = astdumpopToStr( op ) + " " + vregPretty( v1 )
		asm_info("v1="+vregdumpfull(v1))
		if( vr = NULL ) then
			asm_info( "selfuop " + uopdump )
		else
			asm_info( "uop " + uopdump )
			asm_info("vr="+vregdumpfull(vr))
		end if
	#endif

	if vr<>0 then
		if v1->typ<>IR_VREGTYPE_REG then
			select case vr->typ
				case IR_VREGTYPE_REG
					vrreg=reg_findfree(vr->reg)
				case else
					asm_error("in emituop typ not handled vr")
			end select
		else
			asm_info("changing uop virtual register vr->reg=v1->reg")
			vr->reg=v1->reg
			vrreg=reg_findreal(v1->reg)
		end if
	end if

	tempodtype=typeGetDtAndPtrOnly( v1->dtype )
	if typeisptr(tempodtype) then tempodtype=FB_DATATYPE_INTEGER
	select case tempodtype
		case FB_DATATYPE_INTEGER,FB_DATATYPE_UINT,FB_DATATYPE_LONGINT,FB_DATATYPE_ULONGINT,FB_DATATYPE_DOUBLE,FB_DATATYPE_ENUM
			prefix="QWORD PTR "
		case FB_DATATYPE_LONG,FB_DATATYPE_ULONG,FB_DATATYPE_SINGLE
			prefix="DWORD PTR "
		case FB_DATATYPE_SHORT,FB_DATATYPE_USHORT
			prefix="WORD PTR "
		case FB_DATATYPE_BYTE,FB_DATATYPE_UBYTE,FB_DATATYPE_BOOLEAN,FB_DATATYPE_CHAR
			prefix="BYTE PTR "
		case else
			asm_error("UOP datatype not handled 01 ="+typedumpToStr(v1->dtype,0))
	end select

	select case v1->typ
		case IR_VREGTYPE_REG

			if tempodtype=FB_DATATYPE_BOOLEAN then
				op1=*regstrb(reg_findreal(v1->reg))
			else
				op1=*regstrq(reg_findreal(v1->reg))
			end if

			prefix=""

		case IR_VREGTYPE_IDX
			prepare_idx(v1,op1)
		case IR_VREGTYPE_PTR ''format ofs1 <vidx=reg>
			op1=Str(v1->ofs)+"["+*regstrq(reg_findreal(v1->vidx->reg))+"]"

		case IR_VREGTYPE_OFS ''format varname ofs1   static  ofs1 could be zero
			op1=*symbGetMangledName(v1->sym)+"[rip+"+str(v1->ofs)+"]"

		case IR_VREGTYPE_IMM
			exit select

		case IR_VREGTYPE_VAR ''format varname ofs1   local/static  ofs1 could be zero
			if hIsNativeElfTlsSymbol(v1->sym) then
				op1 = hNativeElfTlsOperand(v1->sym, v1->ofs)
			elseif symbIsStatic(v1->sym) Or symbisshared(v1->sym) then
				op1=*symbGetMangledName(v1->sym)+"[rip+"+Str(v1->ofs)+"]"
			else
				op1=Str(v1->ofs)+"[rbp]"
			end if
		case else
			asm_error("in uop typ not handled v1")
	end select

	if op3<>"" then emitop3_op4(op3)

	op1=prefix+op1

	if hEmitIntegerUop( op, *v1, vr, vrreg, tempodtype, op1 ) then
		exit sub
	end if

	if tempodtype = FB_DATATYPE_SINGLE then
		hEmitSingleUop( op, *v1, vr, vrreg, op1 )
		exit sub
	end if

	'' Integer-only operations returned above; remaining inputs are doubles.
	hEmitDoubleUop( op, *v1, vr, vrreg, op1 )
end sub
private sub hEmitRoundFloat(byval dtype1 as FB_DATATYPE,byval dtype2 as FB_DATATYPE = FB_DATATYPE_INVALID)
	dim as string lname1,lname2
	'' Puts ctx.roundfloat to true for later adding of the code filling $sse41[rip]
	ctx.roundfloat=true
	asm_code("test DWORD PTR $sse41[rip], 0b10000000000000000000")
	lname1 = *symbUniqueLabel( )
	asm_code("je "+lname1)

	if dtype1=FB_DATATYPE_DOUBLE then
		asm_code("roundsd xmm0,xmm0,4",KNOFREE)
		if dtype2<>FB_DATATYPE_ULONGINT then
			asm_code("cvttsd2si rax, xmm0")
		end if
	else
	''single
		asm_code("roundss xmm0,xmm0,4",KNOFREE)
		if dtype2<>FB_DATATYPE_ULONGINT then
			asm_code("cvttss2si rax, xmm0")
		end if
	endif

	lname2 = *symbUniqueLabel( )
	asm_code("jmp "+lname2)
	asm_code(lname1+":")

	if dtype1=FB_DATATYPE_DOUBLE then
		if dtype2<>FB_DATATYPE_ULONGINT then
			no_roundsd(@"d")
		else
			asm_code("call nearbyint")
		end if
	else
	''single
		if dtype2<>FB_DATATYPE_ULONGINT then
			no_roundsd(@"s")
		else
			asm_code("call nearbyintf")
		end if
	endif

	asm_code(lname2+":")
end sub

private function hConvertCanonicalDtype _
	( _
		byval dtype as FB_DATATYPE _
	) as FB_DATATYPE

	if( typeIsPtr( dtype ) ) then
		return FB_DATATYPE_LONGINT
	end if

	select case dtype
	case FB_DATATYPE_INTEGER, FB_DATATYPE_ENUM
		return FB_DATATYPE_LONGINT
	case FB_DATATYPE_UINT
		return FB_DATATYPE_ULONGINT
	case else
		return dtype
	end select
end function

private sub hConvertReuseValue(byref destination as IRVREG, byref source as IRVREG)
	'' Sharing storage does not change the requested value type. Later
	'' operations choose signedness and pointer behavior from this view.
	var target_dtype = destination.dtype
	var target_subtype = destination.subtype
	destination = source
	destination.dtype = target_dtype
	destination.subtype = target_subtype
end sub

private function hConvertInitialize _
	( _
		byref v1 as IRVREG, _
		byref v2 as IRVREG, _
		byref v1dtype as FB_DATATYPE, _
		byref v2dtype as FB_DATATYPE _
	) as integer

	if( v1.typ <> IR_VREGTYPE_REG ) then
		asm_error( "v1 in converting not a reg" )
	end if

	v1dtype = typeGetDtAndPtrOnly( v1.dtype )
	v2dtype = typeGetDtAndPtrOnly( v2.dtype )

	if( typeIsPtr( v1dtype ) andalso typeIsPtr( v2dtype ) ) then
		asm_info( "pointer2 -> pointer1" )
		hConvertReuseValue(v1, v2)
		return TRUE
	end if

	v1dtype = hConvertCanonicalDtype( v1dtype )
	v2dtype = hConvertCanonicalDtype( v2dtype )

	if( (v2.typ = IR_VREGTYPE_REG) andalso _
	    (typeGetSize( v1dtype ) = typeGetSize( v2dtype )) andalso _
	    (typeGetClass( v1dtype ) = typeGetClass( v2dtype )) andalso _
	    (v2dtype <> FB_DATATYPE_BOOLEAN) ) then
		asm_info( "no move as exactly same size, vreg changed" + _
		          str( v1.reg ) + " becomes " + str( v2.reg ) )
		v1.reg = v2.reg
		return TRUE
	end if

	if( ((v1dtype = FB_DATATYPE_LONGINT) andalso _
	     (v2dtype = FB_DATATYPE_LONGINT)) orElse _
	    ((v1dtype = FB_DATATYPE_ULONGINT) andalso _
	     (v2dtype = FB_DATATYPE_ULONGINT)) ) then
		asm_info( "no convert as exactly same datatype" )
		hConvertReuseValue(v1, v2)
		return TRUE
	end if

	if( ((v1dtype = FB_DATATYPE_LONGINT) andalso _
	     (v2dtype = FB_DATATYPE_ULONGINT)) orElse _
	    ((v2dtype = FB_DATATYPE_LONGINT) andalso _
	     (v1dtype = FB_DATATYPE_ULONGINT)) ) then
		asm_info( "no convert as INTEGER/UINT" )
		hConvertReuseValue(v1, v2)
		return TRUE
	end if

	if( (typeIsDynamicString( v1dtype )) andalso _
	    (v2dtype = FB_DATATYPE_STRUCT) ) then
		asm_info( "no convert as STRUCT -> STRING" )
		v1 = v2
		return TRUE
	end if

	if( (v1dtype = FB_DATATYPE_STRUCT) andalso _
	    (v2dtype = FB_DATATYPE_STRUCT) ) then
		asm_info( "converting STRUCT -> STRUCT" )
		dim as FBSYMBOL ptr destination_subtype = v1.subtype
		v1 = v2
		v1.subtype = destination_subtype
		asm_info( "v1=" + vregdumpfull( @v1 ) + " xx " + str( v1.reg ) )
		return TRUE
	end if

	return FALSE
end function

private function hConvertSourcePrefix _
	( _
		byref dtype as FB_DATATYPE _
	) as string

	if( dtype = FB_DATATYPE_WCHAR ) then
		select case typeGetSize( FB_DATATYPE_WCHAR )
		case GAS64_WORD_BYTES
			dtype = FB_DATATYPE_USHORT
		case GAS64_DWORD_BYTES
			dtype = FB_DATATYPE_ULONG
		case else
			asm_error( "converting datatype WCHAR not handled" )
		end select
	end if

	if( dtype = FB_DATATYPE_STRUCT ) then
		function = "QWORD PTR "
	else
		function = hBopMemoryPrefix( dtype )
	end if
end function

private function hConvertLoadSource _
	( _
		byref v2 as IRVREG, _
		byval v1dtype as FB_DATATYPE, _
		byref v2dtype as FB_DATATYPE, _
		byref prefix1 as string, _
		byref prefix2 as string, _
		byref op1 as string, _
		byref op2 as string, _
		byref srcreg as integer, _
		byval regresult as integer _
	) as integer

	select case v2.typ
	case IR_VREGTYPE_IDX
		prepare_idx( @v2, op2)

	case IR_VREGTYPE_REG
		prefix2 = ""
		srcreg = reg_findreal( v2.reg )
		op2 = hBopRegisterName( srcreg, v2dtype )

	case IR_VREGTYPE_VAR
		if( v2.sym = NULL ) then
			op2 = str( v2.ofs ) + "[rbp]"
		elseif( hIsNativeElfTlsSymbol( v2.sym ) ) then
			op2 = hNativeElfTlsOperand( v2.sym, v2.ofs )
		elseif( symbIsStatic( v2.sym ) orElse symbIsShared( v2.sym ) ) then
			if( ctx.systemv andalso _
			    (fbGetOption( FB_COMPOPT_OUTTYPE ) = FB_OUTTYPE_DYNAMICLIB) ) then
				op2 = *symbGetMangledName( v2.sym ) + "@GOTPCREL[rip]"
			else
				op2 = *symbGetMangledName( v2.sym ) + _
				      "[rip+" + str( v2.ofs ) + "]"
			end if
		else
			op2 = str( v2.ofs ) + "[rbp]"
		end if

	case IR_VREGTYPE_PTR
		op2 = hPointerOperand(@v2)

	case IR_VREGTYPE_OFS
		op2 = *symbGetMangledName( v2.sym ) + _
		      "[rip+" + str( v2.ofs ) + "]"
		dim as string address_register = op1
		if( typeGetSize( v1dtype ) = GAS64_BYTE_BYTES ) then
			'' LEA has no byte-register form. Materialize the address in the
			'' same physical GPR; subsequent byte uses retain the low bits.
			address_register = *regstrq( regresult )
		end if
		if( (typeGetDtOnly( v2.dtype ) = FB_DATATYPE_FUNCTION) andalso _
		    ctx.systemv andalso _
		    (fbGetOption( FB_COMPOPT_OUTTYPE ) = FB_OUTTYPE_DYNAMICLIB) ) then
			dim as integer bracket = instr( op2, "[" )
			if( bracket <= 1 ) then
				asm_error( "invalid function offset operand" )
			end if
			asm_code( "mov rax, QWORD PTR " + _
			          left( op2, bracket - 1 ) + "@GOTPCREL[rip]" )
			asm_code( "mov " + address_register + ", rax", KNOOPTIM )
		else
			asm_code( "lea " + address_register + ", " + op2, KNOOPTIM )
		end if
		if( v1dtype = FB_DATATYPE_BOOLEAN ) then
			'' Boolean conversion tests the complete address, not its low byte.
			'' Keep the result register live across this instruction pair.
			asm_code( "test " + address_register + ", " + address_register, KNOFREE )
			asm_code( "setne " + op1, KNOFREE )
		end if
		return TRUE

	case IR_VREGTYPE_IMM
		prefix1 = ""
		if( typeGetClass( v2.dtype ) = FB_DATACLASS_FPOINT ) then
			op2 = hFloatToHex_asm64( v2.value.f, v2.dtype, 0 )
		else
			op2 = str( v2.value.i )
		end if

	case else
		asm_error( "convert source vreg type not handled" )
	end select

	return FALSE
end function

private function hConvertLoadOperands _
	( _
		byref v1 as IRVREG, _
		byref v2 as IRVREG, _
		byref v1dtype as FB_DATATYPE, _
		byref v2dtype as FB_DATATYPE, _
		byref prefix1 as string, _
		byref prefix2 as string, _
		byref op1 as string, _
		byref op2 as string, _
		byref regresult as integer, _
		byref srcreg as integer _
	) as integer

	regresult = reg_findfree( v1.reg )

	if( typeIsDynamicString( v1dtype ) ) then
		v1dtype = FB_DATATYPE_LONGINT
	end if

	if( v1dtype = FB_DATATYPE_STRUCT ) then
		prefix1 = "QWORD PTR "
		op1 = *regstrq( regresult )
	else
		prefix1 = hBopMemoryPrefix( v1dtype )
		op1 = hBopRegisterName( regresult, v1dtype )
	end if

	prefix2 = hConvertSourcePrefix( v2dtype )
	function = hConvertLoadSource( v2, v1dtype, v2dtype, prefix1, prefix2, _
	                               op1, op2, srcreg, regresult )
end function

private sub hConvertToFloat _
	( _
		byref v2 as IRVREG, _
		byval v1dtype as FB_DATATYPE, _
		byval v2dtype as FB_DATATYPE, _
		byref op1 as string, _
		byref op2 as string, _
		byval prefix2 as string _
	)

	dim as string lname1, lname2, regtempo
	dim as integer reg
	if( typeGetClass( v2dtype ) = FB_DATACLASS_FPOINT ) then  '' float to float (single <-> double)

		if v1dtype=FB_DATATYPE_DOUBLE then  'Single to double
			asm_info("single to double")
			if v2.typ=IR_VREGTYPE_REG then
				asm_code("movd xmm0, "+op2)
				op2="xmm0"
			end if
			asm_code("cvtss2sd xmm0, "+op2)
			asm_code("movq "+op1+", xmm0")
		else 'Double to single
			asm_info("double to single")
			if v2.typ=IR_VREGTYPE_REG then
				asm_code("movq xmm1, "+op2)
				op2="xmm1"
			end if
			asm_code("cvtsd2ss xmm0, "+op2)
			asm_code("movd "+op1+", xmm0")
		end if
	else
		''int to float
		asm_info("int to float")
		if( v2.typ = IR_VREGTYPE_IMM ) then
			'' CVTSI2S[DS] and the narrow integer extension instructions accept
			'' registers or memory, never immediate operands. FRAC(integer)
			'' can leave an integer zero here even after normal constant folding.
			select case typeGetSize( v2dtype )
			case 1
				asm_code( "mov al, " + op2 )
				op2 = "al"
			case GAS64_WORD_BYTES
				asm_code( "mov ax, " + op2 )
				op2 = "ax"
			case GAS64_DWORD_BYTES
				asm_code( "mov eax, " + op2 )
				op2 = "eax"
			case else
				asm_code( "mov rax, " + op2 )
				op2 = "rax"
			end select
			prefix2 = ""
		end if
		asm_code("pxor xmm0, xmm0",KNOFREE)
		select case v2dtype
			case FB_DATATYPE_ULONGINT
				if v1dtype=FB_DATATYPE_DOUBLE then
					asm_code("mov rax, "+op2)
					asm_code("test  rax, rax")
					lname1 = *symbUniqueLabel( )
					asm_code("js "+lname1)
					asm_code("cvtsi2sd xmm0, rax")
					lname2 = *symbUniqueLabel( )
					asm_code("jmp "+lname2)
					asm_code(lname1+":")

					reg=reg_findtemp()
					regtempo=*regstrq(reg)
					reghandle(reg)=KREGFREE

					asm_code("mov "+regtempo+", rax")
					asm_code("shr "+regtempo)
					asm_code("and eax, 1")
					asm_code("or "+regtempo+", rax")
					asm_code("cvtsi2sd xmm0, "+regtempo)
					asm_code("addsd xmm0, xmm0")
					asm_code(lname2+":")
					asm_code("movq "+op1+", xmm0")
				else''single
					asm_code("mov rax, "+op2)
					asm_code("test rax, rax")
					lname1 = *symbUniqueLabel( )
					asm_code("js "+lname1)
					asm_code("cvtsi2ss  xmm0, rax")
					lname2 = *symbUniqueLabel( )
					asm_code("jmp "+lname2)
					asm_code(lname1+":")

					reg=reg_findtemp()
					regtempo=*regstrq(reg)
					reghandle(reg)=KREGFREE

					asm_code("mov "+regtempo+", rax")
					asm_code("shr "+regtempo)
					asm_code("and eax, 1")
					asm_code("or "+regtempo+", rax")
					asm_code("cvtsi2ss xmm0, "+regtempo)
					asm_code("addss xmm0, xmm0")
					asm_code(lname2+":")
					asm_code("movd "+op1+", xmm0")
				end if
			'' Signed 64-bit input can use CVTSI2S[DS] directly. ULONGINT
			'' is handled above because values with bit 63 set need correction.
			case FB_DATATYPE_LONGINT
				if v1dtype=FB_DATATYPE_DOUBLE then
					asm_code("cvtsi2sd xmm0, "+prefix2+op2)
					asm_code("movq "+op1+", xmm0")
				else
					asm_code("cvtsi2ss xmm0, "+prefix2+op2)
					asm_code("movd "+op1+", xmm0")
				end if

			case FB_DATATYPE_LONG,FB_DATATYPE_ULONG
				if v2dtype=FB_DATATYPE_ULONG then
					asm_code("mov eax, "+prefix2+op2)
					asm_code("cvtsi2sd xmm0, rax")
				else
					asm_code("cvtsi2sd xmm0, "+prefix2+op2)
				end if

				if v1dtype=FB_DATATYPE_DOUBLE then
					asm_code("movq "+op1+", xmm0")
				else
					asm_code("cvtsd2ss xmm0, xmm0")
					asm_code("movd "+op1+", xmm0")
				end if

			case FB_DATATYPE_BYTE,FB_DATATYPE_SHORT,FB_DATATYPE_UBYTE,FB_DATATYPE_USHORT,FB_DATATYPE_BOOLEAN,FB_DATATYPE_CHAR',FB_DATATYPE_WCHAR
				if v2dtype=FB_DATATYPE_BYTE OrElse v2dtype=FB_DATATYPE_SHORT then
					asm_code("movsx eax, "+prefix2+op2)
				elseif v2dtype=FB_DATATYPE_BOOLEAN then
					asm_code("cmp "+prefix2+op2+", 0")
					asm_code("setne al",KNOFREE)
					asm_code("neg al")
					asm_code("movsx eax, al")
				else
					asm_code("movzx eax, "+prefix2+op2)
				end if
				if v1dtype=FB_DATATYPE_DOUBLE then
					asm_code("cvtsi2sd xmm0, eax")
					asm_code("movq "+op1+", xmm0")
				else
					asm_code("cvtsi2ss xmm0, eax")
					asm_code("movd "+op1+", xmm0")
				end if
			case else
				asm_error("Converting datatype not handled 04")
		end select
	end if
end sub

private sub hConvertFloatToInt _
	( _
		byref v2 as IRVREG, _
		byval v1dtype as FB_DATATYPE, _
		byval v2dtype as FB_DATATYPE, _
		byval op1 as string, _
		byval op2 as string _
	)

	dim as string lname1, lname2, regtempo
	dim as integer reg
	asm_info("float to int")
	if( v1dtype = FB_DATATYPE_BOOLEAN ) then
		'' IEEE SINGLE and DOUBLE have only the sign bit above the
		'' magnitude. Discard that bit and test all remaining bits.
		'' Both zeros are false, even the smallest subnormal and NaN
		'' are true. Rounding first would lose fractions such as 0.3.
		if( v2dtype = FB_DATATYPE_SINGLE ) then
			asm_code( "mov eax, " + op2 )
			asm_code( "shl eax, 1" )
		else
			asm_code( "mov rax, " + op2 )
			asm_code( "shl rax, 1" )
		end if
		asm_code( "setne al", KNOFREE )
		asm_code( "mov " + op1 + ", al" )
		exit sub
	end if
	'' double to int
	if v2dtype=FB_DATATYPE_DOUBLE then

		if v1dtype=FB_DATATYPE_ULONGINT then
			asm_code("mov rax, 4890909195324358656")
			asm_code("movq xmm2, rax")
			asm_code("mov rax, "+op2)
			asm_code("movq xmm0, rax")

			hEmitRoundFloat(FB_DATATYPE_DOUBLE,FB_DATATYPE_ULONGINT)

			asm_code("ucomisd xmm0, xmm2",KNOFREE)
			lname1 = *symbUniqueLabel( )
			asm_code("jnb "+lname1)
			asm_code("cvttsd2si rax, xmm0")
			lname2 = *symbUniqueLabel( )
			asm_code("jmp "+lname2)
			asm_code(lname1+":")
			asm_code("movsd xmm1, xmm2")
			asm_code("subsd xmm0, xmm1")
			asm_code("cvttsd2si rax, xmm0")

			reg=reg_findtemp()
			regtempo=*regstrq(reg)
			reghandle(reg)=KREGFREE

			asm_code("movabs "+regtempo+", -9223372036854775808")
			asm_code("xor rax, "+regtempo)
			asm_code(lname2+":")
			asm_code("mov "+op1+", rax")

		elseif v1dtype=FB_DATATYPE_LONGINT _
			OrElse  v1dtype=FB_DATATYPE_LONG OrElse v1dtype=FB_DATATYPE_ULONG _
			OrElse  v1dtype=FB_DATATYPE_SHORT OrElse v1dtype=FB_DATATYPE_USHORT _
			OrElse  v1dtype=FB_DATATYPE_BYTE OrElse v1dtype=FB_DATATYPE_UBYTE _
			OrElse  v1dtype=FB_DATATYPE_CHAR then

			if v2.Typ=IR_VREGTYPE_REG then
				asm_code("movq xmm0, "+op2)
			else
				asm_code("movsd xmm0, "+op2)
			end if

			hEmitRoundFloat(FB_DATATYPE_DOUBLE)

			if v1dtype=FB_DATATYPE_LONGINT then
				asm_code("mov "+op1+", rax")
			elseif v1dtype=FB_DATATYPE_LONG OrElse v1dtype=FB_DATATYPE_ULONG then
				asm_code("mov "+op1+", eax")
			elseif v1dtype=FB_DATATYPE_SHORT OrElse v1dtype=FB_DATATYPE_USHORT then
				asm_code("mov "+op1+", ax")
			else
				asm_code("mov "+op1+", al")
			end if
		else
			asm_error("Converting float to int 01")
		end if
	else
		 ''single to int
		if v1dtype=FB_DATATYPE_ULONGINT then
			asm_code("mov rax, 1593835520")
			asm_code("movq xmm2, rax")
			asm_code("mov eax, "+op2)
			asm_code("movd xmm0, eax")

			hEmitRoundFloat(FB_DATATYPE_SINGLE,FB_DATATYPE_ULONGINT)

			asm_code("ucomiss xmm0, xmm2",KNOFREE)
			lname1 = *symbUniqueLabel( )
			asm_code("jnb "+lname1)
			asm_code("cvttss2si rax, xmm0")
			lname2 = *symbUniqueLabel( )
			asm_code("jmp "+lname2)
			asm_code(lname1+":")
			asm_code("movss xmm1, xmm2")
			asm_code("subss xmm0, xmm1")
			asm_code("cvttss2si rax, xmm0")

			reg=reg_findtemp()
			regtempo=*regstrq(reg)
			reghandle(reg)=KREGFREE

			asm_code("movabs "+regtempo+", -9223372036854775808")
			asm_code("xor rax, "+regtempo)
			asm_code(lname2+":")
			asm_code("mov "+op1+", rax")

		elseif v1dtype=FB_DATATYPE_LONGINT _
			OrElse  v1dtype=FB_DATATYPE_LONG OrElse v1dtype=FB_DATATYPE_ULONG _
			OrElse  v1dtype=FB_DATATYPE_SHORT OrElse v1dtype=FB_DATATYPE_USHORT _
			OrElse  v1dtype=FB_DATATYPE_BYTE OrElse v1dtype=FB_DATATYPE_UBYTE _
			OrElse  v1dtype=FB_DATATYPE_CHAR then

			if v2.Typ=IR_VREGTYPE_REG then
				asm_code("movd xmm0, "+op2)
			else
				asm_code("movss xmm0, "+op2)
			end if

			hEmitRoundFloat(FB_DATATYPE_SINGLE)

			if v1dtype=FB_DATATYPE_LONGINT then
				asm_code("mov "+op1+", rax")
			elseif v1dtype=FB_DATATYPE_LONG OrElse v1dtype=FB_DATATYPE_ULONG then
				asm_code("mov "+op1+", eax")
			elseif v1dtype=FB_DATATYPE_SHORT OrElse v1dtype=FB_DATATYPE_USHORT then
				asm_code("mov "+op1+", ax")
			else
				asm_code("mov "+op1+", al")
			end if
		else
			asm_error("Converting float to int 02")
		end if
	end if
end sub

'' Conversion emission is a datatype-pair dispatch with shared register state.
''
private sub _emitconvert( byval v1 as IRVREG ptr, byval v2 as IRVREG ptr )

	dim as FB_DATATYPE v1dtype,v2dtype
	dim as string op1,op2,op4,prefix1,prefix2
	dim as integer regresult,srcreg

	if( (v1 = NULL) orelse (v2 = NULL) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if
	asm_info("CONVERTING " + vregPretty( v1 ) + " := " + vregPretty( v2 ))
	asm_info("v1="+vregdumpfull(v1)+" xx "+Str(v1->reg))
	asm_info("v2="+vregdumpfull(v2)+" xx "+Str(v2->reg))

	if( hConvertInitialize( *v1, *v2, v1dtype, v2dtype ) ) then
		exit sub
	end if

	if( hConvertLoadOperands( *v1, *v2, v1dtype, v2dtype, _
	                          prefix1, prefix2, op1, op2, _
	                          regresult, srcreg ) ) then
		exit sub
	end if

	''====================  writing code ===============================
	if op4<>"" then emitop3_op4(op4)
	if( typeGetClass( v1dtype ) = FB_DATACLASS_FPOINT ) then
		hConvertToFloat( *v2, v1dtype, v2dtype, op1, op2, prefix2 )
		exit sub
	end if

	'' Converting float to int
	if( (typeGetClass( v2dtype ) = FB_DATACLASS_FPOINT) andalso _
	    (typeGetClass( v1dtype ) = FB_DATACLASS_INTEGER) ) then
		hConvertFloatToInt( *v2, v1dtype, v2dtype, op1, op2 )
		exit sub
	end if


	if v1dtype=FB_DATATYPE_STRUCT orelse v2dtype=FB_DATATYPE_STRUCT then ''2019/11/21
		if v2dtype=FB_DATATYPE_STRUCT then
			asm_code("lea "+op1+", "+op2)
			if v1dtype=FB_DATATYPE_LONGINT then
				asm_code("mov "+op1+", QWORD PTR ["+op1+"]") ''op1 must be a register
			elseif v1dtype<>FB_DATATYPE_STRUCT then
				asm_error("Converting struct to datatype not handled 01")
			end if
		else
			asm_error("Converting to struct not handled 02")
		end if
		exit sub
	end if

	if v1dtype=FB_DATATYPE_BOOLEAN then
		asm_info("To boolean, <>0 --> 1")
		if v2->typ=IR_VREGTYPE_IMM then
			if op2="0" orelse op2="0x0000000000000000" orelse op2="0x00000000" then
				asm_code("mov "+op1+", 0")
			else
				asm_code("mov "+op1+", 1")
			end if
		else
			asm_code("cmp "+prefix2+op2+", 0")
			asm_code("setne al",KNOFREE)
			asm_code("mov "+op1+", al")
		end if
		exit sub
	end if

	if v2dtype=FB_DATATYPE_BOOLEAN then
		asm_info("From boolean, 0 or -1")
		asm_code("cmp "+prefix2+op2+", 0")
		asm_code("setne al",KNOFREE)
		asm_code("neg al")

		if typeGetSize( v1dtype )=1 then
			''byte/ubyte
			asm_code("mov "+op1+", al")
		else
			''2/4/8 byte size datatypes
			asm_code("movsx "+op1+", al")
		end if
		exit sub
	end if

	''size dst<=src
	if( typeGetSize( v1dtype ) <= typeGetSize( v2dtype ) ) then
		if v2->typ=IR_VREGTYPE_REG then ''changing register size as source > destination
			prefix1=""
			select case v1dtype
				case FB_DATATYPE_LONG,FB_DATATYPE_ULONG,FB_DATATYPE_SINGLE
					op2=*regstrd(srcreg)
				case FB_DATATYPE_SHORT,FB_DATATYPE_USHORT
					op2=*regstrw(srcreg)
				case FB_DATATYPE_BYTE,FB_DATATYPE_UBYTE,FB_DATATYPE_CHAR
					op2=*regstrb(srcreg)
				case FB_DATATYPE_BOOLEAN
					''do nothing as comparison is on the whole value
					exit select
				case FB_DATATYPE_LONGINT,FB_DATATYPE_ULONGINT,FB_DATATYPE_DOUBLE
					 ''should not be possible cases
					op2=*regstrq(srcreg)
				case else
					asm_error("Converting datatype not handled 03 ="+typedumpToStr(v2->dtype,0))
			end select
		end if
		asm_info("size dst <= size src  changing src dtype by dst dtype")
		asm_info("initial dtype src="+typedumpToStr(v2dtype,0)+" dst="+typedumpToStr(v1dtype,0))
		asm_code("mov "+op1+", "+prefix1+op2)
		exit sub
	end if

	''size dst>src
	asm_info("size dst > size src  changing src dtype by dst dtype")

	if typeIsSigned( v2dtype ) then
		select case typeGetSize( v2dtype )
			case GAS64_BYTE_BYTES, GAS64_WORD_BYTES ''byte/short
				asm_code("movsx "+op1+", "+prefix2+op2)
			case GAS64_DWORD_BYTES ''long
				asm_code("movsxd "+op1+", "+prefix2+op2)
			case else
				Asm_error("in conv something missing 01")
		end select
	else
		select case typeGetSize( v2dtype )
			case GAS64_BYTE_BYTES, GAS64_WORD_BYTES ''ubyte/ushort
				asm_code("movzx "+op1+", "+prefix2+op2)

			case GAS64_DWORD_BYTES ''ulong
				'' in case of register the higher 32bit are already zeroed
				if v2->typ = IR_VREGTYPE_REG then
					asm_info("changing register v1->reg by "+str(v2->reg)+" / "+str(srcreg)+" and "+str(regresult)+" freed")
					reghandle(regresult)=KREGFREE
					regresult=srcreg
					v1->reg=v2->reg
				else
					asm_code("mov "+*regstrd(regresult)+", "+op2)',KNOOPTIM)
				end if

			case else
				Asm_error("in conv something missing 02")
		end select
	end if

end sub
private sub emitStoreStruct( byref v2 as IRVREG,byref op1 as string,byref op3 as string)
	dim as string dest
	'' A dereferenced pointer or array element need not carry a variable symbol.
	'' Copy the returned UDT's size, not the size of an enclosing array variable.
	dim as integer tail_bytes = symbGetSizeOf( v2.subtype ) - GAS64_QWORD_BYTES
	dim as FB_STRUCT_INREG retin2regs=v2.subtype->udt.retin2regs

	'' The second register carries the remainder of a two-register UDT.
	if( (tail_bytes <= 0) orelse (tail_bytes > GAS64_QWORD_BYTES) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	if op3<>"" then emitop3_op4(op3)

	''the data is already in either rax/rdx or xmm0/xmm1 or the 2 other combinations
	''moving 8 first bytes
	select case retin2regs
	case FB_STRUCT_RR
		asm_code("mov "+op1+", rax")
	case FB_STRUCT_RX
		asm_code("mov "+op1+", rax")
		asm_code("movq rdx, xmm0")
	case FB_STRUCT_XX
		asm_code("movq "+op1+", xmm0")
		asm_code("movq rdx, xmm1")
	case FB_STRUCT_XR
		asm_code("movq "+op1+", xmm0")
		asm_code("movq rdx, rax")
	case else
		'' should never happen because hGetReturnTypeGas64Linux() shouldn't
		'' return FB_DATATYPE_STRUCT unless struct is actually returned in
		'' 2 registers and _emitstore() checks hIsStructIn2Regs() before
			'' calling emitStoreStruct() even though udt.retin2regs may contain
			'' FB_STRUCT_X or FB_STRUCT_R.
			errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
			exit sub
	end select

	'' A single register move suffices for a naturally sized tail on the stack.
	if( (op1[0] = asc("-")) andalso (instr(op1, "[rbp]") > 0) ) then
		select case as const tail_bytes
		case GAS64_BYTE_BYTES: dest = "dl"
		case GAS64_WORD_BYTES: dest = "dx"
		case GAS64_DWORD_BYTES: dest = "edx"
		case GAS64_QWORD_BYTES: dest = "rdx"
		end select
		if( len(dest) > 0 ) then
			op1 = hOffsetMemoryOperand( op1, GAS64_QWORD_BYTES )
			asm_code("mov "+op1+", "+dest)
			exit sub
		end if
	end if

	asm_code("lea rax, "+op1)
	asm_code("add rax, 8")

	'' Shift counts are bits, while these stores consume bytes of the tail.
	select case as const tail_bytes
		case GAS64_BYTE_BYTES
			asm_code("mov [rax], dl")
		case GAS64_WORD_BYTES
			asm_code("mov [rax], dx")
		case GAS64_WORD_BYTES + GAS64_BYTE_BYTES
			asm_code("mov [rax], dx")
			asm_code("shr rdx, " + str(GAS64_WORD_BITS))
			asm_code("mov [rax+2], dl")
		case GAS64_DWORD_BYTES
			asm_code("mov [rax], edx")
		case GAS64_DWORD_BYTES + GAS64_BYTE_BYTES
			asm_code("mov [rax], edx")
			asm_code("shr rdx, " + str(GAS64_DWORD_BITS))
			asm_code("mov [rax+4], dl")
		case GAS64_DWORD_BYTES + GAS64_WORD_BYTES
			asm_code("mov [rax], edx")
			asm_code("shr rdx, " + str(GAS64_DWORD_BITS))
			asm_code("mov [rax+4], dx")
		case GAS64_QWORD_BYTES - GAS64_BYTE_BYTES
			asm_code("mov [rax], edx")
			asm_code("shr rdx, " + str(GAS64_DWORD_BITS))
			asm_code("mov [rax+4], dx")
			asm_code("shr rdx, " + str(GAS64_WORD_BITS))
			asm_code("mov [rax+6], dl")
		case GAS64_QWORD_BYTES
			asm_code("mov [rax], rdx")
	end select
end sub
private function hIsSmallStructResult( byref value as IRVREG ) as integer
	if( (env.target.options and FB_TARGETOPT_GAS64_SYSV_STRUCTRET) = 0 ) then return FALSE
	if( typeGetDtAndPtrOnly( value.dtype ) <> FB_DATATYPE_STRUCT ) then return FALSE
	if( value.subtype = NULL ) then return FALSE
	return (value.subtype->lgt > 0) andalso (value.subtype->lgt <= GAS64_QWORD_BYTES)
end function

private function hIsStructIn2Regs( byval v1 as IRVREG ptr ) as integer
	'' test if the VREG is for a struct that would be returned in 2 registers
	'' sym->udt.retin2regs is set by symbStructEnd() and the udt should become
	'' the subtype of the vreg.

	if( v1 = NULL ) then return FALSE
	'' only if the type is a UDT
	if( typeGetDtAndPtrOnly( v1->dtype ) = FB_DATATYPE_STRUCT ) then

		'' only if the UDT was analyzed to return in 2 registers
		if( v1->subtype = NULL ) then return FALSE
		return ( v1->subtype->udt.retin2regs <> FB_STRUCT_NONE )
	end if
	return FALSE
end function

private sub hStoreLoadDestination _
	( _
		byref v1 as IRVREG, _
		byref v2 as IRVREG, _
		byref op1 as string, _
		byref setup_code as string, _
		byref address_reg as integer _
	)

	select case v1.typ
	case IR_VREGTYPE_IDX
		prepare_idx( @v1, op1)

	case IR_VREGTYPE_REG
		dim as integer real_reg = reg_findreal( v1.reg )
		if( v2.typ = IR_VREGTYPE_IMM ) then
			asm_error( "store of an immediate to a register was not expected" )
			if( (v2.value.i >= 0) andalso _
			    (v2.value.i <= GAS64_SIGNED_DWORD_MAX) ) then
				op1 = *regstrd( real_reg )
			else
				op1 = *regstrq( real_reg )
			end if
		else
			dim as FB_DATATYPE dtype = typeGetDtAndPtrOnly( v1.dtype )
			if( typeIsPtr( dtype ) ) then
				dtype = FB_DATATYPE_INTEGER
			end if
			op1 = hBopRegisterName( real_reg, dtype )
		end if

	case IR_VREGTYPE_VAR
		if( v1.sym = NULL ) then
			op1 = str( v1.ofs ) + "[rbp]"
		elseif( hIsNativeElfTlsSymbol( v1.sym ) ) then
			op1 = hNativeElfTlsOperand( v1.sym, v1.ofs )
		elseif( symbIsStatic( v1.sym ) orElse symbIsShared( v1.sym ) ) then
			op1 = *symbGetMangledName( v1.sym ) + _
			      "[rip+" + str( v1.ofs ) + "]"
		else
			op1 = str( v1.ofs ) + "[rbp]"
		end if

	case IR_VREGTYPE_PTR
		if( v1.vidx <> NULL ) then
			if( v1.ofs = 0 ) then
				op1 = "[" + *regstrq( reg_findreal( v1.vidx->reg ) ) + "]"
			else
				op1 = hPointerOperand( @v1 )
			end if
		elseif( (v1.ofs >= GAS64_SIGNED_DWORD_MIN) andalso _
		        (v1.ofs <= GAS64_SIGNED_DWORD_MAX - GAS64_QWORD_BYTES) ) then
			'' A folded zero address has no index either. Leave room for
			'' the upper half of a two-register store in the displacement.
			op1 = "[" + str(v1.ofs) + "]"
		else
			'' RAX holds the value in memory-to-memory moves and wide
			'' immediate stores. Keep the absolute address in a separate
			'' register until the whole store, including its tail, is done.
			'' The second half of a two-register return uses RDX.
			'' Keep it out of the address register spill rotation.
			if( (v2.typ = IR_VREGTYPE_REG) andalso hIsStructIn2Regs( @v2 ) ) then
				var saved_rdx = reghandle(KREG_RDX)
				reghandle(KREG_RDX) = KREGLOCK
				address_reg = reg_findtemp( )
				reghandle(KREG_RDX) = saved_rdx
			else
				address_reg = reg_findtemp( )
			end if
			setup_code = "mov " + *regstrq(address_reg) + ", " + str(v1.ofs)
			op1 = "[" + *regstrq(address_reg) + "]"
		end if

	case IR_VREGTYPE_OFS
		op1 = *symbGetMangledName( v1.sym ) + _
		      "[rip+" + str( v1.ofs ) + "]"

	case else
		asm_error( "store destination vreg type not handled" )
	end select
end sub

private sub hStoreLoadSource _
	( _
		byref v1 as IRVREG, _
		byref v2 as IRVREG, _
		byref op2 as string _
	)

	select case v2.typ
	case IR_VREGTYPE_IDX
		prepare_idx( @v2, op2)

	case IR_VREGTYPE_REG
		dim as FB_DATATYPE dtype = typeGetDtAndPtrOnly( v2.dtype )
		if( typeIsPtr( dtype ) ) then
			dtype = FB_DATATYPE_INTEGER
		end if
		op2 = hBopRegisterName( reg_findreal( v2.reg ), dtype )

	case IR_VREGTYPE_VAR
		if( v2.sym = NULL ) then
			op2 = str( v2.ofs ) + "[rbp]"
		elseif( hIsNativeElfTlsSymbol( v2.sym ) ) then
			op2 = hNativeElfTlsOperand( v2.sym, v2.ofs )
		elseif( symbIsStatic( v2.sym ) orElse symbIsShared( v2.sym ) ) then
			op2 = *symbGetMangledName( v2.sym ) + _
			      "[rip+" + str( v2.ofs ) + "]"
		else
			op2 = str( v2.ofs ) + "[rbp]"
		end if

	case IR_VREGTYPE_PTR
		op2 = hPointerOperand(@v2)

	case IR_VREGTYPE_OFS
		op2 = *symbGetMangledName( v2.sym ) + _
		      "[rip+" + str( v2.ofs ) + "]"

	case IR_VREGTYPE_IMM
		if( (typeGetDtAndPtrOnly( v1.dtype ) = FB_DATATYPE_BOOLEAN) andalso _
		    (v2.value.i <> 0) ) then
			v2.value.i = 1
		end if
		if( typeGetClass( v2.dtype ) = FB_DATACLASS_FPOINT ) then
			op2 = hFloatToHex_asm64( v2.value.f, v2.dtype, 0 )
		else
			op2 = str( v2.value.i )
		end if

	case else
		asm_error( "store source vreg type not handled" )
	end select
end sub

private sub hStoreGetMovePlan _
	( _
		byval dtype as FB_DATATYPE, _
		byref prefix as string, _
		byref load_code as string, _
		byref store_code as string _
	)

	if( typeIsPtr( dtype ) ) then
		dtype = FB_DATATYPE_INTEGER
	end if

	select case dtype
	case FB_DATATYPE_INTEGER, FB_DATATYPE_UINT, FB_DATATYPE_LONGINT, _
	     FB_DATATYPE_ULONGINT, FB_DATATYPE_DOUBLE, FB_DATATYPE_ENUM
		prefix = "QWORD PTR "
		load_code = "mov rax, "
		store_code = ", rax"
	case FB_DATATYPE_LONG, FB_DATATYPE_ULONG, FB_DATATYPE_SINGLE
		prefix = "DWORD PTR "
		load_code = "mov eax, "
		store_code = ", eax"
	case FB_DATATYPE_SHORT, FB_DATATYPE_USHORT
		prefix = "WORD PTR "
		load_code = "movzx eax, "
		store_code = ", ax"
	case FB_DATATYPE_BYTE, FB_DATATYPE_UBYTE, FB_DATATYPE_BOOLEAN, _
	     FB_DATATYPE_CHAR
		prefix = "BYTE PTR "
		load_code = "mov al, "
		store_code = ", al"
	case FB_DATATYPE_WCHAR
		select case typeGetSize( FB_DATATYPE_WCHAR )
		case GAS64_WORD_BYTES
			prefix = "WORD PTR "
			load_code = "movzx eax, "
			store_code = ", ax"
		case GAS64_DWORD_BYTES
			prefix = "DWORD PTR "
			load_code = "mov eax, "
			store_code = ", eax"
		case else
			asm_error( "emitstore datatype WCHAR not handled" )
		end select
	case else
		asm_error( "emitstore datatype not handled: " + _
		           typedumpToStr( dtype, 0 ) )
	end select
end sub

private function hStoreUsesMemory( byref vreg as IRVREG ) as integer
	select case vreg.typ
	case IR_VREGTYPE_VAR, IR_VREGTYPE_IDX, IR_VREGTYPE_PTR
		function = TRUE
	case else
		function = FALSE
	end select
end function

private function hStoreUsesSystemVGOT( ) as integer
	function = ctx.systemv andalso _
	           (fbGetOption( FB_COMPOPT_OUTTYPE ) = FB_OUTTYPE_DYNAMICLIB)
end function

private sub hStoreResolveCommon _
	( _
		byref vreg as const IRVREG, _
		byref operand as string, _
		byval regnum as integer = INVALID _
	)

	if( not hStoreUsesSystemVGOT( ) ) then exit sub
	if( (vreg.sym = NULL) orelse (not symbIsCommon( vreg.sym )) ) then exit sub

	'' The caller may reserve RAX for the address. If both operands are
	'' indirect, the first one needs a separate temporary register.
	if( regnum = INVALID ) then
		regnum = reg_findtemp( )
		reghandle( regnum ) = KREGFREE
	end if

	dim as string reg_name = *regstrq( regnum )
	asm_code( "mov " + reg_name + ", " + _
	          *symbGetMangledName( vreg.sym ) + "@GOTPCREL[rip]" )
	operand = "[" + reg_name + "]"
end sub

private function hStoreEmitMemoryPair _
	( _
		byref v1 as IRVREG, _
		byref v2 as IRVREG, _
		byref op1 as string, _
		byref op2 as string, _
		byval op3 as string, _
		byval op4 as string, _
		byval prefix as string, _
		byval load_code as string, _
		byval store_code as string _
	) as integer

	if( (not hStoreUsesMemory( v1 )) orElse _
	    (not hStoreUsesMemory( v2 )) ) then
		return FALSE
	end if

	if( (v1.typ = IR_VREGTYPE_VAR) andalso _
	    (v2.typ = IR_VREGTYPE_VAR) ) then
		hStoreResolveCommon( v1, op1 )
		hStoreResolveCommon( v2, op2, KREG_RAX )
	end if

	if( op4 <> "" ) then
		emitop3_op4( op4 )
	end if
	asm_code( load_code + prefix + op2 )
	if( op3 <> "" ) then
		emitop3_op4( op3 )
	end if
	asm_code( "mov " + prefix + op1 + store_code )
	return TRUE
end function

private sub hStoreEmitImmediate _
	( _
		byref v1 as IRVREG, _
		byref v2 as IRVREG, _
		byval dtype as FB_DATATYPE, _
		byref op1 as string, _
		byval op2 as string, _
		byval prefix as string _
	)

	if( v1.typ = IR_VREGTYPE_REG ) then
		asm_code( "movNOTUSED? " + prefix + op1 + ", " + op2 )
		exit sub
	end if

	if( (v1.typ <> IR_VREGTYPE_VAR) andalso _
	    (v1.typ <> IR_VREGTYPE_IDX) andalso _
	    (v1.typ <> IR_VREGTYPE_PTR) ) then
		asm_error( "immediate store destination not handled" )
	end if

	hStoreResolveCommon( v1, op1 )
	select case dtype
	case FB_DATATYPE_SINGLE
		asm_code( "mov " + prefix + op1 + ", " + op2 )
	case FB_DATATYPE_DOUBLE
		asm_code( "mov rax, " + op2 )
		asm_code( "mov " + prefix + op1 + ", rax" )
	case FB_DATATYPE_INTEGER, FB_DATATYPE_UINT, FB_DATATYPE_LONGINT, _
	     FB_DATATYPE_ULONGINT, FB_DATATYPE_ENUM
		if( (v2.value.i < GAS64_SIGNED_DWORD_MIN) orElse _
		    (v2.value.i > GAS64_SIGNED_DWORD_MAX) ) then
			if( (v2.value.i >= 0) andalso _
			    (v2.value.i < GAS64_UNSIGNED_DWORD_LIMIT) ) then
				asm_code( "mov eax, +" + op2 )
			else
				asm_code( "mov rax, " + op2 )
			end if
			asm_code( "mov " + prefix + op1 + ", rax" )
		else
			asm_code( "mov " + prefix + op1 + ", " + op2 )
		end if
	case else
		asm_code( "mov " + prefix + op1 + ", " + op2 )
	end select
end sub

private sub hStoreEmitOffset _
	( _
		byref v1 as IRVREG, _
		byref v2 as IRVREG, _
		byref op1 as string, _
		byval op2 as string _
	)

	if( (typeGetDtOnly( v2.dtype ) = FB_DATATYPE_FUNCTION) andalso _
	    hStoreUsesSystemVGOT( ) ) then
		dim as integer bracket = instr( op2, "[" )
		if( bracket <= 1 ) then
			asm_error( "invalid function offset store operand" )
		end if
		asm_code( "mov rax, QWORD PTR " + _
		          left( op2, bracket - 1 ) + "@GOTPCREL[rip]" )
	else
		asm_code( "lea rax, " + op2 )
	end if

	hStoreResolveCommon( v1, op1 )
	asm_code( "mov " + op1 + ", rax" )
end sub

private sub hStoreEmitOther _
	( _
		byref v1 as IRVREG, _
		byref v2 as IRVREG, _
		byval dtype as FB_DATATYPE, _
		byref op1 as string, _
		byval op2 as string, _
		byval op3 as string, _
		byval op4 as string, _
		byval prefix as string _
	)

	if( op3 <> "" ) then
		emitop3_op4( op3 )
	end if
	if( op4 <> "" ) then
		emitop3_op4( op4 )
	end if

	select case v2.typ
	case IR_VREGTYPE_IMM
		hStoreEmitImmediate( v1, v2, dtype, op1, op2, prefix )
	case IR_VREGTYPE_OFS
		hStoreEmitOffset( v1, v2, op1, op2 )
	case else
		hStoreResolveCommon( v1, op1, KREG_RAX )
		asm_code( "mov " + op1 + ", " + op2 )
	end select
end sub

'' Store forms share address classification and register ownership.
''
private sub hEmitStore( byref v1 as IRVREG, byref v2 as IRVREG, byref address_reg as integer )

	dim as string op1,op2,op3,op4,prefix,code1,code2
	dim as FB_DATATYPE dtype

	asm_info("store " + vregPretty( @v1 ) + " := " + vregPretty( @v2 ) )
	asm_info("v1="+vregdumpfull(@v1))
	asm_info("v2="+vregdumpfull(@v2))
	if( typeIsInteger128Scalar( v1.dtype ) andalso _
	    typeIsInteger128Scalar( v2.dtype ) ) then
		if( (hStoreUsesMemory( v1 ) = FALSE) orElse _
		    (hStoreUsesMemory( v2 ) = FALSE) ) then
			asm_error( "128-bit store requires addressable operands" )
			exit sub
		end if
		if( hStoreUsesSystemVGOT( ) andalso _
		    (((v1.sym <> NULL) andalso symbIsCommon( v1.sym )) orElse _
		     ((v2.sym <> NULL) andalso symbIsCommon( v2.sym ))) ) then
			asm_error( "128-bit stores to common dynamic-library symbols are not supported" )
			exit sub
		end if
		hStoreLoadDestination( v1, v2, op1, op3, address_reg )
		hStoreLoadSource( v1, v2, op2)
		if( op4 <> "" ) then emitop3_op4( op4 )
		if( op3 <> "" ) then emitop3_op4( op3 )
		dim as integer scratch_reg = reg_findtemp( )
		dim as string scratch = *regstrq( scratch_reg )
		asm_code( "mov " + scratch + ", QWORD PTR " + op2 )
		asm_code( "mov QWORD PTR " + op1 + ", " + scratch )
		asm_code( "mov " + scratch + ", QWORD PTR " + _
			hOffsetMemoryOperand( op2, GAS64_QWORD_BYTES ) )
		asm_code( "mov QWORD PTR " + _
			hOffsetMemoryOperand( op1, GAS64_QWORD_BYTES ) + ", " + scratch )
		reghandle( scratch_reg ) = KREGFREE
		exit sub
	end if


	if( typeGetSize( v1.dtype ) < typeGetSize( v2.dtype ) ) then
		dim as IRVREG ptr temp0 = any
		temp0 = irhlAllocVreg( v1.dtype, 0 )
		_EmitConvert( temp0, @v2 )
		v2 = *temp0
	end if

	''DESTINATION

	hStoreLoadDestination( v1, v2, op1, op3, address_reg )


	if( (v2.typ = IR_VREGTYPE_REG) andalso hIsStructIn2Regs( @v2 ) ) then
		'' Implicit temporaries also own their stack slots. Reassigning
		'' the symbol offset here would invalidate earlier references.
		emitStoreStruct( v2, op1, op3 )
		exit sub
	end if

	hStoreLoadSource( v1, v2, op2)
	if( (typeGetDtAndPtrOnly( v1.dtype ) = FB_DATATYPE_STRUCT) andalso _
	    (typeGetDtAndPtrOnly( v2.dtype ) = FB_DATATYPE_STRUCT) andalso _
	    hStoreUsesMemory( v1 ) andalso hStoreUsesMemory( v2 ) ) then
		if( op4 <> "" ) then emitop3_op4( op4 )
		if( op3 <> "" ) then emitop3_op4( op3 )
		memcopy( symbGetSizeOf( v1.subtype ), op2, op1, KUSE_LEA, KUSE_LEA )
		exit sub
	end if
	dtype = typeGetDtAndPtrOnly( v1.dtype )
	if( typeIsPtr( dtype ) ) then
		dtype = FB_DATATYPE_INTEGER
	end if
	hStoreGetMovePlan( dtype, prefix, code1, code2 )


	if( hStoreEmitMemoryPair( v1, v2, op1, op2, op3, op4, _
	                          prefix, code1, code2 ) ) then
		exit sub
	end if

	hStoreEmitOther( v1, v2, dtype, op1, op2, op3, op4, prefix )
end sub

private sub _emitstore( byval v1 as IRVREG ptr, byval v2 as IRVREG ptr )
	if( (v1 = NULL) orelse (v2 = NULL) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if
	dim as integer address_reg = KNOTFOUND
	hEmitStore( *v1, *v2, address_reg )
	if( address_reg <> KNOTFOUND ) then reghandle(address_reg) = KREGFREE
end sub
private sub _emitloadres(byval v1 as IRVREG ptr,byval vr as IRVREG Ptr)

	dim as string op1,op2,op3
	if( v1 = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	dim as FB_DATATYPE dtype=typeGetDtAndPtrOnly(v1->dtype)
	dim as integer lgt

	asm_info( "loadres " + vregPretty( v1 ) )
	asm_info("v1="+vregdumpfull(v1))
	asm_info("vr="+vregdumpfull(vr)) ''always not be used replaced by rax/eax/xmm0/etc

	select case v1->typ ''source

		case IR_VREGTYPE_IDX
			prepare_idx(v1,op1)

		case IR_VREGTYPE_VAR ''format varname ofs1   local/static  ofs1 could be zero
			if( v1->sym = NULL ) then
				errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
				exit sub
			end if
			if hIsNativeElfTlsSymbol(v1->sym) then
				op1 = hNativeElfTlsOperand(v1->sym, v1->ofs)
			elseif symbIsStatic(v1->sym) Or symbisshared(v1->sym) then
				op1=*symbGetMangledName(v1->sym)+"[rip+"+Str(v1->ofs)+"]"
			else
				op1=Str(v1->ofs)+"[rbp]"
			end if

		case IR_VREGTYPE_PTR ''format ofs1 <vidx=reg>
			op1=Str(v1->ofs)+"["+*regstrq(reg_findreal(v1->vidx->reg))+"]"

			'case IR_VREGTYPE_OFS ''format varname ofs1   static  ofs1 could be zero  ''kept as could be used
			'op1=*symbGetMangledName(v1->sym)+"[rip+"+str(v1->ofs)+"]"    ''never happens
			asm_error("in loadres OFS not handled")

		case IR_VREGTYPE_REG
			op1=*regstrq(reg_findreal(v1->reg))

		case else
			asm_error("in loadres typ not handled")
	end select

	if( typeIsInteger128Scalar( v1->dtype ) ) then
		if( v1->typ <> IR_VREGTYPE_VAR ) then
			asm_error( "128-bit return value is not stored in a local result slot" )
			exit sub
		end if
		asm_code( "mov rax, QWORD PTR " + op1 )
		asm_code( "mov rdx, QWORD PTR " + _
			hOffsetMemoryOperand( op1, GAS64_QWORD_BYTES ) )
		exit sub
	end if

	if( hUsesSystemVCAbi( ctx.currproc ) andalso _
	    hIsCLongDoubleType( v1->dtype, v1->subtype ) andalso _
	    (v1->subtype->lgt = GAS64_SYSTEMV_LONG_DOUBLE_BYTES) ) then
		'' A public CDecl procedure returns SysV long double through ST(0).
		asm_code( "fld TBYTE PTR " + op1 )
		exit sub
	end if

	if( hIsSmallStructResult( *v1 ) ) then
		'' The hidden result local occupies a complete stack slot. Only
		'' its low bytes are part of the record, as required by SysV.
		asm_code( "mov rax, QWORD PTR " + op1 )
		exit sub
	end if

	if( hIsStructIn2Regs( v1 ) ) then
		''Structure returned in 2 registers, linux only
		''assuming in this case fb$result is always defined like xxx[rbp]
		if( (v1->typ <> IR_VREGTYPE_VAR) orelse symbIsStatic( v1->sym ) orelse _
		    symbIsShared( v1->sym ) orelse (v1->sym->subtype = NULL) ) then
			asm_error("IR_VREGTYPE not handled in emitloadres (linux)")
			exit sub
		end if
		lgt=v1->sym->lgt
		op2=Str(v1->ofs+GAS64_QWORD_BYTES)+"[rbp]"
		select case as const v1->sym->subtype->udt.retin2regs
			case FB_STRUCT_RR ''only integers in RAX and RDX
				asm_code("mov rax, "+op1)
				asm_code("mov rdx, "+op2)
			case FB_STRUCT_RX ''first part in RAX then in XMMO
				asm_code("mov rax, "+op1)
				if lgt=(GAS64_QWORD_BYTES+GAS64_DWORD_BYTES) then
					asm_code("movss xmm0, "+op2)
				else
					asm_code("movsd xmm0, "+op2)
				end if
			case FB_STRUCT_XR ''first part in XMMO then in RAX
				asm_code("movsd xmm0, "+op1)
				asm_code("mov "+*regstrq(KREG_RAX)+", "+op2)
			case FB_STRUCT_XX ''only floats in XMM0 and XMM1
				asm_code("movsd xmm0, "+op1)
				if lgt=(GAS64_QWORD_BYTES+GAS64_DWORD_BYTES) then
					asm_code("movss xmm1, "+op2)
				else
					asm_code("movsd xmm1, "+op2)
				end if
		end select
	else
		if typeget(dtype)=FB_DATATYPE_POINTER then dtype=FB_DATATYPE_INTEGER
		if op3<>"" then emitop3_op4(op3)
		select case dtype
			case FB_DATATYPE_DOUBLE
				''
				''                                    return   return
				''                                      in       in
				''            struct    not-struct     regs    floats
				'' winlibs     rax        xmm0           1       0
				'' mingw-w64   xmm0       xmm0           1       1
				'' linux       xmm0       xmm0           0       0
				'' freebsd     xmm0       xmm0           1       1
				''
				if symbGetType( v1->sym)<>FB_DATATYPE_STRUCT then
					asm_code("movq xmm0, "+op1)
				else
					if( (env.target.options and FB_TARGETOPT_RETURNINREGS) <> 0 ) then
						if( (env.target.options and FB_TARGETOPT_RETURNINFLTS) <> 0 ) then
							asm_code("movq xmm0, "+op1)
						else
							asm_code("mov rax, "+op1)
						end if
					else
						asm_code("movq xmm0, "+op1)
					end if
				end if
			case FB_DATATYPE_SINGLE
				if symbGetType( v1->sym)<>FB_DATATYPE_STRUCT then
					asm_code("movd xmm0, "+op1)
				else
					if( (env.target.options and FB_TARGETOPT_RETURNINREGS) <> 0 ) then
						if( (env.target.options and FB_TARGETOPT_RETURNINFLTS) <> 0 ) then
							asm_code("movd xmm0, "+op1)
						else
							asm_code("mov eax, "+op1)
						end if
					else
						asm_code("movd xmm0, "+op1)
					end if
				end if
			case FB_DATATYPE_INTEGER,FB_DATATYPE_UINT,FB_DATATYPE_LONGINT,FB_DATATYPE_ULONGINT,FB_DATATYPE_ENUM
				asm_code("mov "+*regstrq(KREG_RAX)+", "+op1)
			case FB_DATATYPE_LONG,FB_DATATYPE_ULONG
				asm_code("mov "+*regstrd(KREG_RAX)+", DWORD PTR "+op1)
			case FB_DATATYPE_SHORT,FB_DATATYPE_USHORT
				asm_code("movzx "+*regstrq(KREG_RAX)+", WORD PTR "+op1)
			case FB_DATATYPE_BYTE,FB_DATATYPE_UBYTE,FB_DATATYPE_BOOLEAN,FB_DATATYPE_CHAR
				asm_code("movzx "+*regstrq(KREG_RAX)+", BYTE PTR "+op1)
			case else
				asm_error("in loadres datatype not handled ="+typedumpToStr(v1->dtype,0))
		end select
	end if

end sub
private sub _emitaddr(byval op as integer,byval v1 as IRVREG ptr,byval vr as IRVREG Ptr)

	if( (v1 = NULL) orelse (vr = NULL) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	dim as string op1,op3
	dim as integer is_native_tls_address = FALSE
	asm_info( IIf(op=AST_OP_ADDROF,"addrof ","deref ") + vregPretty( v1 ) )
	asm_info("v1="+vregdumpfull(v1))
	asm_info("vr="+vregdumpfull(vr))

	if vr->typ<>IR_VREGTYPE_REG then
		asm_error("vr in addrof/deref not a reg")
		exit sub
	end if

	if v1->sym andalso symbisvaliststructarray( v1->sym->typ,v1->sym->subtype)and symbIsParamVarByRef(v1->sym) then
		asm_info("CVA_GCC changing addrof by deref")
		if op=AST_OP_ADDROF then
			op=AST_OP_DEREF
		end if
	end if

	reg_findfree(vr->reg)

	select case( op )
		case AST_OP_ADDROF '' ====== ADDROF =======================================================

			select case v1->typ ''source

				case IR_VREGTYPE_IDX
					prepare_idx(v1,op1)

				case IR_VREGTYPE_VAR ''format varname ofs1   local/static  ofs1 could be zero
					if v1->sym = NULL then
						op1 = Str(v1->ofs) + "[rbp]"
					elseif hIsNativeElfTlsSymbol(v1->sym) then
						hLoadNativeElfTlsAddress( _
							v1->sym, regstrq(reg_findreal(vr->reg)), v1->ofs)
						is_native_tls_address = TRUE
					elseif symbIsStatic(v1->sym) Or symbisshared(v1->sym) or symbIsLabel(v1->sym) then
						op1=*symbGetMangledName(v1->sym)+"[rip+"+Str(v1->ofs)+"]"
					else
						op1=Str(v1->ofs)+"[rbp]"
					end if

				case IR_VREGTYPE_PTR ''format ofs1 <vidx=reg>
					op1=Str(v1->ofs)+"["+*regstrq(reg_findreal(v1->vidx->reg))+"]"

				case IR_VREGTYPE_OFS ''format varname ofs1   static  ofs1 could be zero  ''kept as could be used
					op1=*symbGetMangledName(v1->sym)+"[rip+"+str(v1->ofs)+"]"    ''never happens
					asm_error("in emitaddr OFS not handled")

				case else
					asm_error("typ in addrof not handled")
			end select
			if op3<>"" then emitop3_op4(op3)
			'if v1->typ=IR_VREGTYPE_PTR and instr(vregPretty( v1 ),"FBARRAY1<12PARTICLETAIL>")then' and *symbGetMangledName(v1->sym)=then
				'asm_info("CANCEL addrof ptr=")
				'asm_code("mov "+*regstrq(reg_findreal(vr->reg))+", "+*regstrq(reg_findreal(v1->vidx->reg)))
			'else
				if( is_native_tls_address = FALSE ) then _
					asm_code("lea "+*regstrq(reg_findreal(vr->reg))+", "+op1)
			'end if
		case AST_OP_DEREF '' ====== DEREF =========================================================
			select case v1->typ ''source
				case IR_VREGTYPE_IDX
					prepare_idx(v1,op1)
					if op3<>"" then emitop3_op4(op3)

				case IR_VREGTYPE_VAR ''format varname ofs1   local/static  ofs1 could be zero
					if v1->sym = NULL then
						op1 = Str(v1->ofs) + "[rbp]"
					elseif hIsNativeElfTlsSymbol(v1->sym) then
						op1 = hNativeElfTlsOperand(v1->sym, v1->ofs)
					elseif symbIsStatic(v1->sym) Or symbisshared(v1->sym) then
						if (symbIsCommon(v1->sym)) andalso ctx.systemv=true andalso fbGetOption( FB_COMPOPT_OUTTYPE ) = FB_OUTTYPE_DYNAMICLIB then
							asm_code("mov rax, "+*symbGetMangledName(v1->sym)+"@GOTPCREL[rip]")
							op1="[rax]"
						else
							op1=*symbGetMangledName(v1->sym)+"[rip+"+Str(v1->ofs)+"]"
						end if
					else
						op1=Str(v1->ofs)+"[rbp]"
					end if

				case IR_VREGTYPE_PTR ''format ofs1 <vidx=reg>
					op1=Str(v1->ofs)+"["+*regstrq(reg_findreal(v1->vidx->reg))+"]"

				case IR_VREGTYPE_OFS ''format varname ofs1   static  ofs1 could be zero
					op1=*symbGetMangledName(v1->sym)+"[rip+"+str(v1->ofs)+"]"

				case IR_VREGTYPE_REG
					op1="["+*regstrq(reg_findreal(v1->reg))+"]"
				case else
					asm_error("typ in deref not handled")
			end select

			if v1->typ = IR_VREGTYPE_OFS then
				asm_code("lea "+*regstrq(reg_findreal(vr->reg))+", "+op1)
			else
				asm_code("mov "+*regstrq(reg_findreal(vr->reg))+", "+op1)
			end if
			asm_info("vr type="+Str(vr->reg)+" / "+ Str(vr->typ))
	end select

end sub
sub save_call(byref func as string,byval vr as IRVREG ptr,byval vrreg as integer)

	''vrreg not yet really used so don't need to be spilled and will be forced after by restore_vrreg
	if vr<>0 then reghandle(vrreg)=KREGFREE
	''saving registers if needed
	reg_save

	''proceeding different but need to count the argument otherwise could generate problem if no at least one standard call.
	if ctx.argcptmax=0 then
		ctx.argcptmax=1
	end if

	if ctx.systemv=true andalso fbGetOption( FB_COMPOPT_OUTTYPE ) = FB_OUTTYPE_DYNAMICLIB then
		asm_code("call "+func+"@PLT")
	else
		asm_code("call "+func)
	end if

	if vr<>0 then reghandle(vrreg)=vr->reg
end sub

private sub hCallLoadArgument _
	( _
		byref vreg as IRVREG, _
		byref dtype as FB_DATATYPE, _
		byref operand as string, _
		byref real_reg as integer _
	)

	if( (not typeIsPtr( vreg.dtype )) andalso _
	    symbIsValistStructArray( vreg.dtype, vreg.subtype ) ) then
		asm_info( "CVA_GCC so use the addr and not the value" )
		dim as IRVREG ptr address_vreg
		address_vreg = irhlAllocVreg( FB_DATATYPE_INTEGER, NULL )
		_emitaddr( AST_OP_ADDROF, @vreg, address_vreg )
		vreg = *address_vreg
	end if

	dtype = typeGetDtAndPtrOnly( vreg.dtype )
	if( typeGet( dtype ) = FB_DATATYPE_POINTER ) then
		dtype = FB_DATATYPE_INTEGER
	end if

	select case vreg.typ
	case IR_VREGTYPE_IDX
		prepare_idx( @vreg, operand)

	case IR_VREGTYPE_REG
		real_reg = reg_findreal( vreg.reg )
		if( dtype = FB_DATATYPE_STRUCT ) then
			operand = *regstrq( real_reg )
		else
			operand = hBopRegisterName( real_reg, dtype )
		end if

	case IR_VREGTYPE_VAR
		if( hIsNativeElfTlsSymbol( vreg.sym ) ) then
			operand = hNativeElfTlsOperand( vreg.sym, vreg.ofs )
		elseif( (vreg.sym <> NULL) andalso _
		    (symbIsStatic( vreg.sym ) orElse symbIsShared( vreg.sym )) ) then
			operand = *symbGetMangledName( vreg.sym ) + _
			          "[rip+" + str( vreg.ofs ) + "]"
		else
			operand = str( vreg.ofs ) + "[rbp]"
		end if

	case IR_VREGTYPE_PTR
		if( vreg.vidx <> NULL ) then
			real_reg = reg_findreal( vreg.vidx->reg )
		end if
		operand = hPointerOperand(@vreg)

	case IR_VREGTYPE_OFS
		operand = *symbGetMangledName( vreg.sym ) + _
		          "[rip+" + str( vreg.ofs ) + "]"

	case IR_VREGTYPE_IMM
		if( typeGetClass( dtype ) = FB_DATACLASS_FPOINT ) then
			operand = hFloatToHex_asm64( vreg.value.f, dtype, 0 )
		else
			if( (dtype = FB_DATATYPE_BOOLEAN) andalso _
			    (vreg.value.i <> 0) ) then
				vreg.value.i = 1
			end if
			operand = str( vreg.value.i )
		end if

	case else
		asm_error( "call argument vreg type not handled" )
	end select
end sub

private sub hCallQueuePush _
	( _
		queued_instructions() as string, _
		byref instruction_count as integer, _
		byval instruction as string _
	)

	if( (instruction_count < 0) orelse _
	    (instruction_count >= GAS64_CALL_PUSH_MAXIMUM) ) then
		asm_error( "too many queued call-stack instructions" )
		exit sub
	end if

	if( instruction_count >= ubound( queued_instructions ) ) then
		dim as integer capacity = ubound( queued_instructions )
		dim as integer new_capacity
		if( capacity <= 0 ) then
			new_capacity = GAS64_CALL_PUSH_INITIAL_CAPACITY
		elseif( capacity >= GAS64_CALL_PUSH_MAXIMUM \ 2 ) then
			new_capacity = GAS64_CALL_PUSH_MAXIMUM
		else
			new_capacity = capacity * 2
		end if
		if( new_capacity <= capacity ) then
			asm_error( "cannot grow call-stack instruction queue" )
			exit sub
		end if
		redim preserve queued_instructions(1 to new_capacity)
	end if

	instruction_count += 1
	queued_instructions( instruction_count ) = instruction
	asm_info( "MPUSH=" + str( instruction_count ) + " " + instruction )
end sub

private sub hCallQueueSystemVStackArgument _
	( _
		byref v2 as IRVREG, _
		byval dtype as FB_DATATYPE, _
		byref op1 as string, _
		byval op3 as string, _
		byval reg2 as integer, _
		pushstr() as string, _
		byref pushnbstr as integer, _
		byref pushsize as longint _
	)

	dim as integer lgt, ofst

				''=================================
	''LNX parameter on stack using push
	''=================================
	if v2.typ=IR_VREGTYPE_IMM then
		pushsize+=GAS64_QWORD_BYTES
		asm_info("typeclass="+str(typeGetClass( dtype ))+" "+str(FB_DATACLASS_FPOINT))
		if typeGetClass( dtype ) = FB_DATACLASS_FPOINT then
			if dtype=FB_DATATYPE_SINGLE then
				'' PUSH sign-extends its 32-bit immediate. Signed decimal bits
				'' also encode negative Singles, whose unsigned hex pattern is
				'' outside the assembler's signed immediate range.
				union SINGLE_IMMEDIATE
					value as single
					bits as long
				end union
				dim as SINGLE_IMMEDIATE immediate
				immediate.value = v2.value.f
				hCallQueuePush( pushstr(), pushnbstr, "push " + str( immediate.bits ) )
			else
				hCallQueuePush( pushstr(), pushnbstr, "push rax" )
				hCallQueuePush( pushstr(), pushnbstr, "mov rax, "+op1 )
			end if
		elseif v2.value.i>=GAS64_SIGNED_DWORD_MIN and v2.value.i<GAS64_SIGNED_DWORD_LIMIT then
			hCallQueuePush( pushstr(), pushnbstr, "push "+op1 )
		else
			hCallQueuePush( pushstr(), pushnbstr, "push rax" )
			hCallQueuePush( pushstr(), pushnbstr, "mov rax, "+op1 )
		end if
	else
		if( (dtype=FB_DATATYPE_STRUCT) orElse typeIsInteger128Scalar( dtype ) ) then
			if( typeIsInteger128Scalar( dtype ) ) then
				lgt = GAS64_INT128_BYTES
			else
				lgt = v2.subtype->lgt
			end if
			pushsize += ((clngint(lgt) + GAS64_QWORD_BYTES - 1) and _
			             not (GAS64_QWORD_BYTES - 1))
			if( lgt > GAS64_QWORD_BYTES ) then
				'' PUSH reads a whole eightbyte. Read the high part from
				'' the last eight bytes inside the object, then shift away
				'' any overlap with the preceding slot. The queue is emitted
				'' in reverse, starting with the highest address.
				ofst = lgt - GAS64_QWORD_BYTES
				while( lgt > GAS64_QWORD_BYTES )
					hCallQueuePush( pushstr(), pushnbstr, "push [rax]" )
					lgt -= GAS64_QWORD_BYTES
					dim as integer stepbytes = GAS64_QWORD_BYTES
					if( lgt < stepbytes ) then stepbytes = lgt
					hCallQueuePush( pushstr(), pushnbstr, "sub rax, " + str(stepbytes) )
				wend
				if( lgt < GAS64_QWORD_BYTES ) then
					hCallQueuePush( pushstr(), pushnbstr, "shr QWORD PTR [rsp], " + _
					                str((GAS64_QWORD_BYTES - lgt) * GAS64_BYTE_BITS) )
				end if
				hCallQueuePush( pushstr(), pushnbstr, "push [rax]" )
				hCallQueuePush( pushstr(), pushnbstr, "add rax, " + str(ofst) )
				if v2.typ=IR_VREGTYPE_REG then
					if( typeIsInteger128Scalar( dtype ) ) then
						asm_error( "128-bit stack argument is not in addressable storage" )
						exit sub
					end if
					hCallQueuePush( pushstr(), pushnbstr, "mov rax, "+op1 )
				else
					hCallQueuePush( pushstr(), pushnbstr, "lea rax, "+op1 )
				end if
			elseif( lgt < GAS64_QWORD_BYTES ) then
				'' There is no full eightbyte to read. Build a padded slot
				'' before later arguments can reuse the address register.
				if( hReserveStackSlot( ctx.stkcopy, GAS64_QWORD_BYTES ) = FALSE ) then exit sub
				if( op3 <> "" ) then emitop3_op4( op3 )
				dim as string slot = str(-ctx.stkcopy) + "[rbp]"
				asm_code( "mov QWORD PTR " + slot + ", 0", KNOALL )
				memcopy( lgt, op1, slot, iif( v2.typ = IR_VREGTYPE_REG, KUSE_MOV, KUSE_LEA ), KUSE_LEA )
				hCallQueuePush( pushstr(), pushnbstr, "push QWORD PTR " + slot )
				exit sub
			else
				hCallQueuePush( pushstr(), pushnbstr, "push "+op1 )
			end if
		else
			''not a structure
			pushsize+=GAS64_QWORD_BYTES
			if v2.typ=IR_VREGTYPE_OFS then
				if typeGetDtOnly( v2.dtype )=FB_DATATYPE_FUNCTION andalso fbGetOption( FB_COMPOPT_OUTTYPE ) = FB_OUTTYPE_DYNAMICLIB then
					hCallQueuePush( pushstr(), pushnbstr, "push rax" )
					hCallQueuePush( pushstr(), pushnbstr, "mov rax, QWORD PTR "+left(op1,instr(op1,"[")-1)+"@GOTPCREL[rip]" )
				else
					hCallQueuePush( pushstr(), pushnbstr, "push rax" )
					hCallQueuePush( pushstr(), pushnbstr, "lea rax, "+op1 )
				end if
			else
				if v2.typ=IR_VREGTYPE_REG then
					'MPUSH("mov rax, "+op1)
					'' Pushes are emitted after every argument has been loaded.
					'' Later loads can spill and reuse this register, so keep the
					'' scalar value in the call's temporary stack-copy area.
					if( (ctx.stkcopy < 0) orElse _
					    (ctx.stkcopy > &h7FFFFFFFFFFFFFFFLL - GAS64_QWORD_BYTES) ) then
						asm_error( "call stack-copy size overflow" )
						exit sub
					end if
					ctx.stkcopy += GAS64_QWORD_BYTES
					op1 = "QWORD PTR " + str( -ctx.stkcopy ) + "[rbp]"
					asm_code( "mov " + op1 + ", " + *regstrq( reg2 ), KNOALL )
					hCallQueuePush( pushstr(), pushnbstr, "push " + op1 )
				'elseif dtype=FB_DATATYPE_STRUCT then  ''incoherent test not a strucure before
					'MPUSH("lea rax, "+op1)
				else
					'MPUSH("mov rax, "+op1)
					hCallQueuePush( pushstr(), pushnbstr, "push "+op1 )
				end if
			end if
		end if
		if op3<>"" then
			'' MPUSH entries are emitted in reverse, so address setup
			'' is appended after the instruction that consumes it.
			hCallQueuePush( pushstr(), pushnbstr, op3 )
		end if
	end if
''end of LNX
end sub

private sub hCallEmitWindowsStackSlot _
	( _
		byref v2 as const IRVREG, _
		byval dtype as FB_DATATYPE, _
		byval cptarg as integer, _
		byval op1 as string _
	)

	dim as integer lgt
	dim as string slot = str( (cptarg - 1) * GAS64_QWORD_BYTES ) + "[rsp]"
	if dtype=FB_DATATYPE_STRUCT then
		if( v2.subtype = NULL ) then
			errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
			exit sub
		end if

		lgt = v2.subtype->lgt
	else
		lgt=symbGetDatatypeInfo(dtype).size
	end if

	if v2.typ=IR_VREGTYPE_REG then
		select case as const lgt
			case GAS64_BYTE_BYTES
				asm_code("mov BYTE PTR "+slot+", "+op1)
			case GAS64_WORD_BYTES
				asm_code("mov WORD PTR "+slot+", "+op1)
			case GAS64_DWORD_BYTES
				asm_code("mov DWORD PTR "+slot+", "+op1)
			case GAS64_QWORD_BYTES
				asm_code("mov QWORD PTR "+slot+", "+op1)
		end select
	else
		select case as const lgt
			case GAS64_BYTE_BYTES
				asm_code("mov al, "+op1)
				asm_code("mov BYTE PTR "+slot+", al")
			case GAS64_WORD_BYTES
				asm_code("mov ax, "+op1)
				asm_code("mov WORD PTR "+slot+", ax")
			case GAS64_DWORD_BYTES
				asm_code("mov eax, "+op1)
				asm_code("mov DWORD PTR "+slot+", eax")
			case GAS64_QWORD_BYTES
				asm_code("mov rax, "+op1)
				asm_code("mov QWORD PTR "+slot+", rax")
		end select
	end if
end sub

private sub hCallLoadFloatImmediate _
	( _
		byref vreg as const IRVREG, _
		byval dtype as FB_DATATYPE, _
		byref operand as const string _
	)

	'' Both widths arrive in the IR as DOUBLE. Only the all-zero bit
	'' pattern may use XOR. Numeric equality also matches negative zero.
	if( fbHostFloatBits( vreg.value.f ) = 0 ) then
		asm_code( "xor eax, eax" )
	elseif( dtype = FB_DATATYPE_SINGLE ) then
		asm_code( "mov eax, " + operand )
	else
		asm_code( "mov rax, " + operand )
	end if
end sub

private sub hCallEmitWindowsStackArgument _
	( _
		byval v2 as IRVREG ptr, _
		byval dtype as FB_DATATYPE, _
		byval paramtype as integer, _
		byval cptarg as integer, _
		byval cptint as integer, _
		byval reg2 as integer, _
		byval variadic as boolean, _
		byval op3 as string, _
		byref op1 as string _
	)

	if( v2 = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	dim as integer lgt
	dim as string slot = str( (cptarg - 1) * GAS64_QWORD_BYTES ) + "[rsp]"
	dim as string regtempo
	''======
	'' WDS
	''======

	if op3<>"" then emitop3_op4(op3)
	if paramtype=KPARAMSK1 then

		hCallEmitWindowsStackSlot( *v2, dtype, cptarg, op1 )

	elseif paramtype=KPARAMSK2 then
		''structure passed byval with ptr in a register
		''reg2 contains possibly the register if IR_VREGTYPE_REG
		reg_transfer(listreg(cptint),reg2)''is the reg free ?
		'asm_info("datatype="+str(typeGetDtOnly( v2->dtype ))+" "+str(FB_DATATYPE_FUNCTION))
		'asm_info("DLL="+str(fbGetOption( FB_COMPOPT_OUTTYPE ))+" "+str(FB_OUTTYPE_DYNAMICLIB))

		if( typeIsInteger128Scalar( dtype ) = FALSE ) then
			asm_code("lea "+*regstrq(listreg(cptint))+", "+op1)
		end if

		''byval structure passed by pointer
		asm_info("copying byval parameter on stack")
		asm_info("stk="+Str(ctx.stkcopy))
		if( typeIsInteger128Scalar( dtype ) ) then
			lgt = GAS64_INT128_BYTES
		else
			if( v2->subtype = NULL ) then
				errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
				exit sub
			end if

			lgt = v2->subtype->lgt
		end if
		if( hCallReserveStackCopy( ctx.stkcopy, lgt ) = FALSE ) then
			errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
			exit sub
		end if
		asm_info("stk12="+Str(ctx.stkcopy))
		regtempo=*regstrq(listreg(cptint))
		if( typeIsInteger128Scalar( dtype ) ) then
			if( v2->typ = IR_VREGTYPE_IMM ) then
				asm_code( "mov rax, " + op1 )
				asm_code( "mov QWORD PTR " + str(-ctx.stkcopy) + "[rbp], rax" )
				asm_code( "mov QWORD PTR " + str(-ctx.stkcopy + GAS64_QWORD_BYTES) + _
					"[rbp], " + IIf( typeIsSigned( dtype ) andalso (v2->value.i < 0), "-1", "0" ) )
			else
				asm_code( "mov rax, QWORD PTR " + op1 )
				asm_code( "mov QWORD PTR " + str(-ctx.stkcopy) + "[rbp], rax" )
				asm_code( "mov rax, QWORD PTR " + _
					hOffsetMemoryOperand( op1, GAS64_QWORD_BYTES ) )
				asm_code( "mov QWORD PTR " + str(-ctx.stkcopy + GAS64_QWORD_BYTES) + _
					"[rbp], rax" )
			end if
		else
			memcopy(lgt,regtempo,str(-ctx.stkcopy)+"[rbp]",KUSE_LEA,KUSE_LEA)
		end if
		asm_code("lea "+*regstrq(listreg(cptint))+", "+str(-ctx.stkcopy)+"[rbp]")

		if variadic andalso (ctx.target = FB_COMPTARGET_WIN32) then
			asm_code("mov QWORD PTR "+slot+", "+*regstrq(listreg(cptint)),KNOOPTIM)
		end if
	else
		''KPARAMSK3
		if( typeIsInteger128Scalar( dtype ) ) then
			lgt = GAS64_INT128_BYTES
			if( hCallReserveStackCopy( ctx.stkcopy, lgt ) = FALSE ) then
				errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
				exit sub
			end if
			if( v2->typ = IR_VREGTYPE_IMM ) then
				asm_code( "mov rax, " + op1 )
				asm_code( "mov QWORD PTR " + str(-ctx.stkcopy) + "[rbp], rax" )
				asm_code( "mov QWORD PTR " + str(-ctx.stkcopy + GAS64_QWORD_BYTES) + _
					"[rbp], " + IIf( typeIsSigned( dtype ) andalso (v2->value.i < 0), "-1", "0" ) )
			else
				asm_code( "mov rax, QWORD PTR " + op1 )
				asm_code( "mov QWORD PTR " + str(-ctx.stkcopy) + "[rbp], rax" )
				asm_code( "mov rax, QWORD PTR " + _
					hOffsetMemoryOperand( op1, GAS64_QWORD_BYTES ) )
				asm_code( "mov QWORD PTR " + str(-ctx.stkcopy + GAS64_QWORD_BYTES) + _
					"[rbp], rax" )
			end if
			asm_code( "lea rax, " + str(-ctx.stkcopy) + "[rbp]" )
			asm_code( "mov QWORD PTR " + slot + ", rax" )
		elseif v2->typ=IR_VREGTYPE_IMM then
			if dtype=FB_DATATYPE_SINGLE then
				hCallLoadFloatImmediate( *v2, dtype, op1 )
				asm_code("mov DWORD PTR "+slot+", eax")
			elseif dtype=FB_DATATYPE_DOUBLE then
				hCallLoadFloatImmediate( *v2, dtype, op1 )
				asm_code("mov QWORD PTR "+slot+", rax")
			else
				if v2->value.i<GAS64_SIGNED_DWORD_MIN or v2->value.i>GAS64_SIGNED_DWORD_MAX then
					if (v2->value.i >= 0) andalso (v2->value.i < GAS64_UNSIGNED_DWORD_LIMIT) then
						asm_code("mov eax, "+op1)
					else
						asm_code("mov rax, "+op1)
					end if
					asm_code("mov QWORD PTR "+slot+", rax")
				else
					asm_code("mov QWORD PTR "+slot+", "+op1)
				end if
			end if
		else
			''not immediat
			if v2->typ=IR_VREGTYPE_REG then
				if dtype=FB_DATATYPE_STRUCT then
					''byval structure passed by pointer copy on stack
					asm_info("copying byval parameter on stack")
					asm_info("stk="+Str(ctx.stkcopy))
					if( v2->subtype = NULL ) then
						errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
						exit sub
					end if
					if( hCallReserveStackCopy( ctx.stkcopy, v2->subtype->lgt ) = FALSE ) then
						errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
						exit sub
					end if
					asm_info("stk10="+Str(ctx.stkcopy))
					memcopy(v2->subtype->lgt,op1,str(-ctx.stkcopy)+"[rbp]",KUSE_MOV,KUSE_LEA)
					asm_code("lea rax, "+Str(-ctx.stkcopy)+"[rbp]")
					asm_code("mov "+slot+", rax")
				else
					asm_code("mov "+slot+", "+op1)
				end if
			else
				if v2->typ=IR_VREGTYPE_OFS orelse (dtype=FB_DATATYPE_STRUCT) then
					if typeGetDtOnly( v2->dtype )=FB_DATATYPE_FUNCTION andalso ctx.systemv=true andalso fbGetOption( FB_COMPOPT_OUTTYPE ) = FB_OUTTYPE_DYNAMICLIB then
						asm_code("mov rax, QWORD PTR "+left(op1,instr(op1,"[")-1)+"@GOTPCREL[rip]")
					else
						asm_code("lea rax, "+op1)
					end if
				else
					asm_code("mov rax, "+op1)
				end if

				if dtype=FB_DATATYPE_STRUCT then
					 ''byval structure passed by pointer copy on stack
					asm_info("copying byval parameter on stack")
					asm_info("stk="+Str(ctx.stkcopy))
					if( v2->subtype = NULL ) then
						errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
						exit sub
					end if
					if( hCallReserveStackCopy( ctx.stkcopy, v2->subtype->lgt ) = FALSE ) then
						errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
						exit sub
					end if
					asm_info("stk11="+Str(ctx.stkcopy))
					memcopy(v2->subtype->lgt,"rax",Str(-ctx.stkcopy)+"[rbp]",KUSE_MOV,KUSE_LEA)
					asm_code("lea rax, "+Str(-ctx.stkcopy)+"[rbp]")
					asm_code("mov QWORD PTR "+slot+", rax")
				else
					asm_code("mov QWORD PTR "+slot+", rax")
				end if
			end if
		end if
	end if
end sub

private sub hCallEmitImmediateRegisterArgument _
	( _
		byref v2 as IRVREG, _
		byval dtype as FB_DATATYPE, _
		byval cptarg as integer, _
		byval cptint as integer, _
		byval cptfloat as integer, _
		byval reg2 as integer, _
		byval variadic as boolean, _
		byval op1 as string _
	)

	if( (dtype = FB_DATATYPE_SINGLE) orelse (dtype = FB_DATATYPE_DOUBLE) ) then
		dim as string xmm = "xmm" + str( cptfloat - 1 )
		'' Numeric equality would turn -0.0 into +0.0.
		if( fbHostFloatBits( v2.value.f ) = 0 ) then
			asm_code( "pxor " + xmm + ", " + xmm )
		elseif( dtype = FB_DATATYPE_SINGLE ) then
			asm_code( "mov eax, " + op1 )
			asm_code( "movd " + xmm + ", eax" )
		else
			asm_code( "mov rax, " + op1 )
			asm_code( "movq " + xmm + ", rax" )
		end if
		if( variadic andalso (ctx.target = FB_COMPTARGET_WIN32) ) then
			'' A Windows variadic callee may home the integer registers.
			'' Duplicate the actual XMM bits, including the PXOR case.
			'' Keep the XMM load as well as the copy. Folding the two
			'' moves would leave only the integer argument initialized.
			if( dtype = FB_DATATYPE_SINGLE ) then
				asm_code( "movd " + *regstrd( listreg( cptint ) ) + ", " + xmm, KNOOPTIM )
			else
				asm_code( "movq " + *regstrq( listreg( cptint ) ) + ", " + xmm, KNOOPTIM )
				asm_code( "movq QWORD PTR " + str( (cptarg - 1) * GAS64_QWORD_BYTES ) + _
				          "[rsp], " + xmm, KNOOPTIM )
			end if
		end if
	else
		reg_transfer( listreg( cptint ), reg2 )
		if( v2.value.i = 0 ) then
			asm_code( "xor " + *regstrd( listreg( cptint ) ) + ", " + _
			          *regstrd( listreg( cptint ) ) )
		elseif( (v2.value.i > 0) andalso _
		        (v2.value.i <= GAS64_SIGNED_DWORD_MAX) ) then
			asm_code( "mov " + *regstrd( listreg( cptint ) ) + ", " + op1 )
		else
			select case dtype
			case FB_DATATYPE_INTEGER, FB_DATATYPE_UINT, FB_DATATYPE_LONGINT, _
			     FB_DATATYPE_ULONGINT, FB_DATATYPE_ENUM
				asm_code( "mov " + *regstrq( listreg( cptint ) ) + ", " + op1 )
			case else
				asm_code( "mov " + *regstrd( listreg( cptint ) ) + ", " + op1 )
			end select
		end if
		if( variadic andalso (ctx.target = FB_COMPTARGET_WIN32) ) then
			asm_code( "mov QWORD PTR " + str( (cptarg - 1) * GAS64_QWORD_BYTES ) + _
			          "[rsp], " + *regstrq( listreg( cptint ) ), KNOOPTIM )
		end if
	end if
end sub

private sub hCallEmitStructRegisterArgument _
	( _
		byref v2 as IRVREG, _
		byval paramtype as integer, _
		byval cptarg as integer, _
		byval cptint as integer, _
		byval cptfloat as integer, _
		byval reg2 as integer, _
		byref op1 as string _
	)

	dim as integer lgt = v2.subtype->lgt
	if( v2.typ = IR_VREGTYPE_REG ) then
		op1 = "[" + op1 + "]"
	end if

	if( ctx.systemv ) then
		select case as const paramtype
		case KPARAMR1
			reg_fillr( lgt, op1, listreg(cptint), reg2 )
		case KPARAMRR
			reg_fillr( GAS64_QWORD_BYTES, op1, listreg(cptint - 1), reg2 )
			reg_fillr( lgt, op1, listreg(cptint), reg2 )
		case KPARAMRX
			reg_fillr( GAS64_QWORD_BYTES, op1, listreg(cptint), reg2 )
			reg_fillx( lgt, op1, cptfloat )
		case KPARAMX1
			reg_fillx( lgt, op1, cptfloat )
		case KPARAMXR
			reg_fillx( GAS64_QWORD_BYTES, op1, cptfloat )
			reg_fillr( lgt, op1, listreg(cptint), reg2 )
		case KPARAMXX
			reg_fillx( GAS64_QWORD_BYTES, op1, cptfloat - 1 )
			reg_fillx( lgt, op1, cptfloat )
		end select
	elseif( paramtype = KPARAMR1 ) then
		reg_fillr( lgt, op1, listreg(cptint), reg2 )
	else
		hCallEmitWindowsStackSlot( v2, FB_DATATYPE_STRUCT, cptarg, op1 )
	end if
end sub

private function hOffsetMemoryOperand( byval operand as string, byval byte_offset as integer ) as string
	dim as integer bracket = instr( operand, "[" )
	if( bracket = 0 ) then
		function = operand + "+" + str( byte_offset )
		exit function
	end if

	dim as string prefix = left( operand, bracket - 1 )
	dim as string address = mid( operand, bracket )
	if( (len( prefix ) = 0) orElse (valint( prefix ) <> 0) orElse (trim( prefix ) = "0") ) then
		prefix = str( valint( prefix ) + byte_offset )
	elseif( left( address, len( "[rip+" ) ) = "[rip+" ) then
		const displacement_start = len( "[rip+" ) + 1
		dim as integer close_bracket = instr( address, "]" )
		if( close_bracket > displacement_start ) then
			dim as string displacement = mid( address, displacement_start, close_bracket - displacement_start )
			address = "[rip+" + str( valint( displacement ) + byte_offset ) + "]"
		end if
	else
		address = left( address, len( address ) - 1 ) + "+" + str( byte_offset ) + "]"
	end if

	function = prefix + address
end function

private sub hCallEmitInteger128RegisterArgument _
	( _
		byref v2 as IRVREG, _
		byval cptarg as integer, _
		byval cptint as integer, _
		byval cptfloat as integer, _
		byval reg2 as integer, _
		byval variadic as boolean, _
		byref operand as string, _
		byval setup_code as string _
	)
	dim as integer low_reg = listreg( cptint - 1 )
	dim as integer high_reg = listreg( cptint )
	reg_transfer( low_reg, reg2 )
	reg_transfer( high_reg, reg2 )
	if( setup_code <> "" ) then emitop3_op4( setup_code )

	select case v2.typ
	case IR_VREGTYPE_IMM
		hCallEmitImmediateRegisterArgument( v2, FB_DATATYPE_ULONGINT, cptarg, _
			cptint - 1, cptfloat, reg2, variadic, operand )
		asm_code( "mov " + *regstrq( high_reg ) + ", " + _
			IIf( v2.value.i < 0, "-1", "0" ) )
	case IR_VREGTYPE_VAR, IR_VREGTYPE_IDX, IR_VREGTYPE_PTR
		asm_code( "mov " + *regstrq( low_reg ) + ", QWORD PTR " + operand )
		asm_code( "mov " + *regstrq( high_reg ) + ", QWORD PTR " + _
			hOffsetMemoryOperand( operand, GAS64_QWORD_BYTES ) )
	case IR_VREGTYPE_OFS
		asm_code( "lea rax, " + operand )
		asm_code( "mov " + *regstrq( low_reg ) + ", QWORD PTR [rax]" )
		asm_code( "mov " + *regstrq( high_reg ) + ", QWORD PTR [rax+" + _
			str( GAS64_QWORD_BYTES ) + "]" )
	case else
		asm_error( "128-bit argument is not in addressable storage" )
	end select
end sub

private sub hCallEmitRegisterArgument _
	( _
		byref v2 as IRVREG, _
		byval dtype as FB_DATATYPE, _
		byval paramtype as integer, _
		byval cptarg as integer, _
		byval cptint as integer, _
		byval cptfloat as integer, _
		byval reg2 as integer, _
		byval variadic as boolean, _
		byref op1 as string, _
		byval op3 as string _
	)

	''===================
	''writing TO REGISTER
	''===================

	if op3<>"" then emitop3_op4(op3)

	if v2.typ=IR_VREGTYPE_IMM then
		hCallEmitImmediateRegisterArgument( v2, dtype, cptarg, cptint, _
		                                    cptfloat, reg2, variadic, op1 )

	elseif( typeIsInteger128Scalar( dtype ) ) then
		hCallEmitInteger128RegisterArgument( v2, cptarg, cptint, _
			cptfloat, reg2, variadic, op1, op3 )
	elseif dtype=FB_DATATYPE_STRUCT then
		hCallEmitStructRegisterArgument( v2, paramtype, cptarg, cptint, _
		                                 cptfloat, reg2, op1 )

	else
		if v2.typ=IR_VREGTYPE_OFS then
			reg_transfer(listreg(cptint),reg2)''is the reg free ?
			if typeGetDtOnly( v2.dtype )=FB_DATATYPE_FUNCTION andalso ctx.systemv=true andalso fbGetOption( FB_COMPOPT_OUTTYPE ) = FB_OUTTYPE_DYNAMICLIB then
				asm_code("mov "+*regstrq(listreg(cptint))+", QWORD PTR "+left(op1,instr(op1,"[")-1)+"@GOTPCREL[rip]")
			else
				asm_code("lea "+*regstrq(listreg(cptint))+", "+op1)
			end if
			if variadic=true and ctx.target=FB_COMPTARGET_WIN32 then
				asm_code("mov QWORD PTR "+Str((cptarg - 1) * GAS64_QWORD_BYTES)+"[rsp], "+*regstrq(listreg(cptint)),KNOOPTIM)
			end if
		else
			''====   not byval nor OFS
			if( typeGetClass( dtype ) = FB_DATACLASS_FPOINT ) then
				dim as string xmm = "xmm" + str( cptfloat - 1 )
				if dtype=FB_DATATYPE_DOUBLE then
					if v2.typ=IR_VREGTYPE_REG then
						asm_code("movq "+xmm+", "+op1)
					else
						asm_code("movsd "+xmm+", "+op1)
					end if
				else '' FB_DATATYPE_SINGLE
					if v2.typ=IR_VREGTYPE_REG then
						asm_code("movd "+xmm+", "+op1)
					else
						asm_code("movss "+xmm+", "+op1)
					end if
				end if
				if variadic=true and ctx.target=FB_COMPTARGET_WIN32 then
					asm_code("movsd QWORD PTR "+Str((cptarg - 1) * GAS64_QWORD_BYTES)+"[rsp], "+xmm,KNOOPTIM)
					asm_code("movq "+*regstrq(listreg(cptint))+", "+xmm)
				end if
			else
				reg_transfer(listreg(cptint),reg2)''is the reg free ?
				if dtype=FB_DATATYPE_VA_LIST then
					if ctx.systemv then
						asm_error("in hdocall Va_list and target linux could be a problem")
					else
						dtype = FB_DATATYPE_INTEGER ''forcing type to avoid type va_list
					end if
				end if

				if ctx.systemv=true andalso fbGetOption( FB_COMPOPT_OUTTYPE ) = FB_OUTTYPE_DYNAMICLIB then
					if v2.sym<>0 andalso (symbIsCommon(v2.sym)) then
						asm_code("mov rax, "+*symbGetMangledName(v2.sym)+"@GOTPCREL[rip]")
						op1="[rax]"
					end if
				end if

				select case dtype
					case FB_DATATYPE_INTEGER,FB_DATATYPE_UINT,FB_DATATYPE_LONGINT,FB_DATATYPE_ULONGINT,FB_DATATYPE_ENUM
						asm_code("mov "+*regstrq(listreg(cptint))+", "+op1)
					case FB_DATATYPE_LONG,FB_DATATYPE_ULONG
						asm_code("mov "+*regstrd(listreg(cptint))+", "+op1)
					case FB_DATATYPE_SHORT
						if v2.typ = IR_VREGTYPE_REG then
							asm_code("movsx "+*regstrd(listreg(cptint))+", "+op1)
						else
							asm_code("movsx "+*regstrd(listreg(cptint))+", WORD PTR "+op1)
						end if
					case FB_DATATYPE_USHORT
						if v2.typ = IR_VREGTYPE_REG then
							asm_code("movzx "+*regstrd(listreg(cptint))+", "+op1)
						else
							asm_code("movzx "+*regstrd(listreg(cptint))+", WORD PTR "+op1)
						end if
					case FB_DATATYPE_BYTE
						if v2.typ = IR_VREGTYPE_REG then
							asm_code("movsx "+*regstrd(listreg(cptint))+", "+op1)
						else
							asm_code("movsx "+*regstrd(listreg(cptint))+", BYTE PTR "+op1)
						end if
					case FB_DATATYPE_UBYTE,FB_DATATYPE_BOOLEAN,FB_DATATYPE_CHAR
						if v2.typ = IR_VREGTYPE_REG then
							asm_code("movzx "+*regstrd(listreg(cptint))+", "+op1)
						else
							asm_code("movzx "+*regstrd(listreg(cptint))+", BYTE PTR "+op1)
						end if
					case else
						asm_error("in hdocall datatype not handled 03 ="+typedumpToStr(dtype,0))
				end select
				if variadic=true and ctx.target=FB_COMPTARGET_WIN32 then
					asm_code("mov QWORD PTR "+Str((cptarg - 1) * GAS64_QWORD_BYTES)+"[rsp], "+*regstrq(listreg(cptint)),KNOOPTIM)
				end if
			end if
		end if
	end if
end sub

private sub hCallStoreResult _
	( _
		byref proc as FBSYMBOL, _
		byval vr as IRVREG ptr _
	)

	dim as FB_DATATYPE dtype
	dim as string op1
if( vr ) then ''return value
	if( hUsesSystemVCAbi( @proc ) andalso _
	    hIsCLongDoubleType( vr->dtype, vr->subtype ) andalso _
	    (vr->subtype->lgt = GAS64_SYSTEMV_LONG_DOUBLE_BYTES) ) then
		'' SysV returns native long double in ST(0). Store its 80-bit value
		'' into CLongDouble storage after clearing the ABI padding.
		ctx.stk = (vr->subtype->lgt + ctx.stk + GAS64_STACK_ALIGNMENT - 1) And _
		          (Not(GAS64_STACK_ALIGNMENT - 1))
		vr->typ = IR_VREGTYPE_VAR
		vr->ofs = -ctx.stk
		asm_code( "mov QWORD PTR " + str( vr->ofs ) + "[rbp], 0" )
		asm_code( "mov QWORD PTR " + str( vr->ofs + GAS64_QWORD_BYTES ) + _
		         "[rbp], 0" )
		asm_code( "fstp TBYTE PTR " + str( vr->ofs ) + "[rbp]" )
		exit sub
	end if

	if( typeIsInteger128Scalar( vr->dtype ) ) then
		ctx.stk = (GAS64_INT128_BYTES + ctx.stk + GAS64_INT128_ALIGNMENT - 1) And _
		          (Not(GAS64_INT128_ALIGNMENT - 1))
		vr->typ = IR_VREGTYPE_VAR
		vr->ofs = -ctx.stk
		asm_code( "mov QWORD PTR " + str( vr->ofs ) + "[rbp], rax" )
		asm_code( "mov QWORD PTR " + str( vr->ofs + GAS64_QWORD_BYTES ) + _
			"[rbp], rdx" )
		exit sub
	end if

	if( hIsSmallStructResult( *vr ) ) then
		'' Keep a full slot for RAX. The ordinary aggregate store uses
		'' the subtype size when copying into an array or through a pointer.
		vr->typ = IR_VREGTYPE_VAR
		if( hReserveStackSlot( ctx.stk, GAS64_QWORD_BYTES ) = FALSE ) then exit sub
		vr->ofs = -ctx.stk
		asm_code( "mov " + str( vr->ofs ) + "[rbp], rax" )
		exit sub
	end if

	if( hIsStructIn2Regs( vr ) ) then
		''Structure returned in 2 registers
		vr->typ=IR_VREGTYPE_VAR ''for use when argument
		ctx.stk += GAS64_REGISTER_PAIR_BYTES
		vr->ofs=-ctx.stk
		asm_info("new vr="+vregdumpfull(vr))
		select case as const vr->subtype->udt.retin2regs
			case FB_STRUCT_RR
				asm_code("mov "+str(vr->ofs)+  "[rbp], rax")
				asm_code("mov "+str(vr->ofs+GAS64_QWORD_BYTES)+"[rbp], rdx")
			case FB_STRUCT_RX
				asm_code("mov "+str(vr->ofs)+   "[rbp], rax")
				asm_code("movq "+str(vr->ofs+GAS64_QWORD_BYTES)+"[rbp], xmm0")
			case FB_STRUCT_XR
				asm_code("movq "+str(vr->ofs)+ "[rbp], xmm0")
				asm_code("mov "+str(vr->ofs+GAS64_QWORD_BYTES)+"[rbp], rax")
			case FB_STRUCT_XX
				asm_code("movq "+str(vr->ofs)+  "[rbp], xmm0")
				asm_code("movq "+str(vr->ofs+GAS64_QWORD_BYTES)+"[rbp], xmm1")
		end select
		exit sub
	end if

	dtype=typeGetDtAndPtrOnly(vr->dtype)
	if typeget(dtype)=FB_DATATYPE_POINTER then dtype=FB_DATATYPE_INTEGER
	if dtype=FB_DATATYPE_DOUBLE then
		''
		''                                    return   return
		''                                      in       in
		''            struct    not-struct     regs    floats
		'' winlibs     n/a        xmm0           1       0
		'' mingw-w64   xmm0       xmm0           1       1
		'' linux       xmm0       xmm0           0       0
		'' freebsd     xmm0       xmm0           1       1
		''
		if symbGetType( @proc )<>FB_DATATYPE_STRUCT then
			asm_code("movq rax, xmm0")
		else
			if( (env.target.options and FB_TARGETOPT_RETURNINREGS) <> 0 ) then
				if( (env.target.options and FB_TARGETOPT_RETURNINFLTS) <> 0 ) then
					asm_code("movq rax, xmm0")
				end if
			else
				asm_code("movq rax, xmm0")
			end if
		end if
	elseif dtype=FB_DATATYPE_SINGLE then
		if symbGetType( @proc )<>FB_DATATYPE_STRUCT then
			asm_code("movd eax, xmm0")
		else
			if( (env.target.options and FB_TARGETOPT_RETURNINREGS) <> 0 ) then
				if( (env.target.options and FB_TARGETOPT_RETURNINFLTS) <> 0 ) then
					asm_code("movd eax, xmm0")
				end if
			else
				asm_code("movd eax, xmm0")
			end if
		end if
	end if

	reg_findfree(vr->reg)

	select case vr->typ ''destination
		case IR_VREGTYPE_REG
			asm_info("in hdocall vr->type limited to IR_VREGTYPE_REG")
			select case dtype
				case FB_DATATYPE_INTEGER,FB_DATATYPE_UINT,FB_DATATYPE_LONGINT,FB_DATATYPE_ULONGINT,FB_DATATYPE_DOUBLE,FB_DATATYPE_ENUM
					op1=*regstrq(reg_findreal(vr->reg))
					asm_code("mov "+op1+", "+*regstrq(KREG_RAX))
				case FB_DATATYPE_LONG,FB_DATATYPE_ULONG,FB_DATATYPE_SINGLE
					op1=*regstrd(reg_findreal(vr->reg))
					asm_code("mov "+op1+", "+*regstrd(KREG_RAX))
				case FB_DATATYPE_SHORT,FB_DATATYPE_USHORT
					op1=*regstrw(reg_findreal(vr->reg))
					asm_code("mov "+op1+", "+*regstrw(KREG_RAX))
				case FB_DATATYPE_BYTE,FB_DATATYPE_UBYTE,FB_DATATYPE_BOOLEAN,FB_DATATYPE_CHAR
					op1=*regstrb(reg_findreal(vr->reg))
					asm_code("mov "+op1+", "+*regstrb(KREG_RAX))
				case else
					asm_error("in hdocall datatype not handled 04 ="+typedumpToStr(dtype,0))
					op1=*regstrq(KREG_XXX)
			end select
		case else
			asm_error("in hdocall vr->type not handled (test optim)")
	end select
end if
end sub

'' Call lowering must keep ABI argument state and stack cleanup synchronized.
''
private sub hdocall(byref proc as FBSYMBOL,byref pname as string,byref firstmov as string="",byval vr as IRVREG ptr,byval level as integer _
	, byval variadic as boolean=false, byval callptr as boolean)
	''in case of callptr pname contains the address of the proc and firstmov an eventual move (like op3)
	''otherwise pname (proc name) and firstmov are empty

	''cptarg counts the number of arguments on stack for linux / total for windows
	dim as integer reg2,cptarg,cptint,cptfloat
	dim as FB_DATATYPE dtype
	dim as IRCALLARG ptr arg = any, prev = any
	dim as IRVREG ptr v2 = any
	dim as string op1,op3
	dim as integer paramtype
	dim as string pushstr(1 to GAS64_CALL_PUSH_INITIAL_CAPACITY)
	dim as integer pushnbstr
	dim as longint pushsize,pushpad

	asm_info("variadic="+str(variadic)+" level="+Str(level))

	ctx.proccalling=true
	pushnbstr=0
	pushsize=0
	pushpad=0
	if callptr then reg_callptr(pname,firstmov)

	'' Spill slots precede the outgoing copies.  The spill path checks
	'' stkspil to detect an overlap.
	const SPILL_SLOTS = 13
	ctx.stkcopy = ctx.stk + SPILL_SLOTS * GAS64_QWORD_BYTES
	ctx.stkspil=ctx.stkcopy
	asm_info("stkcopy="+str(ctx.stkcopy)) ''remove
	'' args
	arg = listGetTail( @irhl.callargs )
	while( arg andalso (arg->level = level) )
		prev = listGetPrev( arg )
		v2 = arg->vr
		if( v2 = NULL ) then
			'' Keep consuming this call's argument list even on an IR error.
			errReportEx( FB_ERRMSG_INTERNAL, "missing GAS64 call argument" )
			listDelNode( @irhl.callargs, arg )
			arg = prev
			continue while
		end if
		op3=""
		reg2=-1
		asm_info("arg " + vregPretty( v2 ) )
		asm_info("arg="+vregdumpfull(v2)+" "+"vreg="+Str(v2->reg))

		hCallLoadArgument( *v2, dtype, op1, reg2 )

		'' hUDTPassByval lowers a call result to its scalar return type.
		'' On Win64 a record containing one float still occupies an integer
		'' argument slot. Forward the bits already in the result register.
		if( (ctx.systemv = FALSE) andalso (v2->typ = IR_VREGTYPE_REG) andalso _
		    (arg->param <> NULL) andalso (symbGetType( arg->param ) = FB_DATATYPE_STRUCT) andalso _
		    (symbGetParamMode( arg->param ) = FB_PARAMMODE_BYVAL) ) then
			select case dtype
			case FB_DATATYPE_SINGLE
				dtype = FB_DATATYPE_ULONG
			case FB_DATATYPE_DOUBLE
				dtype = FB_DATATYPE_ULONGINT
			end select
		end if

		if( (ctx.systemv <> 0) andalso _
		    (hIsCLongDoubleType( dtype, v2->subtype ) <> FALSE) andalso _
		    ( (hUsesSystemVCAbi( @proc ) <> FALSE) orElse _
		      (variadic <> FALSE) ) ) then
			'' SysV passes fixed and variadic C long double values in memory.
			paramtype = KPARAMSK0
		else
			paramtype=param_analyze(dtype,v2->subtype,cptarg,cptint,cptfloat)
		end if
		asm_info("KPARAM="+str(paramtype))

		if paramtype>=KPARAMSK0 then
			''=================
			''writing ON STACK
			''=================
			if( ctx.systemv ) then
				hCallQueueSystemVStackArgument( *v2, dtype, op1, op3, reg2, _
				                                   pushstr(), pushnbstr, pushsize )
			else
				hCallEmitWindowsStackArgument( v2, dtype, paramtype, cptarg, _
				                               cptint, reg2, variadic, op3, op1 )
			end if
		''end of param on stack
		else
			hCallEmitRegisterArgument( *v2, dtype, paramtype, cptarg, cptint, _
			                           cptfloat, reg2, variadic, op1, op3 )
		end if

		listDelNode( @irhl.callargs, arg )

		arg = prev

	Wend

	if cptarg>ctx.argcptmax then ctx.argcptmax=cptarg ''used later to calculate stack needed

	if firstmov<>"" then asm_code(firstmov)

	''trick to free registers used in pname and avoid an unusefull save/restore
	''but do not check if call <name>
	if callptr then reg_freeable("call "+pname)

	''for linux only, pushing parameters
	if pushsize then
		const MASK as longint = GAS64_STACK_ALIGNMENT - 1
		pushpad = (GAS64_STACK_ALIGNMENT - (pushsize and MASK)) and MASK
		if pushpad > 0 then
			asm_code("sub rsp, " + str(pushpad))
		end if
		for istr as integer =pushnbstr to 1 step -1
			asm_code( pushstr(istr) )
		next
	end if
	''unlock registers to avoid save just below
	if callptr then reg_allowed(true)
	''preparing the save of registers in use by the calling and that can be used by the called
	reg_save

	if( variadic andalso ctx.systemv ) then
		'' AL is the number of vector registers used, excluding stack arguments.
		if( cptfloat = 0 ) then
			asm_code( "xor eax, eax" )
		else
			asm_code( "mov eax, " + str( iif( cptfloat <= GAS64_SYSTEMV_FLOAT_ARG_REGISTERS, _
			                                 cptfloat, GAS64_SYSTEMV_FLOAT_ARG_REGISTERS ) ) )
		end if
	end if

	dim as string call_target = pname
	if ctx.systemv=true andalso _
	   fbGetOption( FB_COMPOPT_OUTTYPE ) = FB_OUTTYPE_DYNAMICLIB andalso _
	   callptr=false then
		call_target += "@PLT"
	end if
	if( env.clopt.profile = FB_PROFILE_OPT_CYCLES ) then
		hProfileDoCall( call_target )
	else
		asm_code("call " + call_target,KNOALL)
	end if

	''for linux restoring the previous value of rsp in case of parameter put on the stack
	if pushsize then
		asm_code("add rsp, "+str(pushsize + pushpad))
		pushsize=0
		pushpad=0
		pushnbstr=0
	end if

	''in case of byval structure copy allocates max space
	if ctx.stkcopy>ctx.stkmax then ctx.stkmax=ctx.stkcopy
	ctx.stkspil=0

	ctx.proccalling=false

	hCallStoreResult( proc, vr )
end sub
private sub _emitcall _
	( _
	byval proc as FBSYMBOL ptr, _
	byval bytestopop as integer, _
	byval vr as IRVREG ptr, _
	byval level as integer _
	)
	if( (proc = NULL) orelse (ctx.currproc = NULL) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	asm_info("call " + *symbGetMangledName( proc ) +" / mang="+ * symbGetMangledName( proc ))
	asm_info("symbdump="+symbdumpToStr(proc))
	asm_info("vr="+vregdumpfull(vr))
	dim as boolean variadic
	var param = symbGetProctailParam(proc)
	if param then
		if( symbGetParamMode( param ) = FB_PARAMMODE_VARARG ) then '' "..."
			variadic=true ''need to mov also the float parameter into register
		end if
	end if
	var target = *symbGetMangledName(proc)
	if( ctx.target = FB_COMPTARGET_WIN32 andalso symbIsNaked(ctx.currproc) = FALSE andalso _
	    symbGetIsRTL(proc) andalso target = "fb_ErrorSetHandler" ) then
		'' This private leaf retains the setter's one-argument source ABI.
		'' Its exact outgoing size is known only after all calls are emitted.
		if( len(ctx.error_setter_label) = 0 ) then ctx.error_setter_label = *symbUniqueLabel()
		target = ctx.error_setter_label
	end if
	hDoCall(*proc, target,, vr, level, variadic, FALSE)
end sub
private sub _emitcallptr _
	( _
	byval proc as FBSYMBOL ptr, _
	byval v1 as IRVREG ptr, _
	byval vr as IRVREG ptr, _
	byval bytestopop as integer, _
	byval level as integer _
	)
	if( (proc = NULL) orelse (v1 = NULL) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	dim as string op1,op3
	dim as boolean variadic
	dim as FBSYMBOL ptr param

	asm_info("callptr " + *symbGetMangledName( proc ) +" / mang="+ * symbGetMangledName( proc ))
	asm_info("v1="+vregdumpfull(v1))
	asm_info("vr="+vregdumpfull(vr))

	if( ((v1->typ = IR_VREGTYPE_PTR) andalso (v1->vidx = NULL)) orelse _
	    (((v1->typ = IR_VREGTYPE_OFS) orelse (v1->typ = IR_VREGTYPE_VAR)) andalso (v1->sym = NULL)) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	select case v1->typ
	case IR_VREGTYPE_REG
			op1=*regstrq(reg_findreal(v1->reg))

		case IR_VREGTYPE_IDX
			prepare_idx(v1,op1)

		case IR_VREGTYPE_PTR ''format ofs1 <vidx=reg>
			op1=Str(v1->ofs)+"["+*regstrq(reg_findreal(v1->vidx->reg))+"]"

		case IR_VREGTYPE_OFS ''format varname ofs1   static  ofs1 could be zero
			op1 = *symbGetMangledName( v1->sym )

	case IR_VREGTYPE_IMM
		asm_error("Never IMM as first operand")
		exit sub
	case IR_VREGTYPE_VAR ''format varname ofs1   local/static  ofs1 could be zero
			if hIsNativeElfTlsSymbol(v1->sym) then
				op1 = hNativeElfTlsOperand(v1->sym, v1->ofs)
			elseif symbIsStatic(v1->sym) Or symbisshared(v1->sym) then
				op1=*symbGetMangledName(v1->sym)+"[rip+"+Str(v1->ofs)+"]"
			else
				op1=Str(v1->ofs)+"[rbp]"
			end if
		case else
			asm_error("in emitcallptr typ not handled v1")
		exit sub
	end select


	param = symbGetProctailParam(proc)
	if param then
		if( symbGetParamMode( param ) = FB_PARAMMODE_VARARG ) then '' "..."
			variadic=true ''need to mov also the float parameter into register
		end if
	end if

	hDoCall(*proc,op1,op3,vr,level,variadic,true)
end sub
private sub _emitjumpptr( byval v1 as IRVREG ptr )
	if( v1 = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	dim as integer reg
	asm_info("jumpptr vrdump="+vregdumpfull(v1))
	if v1->reg=ctx.jmpvreg then
		reg=ctx.jmpreg
		ctx.jmppass=0
		ctx.jmpvreg=KREGFREE
	else
		reg=reg_findreal(v1->reg)
	end if
	'asm_code("jmp ["+*regstrq(reg)+"]")
	asm_code("jmp "+*regstrq(reg))
end sub
private sub _emitbranch( byval op as integer, byval label as FBSYMBOL ptr )
	asm_info("emit branch = jmp/call (gosub) to "+*symbGetMangledName( label )+" "+Str(op)+" "+*hGetBopCode(op))
	asm_code(*hGetBopCode(op)+" "+*symbGetMangledName( label ))
	if ctx.opereg then
		''useless ? if op<>AST_OP_JUMP and op<>AST_OP_CALL then
		asm_info("emitbranch opereg="+*regstrq(ctx.opereg))
		reghandle(ctx.opereg)=KREGFREE
		ctx.opereg=0
	end if
	if ctx.labelbranch2 then
		ctx.labeljump=label
	end if
	if op<>AST_OP_JMP then
		reg_mark(label)
	end if
end sub
private sub _emitreturn( byval bytestopop as integer )
	asm_info("return for gosub="+str(bytestopop))
	asm_code("add rsp, " + str(GAS64_GOSUB_FRAME_BYTES) + " # restore stack for gosub",KNOFREE)
	asm_code("ret",KNOALL)
end sub

'' GAS64 does not use AST stack nodes for SWAP or argument marshalling.
'' Its two users are computed GOSUB's saved address and RETURN label's
'' immediate discard. Reject other operands instead of calling a NULL vtable
'' entry or silently emitting an instruction with the wrong operand width.
private sub _emitstack( byval op as integer, byval v1 as IRVREG ptr, byval v2 as IRVREG ptr )
	if( (v1 = NULL) orelse (v2 <> NULL) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if
	select case op
	case AST_OP_PUSH
		if( typeGetSize(v1->dtype) <> GAS64_QWORD_BYTES ) then
			errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
			exit sub
		end if
		select case v1->typ
		case IR_VREGTYPE_REG
			asm_code("push " + *regstrq(reg_findreal(v1->reg)))
		case IR_VREGTYPE_OFS
			if( v1->sym = NULL ) then
				errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
				exit sub
			end if
			'' Optimization can retain a label as an address-valued offset.
			'' PUSH imm32 cannot represent every 64-bit/PIC address, so form
			'' it relative to RIP in an allocator-owned scratch register first.
			dim as integer addressreg = reg_findtemp()
			asm_code("lea " + *regstrq(addressreg) + ", [rip+" + _
				*symbGetMangledName(v1->sym) + "+" + str(v1->ofs) + "]")
			asm_code("push " + *regstrq(addressreg))
		case else
			errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		end select
	case AST_OP_POP
		if( (v1->typ <> IR_VREGTYPE_IMM) or (v1->value.i <> GAS64_QWORD_BYTES) ) then
			errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
			exit sub
		end if
		'' Unlike RET, an explicit target discards the saved address itself.
		asm_code("add rsp, " + str(GAS64_GOSUB_FRAME_BYTES + GAS64_QWORD_BYTES), KNOFREE)
	case else
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
	end select
end sub
private sub _emitjmptb _
	( _
	byval v1 as IRVREG ptr, _
	byval tbsym as FBSYMBOL ptr, _
	byval values as ulongint ptr, _
	byval labels as FBSYMBOL ptr ptr, _
	byval labelcount as integer, _
	byval deflabel as FBSYMBOL ptr, _
	byval bias as ulongint, _
	byval span as ulongint _
	)
	if( (v1 = NULL) orelse (deflabel = NULL) orelse (labelcount < 0) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	if( labelcount = 0 ) then
		asm_code( "jmp " + *symbGetMangledName( deflabel ) )
		exit sub
	end if

	'' CMP r64, imm32 sign-extends the limit. Reject an unrepresentable
	'' span before the unsigned loop that writes the table.
	if( (values = NULL) orelse (labels = NULL) orelse _
	    (span > GAS64_SIGNED_DWORD_MAX) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	dim as string lname = *symbUniqueLabel( )
	dim as string op1=Str(v1->ofs)+"[rbp]"
	dim as string op2
	dim as integer idx,regtempo
	asm_info("jmptb " + vregPretty( v1 ) )
	asm_info("v1="+vregdumpfull(v1))
	asm_info("labelcount="+Str(labelcount)+" bias="+Str(bias)+" span="+Str(span))

	'' if( expr < minval or expr > maxval ) then goto deflabel
	'' optimised to:
	'' if( cunsg(expr - bias) > (span) ) then goto deflabel

	asm_code("mov rax, "+op1)

	if bias>GAS64_SIGNED_DWORD_MAX andalso bias<GAS64_SIGN_EXTENDED_DWORD_MIN then
		op2=*regstrq(reg_findtemp())
		asm_code("mov "+op2+", "+Str(bias))
		asm_code("sub rax, "+op2)
	else
		asm_code("sub rax, "+Str(bias))
	end if

	asm_code("cmp rax, "+Str(span))''check limits inf/sup
	asm_code("ja "+*symbGetMangledName(deflabel))
	'' Form the RIP-relative base separately. A direct indexed jump
	'' requires an absolute relocation rejected by ld 2.36.
	regtempo=reg_findtemp()
	reghandle(regtempo)=KREGFREE ''can be reset here as limited use
	asm_code("lea "+*regstrq(regtempo)+", "+lname+"[rip]")
	asm_code("jmp QWORD PTR [rax*8+"+*regstrq(regtempo)+"]")
	asm_section(".data")
	asm_code(".align 8")
	asm_code(lname+":")
	dim as string default_entry = ".quad " + *symbGetMangledName(deflabel)
	for isel as ulongint = 0 to span
		if( (idx < labelcount) andalso (isel = values[idx]) ) then
			asm_code(".quad "+*symbGetMangledName( labels[idx]))
			idx+=1
		else
			asm_code( default_entry )
		end if
	next
	asm_section(".text")
end sub
'' Set up the platform ABI for a memset whose size is only known at run time.
'' A variable contains the pointer. An offset denotes the address
'' itself and therefore needs LEA. Keep that distinction for both
'' inline stores and calls to the runtime memory routines.
private function hMemoryOperand _
	( _
		byref v as IRVREG, _
		byref operand as string, _
		byref mode as integer _
	) as integer

	mode = KUSE_MOV
	select case v.typ
	case IR_VREGTYPE_REG
		operand = *regstrq(reg_findreal(v.reg))
	case IR_VREGTYPE_IMM
		operand = str( v.value.i )
	case IR_VREGTYPE_OFS, IR_VREGTYPE_VAR
		if( v.sym = NULL ) then
			errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
			return FALSE
		end if
		if( v.typ = IR_VREGTYPE_OFS ) then mode = KUSE_LEA
		if( (mode = KUSE_LEA) orelse symbIsStatic( v.sym ) orelse symbIsShared( v.sym ) ) then
			operand = *symbGetMangledName(v.sym) + "[rip+" + str(v.ofs) + "]"
		else
			operand = str(v.ofs) + "[rbp]"
		end if
	case else
		asm_error( "unsupported memory operand" )
		return FALSE
	end select
	return TRUE
end function

private sub emitmemfilldynamic _
	( _
		byref count as IRVREG, _
		byref op1 as string, _
		byval fillchar as integer, _
		byref instruc as const string _
	)

	dim as integer dstreg, fillreg, countreg
	if ctx.systemv then
		dstreg = KREG_RDI
		fillreg = KREG_RSI
		countreg = KREG_RDX
	else
		dstreg = KREG_RCX
		fillreg = KREG_RDX
		countreg = KREG_R8
	end if

	'' Keep all three argument registers out of the temporary pool while
	'' their live values are moved. Resolve the count after the transfers.
	reg_allowed( FALSE )
	reg_transferifused( dstreg )
	reg_transferifused( fillreg )
	reg_transferifused( countreg )

	if( op1 <> *regstrq(dstreg) ) then
		asm_code( instruc + *regstrq(dstreg) + ", " + op1 )
	end if
	asm_code( "mov " + *regstrq(fillreg) + ", " + str( fillchar ), KNOALL )

	if( count.typ = IR_VREGTYPE_REG ) then
		var source = reg_findreal( count.reg )
		if( source <> countreg ) then
			asm_code( "mov " + *regstrq(countreg) + ", " + *regstrq(source) )
		end if
	elseif( symbIsStatic( count.sym ) orelse symbIsShared( count.sym ) ) then
		asm_code( "mov " + *regstrq(countreg) + ", " + *symbGetMangledName(count.sym) + "[rip+" + str(count.ofs) + "]", KNOALL )
	else
		asm_code( "mov " + *regstrq(countreg) + ", " + str(count.ofs) + "[rbp]", KNOALL )
	end if

	if( (ctx.systemv = FALSE) andalso (ctx.argcptmax = 0) ) then ctx.argcptmax = GAS64_WINDOWS_ARG_REGISTERS
	asm_code( "call memset" )
	reg_allowed( TRUE )
end sub

'' Constant sizes can be emitted inline. Dynamic sizes use memset.
private sub emitmemfill(byval v1 as IRVREG ptr,byval v2 as IRVREG ptr,byval fillchar as integer)
	dim as string op1
	dim as string instruc="mov "
	dim as integer srctyp=KUSE_MOV

	if( (v1 = NULL) orelse (v2 = NULL) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

			asm_info("memfill " + vregPretty( v1 ))
			asm_info("v1="+vregdumpfull(v1))
			asm_info("v2="+vregdumpfull(v2))
			asm_info("fillchar="+str(fillchar))
	if( hMemoryOperand( *v1, op1, srctyp ) = FALSE ) then exit sub
	if( srctyp = KUSE_LEA ) then instruc = "lea "

	fillchar and= GAS64_BYTE_VALUE_MASK
	select case v2->typ
	case IR_VREGTYPE_REG, IR_VREGTYPE_VAR
		if( (v2->typ = IR_VREGTYPE_VAR) andalso (v2->sym = NULL) ) then
			errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
			exit sub
		end if
		emitmemfilldynamic( *v2, op1, fillchar, instruc )
		exit sub
	case IR_VREGTYPE_IMM
		memfill( v2->value.i, op1, srctyp, fillchar )
	case else
		asm_error( "unsupported memory fill size" )
	end select
end sub

'' Materialize pointer values before copying a fixed-size object.
private sub emitmemmove(byval v1 as IRVREG ptr,byval v2 as IRVREG ptr,byval bytes as longint)
	dim as string op1,op2
	dim as integer address_reg = INVALID
	dim as integer desttyp=KUSE_MOV
	dim as integer srctyp=KUSE_MOV

	if( bytes = 0 ) then exit sub
	if( (v1 = NULL) orelse (v2 = NULL) orelse (bytes < 0) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	asm_info("memcopy " + vregPretty( v1 ) + " <= " + vregPretty( v2 ) )
	asm_info("v1="+vregdumpfull(v1))
	asm_info("v2="+vregdumpfull(v2))
	asm_info("nb bytes="+Str(bytes))

	select case v1->typ
	case IR_VREGTYPE_IDX
		prepare_idx( v1, op1 )
	case IR_VREGTYPE_PTR
		op1 = hPointerOperand( v1 )
	case else
		if( hMemoryOperand( *v1, op1, desttyp ) = FALSE ) then exit sub
	end select

	if( v2->typ = IR_VREGTYPE_PTR ) then
		op2 = hPointerOperand( v2 )
	elseif( hMemoryOperand( *v2, op2, srctyp ) = FALSE ) then
		exit sub
	end if

	'' The fast path below folds an address into a load or store.
	'' A constant pointer can exceed the signed displacement field.
	'' Use the register copy path for both operands, even for one word.
	if( (v1->typ = IR_VREGTYPE_IMM) orelse (v2->typ = IR_VREGTYPE_IMM) ) then
		memcopy( bytes, op2, op1, srctyp, desttyp, TRUE )
		exit sub
	end if

	dim as string datareg, qualifier
	select case bytes
	case GAS64_BYTE_BYTES
		datareg = "al"
		qualifier = "BYTE PTR "
	case GAS64_WORD_BYTES
		datareg = "ax"
		qualifier = "WORD PTR "
	case GAS64_DWORD_BYTES
		datareg = "eax"
		qualifier = "DWORD PTR "
	case GAS64_QWORD_BYTES
		datareg = "rax"
		qualifier = "QWORD PTR "
	case else
		memcopy( bytes, op2, op1, srctyp, desttyp, TRUE )
		exit sub
	end select

	if( v2->typ = IR_VREGTYPE_VAR ) then
		asm_code( "mov rax, " + op2 )
		op2 = "rax"
	elseif( v2->typ <> IR_VREGTYPE_REG ) then
		asm_code( "lea rax, " + op2 )
		op2 = "rax"
	end if

	if( v1->typ = IR_VREGTYPE_VAR ) then
		address_reg = reg_findtemp( )
		asm_code( "mov " + *regstrq(address_reg) + ", " + op1 )
		op1 = "[" + *regstrq(address_reg) + "]"
	elseif( v1->typ = IR_VREGTYPE_REG ) then
		op1 = qualifier + "[" + op1 + "]"
	end if
	asm_code( "mov " + datareg + ", [" + op2 + "]" )
	asm_code( "mov " + op1 + ", " + datareg )
	if( address_reg <> INVALID ) then reghandle(address_reg) = KREGFREE
end sub

'' Memory operations have separate fill and move implementations so their
'' register-allocation rules can be audited independently.
private sub _emitmem(byval op as integer,byval v1 as IRVREG ptr,byval v2 as IRVREG ptr,byval bytes as longint,byval fillchar as integer)
	select case( op )
	case AST_OP_MEMFILL
		emitmemfill(v1,v2,fillchar)
	case AST_OP_MEMMOVE
		emitmemmove(v1,v2,bytes)
	end select
end sub
private sub _emitcomment( byval text as zstring ptr )
	#ifdef basicdata
		if text=0 OrElse LTrim(*text)="" OrElse left(ltrim(*text, Any Chr(CHAR_SPACE)+Chr(CHAR_TAB)),1)="'" then exit sub
		dim as string trimmedtext = RTrim(*text, Any " "+Chr(CHAR_TAB))
		trimmedtext = LTrim(trimmedtext, Any " "+Chr(CHAR_TAB))

		hWriteasm64 ( "# -----------------------------------------")
		hWriteasm64 ( "# basic --> " + trimmedtext )
		hWriteasm64 ( "# -----------------------------------------")
	#endif
end sub
private sub _emitasmline( byval asmtokenhead as ASTASMTOK ptr )
	dim asmline as DZSTRING
	DZstrZero( asmline )
	DZstrAllocate( asmline, 1 )
	DZstrReset( asmline )
	asm_info("_emitasmline")
	var n = asmtokenhead
	while( n )

		select case( n->type )
			case AST_ASMTOK_TEXT
				DZstrConcatAssign( asmline, n->text )
				'asm_info("asm text="+*n->text)
			case AST_ASMTOK_SYMB

				Var ofs = symbGetOfs( n->sym )
				if( ofs <> 0 ) then
					DZstrConcatAssign( asmline, str( ofs )+"[rbp]" )
				else
					DZstrConcatAssign( asmline, symbGetMangledName( n->sym ) )'*symbGetMangledName( n->sym )
				end if
				'asm_info("asm symb="+*symbGetMangledName( n->sym )+" ofs="+Str(symbGetOfs( n->sym )))
			case else
				asm_error("in emitasm token unknown")
		end select

		n = n->next
	wend
	ctxdbg.lnum=-1 ''to avoid generation of label when debug on
	asm_code(*asmline.data)
	DZstrAllocate( asmline, 0 )
end sub
private sub _emitvarinibegin( byval sym as FBSYMBOL ptr )
	dim as integer align

	if( sym = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	'' Fixed arrays carry their element type in the symbol.  Dynamic arrays use
	'' descriptor symbols and therefore do not require a separate array branch.
	if (symbgettype(sym) = FB_DATATYPE_STRUCT) then
		align=sym->subtype->udt.natalign
		asm_info("length udt="+Str(sym->lgt)+" natalign="+Str(sym->subtype->udt.natalign)+" unpadlgt="+Str(sym->subtype->udt.unpadlgt))
	else
		if symbIsRef(sym) then
			''byref variable, as getsize is wrong
			align=typeGetSize( FB_DATATYPE_LONGINT )
		else
			align=typeGetSize(symbGetType( sym ))
		end if
	end if
	if( sym->var_.align > align ) then align=sym->var_.align
	asm_section(".data")
	if symbIsPublic( sym ) then
		asm_code(".globl "+*symbGetMangledName( sym ))
	end if
	asm_code(".align "+Str(align))
	asm_code(*symbGetMangledName( sym )+":")
	if( symbIsExtern( sym ) = FALSE and symbIsDynamic( sym ) = FALSE ) then
		if( env.clopt.debuginfo = true ) then
			if ( symbGetAttrib( sym ) and _
		(FB_SYMBATTRIB_COMMON or FB_SYMBATTRIB_PUBLIC or _
		FB_SYMBATTRIB_EXTERN or FB_SYMBATTRIB_SHARED)  ) then
				edbgemitglobalvar_asm64(*sym,IR_SECTION_DATA)
			else
				''static attrib only
				edbgemitlocalvar_asm64( *sym, symbIsStatic( sym ) )
			end if
		end if
	end if
end sub
private sub _emitvarinii( byval sym as FBSYMBOL ptr, byval value as longint )
	if( sym = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	dim as const zstring ptr directive
	var dtype = typeGetDtAndPtrOnly( symbGetType( sym ) )
	if( typeIsPtr( dtype ) ) then dtype = FB_DATATYPE_INTEGER

	'' AST stores boolean true as -1, but we emit it as 1 for gcc compatibility
	if( (dtype = FB_DATATYPE_BOOLEAN) andalso (value <> 0) ) then value = 1

	dim as integer byte_count = typeGetSize( dtype )
	select case as const byte_count
	case GAS64_BYTE_BYTES
		directive = @".byte 0x"
	case GAS64_WORD_BYTES
		directive = @".word 0x"
	case GAS64_DWORD_BYTES
		directive = @".long 0x"
	case else
		'' Keep the full initializer for the default .quad representation.
		byte_count = GAS64_QWORD_BYTES
		directive = @".quad 0x"
	end select
	asm_info( "Decimal value = " + str(value) )
	asm_code( *directive + right( hex(value), byte_count * GAS64_HEX_DIGITS_PER_BYTE ) )
end sub

private function hEmitInt128Word( byval value as longint ) as string
	var result = hex( culngint( value ) )
	const WORD_DIGITS = GAS64_QWORD_BYTES * GAS64_HEX_DIGITS_PER_BYTE
	if( len( result ) < WORD_DIGITS ) then result = string( WORD_DIGITS - len( result ), "0" ) + result
	function = result
end function

private sub _emitVarIni128( byval sym as FBSYMBOL ptr, byval low as longint, byval high as longint )
	asm_code( ".quad 0x" + hEmitInt128Word( low ) )
	asm_code( ".quad 0x" + hEmitInt128Word( high ) )
end sub
private sub _emitvarinif( byval sym as FBSYMBOL ptr, byval value as double )
	if( sym = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	asm_code(hFloatToHex_asm64(value,symbGetType( sym )))
end sub
private sub _emitprocbegin(byval proc as FBSYMBOL ptr,byval initlabel as FBSYMBOL ptr)
	if( proc = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	irhlEmitProcBegin( ) ''just : irhl.regcount = 0
	ctx.currproc = proc
	dim as string proc_name = *symbGetMangledName( proc )
	ctx.error_setter_label = ""

	ctx.prolog_txt=""
	ctx.epilog_txt=""

	''useful ?
	ctx.labelbranch2=0
	ctx.labeljump=0
	ctx.jmpvreg=KREGFREE
	ctx.jmppass=0
	ctx.opepass=0

	ctx.variadic=false
	'' Reuse the preceding procedure's buffer. Only the prefix counted
	'' by proc_used belongs to this procedure.
	hOptimResetState( )
	ctx.proc_used = 0
	ctx.section=SECTION_PROLOG
	ctx.proccalling=false
	ctxdbg.lnum=-1
	asm_info("=============================================================================")
	asm_info("===== Proc begin : "+ proc_name+" =====")
	asm_info("=============================================================================")

	ctx.arginteg=0 ''nb arg integer
	ctx.argfloat=0 ''nb arg float
	if ctx.systemv then
		ctx.ofs = GAS64_FIRST_STACK_ARG
		ctx.stk = GAS64_SYSTEMV_SAVED_BYTES
	else
		'' Win64 advances the offset before assigning each parameter.
		ctx.ofs = GAS64_FIRST_STACK_ARG - GAS64_QWORD_BYTES
		ctx.stk = GAS64_WINDOWS_SAVED_BYTES
	end if

	ctx.argcptmax=0
	ctx.usedreg=0 ''registers used
	ctx.stkmax=0

	if( symbIsExport( proc ) ) then
		asm_section(".drectve")
		asm_code(".ascii "" -export:"+proc_name+"""")
		asm_section(".text")
	end if

	asm_info( hEmitProcHeader( proc)  )

	''variadic ?
	var param = symbGetProcTailParam( proc )
	if param then
		if( symbGetParamMode( param ) = FB_PARAMMODE_VARARG ) then
			ctx.variadic=true
			if ctx.systemv then
				''SysV saves six 8-byte GP slots followed by eight 16-byte XMM slots.
				ctx.stk += GAS64_SYSTEMV_INTEGER_ARG_REGISTERS * GAS64_QWORD_BYTES + _
				           GAS64_SYSTEMV_FLOAT_ARG_REGISTERS * GAS64_SYSTEMV_XMM_SLOT_BYTES
			end if
		end if
	end if

	asm_code(".text")
	if symbisprivate(proc)=FALSE then
		asm_code(".globl "+proc_name)
	end if
	cfi_windows_asm_code(".seh_proc "+proc_name)
	asm_code(proc_name+":")
	cfi_asm_code(".cfi_startproc")

	asm_info("stk4="+Str(ctx.stk)+" reserved space for saving registers when proc calls")

	if( env.clopt.debuginfo = true ) then edbgEmitProcHeader_asm64(*proc)

	ctx.section=SECTION_PROC

end sub

private sub hSaveNonvolatileRegister(byval reg as integer, _
	byval ofs as integer,byref restreg as string)

	if (ctx.usedreg And (1 Shl reg))=0 then exit sub

	asm_code("mov QWORD PTR "+Str(ofs)+"[rbp], "+*regstrq(reg))
	restreg+="mov  "+*regstrq(reg)+", QWORD PTR "+Str(ofs)+"[rbp]"+NEWLINE2
end sub

private sub hSaveNextNonvolatileRegister(byval reg as integer, _
	byref ofs as integer,byref restreg as string)

	hSaveNonvolatileRegister(reg,ofs,restreg)
	ofs-=GAS64_QWORD_BYTES
end sub

private sub hSaveUsedNonvolatileRegisters(byref restreg as string)
	dim as integer ofs=-GAS64_QWORD_BYTES
	hSaveNextNonvolatileRegister(KREG_RBX,ofs,restreg)

	if ctx.target=FB_COMPTARGET_WIN32 then
		hSaveNextNonvolatileRegister(KREG_RDI,ofs,restreg)
		hSaveNextNonvolatileRegister(KREG_RSI,ofs,restreg)
		hSaveNextNonvolatileRegister(KREG_R12,ofs,restreg)
		hSaveNextNonvolatileRegister(KREG_R13,ofs,restreg)
		hSaveNextNonvolatileRegister(KREG_R14,ofs,restreg)
		hSaveNextNonvolatileRegister(KREG_R15,ofs,restreg)
	else
		hSaveNextNonvolatileRegister(KREG_R12,ofs,restreg)
		hSaveNextNonvolatileRegister(KREG_R13,ofs,restreg)
		hSaveNextNonvolatileRegister(KREG_R14,ofs,restreg)
		hSaveNextNonvolatileRegister(KREG_R15,ofs,restreg)
	end if

	if restreg<>"" then restreg=rtrim(restreg)
end sub

'' C va_arg returns UDTs through memory in the gas64 IR. Materialize the
'' aggregate there, while reading each ABI eightbyte from its classified area.
private function hCvaArgAllocateStructTemp _
	( _
		byref vr as IRVREG, _
		byval lgt as longint, _
		byval alignment as integer _
	) as integer

	'' The temporary is addressed by a signed displacement from RBP.
	'' Check before adding the size or rounding up, even on a 32-bit host.
	if( lgt <= 0 ) then
		asm_error( "Cva_Arg cannot read a zero-sized aggregate" )
		return FALSE
	end if
	if( (alignment <= 0) orelse ((alignment and (alignment - 1)) <> 0) orelse _
	    (ctx.stk < 0) orelse (ctx.stk > GAS64_SIGNED_DWORD_MAX) orelse _
	    (lgt > GAS64_SIGNED_DWORD_MAX - ctx.stk - (alignment - 1)) ) then
		asm_error( "Cva_Arg aggregate cannot fit in the stack frame" )
		return FALSE
	end if

	ctx.stk = (lgt + ctx.stk + alignment - 1) And Not(clngint(alignment) - 1)
	vr.typ = IR_VREGTYPE_VAR
	vr.ofs = -ctx.stk
	return TRUE
end function

'' Copy one register-save-area slice into a temporary aggregate slot.
private sub hCvaArgCopyFromSaveArea(byval valist_slot as integer, _
	byval offset_field as integer, byval save_area_offset as integer, _
	byval destination_offset as integer, byval bytes as integer)

	if( bytes <= 0 ) then exit sub
	if( (offset_field <> GAS64_VA_GP_OFFSET) andalso (offset_field <> GAS64_VA_FP_OFFSET) ) then
		asm_error( "Cva_Arg has an invalid register-save-area offset" )
		exit sub
	end if

	dim as integer valist_reg = reg_findtemp( )
	dim as integer source_reg = reg_findtemp( )
	dim as string valist = *regstrq( valist_reg )
	dim as string source = *regstrq( source_reg )
	asm_code( "mov " + valist + ", QWORD PTR " + str( valist_slot ) + "[rbp]" )
	asm_code( "mov " + source + ", QWORD PTR 16[" + valist + "]" )
	if( offset_field = GAS64_VA_GP_OFFSET ) then
		asm_code( "mov eax, DWORD PTR [" + valist + "]" )
	else
		asm_code( "mov eax, DWORD PTR " + str( offset_field ) + "[" + valist + "]" )
	end if
	asm_code( "add " + source + ", rax" )
	if( save_area_offset <> 0 ) then
		asm_code( "add " + source + ", " + str( save_area_offset ) )
	end if
	reghandle( valist_reg ) = KREGFREE
	memcopy( bytes, source, str( destination_offset ) + "[rbp]", KUSE_MOV, KUSE_LEA )
	reghandle( source_reg ) = KREGFREE

end sub

'' A memory-class aggregate consumes one aligned slot in overflow_arg_area.
private sub hCvaArgCopyFromOverflowArea(byval valist_slot as integer, _
	byref vr as const IRVREG, byval lgt as longint, byval alignment as integer)

	dim as longint slot_size = (lgt + GAS64_QWORD_BYTES - 1) And _
	                            Not(GAS64_QWORD_BYTES - 1)
	dim as integer next_pointer_slot
	dim as integer valist_reg = reg_findtemp( )
	dim as integer source_reg = reg_findtemp( )
	dim as string valist = *regstrq( valist_reg )
	dim as string source = *regstrq( source_reg )

	asm_code( "mov " + valist + ", QWORD PTR " + str( valist_slot ) + "[rbp]" )
	asm_code( "mov " + source + ", QWORD PTR 8[" + valist + "]" )
	if( alignment > GAS64_QWORD_BYTES ) then
		asm_code( "add " + source + ", " + str( alignment - 1 ) )
		asm_code( "and " + source + ", " + str( -alignment ) )
	end if
	ctx.stk = (GAS64_QWORD_BYTES + ctx.stk + _
	           GAS64_QWORD_BYTES - 1) And Not(GAS64_QWORD_BYTES - 1)
	next_pointer_slot = -ctx.stk
	asm_code( "mov QWORD PTR " + str( next_pointer_slot ) + _
	          "[rbp], " + source )
	asm_code( "add QWORD PTR " + str( next_pointer_slot ) + _
	          "[rbp], " + str( slot_size ) )
	reghandle( valist_reg ) = KREGFREE
	memcopy( lgt, source, str( vr.ofs ) + "[rbp]", KUSE_MOV, KUSE_LEA )
	reghandle( source_reg ) = KREGFREE
	valist_reg = reg_findtemp( )
	dim as integer next_reg = reg_findtemp( )
	valist = *regstrq( valist_reg )
	dim as string next_address = *regstrq( next_reg )
	asm_code( "mov " + valist + ", QWORD PTR " + str( valist_slot ) + "[rbp]" )
	asm_code( "mov " + next_address + ", QWORD PTR " + _
	          str( next_pointer_slot ) + "[rbp]" )
	asm_code( "mov QWORD PTR 8[" + valist + "], " + next_address )
	reghandle( valist_reg ) = KREGFREE
	reghandle( next_reg ) = KREGFREE

end sub

'' System V classifies at most two eightbytes into GP/SSE registers. If either
'' register bank cannot satisfy the complete aggregate, the whole value spills.
private sub hCvaArgSystemvStruct(byval vr as IRVREG ptr, _
	byval valist_slot as integer)

	if( (vr = NULL) orelse (vr->subtype = NULL) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	dim as longint lgt = symbGetSizeOf( vr->subtype )
	dim as integer alignment = vr->subtype->udt.natalign
	dim as integer stack_alignment = alignment
	dim as integer cptarg = 0
	dim as integer cptint = 0
	dim as integer cptfloat = 0
	dim as integer paramtype = KPARAMSK0
	dim as integer valist_reg
	dim as integer first_bytes = iif( lgt > GAS64_QWORD_BYTES, _
	                                  GAS64_QWORD_BYTES, lgt )
	dim as integer second_bytes = lgt - first_bytes
	dim as string regvalist
	dim as string stack_label = *symbUniqueLabel( )
	dim as string done_label = *symbUniqueLabel( )

	if( alignment < GAS64_QWORD_BYTES ) then stack_alignment = GAS64_QWORD_BYTES
	if( stack_alignment > GAS64_STACK_ALIGNMENT ) then _
		stack_alignment = GAS64_STACK_ALIGNMENT
	if( hCvaArgAllocateStructTemp( *vr, lgt, stack_alignment ) = FALSE ) then exit sub
	valist_reg = reg_findtemp( )
	regvalist = *regstrq( valist_reg )
	asm_code( "mov " + regvalist + ", QWORD PTR " + str( valist_slot ) + "[rbp]" )

	if( lgt <= GAS64_REGISTER_PAIR_BYTES ) then
		paramtype = param_analyze_sysv( FB_DATATYPE_STRUCT, vr->subtype, _
		                                cptarg, cptint, cptfloat )
	end if

	if( paramtype <> KPARAMSK0 ) then
		if( cptint > 0 ) then
			asm_code( "cmp DWORD PTR [" + regvalist + "], " + _
			          str( GAS64_SYSTEMV_INTEGER_ARG_REGISTERS * _
		               GAS64_QWORD_BYTES - cptint * GAS64_QWORD_BYTES ) )
			asm_code( "ja " + stack_label )
		end if
		if( cptfloat > 0 ) then
			asm_code( "cmp DWORD PTR 4[" + regvalist + "], " + _
			          str( GAS64_SYSTEMV_INTEGER_ARG_REGISTERS * _
		               GAS64_QWORD_BYTES + _
		               GAS64_SYSTEMV_FLOAT_ARG_REGISTERS * GAS64_SYSTEMV_XMM_SLOT_BYTES - cptfloat * GAS64_SYSTEMV_XMM_SLOT_BYTES ) )
			asm_code( "ja " + stack_label )
		end if
		reghandle( valist_reg ) = KREGFREE
		valist_reg = -1

		select case as const paramtype
		case KPARAMR1
			hCvaArgCopyFromSaveArea( valist_slot, GAS64_VA_GP_OFFSET, 0, vr->ofs, lgt )
		case KPARAMX1
			hCvaArgCopyFromSaveArea( valist_slot, GAS64_VA_FP_OFFSET, 0, vr->ofs, lgt )
		case KPARAMRR
			hCvaArgCopyFromSaveArea( valist_slot, GAS64_VA_GP_OFFSET, 0, vr->ofs, first_bytes )
			hCvaArgCopyFromSaveArea( valist_slot, GAS64_VA_GP_OFFSET, GAS64_QWORD_BYTES, _
			                         vr->ofs + GAS64_QWORD_BYTES, second_bytes )
		case KPARAMRX
			hCvaArgCopyFromSaveArea( valist_slot, GAS64_VA_GP_OFFSET, 0, vr->ofs, first_bytes )
			hCvaArgCopyFromSaveArea( valist_slot, GAS64_VA_FP_OFFSET, 0, _
			                         vr->ofs + GAS64_QWORD_BYTES, second_bytes )
		case KPARAMXR
			hCvaArgCopyFromSaveArea( valist_slot, GAS64_VA_FP_OFFSET, 0, vr->ofs, first_bytes )
			hCvaArgCopyFromSaveArea( valist_slot, GAS64_VA_GP_OFFSET, 0, _
			                         vr->ofs + GAS64_QWORD_BYTES, second_bytes )
		case KPARAMXX
			hCvaArgCopyFromSaveArea( valist_slot, GAS64_VA_FP_OFFSET, 0, vr->ofs, first_bytes )
			hCvaArgCopyFromSaveArea( valist_slot, GAS64_VA_FP_OFFSET, GAS64_SYSTEMV_XMM_SLOT_BYTES, _
			                         vr->ofs + GAS64_QWORD_BYTES, second_bytes )
		case else
			paramtype = KPARAMSK0
		end select

		if( paramtype <> KPARAMSK0 ) then
			valist_reg = reg_findtemp( )
			regvalist = *regstrq( valist_reg )
			asm_code( "mov " + regvalist + ", QWORD PTR " + _
			          str( valist_slot ) + "[rbp]" )
			if( cptint > 0 ) then
				asm_code( "add DWORD PTR [" + regvalist + "], " + _
				          str( cptint * GAS64_QWORD_BYTES ) )
			end if
			if( cptfloat > 0 ) then
				asm_code( "add DWORD PTR 4[" + regvalist + "], " + _
				          str( cptfloat * GAS64_SYSTEMV_XMM_SLOT_BYTES ) )
			end if
			reghandle( valist_reg ) = KREGFREE
			valist_reg = -1
			asm_code( "jmp " + done_label )
		end if
	end if

	asm_code( stack_label + ":" )
	if( valist_reg >= 0 ) then reghandle( valist_reg ) = KREGFREE
	hCvaArgCopyFromOverflowArea( valist_slot, *vr, lgt, stack_alignment )
	asm_code( done_label + ":" )
	reghandle( valist_reg ) = KREGFREE

end sub

'' Microsoft x64 passes small aggregates in an eightbyte and larger ones
'' indirectly. va_list is a pointer to the next eightbyte slot on this target.
private sub hCvaArgWindowsStruct(byval v1 as IRVREG ptr, _
	byval vr as IRVREG ptr)

	if( (vr = NULL) orelse (vr->subtype = NULL) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	dim as longint lgt = symbGetSizeOf( vr->subtype )
	dim as integer alignment = vr->subtype->udt.natalign
	if( alignment < 1 ) then alignment = 1
	if( alignment > GAS64_STACK_ALIGNMENT ) then alignment = GAS64_STACK_ALIGNMENT
	if( hCvaArgAllocateStructTemp( *vr, lgt, alignment ) = FALSE ) then exit sub

	dim as IRVREG ptr argument_address = irhlAllocVreg( FB_DATATYPE_INTEGER, NULL )
	dim as IRVREG ptr next_slot = irhlAllocVrImm( FB_DATATYPE_INTEGER, NULL, GAS64_QWORD_BYTES )
	dim as integer argument_reg
	dim as string argument_ptr
	if( (argument_address = NULL) orelse (next_slot = NULL) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	_emitaddr( AST_OP_DEREF, v1, argument_address )
	argument_reg = reg_findreal( argument_address->reg )
	argument_ptr = *regstrq( argument_reg )
	_emitbop( AST_OP_ADD, v1, next_slot, 0, 0, IR_EMITOPT_NONE )
	reg_findfree( vr->reg )

	if( hWin64PassByValue( lgt ) = FALSE ) then
		asm_code( "mov " + argument_ptr + ", QWORD PTR [" + argument_ptr + "]" )
	end if
	memcopy( lgt, argument_ptr, str( vr->ofs ) + "[rbp]", KUSE_MOV, KUSE_LEA )
	reghandle( argument_reg ) = KREGFREE
	reg_findfree( vr->reg )

end sub

'' Procedure teardown keeps ABI restoration and emitted epilogue order together.
''
private sub _emitprocend _
	( _
	byval proc as FBSYMBOL ptr, _
	byval initlabel as FBSYMBOL ptr, _
	byval exitlabel as FBSYMBOL ptr _
	)
	if( proc = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	dim as integer idx
	dim as string proc_name = *symbGetMangledName( proc )
	dim as string restreg,lname
	asm_info("stk="+Str(ctx.stk))
	if ctx.stkmax>ctx.stk then ctx.stk=ctx.stkmax

	if ctx.target=FB_COMPTARGET_WIN32 then
		''if there is at least one argument then 32
		if ctx.argcptmax then
			ctx.stk+=IIf(ctx.argcptmax>GAS64_WINDOWS_ARG_REGISTERS, _
			             ctx.argcptmax*GAS64_QWORD_BYTES, _
			             GAS64_WINDOWS_SHADOW_SPACE_BYTES)
		end if
	else
		ctx.stk+=ctx.argcptmax*GAS64_QWORD_BYTES
	end if

	ctx.stk=((ctx.stk+GAS64_STACK_ALIGNMENT-1) and (Not (GAS64_STACK_ALIGNMENT-1)))

	asm_info("stk5="+Str(ctx.stk))
	''--> PROLOG code select special area before writing
	ctx.section=SECTION_PROLOG
	''profiling
	if env.clopt.profile = FB_PROFILE_OPT_CYCLES then
		hProfileProcProlog()
	end if
	if symbIsNaked(proc)=false then

		asm_code("push rbp")
		'' the locations of the cfi/seh statements are important
		'' so they do have to split the two prologue instructions
		cfi_windows_asm_code(".seh_pushreg rbp")
		cfi_asm_code(".cfi_def_cfa_offset 16") '' 16 = return address + this push
		cfi_asm_code(".cfi_offset 6, -16") '' register 6 = rbp
		asm_code("mov rbp, rsp")
		cfi_windows_asm_code(".seh_setframe rbp, 0") '' 0 = offset into this function's stack alloocation
		cfi_asm_code(".cfi_def_cfa_register 6")

		if ctx.stk>=GAS64_SIGNED_DWORD_LIMIT then
			asm_code("mov rax, "+Str(ctx.stk))
			asm_code("sub rsp, rax")
		else
			asm_code("sub rsp, "+Str(ctx.stk))
		end if
		cfi_windows_asm_code(".seh_stackalloc " + Str(ctx.stk))
		cfi_windows_asm_code(".seh_endprologue")

		if ctx.stk>=culngint( ctx.maxstack ) then
			dim as string msgex=" proc="+proc_name+" STACK OVERFLOW, review array size, use redim/shared or increase stack size"
			errReportWarnex(FB_WARNINGMSG_HUGEVARONSTACK,0,-1,,strptr(msgex) )
		end if
		'inside prolog/epilog
		'--------------------
		''reg used in called
		hSaveUsedNonvolatileRegisters(restreg)

		if( ctx.variadic andalso (ctx.systemv = FALSE) ) then
			'' The caller reserves the home area but need not fill it.
			'' Save the registers before any argument or local setup can
			'' reuse them. Cva_Start can then walk a contiguous argument list.
			for idx = 1 to GAS64_WINDOWS_ARG_REGISTERS
				var slot = GAS64_FIRST_STACK_ARG + (idx - 1) * GAS64_QWORD_BYTES
				asm_code( "mov QWORD PTR " + str(slot) + "[rbp], " + *regstrq(listreg(idx)), KNOALL )
			next
		end if
	end if

	if ctx.systemv then
		if ctx.variadic then
			assert( ctx.arginteg >= 0 )
			assert( ctx.argfloat >= 0 )
			for idx = ctx.arginteg to GAS64_SYSTEMV_INTEGER_ARG_REGISTERS-1
				asm_code("mov QWORD PTR "+ _
				         Str(GAS64_SYSTEMV_INTEGER_SAVE_BASE+idx*GAS64_QWORD_BYTES)+ _
				         "[rbp], "+*regstrq(listreg(idx+1)))
			next
			'' The SysV caller supplies the XMM count in AL only.
			lname = *symbUniqueLabel( )
			asm_code("test al, al")
			asm_code("jz "+lname)
			for idx = ctx.argfloat to GAS64_SYSTEMV_FLOAT_ARG_REGISTERS-1
				asm_code("movdqu XMMWORD PTR "+ _
				         Str(GAS64_SYSTEMV_FLOAT_SAVE_BASE+idx*GAS64_SYSTEMV_XMM_SLOT_BYTES)+ _
				         "[rbp], xmm"+Str(idx))
			next
			asm_code(lname+":")
		end if
	end if

	''--> EPILOG code
	ctx.section=SECTION_EPILOG
	''profiling total time + next proc
	if env.clopt.profile = FB_PROFILE_OPT_CYCLES then
		hProfileProcEpilog()
		hProfileProcEmitData( proc )
	end if
	if( env.clopt.debuginfo = true ) then
		lname = *symbUniqueLabel( )
		dbg_addstab(,STAB_TYPE_RBRAC,,lname+"-"+proc_name)
		asm_code(lname+":")
	end if

	if symbIsNaked(proc)=false then
		if restreg<>"" then asm_code(restreg)
		''not usefull Asm_code("add rsp,XXXXX") as moving rbp to rsp restore the value just after the call and the push rbp
		asm_code("mov rsp, rbp")
		asm_code("pop rbp",KNOFREE)
		cfi_asm_code(".cfi_restore 6") '' rbp now back to what it was
		cfi_asm_code(".cfi_def_cfa 7, 8") '' and the stack frame is back to rsp+8
	end if
	asm_code("ret",KNOFREE)
	cfi_asm_code(".cfi_endproc")
	cfi_windows_asm_code(".seh_endproc")

	if( env.clopt.debuginfo = true ) then
		dim as string endlabel = *symbUniqueLabel( )
		dbg_addstab(,STAB_TYPE_FUN,,endlabel+"-"+proc_name)
		asm_code(endlabel+":")
	end if

	if( len(ctx.error_setter_label) > 0 ) then
		'' Only the argument area is needed on the alternate handler stack;
		'' locals and BYVAL object copies continue to use the owner's RBP.
		dim as longint outgoing = GAS64_WINDOWS_SHADOW_SPACE_BYTES
		if( ctx.argcptmax > GAS64_WINDOWS_ARG_REGISTERS ) then outgoing = clngint(ctx.argcptmax) * GAS64_QWORD_BYTES
		asm_code(".p2align 4")
		cfi_windows_asm_code(".seh_proc " + ctx.error_setter_label)
		asm_code(ctx.error_setter_label + ":")
		cfi_windows_asm_code(".seh_endprologue")
		asm_code("mov rdx, rbp", KNOALL)
		asm_code("mov r8, " + str(outgoing), KNOALL)
		asm_code("jmp fb_ErrorSetNativeHandlerSized", KNOALL)
		cfi_windows_asm_code(".seh_endproc")
	end if
#ifdef __GAS64_DEBUG__
	'' At a procedure boundary no virtual register or spill slot
	'' should outlive the procedure that allocated it.
	for i as integer = 0 to KREGUPPER
		if( (i = KREG_RBP) orelse (i = KREG_RSP) ) then continue for
		if( reghandle(i) >= 0 ) then
			asm_info( proc_name + " live " + *regstrq(i) + " vreg=" + str(reghandle(i)) )
		end if
		if( regroom(i).status <> KROOMFREE ) then
			asm_info( proc_name + " spill " + *regstrq(i) + " status=" + str(regroom(i).status) )
		end if
	next
#endif
	asm_info("===== End of proc =====")

	flistReset( @ctx.spillvregs )
	ctx.vreg_count = 0

	irhlEmitProcEnd( ) ''just flistReset( @irhl.vregs )

	'' Append each part directly to avoid a second full procedure copy.
	ctx.body_txt += ctx.prolog_txt
	if( ctx.proc_used < len( ctx.proc_txt ) ) then
		ctx.body_txt += left( ctx.proc_txt, ctx.proc_used )
	else
		ctx.body_txt += ctx.proc_txt
	end if
	ctx.body_txt += ctx.epilog_txt
	ctx.section=SECTION_HEAD ''to keep information that could be send after as ctx.epilog_txt will be erased

end sub
private sub _emitvariniofs(byval sym as FBSYMBOL ptr,byval rhs as FBSYMBOL ptr,byval ofs as longint)

	asm_info("in _emitVarIniOfs  sym="+*symbGetMangledName(sym))
	asm_info("rhs="+*symbGetMangledName(rhs)+" / "+*symbGetMangledName( rhs ))
	asm_info("ofs="+Str(ofs))

	var s = *symbGetMangledName( rhs )
#ifdef __GAS64_DEBUG__
	var symdtype = symbGetType( sym )
	var ptrdtype = typeAddrOf( symbGetType( rhs ) )
#endif

	asm_info("symdtype="+typedumpToStr(symdtype,0))
	asm_info("ptrdtype="+typedumpToStr(ptrdtype,0))

	if( ofs <> 0 ) then
		asm_info("_emitVarIniOfs s="+s+" if ofs <>0 should be added ")
		asm_code(".quad "+s+"+"+Str(ofs))
	else
		asm_code(".quad "+s)
	end if
end sub
private sub _emitvarinipad( byval bytes as longint, byval fillchar as integer )
	asm_info("_emitvarinipad="+Str(bytes)+","+Str(fillchar))
	asm_code(".skip "+Str(bytes)+","+Str(fillchar))
end sub
private sub _emitfbctinfstring( byval s as const zstring ptr )
	asm_info("_emitfbctinfstring="+*s)
	asm_section("."+FB_INFOSEC_NAME)
	asm_code(".ascii """+*s+$"\0""")
end sub
private sub _emitvarinistr(byval varlength as longint,byval literal as zstring ptr,byval litlength as longint,byval noterm as integer)
	dim as const zstring ptr s
	DIM AS INTEGER fillvalue
	asm_info("emitVarIniStr="+*literal)
	'asm_code(".align 8")
	if varlength=0 then
		asm_code(".byte 0 # 0")
		exit sub
	end if
	if varlength<litlength then ''too big for planned space ?
		errReportWarn( FB_WARNINGMSG_LITSTRINGTOOBIG )
		s = hEscape( literal, varlength )
	else
		s = hEscape( literal )
	end if
	if( noterm ) then
		'' pad with spaces no null terminator
		fillvalue=32
		asm_code(".ascii """+*s+$"""")
	else
		asm_code(".ascii """+*s+$"\0""")
	end if
	If( litlength < varlength ) then
		'' pad with spaces or zeros
		asm_code(".skip "+Str( varlength - litlength )+","+str(fillvalue))
	end if
end sub

private sub _emitVarIniWstr (byval varlength as longint,byval literal as wstring ptr,byval litlength as longint)

	dim as zstring ptr s
	dim as string ostr
	dim as integer wclen=typeGetSize( FB_DATATYPE_WCHAR )
	asm_info("MYWSTR="+str(litlength))
	'asm_code(".align 8")
	if( varlength = 0 ) then
		if( wclen = GAS64_WORD_BYTES ) then
			asm_code(".word "+str(0))
		else
			asm_code(".long "+str(0))
		end if
		exit sub
	end if

	''
	if( litlength > varlength ) then
		errReportWarn( FB_WARNINGMSG_LITSTRINGTOOBIG )
		s = hEscapeW( literal, varlength )
	else
		s = hEscapeW( literal )
	end if
	ostr = ".ascii " + QUOTE + *s + left($"\0\0\0\0",typeGetSize( FB_DATATYPE_WCHAR )*2) + QUOTE
	asm_code( ostr )

	if( litlength < varlength ) then
		'emitVARINIPAD( (varlength - litlength) * wclen )
		asm_code(".zero "+Str((varlength - litlength) * wclen))
	end if
'
end sub

private sub _emitMacro( byval op as integer,byval v1 as IRVREG ptr, byval v2 as IRVREG ptr, byval vr as IRVREG ptr )
	dim as IRVREG ptr tempo1,tempo2
	dim as integer savereg,vreg,valist_slot
	dim as string regvalist,lname1,lname2
	if( v1 = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	asm_info( "Macro op=" + astdumpopToStr( op ))
	asm_info("v1="+vregdumpfull(v1))
	asm_info("v2="+vregdumpfull(v2))
	asm_info("vr="+vregdumpfull(vr))

	if ctx.target=FB_COMPTARGET_WIN32 then
		v1->dtype= FB_DATATYPE_INTEGER ''forcing type to avoid type va_list
	end if
	select case op
		case AST_OP_VA_START
			if( (v2 = NULL) orelse ((v2->typ = IR_VREGTYPE_PTR) andalso (v2->vidx = NULL)) ) then
				errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
				exit sub
			end if

'# Info --> Macro op=VA_START
'# Info --> v1=var ARGS ofs=-144 [va_list alias "va_list"] symbdump=var local accessed declared ARGS [any alias "va_list" ptr]
'# Info --> v2=var PAD4 ofs=48 [integer] symbdump=var local parambyval accessed declared PAD4 [integer]
'# Info --> vr=<NULL>
			tempo1 = irhlAllocVreg( FB_DATATYPE_INTEGER, 0 )
			'' On System V _emitaddr allocates the destination register.
			''gp_offset
			''fp_offset
			''overflow_arg_area
			''reg_save_area

			if ctx.systemv then
				_emitaddr(AST_OP_ADDROF,v1,tempo1)
				regvalist=*regstrq(reg_findreal(tempo1->reg))
				asm_code("mov DWORD PTR ["+regvalist+"], "+str(ctx.arginteg*GAS64_QWORD_BYTES),KNOALL)  ''offset reg size 4
				asm_code("mov DWORD PTR 4["+regvalist+"], "+ _
				         str(ctx.argfloat*GAS64_SYSTEMV_XMM_SLOT_BYTES+ _
				             GAS64_SYSTEMV_INTEGER_ARG_REGISTERS*GAS64_QWORD_BYTES)) ''offset float 4
				'' The parameter allocator already counted the stack slots
				'' occupied by named arguments, including memory-class records
				'' that did not consume an integer or floating-point register.
				asm_code( "lea rax, " + str(ctx.ofs) + "[rbp]" )
				asm_code("mov QWORD PTR 8["+regvalist+"], rax")
				asm_code("lea rax, "+Str(GAS64_SYSTEMV_INTEGER_SAVE_BASE)+"[rbp]") ''ad reg see stack organization
				asm_code("mov QWORD PTR 16["+regvalist+"], rax")

			else
				asm_code("lea "+*regstrq(reg_findfree(tempo1->reg))+", "+ _
				         str(ctx.arginteg*GAS64_QWORD_BYTES+GAS64_FIRST_STACK_ARG)+"[rbp]")
				_emitstore(v1,tempo1)
			end if

			if v2->typ=IR_VREGTYPE_PTR then
				''removal of useless register as v2 not used / PTR -> ofs1 <vidx=reg>
				vreg=v2->vidx->reg
				for ireg as integer =1 to KREGUPPER
					if reghandle(ireg)=vreg then
						asm_info("VA_START release for PTR reg not used="+str(vreg))
						reghandle(ireg)=KREGFREE
						exit for
					end if
				next
			end if

		case AST_OP_VA_ARG

'# -----------------------------------------
'# basic --> sum += Cva_Arg(args,byte)
'# -----------------------------------------
'# Info --> Macro op=VA_ARG
'# Info --> v1=var ARGS ofs=-144 [va_list alias "va_list"] symbdump=var local accessed declared ARGS [any alias "va_list" ptr]
'# Info --> v2=<NULL>
'# Info --> vr=reg 3 [integer] or double if single/double


			if( vr = NULL ) then
				errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
				exit sub
			end if

			if( typeGetDtAndPtrOnly( vr->dtype ) = FB_DATATYPE_STRUCT ) then
				if( ctx.systemv ) then
					tempo1 = irhlAllocVreg( FB_DATATYPE_INTEGER, NULL )
					reg_findfree( vr->reg )
					_emitaddr( AST_OP_ADDROF, v1, tempo1 )
					regvalist = *regstrq( reg_findreal( tempo1->reg ) )
					ctx.stk = (GAS64_QWORD_BYTES + ctx.stk + _
					           GAS64_QWORD_BYTES - 1) And _
					          Not(GAS64_QWORD_BYTES - 1)
					valist_slot = -ctx.stk
					asm_code( "mov QWORD PTR " + str( valist_slot ) + _
					          "[rbp], " + regvalist )
					reg_findfree( tempo1->reg )
					hCvaArgSystemvStruct( vr, valist_slot )
				else
					hCvaArgWindowsStruct( v1, vr )
				end if
			elseif( ctx.systemv ) then
				''linux
				tempo1 = irhlAllocVreg( FB_DATATYPE_INTEGER, 0 )
				reg_findfree(vr->reg)
				_emitaddr(AST_OP_ADDROF,v1,tempo1)
				regvalist=*regstrq(reg_findreal(tempo1->reg))
				lname1 = *symbUniqueLabel( )
				lname2 = *symbUniqueLabel( )
				if vr->dtype=FB_DATATYPE_DOUBLE or vr->dtype=FB_DATATYPE_SINGLE then
					''double/single
					asm_code("cmp DWORD PTR 4["+regvalist+"], 160")
					asm_code("ja "+lname1)
					''in a register
					asm_code("mov eax, DWORD PTR 4["+regvalist+"]")
					asm_code("add DWORD PTR 4["+regvalist+"], 16")
					'asm_code("neg rax")
					asm_code("add rax, QWORD PTR 16["+regvalist+"]")
					asm_code("jmp "+lname2)
					asm_code(lname1+":")
					''should be on stack
					asm_code("mov rax, QWORD PTR 8["+regvalist+"]")
					asm_code("add QWORD PTR 8["+regvalist+"], 8")
					asm_code(lname2+":")
					asm_code("mov "+*regstrq(reg_findreal(vr->reg))+", [rax]")
				else
					''others
					asm_code("cmp DWORD PTR ["+regvalist+"], 40")
					asm_code("ja "+lname1)
					''in a register
					asm_code("mov eax, DWORD PTR ["+regvalist+"]")
					asm_code("add DWORD PTR ["+regvalist+"], 8")
					'asm_code("neg rax")
					asm_code("add rax, QWORD PTR 16["+regvalist+"]")
					asm_code("jmp "+lname2)
					asm_code(lname1+":")
					''should be on stack
					asm_code("mov rax, QWORD PTR 8["+regvalist+"]")
					asm_code("add QWORD PTR 8["+regvalist+"], 8")
					asm_code(lname2+":")
					asm_code("mov "+*regstrq(reg_findreal(vr->reg))+", [rax]")
				end if
			else
				''windows
				if v1->typ=IR_VREGTYPE_PTR then
					savereg=reg_findreal(v1->vidx->reg)
				elseif v1->typ=IR_VREGTYPE_REG then
					savereg=reg_findreal(v1->reg)
				end if

				if v1->typ<>IR_VREGTYPE_REG or typeIsPtr( v1->dtype )=true then
					_emitaddr(AST_OP_DEREF,v1,vr)

					if v1->typ=IR_VREGTYPE_PTR then
						reghandle(savereg)=v1->vidx->reg
					elseif v1->typ=IR_VREGTYPE_REG then
						reghandle(savereg)=v1->reg
					end if
					tempo1=irhlAllocVrImm( FB_DATATYPE_INTEGER, NULL, GAS64_QWORD_BYTES )
					_emitbop(AST_OP_ADD,v1,tempo1,0,0,IR_EMITOPT_NONE)''add 8 for next arg
				else
					vr->reg=v1->reg
				end if

				asm_code("mov "+*regstrq(reg_findreal(vr->reg))+", ["+*regstrq(reg_findreal(vr->reg))+"]")

			end if

		case AST_OP_VA_END
			asm_info("Call emit macro END  nothing to do ?")
			if v1->typ=IR_VREGTYPE_PTR then
				''removal of useless register as v1 not used / PTR -> ofs1 <vidx=reg>
				vreg=v1->vidx->reg
				for ireg as integer =1 to KREGUPPER
					if reghandle(ireg)=vreg then
						asm_info("VA_END release for PTR reg not used="+str(vreg))
						reghandle(ireg)=KREGFREE
						exit for
					end if
				next
			end if
		case AST_OP_VA_COPY
			if( v2 = NULL ) then
				errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
				exit sub
			end if

			if ctx.systemv then
				''linux
				tempo1 = irhlAllocVreg( FB_DATATYPE_INTEGER, 0 )
				_emitaddr(AST_OP_ADDROF,v1,tempo1)
				tempo2 = irhlAllocVreg( FB_DATATYPE_INTEGER, 0 )
				_emitaddr(AST_OP_ADDROF,v2,tempo2)
				_emitmem(AST_OP_MEMMOVE,tempo1,tempo2,v1->sym->lgt, 0)
			else
				''windows
				_emitstore(v1,v2)
			end if
	end select
end sub

static as IR_VTBL irgas64_vtbl = _
( _
@_init, _
@_end, _
@_emitBegin, _
@_emitEnd, _
@_getOptionValue, _
@_supportsOp, _
@irRecordProcStart, _
@irRecordProcEnd, _
@_procAllocArg, _
@_procAllocLocal, _
NULL, _ /'_procGetFrameRegName '/
@irIgnoreSymbol, _
@irIgnoreSymbol, _
@_procAllocStaticVars, _
@_emitConvert, _
@_emitLabel, _
@_emitLabel,_ 'lNF, _ 'NULL, _ /' _emitLabelNF, '/
@_emitreturn, _
@_emitProcBegin, _
@_emitProcEnd, _
@irhlEmitPushArg, _
@_emitAsmLine, _
@_emitComment, _
@_emitBop, _
@_emitUop, _
@_emitStore, _
@irIgnoreEvent, _
@irIgnoreLoad, _
@_emitLoadRes, _
@_emitStack, _
@_emitAddr, _
@_emitCall, _
@_emitCallPtr, _
NULL, _ /' _emitStackAlign '/
@_emitJumpPtr, _
@_emitBranch, _
@_emitJmpTb, _
@_emitMem, _
@_emitMacro, _
@irIgnoreSymbol, _
@irIgnoreSymbol, _
@irIgnoreSymbol, _
@_emitDBG, _
@_emitVarIniBegin, _
@irIgnoreSymbol, _
@_emitVarIniI, _
@_emitVarIni128, _
@_emitVarIniF, _
@_emitVarIniOfs, _
@_emitVarIniStr, _
@_emitVarIniWstr, _
@_emitVarIniPad, _
@irIgnoreIniScope, _
@irIgnoreEvent, _
@irIgnoreEvent, _
@_emitFbctinfString, _
@irIgnoreEvent, _
@irhlAllocVreg, _
@irhlAllocVrImm, _
@irhlAllocVrImmF, _
@irhlAllocVrVar, _
@irhlAllocVrIdx, _
@irhlAllocVrPtr, _
@irhlAllocVrOfs, _
@_setVregDataType, _
NULL, _ '/ _getDistance '/
NULL, _ '/ _loadVr '/
NULL, _ '/ _storeVr '/
NULL _ '/ _xchgTOS '/
)
private sub _emitlabelnf(byval label as FBSYMBOL Ptr)
	'_emit( AST_OP_LABEL, NULL, NULL, NULL, label )
	asm_error("emitlabelINF used ???? = "+ *symbGetMangledName( label ) )
end sub
private sub cfi_windows_asm_code(byval statement as string)
	if( env.clopt.unwindinfo = true ) then
		if ctx.target = FB_COMPTARGET_WIN32 then
			hWriteasm64(statement)
		end if
	end if
end sub

'' end of backend/gas64/ir-gas64.bas
