'' Project: FreeBASIC compiler - compiler storage containers
'' -----------------------------------------
''
'' File: support/containers/flist.bas
''
'' Purpose:
''
''     Provide append-only arena items that can be reset and reused together.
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

'' one-way list, w/o deallocations
''
'' chng: apr/2005 written [v1ctor]
''


#include once "support/containers/flist.bi"

'' A block remains allocated across resets. Only items appended since
'' the last reset belong to the current chain.
private sub hStartBlock( byref arena as TFLIST, byref block as TLISTTB )
	arena.listtb = @block
	arena.itemtb = block.nodetb
	arena.items = block.nodes
	arena.index = 0
end sub

sub flistInit _
	( _
		byval flist as TFLIST ptr, _
		byval items as integer, _
		byval itemlen as integer _
	)

	if( flist = NULL ) then exit sub
	listInit( @flist->list, items, xcheckedAdd( itemlen, sizeof( TFLISTITEM ) ), LIST_FLAGS_NONE )
	flist->totitems = items
	flistReset( flist )
end sub

sub flistEnd( byval flist as TFLIST ptr )
	if( flist = NULL ) then exit sub
	listEnd( @flist->list )
	flist->listtb = NULL
	flist->itemtb = NULL
	flist->totitems = 0
	flist->items = 0
	flist->index = 0
	flist->lastitem = NULL
end sub

function flistNewItem( byval flist as TFLIST ptr ) as any ptr
	if( (flist = NULL) orelse (flist->listtb = NULL) ) then return NULL
	dim byref arena as TFLIST = *flist
	if( arena.items = 0 ) then
		'' Reuse the next block after a reset. Grow only at the end of
		'' the chain, by half the capacity already owned by the arena.
		var block = arena.listtb->next
		if( block = NULL ) then
			const GROWTH_DIVISOR = 2
			listAllocTB( @arena.list, xgrowthCount( arena.totitems, GROWTH_DIVISOR ) )
			arena.totitems = arena.list.nodes
			block = arena.list.tbtail
		end if
		hStartBlock( arena, *block )
	end if

	dim byref item as TFLISTITEM = *cast( TFLISTITEM ptr, _
		cast( ubyte ptr, arena.itemtb ) + arena.index * arena.list.nodelen )
	arena.index += 1
	arena.items -= 1
	if( arena.lastitem <> NULL ) then
		arena.lastitem->next = @item
	end if
	arena.lastitem = @item
	item.next = NULL
	return @item + 1
end function

sub flistReset( byval flist as TFLIST ptr )
	if( (flist = NULL) orelse (flist->list.tbhead = NULL) ) then exit sub
	hStartBlock( *flist, *flist->list.tbhead )
	flist->lastitem = NULL
end sub

function flistGetHead( byval flist as TFLIST ptr ) as any ptr
	if( (flist = NULL) orelse (flist->lastitem = NULL) ) then return NULL
	dim as TFLISTITEM ptr item = flist->list.tbhead->nodetb
	if( item = NULL ) then return NULL
	return item + 1
end function

function flistGetNext( byval node as any ptr ) as any ptr
	if( node = NULL ) then return NULL
	dim byref item as TFLISTITEM = cast( TFLISTITEM ptr, node )[-1]
	if( item.next = NULL ) then return NULL
	return item.next + 1
end function

'' end of support/containers/flist.bas
