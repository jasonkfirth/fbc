'' Project: FreeBASIC compiler - x86 assembly backend
'' -----------------------------------------
''
'' File: backend/x86/reg.bi
''
'' Purpose:
''
''     Define the x86 register allocation contract and register class state.
''
'' Responsibilities:
''
''     - track physical registers, their owners and spill order
''     - maintain the x87 register stack
''
'' Ownership: The emitter owns the register classes until regDelClass().
'' Virtual registers belong to the IR and are only borrowed here.
''
'' This file intentionally does NOT contain:
''
''     - BASIC grammar or external assembler execution
''

#ifndef __REG_BI__
#define __REG_BI__

'' The x86 emitter's general-purpose and floating-point register classes
'' cannot contain more than the eight architectural register slots.
const REG_MAXREGS   = 8

type REG_FREETB     as integer

#include once "backend/ir.bi"

enum REG_SIZEMASK
	REG_SIZEMASK_8  = &h0001
	REG_SIZEMASK_16 = &h0002
	REG_SIZEMASK_32 = &h0004
	REG_SIZEMASK_64 = &h0008
end enum

'' Non-stacked registers have a bitmask for availability and a chain
'' for allocation order. A register supplies its own link while free.
'' INVALID ends the chain. No links are needed for occupied registers.
type REG_REGCTX
	freeTB          as REG_FREETB
	firstfree       as integer
	nextfree(0 to REG_MAXREGS-1) as integer

	sizeTB ( _
				0 to REG_MAXREGS-1 _
		)       as REG_SIZEMASK

	nextTB ( _
				0 to REG_MAXREGS-1 _
		)       as uinteger     '' distance of next vreg usage
end type

'' f/ stacked sets only
type REG_STKCTX
	regTB ( _
				0 to REG_MAXREGS-1 _
		)       as integer      '' real register (st(#))

	fregs       as integer      '' free regs
end type

type REGCLASS

	'' All operations require a live class. Only regDelClass accepts NULL.
	ensure          as function _
	( _
		byref this_ as REGCLASS, _
		byval vreg as IRVREG ptr, _
		byval vauxparent as IRVREG ptr, _
		byval size as integer _                '' in bytes
	) as integer

	_allocate       as function _
	( _
		byref this_ as REGCLASS, _
		byval vreg as IRVREG ptr, _
		byval vauxparent as IRVREG ptr, _
		byval size as integer _                '' in bytes
	) as integer

	allocateReg     as function _
	( _
		byref this_ as REGCLASS, _
		byval r as integer, _
		byval vreg as IRVREG ptr, _
		byval vauxparent as IRVREG ptr _
	) as integer

	free            as sub _
	( _
		byref this_ as REGCLASS, _
		byval r as integer _
	)

	isFree          as function _
	( _
		byref this_ as REGCLASS, _
		byval r as integer _
	) as integer

	setOwner        as sub _
	( _
		byref this_ as REGCLASS, _
		byval r as integer, _
		byval vreg as IRVREG ptr, _
		byval vauxparent as IRVREG ptr _
	)

	getMaxRegs      as function _
	( _
		byref this_ as REGCLASS _
	) as integer

	getFirst        as function _
	( _
		byref this_ as REGCLASS _
	) as integer

	getNext         as function _
	( _
		byref this_ as REGCLASS, _
		byval r as integer _
	) as integer

	getVreg         as function _
	( _
		byref this_ as REGCLASS, _
		byval r as integer, _
		byref vreg as IRVREG ptr _
	) as IRVREG ptr

	getRealReg      as function _
	( _
		byref this_ as REGCLASS, _
		byval r as integer _
	) as integer

	clear           as sub _
	( _
		byref this_ as REGCLASS _
	)

	dump            as sub _
	( _
		byref this_ as REGCLASS _
	)

	'' private data
	class           as integer
	isstack         as integer
	regs            as integer

	vregTB(0 to REG_MAXREGS-1)  as IRVREG ptr '' vregs currently using each register
	vauxparent(0 to REG_MAXREGS-1)  as IRVREG ptr '' if vregTB(i) is a vaux, this points to the main longint vreg

	regctx          as REG_REGCTX

	stkctx          as REG_STKCTX
end type

#define REG_ISFREE(m,r) (((m) and (1 shl (r))) <> 0)
#define REG_ISUSED(m,r) (((m) and (1 shl (r))) = 0)
#define REG_SETFREE(m,r) m or= (1 shl r)
#define REG_SETUSED(m,r) m and= not (1 shl r)

''
''
''
declare function regNewClass _
	( _
		byval class as integer, _
		byval regs as integer, _
		sizeTb() as REG_SIZEMASK, _
		byval isstack as integer _
	) as REGCLASS ptr

declare function regDelClass _
	( _
		byval this_ as REGCLASS ptr _
	) as integer

#if __FB_DEBUG__
declare sub regDump2( byval this_ as REGCLASS ptr )
#endif

#endif '' __REG_BI__

'' end of backend/x86/reg.bi
