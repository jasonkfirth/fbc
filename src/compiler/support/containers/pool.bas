'' Project: FreeBASIC compiler - compiler storage containers
'' -----------------------------------------
''
'' File: support/containers/pool.bas
''
'' Purpose:
''
''     Allocate variable-sized payloads from reusable size classes.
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

'' memory pools
''
'' chng: may/2006 written [v1ctor]
''

#include once "support/containers/pool.bi"

'' Size classes retain the historical four-byte payload granularity. The
'' underlying list independently aligns its node stride to host pointers.
const MIN_SIZE = 4

'':::::
sub poolInit _
	( _
		byval pool as TPOOL ptr, _
		byval items as integer, _
		byval minlen as integer, _
		byval maxlen as integer _
	)

	if( pool = NULL ) then exit sub
	minlen = xcheckedAlign(minlen, MIN_SIZE)
	maxlen = xcheckedAlign(maxlen, MIN_SIZE)

	'' A zero size class cannot be indexed. Reject it before division.
	if( minlen = 0 ) then
		const INVALID_SIZE = 5  '' Illegal function call
		error( INVALID_SIZE )
	end if
	pool->chunks = xcheckedAdd(maxlen, minlen-1) \ minlen
	pool->chunksize = minlen

	pool->chunktb = xallocate( xcheckedMultiply(len(TLIST), pool->chunks) )

	'' Free nodes reuse the payload for their links. A live item needs
	'' its size-class index in addition to the requested client bytes.
	dim as integer len_ = xcheckedAdd( minlen, sizeof( TPOOLITEM ) )
	for i as integer = 0 to pool->chunks-1
		listInit( @pool->chunktb[i], items, len_, LIST_FLAGS_LINKFREENODES )
		if( i < pool->chunks-1 ) then
			len_ = xcheckedAdd(len_, pool->chunksize)
		end if
	next

end sub

sub poolEnd(byval pool as TPOOL ptr)
	if( (pool = NULL) orelse (pool->chunktb = NULL) ) then exit sub
	for i as integer = 0 to pool->chunks-1
		listEnd( @pool->chunktb[i] )
	next
	deallocate( pool->chunktb )
	pool->chunktb = NULL
	pool->chunks = 0
	pool->chunksize = 0
end sub

'':::::
function poolNewItem _
	( _
		byval pool as TPOOL ptr, _
		byval len_ as integer _
	) as any ptr

	dim as TPOOLITEM ptr item
	dim as integer idx

	if( (pool = NULL) orelse (pool->chunksize <= 0) orelse (len_ <= 0) ) then
		return NULL
	end if

	idx = (len_ - 1) \ pool->chunksize

	if( idx >= pool->chunks ) then
		item = xallocate( xcheckedAdd(len_, len(TPOOLITEM)) )
	else
		item = listNewNode( @pool->chunktb[idx] )
	end if

	item->idx = idx

	return item + 1

end function

'':::::
sub poolDelItem _
	( _
		byval pool as TPOOL ptr, _
		byval node as any ptr _
	)

	if( (node = NULL) orelse (pool = NULL) ) then
		exit sub
	end if

	'' The size-class index immediately precedes the payload.
	dim byref item as TPOOLITEM = cast( TPOOLITEM ptr, node )[-1]
	if( item.idx >= pool->chunks ) then
		deallocate( @item )
	else
		assert( item.idx >= 0 )
		if( item.idx >= 0 ) then listDelNode( @pool->chunktb[item.idx], @item )
	end if

end sub

'' end of support/containers/pool.bas
