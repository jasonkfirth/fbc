'' Project: FreeBASIC compiler - x86 assembly backend
'' -----------------------------------------
''
'' File: backend/x86/reg.bas
''
'' Purpose:
''
''     Allocate normal and stacked register classes for the x86 emitter.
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

'' local register allocation, based on the bottom-up algorithm (both
'' for stacked and normal sets)
''
'' obs: only works locally, can't be used between blocks
''
'' chng: sep/2004 written [v1ctor]
''       jan/2005 much more modular using fake classes [v1ctor]


#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "backend/ir.bi"
#include once "backend/x86/reg.bi"
#include once "backend/x86/emit.bi"

'' internals

declare sub regInitClass _
	( _
		byref this_ as REGCLASS, _
		sizeTb() as REG_SIZEMASK _
	)

declare sub sregInitClass _
	( _
		byref this_ as REGCLASS _
	)

'':::::
function regNewClass _
	( _
		byval class_ as integer, _
		byval regs as integer, _
		sizeTb() as REG_SIZEMASK, _
		byval isstack as integer _
	) as REGCLASS ptr

	dim as REGCLASS ptr this_

	if( (regs < 1) orelse (regs > REG_MAXREGS) orelse (lbound(sizeTb) > 0) orelse (ubound(sizeTb) < regs - 1) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return NULL
	end if
	this_ = xcallocate( len( REGCLASS ) )

	this_->class = class_
	this_->regs = regs
	this_->isstack = isstack

	if( this_->isstack = FALSE ) then
		regInitClass( *this_, sizeTb() )
	else
		sregInitClass( *this_ )
	end if

	return this_

end function

'':::::
function regDelClass _
	( _
		byval this_ as REGCLASS ptr _
	) as integer

	function = FALSE

	if( this_ = NULL ) then
		exit function
	end if

	deallocate( this_ )

	function = TRUE

end function

#if __FB_DEBUG__
sub regDump2( byval this_ as REGCLASS ptr )
	for i as integer = 0 to this_->regs - 1
		print i & " " & emitDumpRegName( iif( this_->class = FB_DATACLASS_INTEGER, FB_DATATYPE_INTEGER, FB_DATATYPE_DOUBLE ), i );

		if( REG_ISUSED( this_->regctx.freeTB, i ) ) then
			print ", used";
		else
			print ", free";
		end if

		if( this_->vregTB(i) ) then
			print ", vreg=" & vregDumpToStr( this_->vregTB(i) );
		else
			print ", no vreg";
		end if
		if( this_->vauxparent(i) ) then
			print ", vauxparent=" & vregDumpToStr( this_->vauxparent(i) );
		end if
		print
	next
end sub
#endif

''::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::
'' non-stack registers allocator
''::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::

'' nextTB is unsigned.  A free register has no next use, so its
'' sentinel sorts beyond every distance returned for a live value.
const REG_NO_NEXT_USE as uinteger = cuint( IR_INVALIDDIST )

'':::::
'' Remove the newest compatible register, or the specific register
'' requested by a fixed-register instruction. A spill can free more than
'' one register, so its destination need not be first in the chain.
private function regTakeFree _
	( _
		byref this_ as REGCLASS, _
		byval size as integer, _
		byval wanted as integer = INVALID _
	) as integer

	dim as integer previous = INVALID
	with this_.regctx
		dim as integer r = .firstfree
		for remaining as integer = this_.regs to 1 step -1
			if( r = INVALID ) then exit for
			if( (r < 0) orelse (r >= this_.regs) ) then exit for
			if( (r = wanted) orelse ((wanted = INVALID) andalso ((.sizeTB(r) and size) <> 0)) ) then
				if( previous = INVALID ) then
					.firstfree = .nextfree(r)
				else
					.nextfree(previous) = .nextfree(r)
				end if
				REG_SETUSED( .freeTB, r )
				return r
			end if
			previous = r
			r = .nextfree(r)
		next

		'' No size match is normal. A cycle or a missing reserved
		'' register means the mask and allocation order disagree.
		if( (r <> INVALID) orelse (wanted <> INVALID) ) then
			errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		end if
	end with
	return INVALID
end function

private sub regClear( byref this_ as REGCLASS )
	this_.regctx.freeTB = -1
	this_.regctx.firstfree = INVALID
	for n as integer = 0 to this_.regs - 1
		this_.vregTB(n) = NULL
		this_.vauxparent(n) = NULL
		this_.regctx.nextTB(n) = REG_NO_NEXT_USE
		this_.regctx.nextfree(n) = this_.regctx.firstfree
		this_.regctx.firstfree = n
	next
end sub

private function regFindFarthest _
	( _
		byref this_ as REGCLASS, _
		byval size as integer, _ '' in bytes
		byval reservedreg as integer _
	) as integer

	'' all regs must be used atm

	dim as uinteger maxdist = 0
	var r = INVALID
	for i as integer = 0 to this_.regs - 1
		if( i <> reservedreg ) then
			'' valid bits?
			if( this_.regctx.sizeTB(i) and size ) then
				if( maxdist <= this_.regctx.nextTB(i) ) then
					maxdist = this_.regctx.nextTB(i)
					r = i
				end if
			end if
		end if
	next

	assert( r <> INVALID )
	function = r
end function

'':::::
private function regAllocate _
	( _
		byref this_ as REGCLASS, _
		byval vreg as IRVREG ptr, _
		byval vauxparent as IRVREG ptr, _
		byval size as integer _                '' in bytes
	) as integer

	dim as integer r = any

	'' typeGetSize() supplies a signed byte count. A missing width
	'' cannot select a register and must not trigger a spill.
	if( (vreg = NULL) orelse (size <= 0) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return INVALID
	end if

	r = regTakeFree( this_, size )
	if( r = INVALID ) then
		'' No register free; need to spill something.
		'' But don't spill our vaux if we have one (it doesn't make
		'' sense to spill one half while trying to allocate the other).
		'' In that case, we need to find something else to spill.
		var reservedreg = INVALID
		if( (vreg->vaux <> NULL) andalso irIsREG( vreg->vaux ) ) then
			reservedreg = vreg->vaux->reg
		end if
		r = regFindFarthest( this_, size, reservedreg )
		if( r = INVALID ) then
			errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
			return INVALID
		end if

		assert( vreg->vaux <> this_.vregTB(r) )  '' shouldn't spill vaux when trying to allocate vauxparent
		assert( vauxparent <> this_.vregTB(r) )  '' shouldn't spill vauxparent when trying to allocate vaux

		'' This will regFree() the register
		irStoreVR( this_.vregTB(r), this_.vauxparent(r) )

		'' But remove it from the free list again, since we'll use it now
		if( regTakeFree( this_, 0, r ) = INVALID ) then return INVALID
	end if

	this_.vregTB(r) = vreg
	this_.vauxparent(r) = vauxparent
	this_.regctx.nextTB(r) = irGetDistance( vreg )

	return r

end function

'':::::
private function regAllocateReg _
	( _
		byref this_ as REGCLASS, _
		byval r as integer, _
		byval vreg as IRVREG ptr, _
		byval vauxparent as IRVREG ptr _
	) as integer

	'' Check the requested hardware register before forming a bit mask.
	if( (r < 0) or (r >= this_.regs) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return INVALID
	end if

	if( REG_ISFREE( this_.regctx.freeTB, r ) ) then
		if( regTakeFree( this_, 0, r ) = INVALID ) then return INVALID
	end if

	this_.vregTB(r) = vreg
	this_.vauxparent(r) = vauxparent
	this_.regctx.nextTB(r) = irGetDistance( vreg )

	return r

end function

'':::::
private function regEnsure _
	( _
		byref this_ as REGCLASS, _
		byval vreg as IRVREG ptr, _
		byval vauxparent as IRVREG ptr, _
		byval size as integer _
	) as integer

	dim as integer r = any

	if( vreg = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return INVALID
	end if

	r = vreg->reg
	if( r = INVALID ) then
		r = regAllocate( this_, vreg, vauxparent, size )
		if( r = INVALID ) then return INVALID
		irLoadVR( r, vreg, vauxparent )
	end if

	return r

end function

'':::::
private sub regSetOwner _
	( _
		byref this_ as REGCLASS, _
		byval r as integer, _
		byval vreg as IRVREG ptr, _
		byval vauxparent as IRVREG ptr _
	)

	REG_SETUSED( this_.regctx.freeTB, r )
	this_.vregTB(r) = vreg
	this_.vauxparent(r) = vauxparent
	this_.regctx.nextTB(r) = irGetDistance( vreg )

end sub

'':::::
private sub regFree _
	( _
		byref this_ as REGCLASS, _
		byval r as integer _
	) static

	if( REG_ISUSED( this_.regctx.freeTB, r ) ) then
		REG_SETFREE( this_.regctx.freeTB, r )
		this_.vregTB(r) = NULL
		this_.vauxparent(r) = NULL
		this_.regctx.nextTB(r) = REG_NO_NEXT_USE
		this_.regctx.nextfree(r) = this_.regctx.firstfree
		this_.regctx.firstfree = r
	end if

end sub

'':::::
private function regIsFree _
	( _
		byref this_ as REGCLASS, _
		byval r as integer _
	) as integer static

	function = REG_ISFREE( this_.regctx.freeTB, r )

end function

'':::::
private function regGetMaxRegs _
	( _
		byref this_ as REGCLASS _
	) as integer static

	function = this_.regs

end function

'':::::
private function regGetFirst _
	( _
		byref this_ as REGCLASS _
	) as integer static

	function = 0

end function

'':::::
private function regGetNext _
	( _
		byref this_ as REGCLASS, _
		byval r as integer _
	) as integer static

	function = INVALID

	if( r >= 0 ) then
		r += 1
		if( r < this_.regs ) then
			function = r
		end if
	end if

end function

'':::::
private function regGetVreg _
	( _
		byref this_ as REGCLASS, _
		byval r as integer, _
		byref vauxparent as IRVREG ptr _
	) as IRVREG ptr static

	function = this_.vregTB(r)
	vauxparent = this_.vauxparent(r)

end function

'':::::
private function regGetRealReg _
	( _
		byref this_ as REGCLASS, _
		byval r as integer _
	) as integer static

	function = r

end function

'':::::
private sub regDump _
	( _
		byref this_ as REGCLASS _
	)
#if 0
	dim as integer i, cnt

	cnt = 0
	for i = 0 to this_.regs - 1
		if( REG_ISUSED( this_.regctx.freeTB, i ) ) then
			print i;
			cnt += 1
		end If
	next

	if( cnt > 0 ) then print
#endif
end sub

'':::::
private sub regInitClass _
	( _
		byref this_ as REGCLASS, _
		sizeTb() as REG_SIZEMASK _
	) static

	dim as integer i

	regClear( this_ )

	for i = 0 to this_.regs - 1
		this_.regctx.sizeTb(i) = sizeTb(i)
	next

	this_.ensure = @regEnsure
	this_._allocate = @regAllocate
	this_.allocateReg = @regAllocateReg
	this_.free = @regFree
	this_.isFree = @regIsFree
	this_.setOwner = @regSetOwner
	this_.getMaxRegs = @regGetMaxRegs
	this_.getFirst = @regGetFirst
	this_.getNext = @regGetNext
	this_.getVreg = @regGetVreg
	this_.getRealReg = @regGetRealReg
	this_.clear = @regClear
	this_.dump = @regDump

end sub

''::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::
'' stack registers allocator
''::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::

'':::::
private function sregFindReg _
	( _
		byref this_ as REGCLASS, _
		byval vreg as IRVREG ptr _
	) as integer static

	dim as integer r

	function = INVALID

	if( this_.stkctx.fregs = this_.regs ) then
		exit function
	end if

	for r = 0 to this_.regs - 1
		if( this_.stkctx.regTB(r) <> INVALID ) then
			if( this_.vregTB(r) = vreg ) then
				return r
			end If
		end if
	next

end function

'':::::
private sub sregXchg _
	( _
		byref this_ as REGCLASS, _
		byval r1 as integer _
	) Static

	dim as integer i, r2

	irXchgTOS( r1 )

	r2 = INVALID

	for i = 0 to this_.regs - 1
		if( this_.stkctx.regTB(i) = 0 ) then
			r2 = i
			exit for
		end if
	next

	swap this_.stkctx.regTB(r1), this_.stkctx.regTB(r2)

end sub

'':::::
private function sregFindFreeReg _
	( _
		byref this_ as REGCLASS _
	) as integer Static

	dim as integer r

	function = INVALID

	if( this_.stkctx.fregs = 0 ) then
		exit function
	end if

	for r = 0 to this_.regs - 1
		if( this_.stkctx.regTB(r) = INVALID ) then
			return r
		end If
	next

	'' The register table is authoritative when its cached free count disagrees.
	errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
	this_.stkctx.fregs = 0
end function

'':::::
private function sregFindLowestReg _
	( _
		byref this_ as REGCLASS _
	) as integer Static

	dim as integer r, i, lowest
	'' Register stack positions are non-negative; start below every valid one.
	const LOWEST_REGISTER_STACK_POSITION = -32768

	i = INVALID
	lowest = LOWEST_REGISTER_STACK_POSITION

	for r = 0 to this_.regs - 1
		if( this_.stkctx.regTB(r) <> INVALID ) then
			if( this_.stkctx.regTB(r) > lowest ) then
				lowest = this_.stkctx.regTB(r)
				i = r
			end if
		end If
	next

	function = i

end function

'':::::
private function sregFindTOSReg _
	( _
		byref this_ as REGCLASS _
	) as integer Static

	dim as integer r

	for r = 0 to this_.regs - 1
		if( this_.stkctx.regTB(r) = 0 ) then
			return r
		end If
	next

	function = INVALID

end function

private function sregAllocate _
	( _
		byref this_ as REGCLASS, _
		byval vreg as IRVREG ptr, _
		byval vauxparent as IRVREG ptr, _
		byval size as integer _                '' unused
	) as integer

	dim as integer r = any

	r = sregFindFreeReg( this_ )
	if( r = INVALID ) then
		'' No register free, find one to spill
		r = sregFindTOSReg( this_ )

		'' Spill it. This will also sregFree() the register,
		'' so it's marked as free again.
		irStoreVR( this_.vregTB(r), this_.vauxparent(r) )

		assert( sregFindFreeReg( this_ ) = r )
	end If

	'' Mark as used (no longer free)
	this_.stkctx.fregs -= 1
	for i as integer = 0 to this_.regs - 1
		if( this_.stkctx.regTB(i) <> INVALID ) then
			this_.stkctx.regTB(i) += 1
		end If
	next

	this_.vregTB(r) = vreg
	this_.vauxparent(r) = vauxparent
	this_.stkctx.regTB(r)  = 0

	function = r
end function

private function sregAllocateReg _
	( _
		byref this_ as REGCLASS, _
		byval r as integer, _
		byval vreg as IRVREG ptr, _
		byval vauxparent as IRVREG ptr _
	) as integer

	'' assuming r will be always 0 (result, TOS)
	function = sregAllocate( this_, vreg, vauxparent, REG_SIZEMASK_64 )

end function

private function sregEnsure _
	( _
		byref this_ as REGCLASS, _
		byval vreg as IRVREG ptr, _
		byval vauxparent as IRVREG ptr, _
		byval size as integer _                '' unused
	) as integer

	dim as integer r = any

	r = sregFindReg( this_, vreg )
	if( r = INVALID ) then
		r = sregAllocate( this_, vreg, vauxparent, REG_SIZEMASK_64 )
		irLoadVR( r, vreg, vauxparent )
	else
		assert( vreg->reg = r )
		if( this_.stkctx.regTB(r) <> 0 ) then
			sregXchg( this_, r )
		end if
	end if

	function = r
end function

private sub sregFree _
	( _
		byref this_ as REGCLASS, _
		byval r as integer _
	)

	dim as integer i, realreg

	if( this_.stkctx.regTB(r) = INVALID ) then
		exit sub
	end if

	realreg = this_.stkctx.regTB(r)
	this_.stkctx.regTB(r) = INVALID
	this_.vregTB(r) = NULL
	this_.vauxparent(r) = NULL

	for i = 0 to this_.regs - 1
		if( this_.stkctx.regTB(i) <> INVALID ) then
			if( this_.stkctx.regTB(i) > realreg ) then
				this_.stkctx.regTB(i) -= 1
			end if
		end If
	next

	this_.stkctx.fregs += 1

end sub

'':::::
private function sregIsFree _
	( _
		byref this_ as REGCLASS, _
		byval r as integer _
	) as integer static

	function = this_.stkctx.regTB(r) = INVALID

end function

'':::::
private sub sregSetOwner _
	( _
		byref this_ as REGCLASS, _
		byval r as integer, _
		byval vreg as IRVREG ptr, _
		byval vauxparent as IRVREG ptr _
	)

	this_.vregTB(r) = vreg
	this_.vauxparent(r) = vauxparent

end sub

'':::::
private function sregGetRealReg _
	( _
		byref this_ as REGCLASS, _
		byval r as integer _
	) as integer static

	function = this_.stkctx.regTB(r)

end function

'':::::
private function sregGetMaxRegs _
	( _
		byref this_ as REGCLASS _
	) as integer static

	function = this_.regs

end function

'':::::
private function sregGetFirst _
	( _
		byref this_ as REGCLASS _
	) as integer static

	function = sregFindTOSReg( this_ )

end function

'':::::
private function sregGetNext _
	( _
		byref this_ as REGCLASS, _
		byval r as integer _
	) as integer static

	if( (r < 0) or (r >= this_.regs) ) then
		function = INVALID
	else
		function = sregFindTOSReg( this_ )
	end if

end function

'':::::
private function sregGetVreg _
	( _
		byref this_ as REGCLASS, _
		byval r as integer, _
		byref vauxparent as IRVREG ptr _
	) as IRVREG ptr

	function = this_.vregTB(r)
	vauxparent = this_.vauxparent(r)

end function

'':::::
private sub sregDump _
	( _
		byref this_ as REGCLASS _
	)
#if 0
	dim as integer i, cnt

	cnt = 0
	for i = 0 to this_.regs - 1
		if( this_.stkctx.regTB(i) <> INVALID ) then
			print i;
			cnt += 1
		end If
	next

	if( cnt > 0 ) then print
#endif
end sub

'':::::
private sub sregClear _
	( _
		byref this_ as REGCLASS _
	)

	dim as integer r = any

	this_.stkctx.fregs = this_.regs

	for r = 0 to this_.regs - 1
		this_.stkctx.regTB(r) = INVALID
		this_.vregTB(r) = NULL
		this_.vauxparent(r) = NULL
	next

end sub

'':::::
private sub sregInitClass _
	( _
		byref this_ as REGCLASS _
	)

	'' Stacked x86 registers do not select registers by size mask.

	sregClear( this_ )

	this_.ensure = @sregEnsure
	this_._allocate    = @sregAllocate
	this_.allocateReg = @sregAllocateReg
	this_.free = @sregFree
	this_.isFree = @sregIsFree
	this_.setOwner = @sregSetOwner
	this_.getMaxRegs = @sregGetMaxRegs
	this_.getFirst = @sregGetFirst
	this_.getNext = @sregGetNext
	this_.getVreg = @sregGetVreg
	this_.getRealReg = @sregGetRealReg
	this_.clear = @sregClear
	this_.dump = @sregDump

end sub

'' end of backend/x86/reg.bas
