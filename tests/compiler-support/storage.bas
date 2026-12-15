'' Project: FreeBASIC compiler support regression tests
'' -----------------------------------------
''
'' File: storage.bas
''
'' Purpose:
''
''     Exercise compiler storage directly, including small initial pools.
''
'' Responsibilities:
''
''     - check alignment, growth, traversal, clearing, and buffer lengths
''     - provide isolated invalid-size cases for the regression runner
''
'' This file intentionally does NOT contain:
''
''     - parser or backend mocks
''

#include once "support/common.bi"
#include once "support/containers/list.bi"
#include once "support/containers/hash.bi"
#include once "support/containers/flist.bi"
#include once "support/containers/stack.bi"
#include once "support/containers/pool.bi"
#include once "support/strings/dstr.bi"

'' Each invalid case must stop before allocating or returning a wrapped size.
select case command(1)
case "add-overflow": print xcheckedAdd(XALLOC_MAX_SIZE, 1): end 0
case "multiply-overflow": print xcheckedMultiply(XALLOC_MAX_SIZE, 2): end 0
case "align-overflow": print xcheckedAlign(XALLOC_MAX_SIZE, 16): end 0
case "negative-size": print xcheckedMultiply(-1, 1): end 0
case "zero-allocation": print xallocate(0): end 0
case "invalid-alignment": print xcheckedAlign(1, 3): end 0
case "negative-buffer"
	dim as DZSTRING text
	DZstrAllocate(text, -1)
	end 0
end select

assert(xcheckedAdd(7, 9) = 16)
assert(xcheckedMultiply(7, 9) = 63)
assert(xcheckedMultiply(0, XALLOC_MAX_SIZE) = 0)
assert(xcheckedAlign(17, 16) = 32)
assert(xgrowthCount(1, 4) = 1)
assert(xgrowthCount(16, 4) = 4)

'' Odd payload sizes expose a stride that would misalign later nodes.
for initial as integer = 1 to 3
	dim as TLIST nodes
	dim as ubyte ptr payloads(0 to 31)
	listInit(@nodes, initial, 3)
	for i as integer = 0 to 31
		payloads(i) = listNewNode(@nodes)
		assert((cuint(payloads(i)) mod len(any ptr)) = 0)
		assert(payloads(i)[0] = 0)
		payloads(i)[0] = i + 1
	next
	dim as integer count = 0
	dim as ubyte ptr node = listGetHead(@nodes)
	while node <> NULL
		assert(node[0] = count + 1)
		node = listGetNext(node)
		count += 1
	wend
	assert(count = 32)
	listDelNode(@nodes, payloads(15))
	node = listNewNode(@nodes)
	assert(node = payloads(15))
	assert(node[0] = 0)
	listEnd(@nodes)
	assert(listGetHead(@nodes) = NULL)
next

'' Growing a partly used list must keep its remaining free nodes.
scope
	dim as TLIST nodes
	listInit(@nodes, 2, sizeof(integer))
	var firstNode = listNewNode(@nodes)
	listAllocTB(@nodes, 1)
	var secondNode = listNewNode(@nodes)
	var thirdNode = listNewNode(@nodes)
	assert(nodes.nodes = 3)
	assert(listGetHead(@nodes) = firstNode)
	assert(listGetTail(@nodes) = thirdNode)
	assert(listGetPrev(thirdNode) = secondNode)
	assert(listGetNext(firstNode) = secondNode)
	listEnd(@nodes)
end scope

'' Unlinked payloads share their first bytes with the free-list links.
'' Repeated use must clear the payload without losing the rest of the pool.
scope
	dim as TLIST rawNodes
	const payloadSize = 3 * sizeof(any ptr)
	listInit(@rawNodes, 2, payloadSize, LIST_FLAGS_LINKFREENODES or LIST_FLAGS_CLEARNODES)
	dim as ubyte ptr firstNode = listNewNode(@rawNodes)
	for i as integer = 0 to payloadSize - 1
		assert(firstNode[i] = 0)
		firstNode[i] = &hff
	next
	listDelNode(@rawNodes, firstNode)
	dim as ubyte ptr reused = listNewNode(@rawNodes)
	assert(reused = firstNode)
	for i as integer = 0 to payloadSize - 1
		assert(reused[i] = 0)
	next
	var other = listNewNode(@rawNodes)
	assert(other <> reused)
	assert(rawNodes.nodes = 2)
	listEnd(@rawNodes)
end scope

'' A single bucket forces collisions. Multiple tables share one item
'' pool, but ending one must leave the other table's keys intact.
scope
	dim as TSTRSET names, copied
	strsetInit(@names, 1)
	strsetInit(@copied, 1)
	strsetAdd(@names, "first", 1)
	strsetAdd(@names, "middle", 2)
	strsetAdd(@names, "last", 3)
	strsetAdd(@names, "middle", 4)
	strsetCopy(@copied, @names)
	dim as TSTRSETITEM ptr entry = hashLookup(@names.hash, "middle")
	assert(entry <> NULL)
	assert(entry->userdata = 2)
	strsetDel(@names, entry->s)
	assert(hashLookup(@names.hash, "middle") = NULL)
	assert(listGetNext(listGetHead(@names.list)) = listGetTail(@names.list))
	strsetDel(@names, "first")
	strsetDel(@names, "last")
	assert(listGetHead(@names.list) = NULL)
	strsetAdd(@names, "other", 5)
	strsetEnd(@names)
	entry = hashLookup(@copied.hash, "middle")
	assert(entry <> NULL)
	assert(entry->userdata = 2)
	strsetEnd(@copied)
end scope

dim as TFLIST arena
flistInit(@arena, 1, 3)
assert(flistGetHead(@arena) = NULL)
assert(arena.list.nodelen = xcheckedAlign(3 + sizeof(TFLISTITEM), sizeof(any ptr)))
dim as ubyte ptr firstitem = flistNewItem(@arena)
firstitem[0] = 1
for i as integer = 2 to 32
	dim as ubyte ptr item = flistNewItem(@arena)
	assert((cuint(item) mod len(any ptr)) = 0)
	item[0] = i
next
dim as ubyte ptr item = flistGetHead(@arena)
for i as integer = 1 to 32
	assert(item <> NULL)
	assert(item[0] = i)
	item = flistGetNext(item)
next
assert(item = NULL)
var oldCapacity = arena.totitems
flistReset(@arena)
assert(flistGetHead(@arena) = NULL)
item = flistNewItem(@arena)
assert(item = firstitem)
assert(flistGetNext(item) = NULL)
for i as integer = 2 to 32
	item = flistNewItem(@arena)
	assert(item <> NULL)
next
assert(arena.totitems = oldCapacity)
flistEnd(@arena)
assert(flistGetHead(@arena) = NULL)

for initial as integer = 0 to 3
	dim as TSTACK frames
	stackNew(@frames, initial, 3)
	for i as integer = 1 to 32
		dim as ubyte ptr frame = stackPush(@frames)
		assert((cuint(frame) mod len(any ptr)) = 0)
		assert(frame[0] = 0)
		frame[0] = i
	next
	for i as integer = 32 to 1 step -1
		dim as ubyte ptr frame = stackGetTOS(@frames)
		assert(frame[0] = i)
		stackPop(@frames)
	next
	assert(stackGetTOS(@frames) = NULL)
	dim as ubyte ptr reused = stackPush(@frames)
	assert(reused[0] = 0)
	stackPop(@frames)
	stackFree(@frames)
	assert(stackGetTOS(@frames) = NULL)
next

dim as TPOOL classes
poolInit(@classes, 3, 4, 16)
for bytes as integer = 1 to 32
	'' Fill adjacent live items all the way to the end of each size class,
	'' then free in reverse order. A short stride corrupts the next index.
	dim as ubyte ptr items(0 to 2)
	for i as integer = 0 to ubound(items)
		items(i) = poolNewItem(@classes, bytes)
		assert(items(i) <> NULL)
		for j as integer = 0 to bytes - 1
			items(i)[j] = i + j
		next
	next
	for i as integer = ubound(items) to 0 step -1
		for j as integer = 0 to bytes - 1
			assert(items(i)[j] = i + j)
		next
		poolDelItem(@classes, items(i))
	next
next
poolEnd(@classes)

dim as DZSTRING text
DZstrAssign(text, "a")
for i as integer = 1 to 100
	DZstrConcatAssignC(text, asc("b"))
next
assert(text.len = 101)
assert(*text.data = "a" + string(100, "b"))
DZstrAssign(text, "short")
assert(text.len = 5)
assert(*text.data = "short")
DZstrAllocate(text, 0)
assert(text.data = NULL)

dim as DWSTRING wide
DWstrAssignC(wide, asc("a"))
assert(wide.len = 1)
assert(*wide.data = wstr("a"))
DWstrConcatAssignC(wide, asc("b"))
assert(wide.len = 2)
assert(*wide.data = wstr("ab"))
DWstrAssign(wide, wstr("a"))
for i as integer = 1 to 100
	DWstrConcatAssignC(wide, asc("b"))
next
assert(wide.len = 101)
assert(*wide.data = wstr("a" + string(100, "b")))
'' Repeated appends should reuse spare capacity, including after reset.
dim as integer growths = 0
for i as integer = 1 to 4096
	var previousSize = wide.size
	DWstrConcatAssignC(wide, asc("x"))
	if wide.size <> previousSize then growths += 1
	assert(wide.len <= wide.size)
next
assert(growths < 64)
assert(wide.len = 4197)
assert(len(*wide.data) = wide.len)
var savedBuffer = wide.data
var savedSize = wide.size
DWstrReset(wide)
DWstrConcatAssignC(wide, asc("z"))
assert(wide.data = savedBuffer)
assert(wide.size = savedSize)
assert(*wide.data = wstr("z"))
DWstrAllocate(wide, 0)
assert(wide.data = NULL)

print "compiler storage passed"

'' end of storage.bas
