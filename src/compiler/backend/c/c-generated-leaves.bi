/'
	Project: FreeBASIC C backend
	File: backend/c/c-generated-leaves.bi
	Private implementation include for ir-hlc.bas.
	Purpose: Omit unreachable private bodies and unused external declarations.
	Responsibilities: Own per-output C-name records, observe actual references,
	trace private and adapter dependencies, retain roots, and compact checked spans.
	This file intentionally does NOT contain: BASIC access flag, ABI or source diagnostic changes.
'/

type CPROCLEAFEDGE as CPROCLEAFEDGE_
type CPROCLEAFSPAN as CPROCLEAFSPAN_

type CPROCLEAF
	name as zstring ptr
	referenced as integer
	abi_referenced as integer
	'' Native roots exclude bodies retained only for source debugging.
	native_referenced as integer
	native_abi_referenced as integer
	asm_candidate as integer
	native_asm_referenced as integer
	debug_attribute_first as uinteger
	debug_attribute_last as uinteger
	separate_abi as integer
	must_keep as integer
	body_span as CPROCLEAFSPAN ptr
	dependencies as CPROCLEAFEDGE ptr
	work_next as CPROCLEAF ptr
end type

type CPROCLEAFEDGE_
	target as CPROCLEAF ptr
	needs_abi as integer
	asm_reference as integer
	next_edge as CPROCLEAFEDGE ptr
end type

type CPROCLEAFSPAN_
	owner as CPROCLEAF ptr
	needs_abi as integer
	first as uinteger
	last as uinteger
	next_span as CPROCLEAFSPAN ptr
end type

dim shared as TLIST c_leaf_nodes, c_leaf_edges, c_leaf_spans
dim shared as THASH c_leaf_names
dim shared as integer c_leaf_ready, c_leaf_opaque
dim shared as CPROCLEAF ptr c_leaf_current
dim shared as CPROCLEAFSPAN ptr c_leaf_bodies, c_leaf_body_tail
dim shared as CPROCLEAFSPAN ptr c_leaf_protos, c_leaf_proto_tail

'' Storage initializers can lead back to procedures and their ASM operands.
'' Both kinds of node share this closure before global declarations are emitted.
declare function hCLeafGetName(byref identifier as string) as CPROCLEAF ptr
declare function hCLeafGet(byval proc as FBSYMBOL ptr) as CPROCLEAF ptr
declare function hCLeafExternal(byval proc as FBSYMBOL ptr) as CPROCLEAF ptr
declare sub hCLeafLink(byval owner as CPROCLEAF ptr, byval target as CPROCLEAF ptr, _
	byval needs_abi as integer = TRUE, byval asm_reference as integer = FALSE)
declare sub hCLeafReachable(byval native_only as integer = FALSE)

#include once "backend/c/c-asm-procedure-references.bi"
#include once "backend/c/c-generated-storage.bi"

private sub hCLeafFinish( )
	hCGlobalStorageFinish()
	if( c_leaf_ready = FALSE ) then exit sub
	listEnd(@c_leaf_spans)
	listEnd(@c_leaf_edges)
	hashEnd(@c_leaf_names)
	var entry = cptr(CPROCLEAF ptr, listGetHead(@c_leaf_nodes))
	while( entry <> NULL )
		ZstrFree(entry->name)
		entry = listGetNext(entry)
	wend
	listEnd(@c_leaf_nodes)
	c_leaf_current = NULL
	c_leaf_bodies = NULL
	c_leaf_body_tail = NULL
	c_leaf_protos = NULL
	c_leaf_proto_tail = NULL
	c_leaf_ready = FALSE
end sub

private sub hCLeafInit( )
	hCLeafFinish( )
	listInit(@c_leaf_nodes, C_POOL_NODES, sizeof(CPROCLEAF), LIST_FLAGS_CLEAR) '' Match expression-pool block sizing.
	listInit(@c_leaf_edges, C_POOL_NODES, sizeof(CPROCLEAFEDGE), LIST_FLAGS_CLEAR)
	listInit(@c_leaf_spans, C_POOL_NODES, sizeof(CPROCLEAFSPAN), LIST_FLAGS_CLEAR)
	hashInit(@c_leaf_names, C_PROC_HASH_BUCKETS, FALSE) '' Chained buckets do not limit procedure count.
	c_leaf_ready = TRUE
	c_leaf_opaque = FALSE
	c_asm_procedure_refs_complete = FALSE
	hCGlobalStorageInit()
end sub

private function hCLeafGetName( byref identifier as string ) as CPROCLEAF ptr
	if( c_leaf_ready = FALSE ) then return NULL
	if( len(identifier) = 0 ) then return NULL
	var entry = cptr(CPROCLEAF ptr, hashLookup(@c_leaf_names, strptr(identifier)))
	if( entry = NULL ) then
		entry = listNewNode(@c_leaf_nodes)
		entry->name = ZstrDup(strptr(identifier))
		hashAdd(@c_leaf_names, entry->name, entry, hashHash(entry->name))
	end if
	return entry
end function

private function hCLeafGet( byval proc as FBSYMBOL ptr ) as CPROCLEAF ptr
	if( proc = NULL ) then return NULL
	if( symbIsPrivate(proc) = FALSE ) then return NULL
	var identifier = hGetCId(proc)
	var entry = hCLeafGetName(identifier)
	if( entry = NULL ) then return NULL
	entry->asm_candidate or= astCProcHasAsmReference(proc)
	'' Private visibility supplies no external C entry point. Startup,
	'' exported and virtual entries still have callers outside this graph.
	var required_entry = symbGetIsGlobalCtor(proc) or symbGetIsGlobalDtor(proc) or _
		symbGetIsModLevelProc(proc) or symbIsExport(proc) or symbIsVirtual(proc)
	entry->must_keep or= required_entry
	entry->abi_referenced or= required_entry
	entry->native_referenced or= required_entry
	entry->native_abi_referenced or= required_entry
	'' Debuggers may inspect source-defined private bodies even without a
	'' C call. Generated default members have no independent source body;
	'' retain those only through real calls, addresses and required roots.
	if( env.clopt.debuginfo andalso ((proc->attrib and FB_SYMBATTRIB_INTERNAL) = 0) ) then
		entry->must_keep = TRUE
		entry->abi_referenced = TRUE
	end if
	return entry
end function

private function hCLeafExternal(byval proc as FBSYMBOL ptr) as CPROCLEAF ptr
	if( c_leaf_ready = FALSE orelse proc = NULL ) then return NULL
	if( symbIsPrivate(proc) ) then return NULL
	if( symbGetIsFuncPtr(proc) or symbGetIsParsed(proc) or symbGetProcIsEmitted(proc) ) then return NULL
	'' A discarded private helper can leave this declaration's AST access
	'' flag set. Keep only references from emitted roots and their dependencies.
	var identifier = hGetCId(proc)
	var entry = hCLeafGetName(identifier)
	if( entry = NULL ) then return NULL
	var required_entry = symbIsExport(proc) or symbIsVirtual(proc)
	entry->must_keep or= required_entry
	entry->abi_referenced or= required_entry
	return entry
end function

private sub hCLeafLink( byval owner as CPROCLEAF ptr, byval target as CPROCLEAF ptr, _
	byval needs_abi as integer, byval asm_reference as integer )
	if( target = NULL ) then exit sub
	if( owner = NULL ) then
		'' Public bodies and global initializers are roots outside private spans.
		target->referenced = TRUE
		target->abi_referenced or= needs_abi
		target->native_referenced = TRUE
		target->native_abi_referenced or= needs_abi
		target->native_asm_referenced or= asm_reference
		exit sub
	end if
	'' A redirected recursive call needs only the implementation. An address
	'' of the current procedure still needs its original ABI entry point.
	if( target = owner andalso needs_abi = FALSE ) then exit sub
	var edge = owner->dependencies
	while( edge <> NULL )
		if( edge->target = target ) then
			edge->needs_abi or= needs_abi
			edge->asm_reference or= asm_reference
			exit sub
		end if
		edge = edge->next_edge
	wend
	edge = listNewNode(@c_leaf_edges)
	edge->target = target
	edge->needs_abi = needs_abi
	edge->asm_reference = asm_reference
	edge->next_edge = owner->dependencies
	owner->dependencies = edge
end sub

private sub hCLeafDependency( byval target as CPROCLEAF ptr, byval needs_abi as integer = TRUE )
	hCLeafLink(c_leaf_current, target, needs_abi)
end sub

private sub hCLeafEnqueue( byref first as CPROCLEAF ptr, byref last as CPROCLEAF ptr, _
	byref entry as CPROCLEAF )
	entry.work_next = NULL
	if( last = NULL ) then
		first = @entry
	else
		last->work_next = @entry
	end if
	last = @entry
end sub

'' The output owns every node and edge until pruning finishes. Edges borrow
'' pooled nodes, never FBSYMBOL pointers that may expire during IR flushing.
private sub hCLeafReachable( byval native_only as integer )
	dim as CPROCLEAF ptr first = NULL, last = NULL
	var entry = cptr(CPROCLEAF ptr, listGetHead(@c_leaf_nodes))
	while( entry <> NULL )
		if( native_only ) then
			if( entry->native_referenced ) then hCLeafEnqueue(first, last, *entry)
		elseif( entry->referenced or entry->must_keep ) then
			entry->referenced = TRUE
			hCLeafEnqueue(first, last, *entry)
		end if
		entry = listGetNext(entry)
	wend
	'' Each reachable node enters this queue once, including cycles. The pool
	'' supplies the links, so traversal needs neither recursion nor allocation.
	while( first <> NULL )
		entry = first
		first = first->work_next
		if( first = NULL ) then last = NULL
		var edge = entry->dependencies
		while( edge <> NULL )
			var target = edge->target
			if( target = NULL ) then
				c_leaf_opaque = TRUE
				errReportEx(FB_ERRMSG_INTERNAL, __FUNCTION__)
				exit sub
			end if
			'' A second edge may require the ABI wrapper or an ASM
			'' reference even when the body is already in the queue.
			if( native_only ) then
				target->native_asm_referenced or= edge->asm_reference
				target->native_abi_referenced or= edge->needs_abi
				if( target->native_referenced = FALSE ) then
					target->native_referenced = TRUE
					hCLeafEnqueue(first, last, *target)
				end if
			else
				target->abi_referenced or= edge->needs_abi
				if( target->referenced = FALSE ) then
					target->referenced = TRUE
					hCLeafEnqueue(first, last, *target)
				end if
			end if
			edge = edge->next_edge
		wend
	wend
end sub

private function hCLeafNativeEntryNeeded(byval proc as FBSYMBOL ptr) as integer
	if( astCProcHasAsmReference(proc) ) then return TRUE
	var entry = hCLeafGet(proc)
	if( entry = NULL ) then return TRUE
	return entry->native_abi_referenced
end function

private sub hCLeafRememberDebugAttribute(byref header as string)
	if( c_leaf_current = NULL ) then exit sub
	var marker = " __attribute__((used))"
	var position = instr(header, marker)
	if( position = 0 ) then exit sub
	'' This is the header just written by hWriteLine, not a parsed C body.
	'' Record its owned attribute span before subsequent body emission. The
	'' closing graph pass removes it from ordinary native-callable entries.
	assert(ctx.section = 2)
	var bytes = len(header) + len(NEWLINE)
	assert(cuint(bytes) <= ctx.sections(2).bufferlen)
	var first = ctx.sections(2).bufferlen - bytes + position - 1
	c_leaf_current->debug_attribute_first = first
	c_leaf_current->debug_attribute_last = first + len(marker)
end sub

private function hCLeafNeeded(byval proc as FBSYMBOL ptr) as integer
	if( c_leaf_ready = FALSE orelse c_leaf_opaque ) then return TRUE
	var entry = hCLeafGet(proc)
	if( entry = NULL ) then return TRUE
	return entry->referenced or entry->must_keep
end function

private function hCLeafEntryNeeded(byval proc as FBSYMBOL ptr) as integer
	if( astCProcHasAsmReference(proc) ) then return TRUE
	if( c_leaf_ready = FALSE orelse c_leaf_opaque ) then return TRUE
	var entry = hCLeafGet(proc)
	if( entry = NULL ) then return TRUE
	return entry->abi_referenced
end function

private sub hCLeafSeparateEntry(byval proc as FBSYMBOL ptr)
	var entry = hCLeafGet(proc)
	if( entry <> NULL ) then entry->separate_abi = TRUE
end sub

private sub hCLeafReference( byval sym as FBSYMBOL ptr, byval needs_abi as integer = TRUE )
	if( c_leaf_ready = FALSE orelse sym = NULL ) then exit sub
	if( symbIsProc(sym) ) then
		var entry = hCLeafGet(sym)
		if( entry = NULL ) then entry = hCLeafExternal(sym)
		if( entry <> NULL ) then hCLeafDependency(entry, needs_abi)
	elseif( symbIsVar(sym) andalso (symbGetIsLiteral(sym) = FALSE) ) then
		if( (symbIsLocal(sym) = FALSE) or symbIsStatic(sym) ) then
			hCGlobalStorageReference(sym)
			'' Global and hoisted static declarations remain in the output.
			'' Retain their users so omission cannot create unused storage.
			if( c_leaf_current <> NULL ) then c_leaf_current->must_keep = TRUE
		end if
	end if
end sub

private sub hCLeafAsmReference( byval proc as FBSYMBOL ptr )
	var entry = hCLeafGet(proc)
	if( entry = NULL ) then entry = hCLeafExternal(proc)
	'' Only an emitted, reachable ASM user requires native code retention.
	'' A parsed reference in a discarded caller must not add link dependencies.
	hCLeafLink(c_leaf_current, entry, TRUE, TRUE)
end sub

private sub hCLeafNativeReference( byref identifier as string )
	hCLeafDependency(hCLeafGetName(identifier))
end sub

private sub hCLeafCallback( byval target as FBSYMBOL ptr, byref identifier as string )
	if( c_leaf_ready = FALSE ) then exit sub
	var adapter = hCLeafGetName(identifier)
	'' A typed adapter belongs to its callers, not to the output as a whole.
	'' Its original target is retained only when the adapter is reachable.
	hCLeafDependency(adapter)
	var entry = hCLeafGet(target)
	if( entry = NULL ) then entry = hCLeafExternal(target)
	hCLeafLink(adapter, entry)
end sub

private function hCLeafSpan(byval entry as CPROCLEAF ptr, byval is_header as integer, _
	byval first as uinteger, byval last as uinteger, byval needs_abi as integer = FALSE) as CPROCLEAFSPAN ptr
	var span = cptr(CPROCLEAFSPAN ptr, listNewNode(@c_leaf_spans))
	span->owner = entry
	span->needs_abi = needs_abi
	span->first = first
	span->last = last
	if( is_header ) then
		if( c_leaf_proto_tail <> NULL ) then
			c_leaf_proto_tail->next_span = span
		else
			c_leaf_protos = span
		end if
		c_leaf_proto_tail = span
	else
		if( c_leaf_body_tail <> NULL ) then
			c_leaf_body_tail->next_span = span
		else
			c_leaf_bodies = span
		end if
		c_leaf_body_tail = span
	end if
	return span
end function

private sub hCLeafNativeSpan(byref identifier as string, byval is_header as integer, _
	byval first as uinteger, byval last as uinteger)
	var entry = hCLeafGetName(identifier)
	if( entry = NULL ) then exit sub
	var span = hCLeafSpan(entry, is_header, first, last)
	if( is_header = FALSE ) then
		assert(entry->body_span = NULL)
		entry->body_span = span
	end if
end sub

private sub hCLeafBegin( byval proc as FBSYMBOL ptr )
	c_leaf_current = NULL
	c_asm_procedure_refs_complete = FALSE
	if( proc = NULL orelse astGetProc() = NULL orelse symbIsNaked(proc) ) then
		c_leaf_opaque = TRUE
		exit sub
	end if
	c_asm_procedure_refs_complete = hCAsmProcedureReferencesComplete(astGetProc()->l)
	var entry = hCLeafGet(proc)
	if( entry = NULL ) then exit sub
	assert(entry->body_span = NULL)
	entry->body_span = hCLeafSpan(entry, FALSE, ctx.sections(1).bufferlen, 0)
	c_leaf_current = entry
end sub

private sub hCLeafEnd( )
	if( c_leaf_current <> NULL ) then
		'' Section 2 owns the procedure until sectionEnd appends it to the
		'' module's body section. Relocate the header span only after that append.
		if( c_leaf_current->debug_attribute_last > c_leaf_current->debug_attribute_first ) then
			assert(ctx.sections(2).bufferlen <= ctx.sections(1).bufferlen)
			var first = ctx.sections(1).bufferlen - ctx.sections(2).bufferlen
			c_leaf_current->debug_attribute_first += first
			c_leaf_current->debug_attribute_last += first
		end if
		c_leaf_current->body_span->last = ctx.sections(1).bufferlen
	end if
	c_leaf_current = NULL
	c_asm_procedure_refs_complete = FALSE
end sub

private sub hCLeafAuxPrototype(byval proc as FBSYMBOL ptr, byval first as uinteger)
	var entry = hCLeafGet(proc)
	if( entry = NULL ) then exit sub
	'' A read-only implementation can be declared before its body. Every
	'' declaration owns a separate ordered span, including the later ABI one.
	hCLeafSpan(entry, TRUE, first, ctx.sections(0).bufferlen)
end sub

private sub hCLeafPrototype( byval proc as FBSYMBOL ptr, byval first as uinteger )
	var entry = hCLeafGet(proc)
	if( entry = NULL ) then
		entry = hCLeafExternal(proc)
		if( entry = NULL ) then exit sub
	elseif( entry->body_span = NULL ) then
		exit sub
	end if
	hCLeafSpan(entry, TRUE, first, ctx.sections(0).bufferlen, TRUE)
end sub

private function hCLeafRangesValid( byval is_header as integer, byref section_entry as const SECTIONENTRY ) as integer
	var span = iif(is_header, c_leaf_protos, c_leaf_bodies)
	dim as uinteger previous_last = 0
	if( section_entry.bufferlen > 0 andalso section_entry.buffer = NULL ) then return FALSE
	while( span <> NULL )
		var first = span->first
		var last = span->last
		if( (first < previous_last) orelse (last < first) orelse _
			(last > section_entry.bufferlen) ) then return FALSE
		var entry = span->owner
		if( entry = NULL ) then return FALSE
		if( (is_header = FALSE) andalso (span = entry->body_span) andalso _
		    (entry->debug_attribute_last > entry->debug_attribute_first) ) then
			if( (entry->debug_attribute_first < first) or _
			    (entry->debug_attribute_last > last) ) then return FALSE
		end if
		previous_last = last
		span = span->next_span
	wend
	return TRUE
end function

private sub hCLeafCompact( byval is_header as integer, byref section_entry as SECTIONENTRY, _
	byval attributes_only as integer = FALSE )
	var span = iif(is_header, c_leaf_protos, c_leaf_bodies)
	dim as uinteger read_position = 0, write_position = 0
	while( span <> NULL )
		var entry = span->owner
		var omit_span = (attributes_only = FALSE) andalso _
		    (((entry->referenced = FALSE) and (entry->must_keep = FALSE)) or _
		     (span->needs_abi andalso entry->separate_abi andalso (entry->abi_referenced = FALSE)))
		var inactive_asm_attribute = entry->asm_candidate and (entry->must_keep = FALSE)
		var omit_attribute = ((is_header = FALSE) andalso (span = entry->body_span) andalso _
		    (entry->native_asm_referenced = FALSE) andalso _
		    (inactive_asm_attribute or ((attributes_only = FALSE) and entry->native_referenced)) andalso _
		    (entry->debug_attribute_last > entry->debug_attribute_first))
		if( omit_span or omit_attribute ) then
			if( omit_attribute andalso (omit_span = FALSE) ) then hCAbiRemoveDebugRetention(entry->name)
			var first = iif(omit_span, span->first, entry->debug_attribute_first)
			var last = iif(omit_span, span->last, entry->debug_attribute_last)
			var bytes = first - read_position
			if( bytes > 0 ) then memmove(section_entry.buffer + write_position, section_entry.buffer + read_position, bytes)
			write_position += bytes
			read_position = last
		end if
		span = span->next_span
	wend
	var bytes = section_entry.bufferlen - read_position
	if( bytes > 0 ) then memmove(section_entry.buffer + write_position, section_entry.buffer + read_position, bytes)
	section_entry.bufferlen = write_position + bytes
end sub

private sub hCLeafPrune( )
	'' Opaque assembly can name procedures without typed IR references.
	'' Adapter declarations and bodies have the same checked spans as BASIC
	'' procedures. Reachability retains shared adapters and their typed targets.
	'' Numeric conversion helpers use reserved names and only system builtins;
	'' they cannot refer to a private BASIC procedure.
	'' hWriteLine emits an explicit #line before each mapped C line. Removing
	'' a complete generated body preserves the mappings of retained lines.
	'' Source-defined debug bodies remain roots in hCLeafGet.
	if( (hCLeafRangesValid(TRUE, ctx.sections(0)) = FALSE) or (hCLeafRangesValid(FALSE, ctx.sections(1)) = FALSE) ) then
		errReportEx(FB_ERRMSG_INTERNAL, __FUNCTION__)
		exit sub
	end if
	if( c_leaf_opaque ) then
		'' Keep the existing opaque-body policy. Removing an inactive ASM
		'' retention attribute does not discard a procedure or declaration.
		hCLeafCompact(FALSE, ctx.sections(1), TRUE)
		exit sub
	end if
	'' Reachability was closed after global initializers and before deferred
	'' private ABI wrappers. Unreachable wrappers were never emitted.
	'' Each byte is moved at most once. Buffers retain their allocated capacity.
	hCLeafCompact(TRUE, ctx.sections(0))
	hCLeafCompact(FALSE, ctx.sections(1))
end sub

'' end of backend/c/c-generated-leaves.bi
