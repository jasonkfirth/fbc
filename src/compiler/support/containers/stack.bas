'' Project: FreeBASIC compiler - compiler storage containers
'' -----------------------------------------
''
'' File: support/containers/stack.bas
''
'' Purpose:
''
''     Provide block-allocated LIFO payloads for nested compiler operations.
''
'' Responsibilities:
''
''     - manage container-owned storage and its reuse policy
''     - expose stable traversal and allocation contracts to callers
''
'' This file intentionally does NOT contain:
''
''     - ownership of pointers stored inside caller payloads
''

'' generic stack
''
'' chng: jan/2005 written [v1ctor]
''

#include once "support/containers/stack.bi"

declare function hAllocTB _
	( _
		byref stk as TSTACK, _
		byval nodes as integer _
	) as integer

'':::::
function stackNew _
	( _
		byval stk as TSTACK ptr, _
		byval nodes as integer, _
		byval nodelen as integer, _
		byval doclear as integer _
	) as integer

	if( stk = NULL ) then return FALSE

	'' fill ctrl struct
	stk->tbhead     = NULL
	stk->tbtail     = NULL
	stk->nodes      = 0
	'' Consecutive payloads must preserve pointer alignment on hosts that
	'' reject misaligned loads. Use the same stride policy as pooled lists.
	stk->nodelen    = xcheckedAdd(xcheckedAlign(nodelen, len(any ptr)), len(TSTACKNODE))
	stk->tos        = NULL
	stk->clear      = doclear

	'' allocate the initial pool
	return hAllocTB( *stk, nodes )

end function

'':::::
function stackFree _
	( _
		byval stk as TSTACK ptr _
	) as integer

	if( stk = NULL ) then return FALSE
	dim as TSTACKTB ptr tb, nxt

	'' for each pool, free the mem block and the pool ctrl struct
	tb = stk->tbhead
	do while( tb <> NULL )
		nxt = tb->next
		deallocate( tb->nodetb )
		deallocate( tb )
		tb = nxt
	loop

	stk->tbhead     = NULL
	stk->tbtail     = NULL
	stk->nodes      = 0
	stk->tos        = NULL

	return TRUE

end function

'':::::
private function hAllocTB _
	( _
		byref stk as TSTACK, _
		byval nodes as integer _
	) as integer

	if( nodes <= 0 ) then return FALSE
	var total = xcheckedAdd( stk.nodes, nodes )
	var bytes = xcheckedMultiply( nodes, stk.nodelen )
	dim as TSTACKNODE ptr nodetb
	if( stk.clear ) then
		nodetb = xcallocate( bytes )
	else
		nodetb = xallocate( bytes )
	end if

	dim as TSTACKTB ptr tb = xallocate( sizeof( TSTACKTB ) )
	tb->next = NULL
	tb->nodetb = nodetb
	tb->nodes = nodes
	if( stk.tbtail <> NULL ) then
		stk.tbtail->next = tb
	else
		stk.tbhead = tb
	end if
	stk.tbtail = tb
	stk.nodes = total

	'' Growth happens only at the top. Link the first new frame to the
	'' previous top so a pop across a block boundary can reuse both blocks.
	var previous = stk.tos
	for i as integer = 0 to nodes - 1
		dim byref node as TSTACKNODE = *cast( TSTACKNODE ptr, cast( ubyte ptr, nodetb ) + i * stk.nodelen )
		node.prev = previous
		if( previous <> NULL ) then previous->next = @node
		previous = @node
	next
	previous->next = NULL
	return TRUE
end function

'':::::
function stackPush( byval stk as TSTACK ptr ) as any ptr
	if( stk = NULL ) then return NULL
	if( stk->tos = NULL ) then
		'' A zero initial count defers the first allocation until push.
		if( stk->tbhead = NULL ) then
			if( hAllocTB( *stk, 1 ) = FALSE ) then return NULL
		end if
		stk->tos = stk->tbhead->nodetb
	else
		if( stk->tos->next = NULL ) then
			const GROWTH_DIVISOR = 4  '' Add a quarter of current capacity.
			if( hAllocTB( *stk, xgrowthCount( stk->nodes, GROWTH_DIVISOR ) ) = FALSE ) then return NULL
		end if
		stk->tos = stk->tos->next
	end if
	return stk->tos + 1
end function

sub stackPop( byval stk as TSTACK ptr )
	if( stk = NULL ) then exit sub
	var top = stk->tos
	assert( top <> NULL )
	if( top = NULL ) then exit sub

	'' Clear descriptors before a popped frame returns to the free chain.
	if( stk->clear ) then
		clear( byval top + 1, 0, cuint( stk->nodelen - sizeof( TSTACKNODE ) ) )
	end if
	stk->tos = top->prev
end sub

function stackGetTOS( byval stk as TSTACK ptr ) as any ptr
	if( (stk = NULL) orelse (stk->tos = NULL) ) then return NULL
	return stk->tos + 1
end function

'' end of support/containers/stack.bas
