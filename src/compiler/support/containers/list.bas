'' Project: FreeBASIC compiler - compiler storage containers
'' -----------------------------------------
''
'' File: support/containers/list.bas
''
'' Purpose:
''
''     Provide reusable pooled doubly linked nodes.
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

'' FreeBASIC compiler memory lists
'' --------------------------------
''
'' File: src/compiler/support/containers/list.bas
''
'' Purpose:
''
''     Provide pooled list storage and checked allocation helpers used by the
''     compiler's internal tables.
''
'' Responsibilities:
''
''     - allocate and release list-owned node blocks
''     - maintain free-node and used-node links
''     - return naturally aligned caller payloads
''     - stop compilation immediately when an allocation fails
''
'' This file intentionally does NOT contain:
''
''     - ownership policy for pointers stored inside caller payloads
''     - compiler subsystem-specific node layouts
''     - general-purpose container templates
''
'' Ownership:
''
''     Lists own their node storage, but not caller payloads. The
''     LIST_FLAGS_CLEARNODES option clears payload storage before reuse.
''
'' chng: jan/2005 written [v1ctor]
''

#include once "support/containers/list.bi"

'' Callers require a usable pool or a fatal error, just as for xallocate().
const INVALID_LIST_ARGUMENT = 5  '' Illegal function call

'' Linked lists keep a private header immediately before the payload.
'' Raw pools reuse those same bytes for client data while a node is live.
private function hListPayload( byval node as TLISTNODE ptr ) as any ptr
	if( node = NULL ) then return NULL
	return node + 1
end function

sub listInit _
	( _
		byval list as TLIST ptr, _
		byval nodes as integer, _
		byval nodelen as integer, _
		byval flags as LIST_FLAGS _
	)
	if( list = NULL ) then error( INVALID_LIST_ARGUMENT )
	const nodealignment = len( any ptr )

	assert( nodelen >= 0 )
	#assert (nodealignment and (nodealignment - 1)) = 0

	'' fill ctrl struct
	list->tbhead = NULL
	list->tbtail = NULL
	list->nodes = 0

	'' Every block contains adjacent nodes. malloc aligns the first node, but
	'' the stride must also preserve natural pointer alignment. MIPS64 traps on
	'' the misaligned loads that x86_64 historically tolerated here.
	nodelen = xcheckedAlign(nodelen, nodealignment)
	'' A live linked node needs its own header. A raw pool uses the same
	'' bytes for the free link and the client payload at different times.
	'' FLIST owns its own link and uses only the block allocator.
	if( (flags and LIST_FLAGS_LINKUSEDNODES) <> 0 ) then
		nodelen = xcheckedAdd( nodelen, sizeof( TLISTNODE ) )
	elseif( (flags and LIST_FLAGS_LINKFREENODES) <> 0 ) then
		if( nodelen < sizeof( TLISTNODE ) ) then nodelen = sizeof( TLISTNODE )
	end if
	list->nodelen = nodelen
	list->head = NULL
	list->tail = NULL
	list->fhead = NULL
	list->flags = flags

	'' allocate the initial pool
	listAllocTB( list, nodes )

end sub

sub listEnd(byval list as TLIST ptr)
	if( list = NULL ) then exit sub
	dim as TLISTTB ptr tb = any, nxt = any

	'' for each pool, free the mem block and the pool ctrl struct
	tb = list->tbhead
	do while( tb <> NULL )
		nxt = tb->next
		deallocate( tb->nodetb )
		deallocate( tb )
		tb = nxt
	loop

	list->tbhead = NULL
	list->tbtail = NULL
	list->nodes = 0
	list->fhead = NULL
	list->head = NULL
	list->tail = NULL
end sub

sub listAllocTB _
	( _
		byval list as TLIST ptr, _
		byval nodes as integer _
	)

	if( list = NULL ) then error( INVALID_LIST_ARGUMENT )
	assert( nodes >= 1 )

	var total = xcheckedAdd( list->nodes, nodes )
	var bytes = xcheckedMultiply( nodes, list->nodelen )
	dim as TLISTNODE ptr nodetb
	if( (list->flags and LIST_FLAGS_CLEARNODES) <> 0 ) then
		nodetb = xcallocate( bytes )
	else
		nodetb = xallocate( bytes )
	end if

	dim as TLISTTB ptr tb = xallocate( sizeof( TLISTTB ) )
	tb->next = NULL
	tb->nodetb = nodetb
	tb->nodes = nodes
	if( list->tbtail <> NULL ) then
		list->tbtail->next = tb
	else
		list->tbhead = tb
	end if
	list->tbtail = tb
	list->nodes = total

	'' Link from the end of the new block to preserve allocation order.
	'' listAllocTB may also be called before the previous block is empty.
	'' Only the used list is doubly linked.
	if( (list->flags and LIST_FLAGS_LINKFREENODES) <> 0 ) then
		var nextFree = list->fhead
		for i as integer = nodes - 1 to 0 step -1
			dim as TLISTNODE ptr node = cast( TLISTNODE ptr, cast( ubyte ptr, nodetb ) + i * list->nodelen )
			node->next = nextFree
			nextFree = node
		next
	end if
	list->fhead = nodetb
end sub

'':::::
function listNewNode _
	( _
		byval list as TLIST ptr _
	) as any ptr

	if( list = NULL ) then error( INVALID_LIST_ARGUMENT )
	if( (list->flags and LIST_FLAGS_LINKFREENODES) = 0 ) then error( INVALID_LIST_ARGUMENT )
	const GROWTH_DIVISOR = 4  '' Add a quarter of the current capacity.
	if( list->fhead = NULL ) then
		listAllocTB( list, xgrowthCount( list->nodes, GROWTH_DIVISOR ) )
	end if

	var node = list->fhead
	if( node = NULL ) then error( INVALID_LIST_ARGUMENT )
	list->fhead = node->next

	if( (list->flags and LIST_FLAGS_LINKUSEDNODES) = 0 ) then
		'' The next pointer overlaps the payload. Read it before clearing.
		if( (list->flags and LIST_FLAGS_CLEARNODES) <> 0 ) then
			clear( byval node, 0, cuint( list->nodelen ) )
		end if
		return node
	end if

	dim as TLISTNODE ptr tail = list->tail
	if( tail <> NULL ) then
		tail->next = node
	else
		list->head = node
	end if
	node->prev = tail
	node->next = NULL
	list->tail = node
	return hListPayload( node )
end function

'':::::
sub listDelNode _
	( _
		byval list as TLIST ptr, _
		byval node_ as any ptr _
	)

	dim as TLISTNODE ptr node = any, prv = any, nxt = any

	if( (list = NULL) orelse (node_ = NULL) ) then
		exit sub
	end if

	if( (list->flags and LIST_FLAGS_LINKUSEDNODES) <> 0 ) then
		node = cast( TLISTNODE ptr, node_ ) - 1

		'' remove from used list
		prv = node->prev
		nxt = node->next
		if( prv <> NULL ) then
			prv->next = nxt
		else
			list->head = nxt
		end If

		if( nxt <> NULL ) then
			nxt->prev = prv
		else
			list->tail = prv
		end If

		'' Linked payloads never overlap the free-list links.
		if( (list->flags and LIST_FLAGS_CLEARNODES) <> 0 ) then
			clear( byval node_, 0, cuint( list->nodelen - sizeof( TLISTNODE ) ) )
		end if
	else
		node = cast( TLISTNODE ptr, node_ )
	end if

	node->next = list->fhead
	list->fhead = node
end sub

'':::::
function listGetHead _
	( _
		byval list as TLIST ptr _
	) as any ptr

	if( list = NULL ) then return NULL
	assert( (list->flags and LIST_FLAGS_LINKUSEDNODES) <> 0 )
	return hListPayload( list->head )
end function

'':::::
function listGetTail _
	( _
		byval list as TLIST ptr _
	) as any ptr

	if( list = NULL ) then return NULL
	assert( (list->flags and LIST_FLAGS_LINKUSEDNODES) <> 0 )
	return hListPayload( list->tail )
end function

'':::::
function listGetPrev _
	( _
		byval node as any ptr _
	) as any ptr

	if( node = NULL ) then return NULL
	dim byref header as TLISTNODE = cast( TLISTNODE ptr, node )[-1]
	return hListPayload( header.prev )
end function

'':::::
function listGetNext _
	( _
		byval node as any ptr _
	) as any ptr

	if( node = NULL ) then return NULL
	dim byref header as TLISTNODE = cast( TLISTNODE ptr, node )[-1]
	return hListPayload( header.next )
end function

sub strlistAppend(byval list as TLIST ptr, byref s as string)
	dim as string ptr p = listNewNode(list)
	if( p = NULL ) then error( INVALID_LIST_ARGUMENT )
	*p = s
end sub

sub strlistInit(byval list as TLIST ptr, byval nodes as integer)
	listInit(list, nodes, sizeof(string))
end sub

'' end of support/containers/list.bas
