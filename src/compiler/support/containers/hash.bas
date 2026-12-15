'' Project: FreeBASIC compiler - compiler storage containers
'' -----------------------------------------
''
'' File: support/containers/hash.bas
''
'' Purpose:
''
''     Provide string-keyed lookup and ordered string sets with shared item
''     storage.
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

'' generic hash tables
''
'' Ownership: Hash tables own their internal items.  The shared item pool is
'' reference-counted and is released when its final table is destroyed.
''
'' chng: sep/2004 written [v1ctor]
''       jan/2005 updated to use real linked-lists [v1ctor]

#include once "core/fb.bi"
#include once "support/containers/hash.bi"
#include once "support/hlp.bi"

type HASHITEMPOOL
	as integer refcount
	as TLIST list
end type


'' Module state: the shared item pool is reference-counted by hash instances.
dim shared as HASHITEMPOOL itempool


private sub lazyInit()
	itempool.refcount += 1
	if (itempool.refcount > 1) then
		exit sub
	end if

	const INITIAL_ITEMS = 8096

	'' HASHITEM already links each live entry to its bucket. The pool
	'' needs links only while the slot is free.
	listInit(@itempool.list, INITIAL_ITEMS, sizeof(HASHITEM), LIST_FLAGS_LINKFREENODES)
end sub

private sub lazyEnd()
	itempool.refcount -= 1
	if (itempool.refcount > 0) then
		exit sub
	end if

	listEnd(@itempool.list)
end sub

sub hashInit _
	( _
		byval hash as THASH ptr, _
		byval nodes as integer, _
		byval delstr as integer _
	)

	if( hash = NULL ) then exit sub
	lazyInit()

	'' allocate a fixed list of internal linked-lists
	hash->list = xcallocate( xcheckedMultiply(nodes, len(HASHLIST)) )
	hash->nodes = nodes
	hash->delstr = delstr

end sub

sub hashEnd(byval hash as THASH ptr)

	if( (hash = NULL) orelse (hash->list = NULL) ) then exit sub

	'' No bucket survives destruction. Return slots directly to the
	'' shared pool and avoid relinking a chain about to be discarded.
	'' The final owner frees the blocks wholesale.
	var recycle = (itempool.refcount > 1)
	if( recycle orelse hash->delstr ) then
		for i as integer = 0 to hash->nodes - 1
			var item = hash->list[i].head
			while( item <> NULL )
				var nxt = item->next
				if( hash->delstr ) then deallocate( item->name )
				if( recycle ) then listDelNode( @itempool.list, item )
				item = nxt
			wend
		next
	end if

	deallocate( hash->list )
	hash->list = NULL
	hash->nodes = 0
	lazyEnd()
end sub

function hashHash(byval s as const zstring ptr) as uinteger
	'' This is the traditional multiply-by-31 string hash, written as a shift.
	const HASH_MULTIPLIER_SHIFT = 5
	dim as uinteger index = 0
	if( s = NULL ) then return 0
	dim as integer i = 0
	while( s[i] <> 0 )
		index = s[i] + (index shl HASH_MULTIPLIER_SHIFT) - index
		i += 1
	wend
	return index
end function

''::::::
function hashLookupEx _
	( _
		byval hash as THASH ptr, _
		byval symbol as const zstring ptr, _
		byval index as uinteger _
	) as any ptr

	if( (hash = NULL) orelse (hash->list = NULL) orelse (symbol = NULL) ) then return NULL
	'' An initialized table has a positive bucket count. Reduce the full
	'' unsigned hash before converting it to the signed array subscript.
	var bucket = cint( index mod cuint( hash->nodes ) )
	var item = hash->list[bucket].head
	while( item <> NULL )
		if( *item->name = *symbol ) then return item->data
		item = item->next
	wend
	return NULL
end function

''::::::
function hashLookup _
	( _
		byval hash as THASH ptr, _
		byval symbol as const zstring ptr _
	) as any ptr

	return hashLookupEx( hash, symbol, hashHash( symbol ) )

end function

''::::::
function hashAdd _
	( _
		byval hash as THASH ptr, _
		byval symbol as const zstring ptr, _
		byval userdata as any ptr, _
		byval index as uinteger _
	) as HASHITEM ptr

	if( (hash = NULL) orelse (hash->list = NULL) orelse (symbol = NULL) ) then return NULL
	if( index = cuint( INVALID ) ) then index = hashHash( symbol )

	dim byref bucket as HASHLIST = hash->list[cint( index mod cuint( hash->nodes ) )]
	dim as HASHITEM ptr item = listNewNode( @itempool.list )
	if( item = NULL ) then return NULL
	item->name = symbol
	item->data = userdata
	item->prev = bucket.tail
	item->next = NULL
	if( bucket.tail <> NULL ) then
		bucket.tail->next = item
	else
		bucket.head = item
	end if
	bucket.tail = item
	return item
end function

''::::::
sub hashDel _
	( _
		byval hash as THASH ptr, _
		byval item as HASHITEM ptr, _
		byval index as uinteger _
	)

	if( (hash = NULL) orelse (hash->list = NULL) orelse (item = NULL) ) then exit sub

	dim byref bucket as HASHLIST = hash->list[cint( index mod cuint( hash->nodes ) )]
	if( item->prev <> NULL ) then
		item->prev->next = item->next
	else
		bucket.head = item->next
	end if
	if( item->next <> NULL ) then
		item->next->prev = item->prev
	else
		bucket.tail = item->prev
	end if
	if( hash->delstr ) then deallocate( item->name )
	listDelNode( @itempool.list, item )
end sub

sub strsetAdd _
	( _
		byval set as TSTRSET ptr, _
		byref s as const string, _
		byval userdata as integer _
	)

	if( (set = NULL) orelse (len( s ) = 0) ) then exit sub
	var index = hashHash( strptr( s ) )
	if( hashLookupEx( @set->hash, strptr( s ), index ) <> NULL ) then exit sub

	'' Copy the key before publishing its address. If the string cannot be
	'' copied, leave neither a hash entry nor an unindexed list element.
	dim as TSTRSETITEM ptr item = listNewNode( @set->list )
	if( item = NULL ) then exit sub
	item->s = s
	if( len( item->s ) <> 0 ) then
		item->userdata = userdata
		item->hashitem = hashAdd( @set->hash, strptr( item->s ), item, index )
		if( item->hashitem <> NULL ) then exit sub
		item->s = ""
	end if
	listDelNode( @set->list, item )
end sub

sub strsetDel(byval set as TSTRSET ptr, byref s as const string)
	if( (set = NULL) orelse (len( s ) = 0) ) then exit sub
	var index = hashHash( strptr( s ) )
	dim as TSTRSETITEM ptr item = hashLookupEx( @set->hash, strptr( s ), index )
	if( item = NULL ) then exit sub

	'' The bucket points directly to the list entry. Remove it before
	'' releasing the string since the hash borrows the key's storage.
	hashDel( @set->hash, item->hashitem, index )
	item->s = ""
	listDelNode( @set->list, item )
end sub

sub strsetCopy(byval target as TSTRSET ptr, byval source as TSTRSET ptr)
	if( (source = NULL) orelse (target = NULL) orelse (source = target) ) then exit sub
	dim as TSTRSETITEM ptr i = listGetHead(@source->list)
	while (i)
		strsetAdd(target, i->s, i->userdata)
		i = listGetNext(i)
	wend
end sub

sub strsetInit(byval set as TSTRSET ptr, byval nodes as integer)
	if( set = NULL ) then exit sub
	listInit(@set->list, nodes, sizeof(TSTRSETITEM))
	hashInit(@set->hash, nodes)
end sub

sub strsetEnd(byval set as TSTRSET ptr)
	if( set = NULL ) then exit sub
	hashEnd(@set->hash)
	dim as TSTRSETITEM ptr i = listGetHead(@set->list)
	while (i)
		i->s = ""
		i = listGetNext(i)
	wend
	listEnd(@set->list)
end sub

'' end of support/containers/hash.bas
