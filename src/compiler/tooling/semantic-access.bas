'' Project: FreeBASIC compiler - semantic source accesses
'' File: tooling/semantic-access.bas
'' Purpose: Preserve parser-selected access roles independently of AST emission.
'' Responsibilities: Own binding-indexed roles and export surviving node links.
'' Module state ownership: This module releases role arrays and the write bitmap at reset.
'' The shared role vocabulary is immutable and contains only string literals.
'' This file intentionally does NOT contain: invented writes by BYREF callees.

#include once "tooling/semantic-private.bi"
#include once "tooling/semantic-access.bi"
#include once "crt/mem.bi"
#include once "tooling/semantic-extra-facts.bi"

'' -------------------------------------------------------------------------
'' Access roles for ordinary and macro-generated occurrences
'' -------------------------------------------------------------------------

'' Slot zero means the parser has not captured a binding. A captured binding
'' starts as a read until the parser selects a more specific role.
const ACCESS_READ as ubyte = 1
private dim shared as const zstring const ptr role_names(ACCESS_READ to ...) => _
	{ @"read", @"write", @"read-write", @"address", @"byref", @"callee" }

private sub hSetRole( byref current as ubyte, byref role as const string )
	if( current = 0 ) then exit sub
	for i as integer = lbound(role_names) to ubound(role_names)
		if( role = *role_names(i) ) then
			current = cubyte(i)
			exit sub
		end if
	next
end sub

const SEMANTIC_ACCESS_MAX_BINDINGS = 1000000
const ACCESS_INITIAL_CAPACITY = 128
const ACCESS_MAX_WRAPPERS = 64
const BITS_PER_WRITE_BYTE = 8

'' The caller validates the index before growth. Capacities count elements,
'' except for the direct-write bitmap where the index is a byte offset.
private function hAccessCapacity( byval capacity as integer, byval index as longint ) as integer
	if( capacity = 0 ) then capacity = ACCESS_INITIAL_CAPACITY
	while( capacity <= index )
		capacity += capacity
		if( capacity >= SEMANTIC_ACCESS_MAX_BINDINGS ) then return SEMANTIC_ACCESS_MAX_BINDINGS
	wend
	return capacity
end function

'' Macro references use their own numbering and retain the selected symbol.
dim shared as ubyte ptr macro_access_roles
dim shared as longint ptr macro_access_symbols
dim shared as integer macro_access_capacity
dim shared as longint macro_access_last, macro_access_count

private sub hMacroAccessReset( )
	deallocate(macro_access_roles)
	deallocate(macro_access_symbols)
	macro_access_roles = NULL
	macro_access_symbols = NULL
	macro_access_capacity = 0
	macro_access_last = 0
	macro_access_count = 0
end sub

'' Like the existing physical binding counter, this tag is sampled immediately
'' around one parser-selected variable/member export, before its operands.
'' A changed tag belongs to that occurrence, never a later nested expression.
function fbSemanticModelMacroAccessBinding( ) as longint
	if( fbSemanticExtraFactsEnabled(FB_SEMEXTRA_MACRO_ACCESS) = FALSE ) then return 0
	return -macro_access_last
end function

sub fbSemanticModelCaptureMacroAccess(byval reference as longint, byval symbolid as longint)
	if( fbSemanticExtraFactsEnabled(FB_SEMEXTRA_MACRO_ACCESS) = FALSE ) then exit sub
	if( (fbSemanticModelFullEnabled( ) = FALSE) orelse _
		(fbSemanticModelMacroProvenanceEnabled( ) = FALSE) orelse lex.ctx->semantic_probe ) then exit sub
	if( (reference < 1) orelse (reference >= SEMANTIC_ACCESS_MAX_BINDINGS) orelse (symbolid < 1) ) then
		fbSemanticModelFailAt("invalid macro source access identity")
		exit sub
	end if
	if( reference >= macro_access_capacity ) then
		dim as integer capacity = hAccessCapacity(macro_access_capacity, reference)
		dim as ubyte ptr roles = reallocate(macro_access_roles, cuint(capacity))
		if( roles = NULL ) then fbSemanticModelFailAt("macro access role allocation failed"): exit sub
		macro_access_roles = roles
		dim as longint ptr symbols = reallocate(macro_access_symbols, cuint(capacity) * sizeof(longint))
		if( symbols = NULL ) then fbSemanticModelFailAt("macro access symbol allocation failed"): exit sub
		macro_access_symbols = symbols
		memset(macro_access_roles + macro_access_capacity, 0, cuint(capacity - macro_access_capacity))
		memset(macro_access_symbols + macro_access_capacity, 0, cuint(capacity - macro_access_capacity) * sizeof(longint))
		macro_access_capacity = capacity
	end if
	if( macro_access_roles[reference] <> 0 ) then
		fbSemanticModelFailAt("macro source access was captured twice")
		exit sub
	end if
	macro_access_symbols[reference] = symbolid
	macro_access_roles[reference] = ACCESS_READ
	macro_access_count += 1
	if( reference > macro_access_last ) then macro_access_last = reference
end sub

private sub hMacroAccessSet(byval binding as longint, byref role as const string)
	if( fbSemanticExtraFactsEnabled(FB_SEMEXTRA_MACRO_ACCESS) = FALSE ) then exit sub
	if( (binding >= 0) orelse (binding <= -macro_access_capacity) ) then exit sub
	dim as longint reference = -binding
	hSetRole(macro_access_roles[reference], role)
end sub

private sub hMacroAccessExport( )
	if( fbSemanticExtraFactsEnabled(FB_SEMEXTRA_MACRO_ACCESS) = FALSE ) then exit sub
	if( (fbSemanticModelFullEnabled( ) = FALSE) or _
		(fbSemanticModelMacroProvenanceEnabled( ) = FALSE) ) then exit sub
	for reference as longint = 1 to macro_access_last
		dim as ubyte code = macro_access_roles[reference]
		if( code = 0 ) then continue for
		if( code > ubound(role_names) ) then
			fbSemanticModelFailAt("invalid source access role")
			exit sub
		end if
		fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + _
			fbSemanticModelNumber(macro_access_symbols[reference]) + TABCHAR + _
			"macro-source-access:" + fbSemanticModelNumber(reference) + TABCHAR + *role_names(code))
	next
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + _
		fbSemanticModelNumber(fbSemanticModelSymbolId(@symbGetGlobalNamespc( ))) + TABCHAR + _
		"macro-source-access-count:" + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + TABCHAR + _
		fbSemanticModelNumber(macro_access_count))
end sub


'' Binding identities are contiguous across one invocation. Roles are staged
'' with their module; AST copies retain the binding identity without owning
'' this checked array. Classification never changes compiler symbol flags.
dim shared as ubyte ptr access_roles
dim shared as integer access_capacity
dim shared as longint access_base, access_last
'' Counts surviving CALL-to-MR associations, including cloned call nodes.
'' Reset with the module; MR identities themselves belong to the exporter.
dim shared as longint macro_call_count, macro_access_node_count
'' Direct writes are separate from final ACC roles. Runtime lowering may use
'' BYREF and generated tokens may have no binding, but neither is a negative
'' observation about a parser-selected assignment to a parameter variable.
dim shared as ubyte ptr direct_writes
dim shared as integer direct_capacity

sub fbSemanticModelResetAccess( )
	hMacroAccessReset( )
	macro_call_count = 0
	macro_access_node_count = 0
	deallocate(access_roles)
	deallocate(direct_writes)
	direct_writes = NULL
	direct_capacity = 0
	access_roles = NULL
	access_capacity = 0
	access_base = fbSemanticModelBindingCount( )
	access_last = access_base
end sub

sub fbSemanticModelCaptureAccess(byval binding as longint)
	if( binding <= access_base ) then exit sub
	dim as longint index = binding - access_base - 1
	if( index >= SEMANTIC_ACCESS_MAX_BINDINGS ) then
		fbSemanticModelFailAt("source access binding limit exceeded")
		exit sub
	end if
	if( index >= access_capacity ) then
		dim as integer capacity = hAccessCapacity(access_capacity, index)
		dim as ubyte ptr storage = reallocate(access_roles, cuint(capacity))
		if( storage = NULL ) then
			fbSemanticModelFailAt("source access role allocation failed")
			exit sub
		end if
		memset(storage + access_capacity, 0, cuint(capacity - access_capacity))
		access_roles = storage
		access_capacity = capacity
	end if
	access_roles[index] = ACCESS_READ
	if( binding > access_last ) then access_last = binding
end sub

private sub hDirectSourceWrite(byval node as ASTNODE ptr, byref role as const string)
	if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( (role <> "write") and (role <> "read-write") ) then exit sub
	dim as integer depth = 0
	while( node <> NULL )
		select case node->class
		case AST_NODECLASS_CONV, AST_NODECLASS_ADDROF, AST_NODECLASS_NIDXARRAY
			node = node->l
		case AST_NODECLASS_DEREF
			'' String/BYREF parameter variables use an implicit dereference.
			'' It is still the written variable when the inner VAR's declared
			'' type equals this lvalue type. Explicit *pointer writes have a
			'' different declared pointer type, so must stop here instead.
			if( node->l = NULL ) then exit sub
			if( node->l->class <> AST_NODECLASS_VAR ) then exit sub
			if( node->l->sym = NULL ) then exit sub
			if( node->l->sym->typ <> node->dtype ) then exit sub
			if( (node->l->sym->attrib and (FB_SYMBATTRIB_PARAMVARBYVAL or _
				FB_SYMBATTRIB_PARAMVARBYREF)) = 0 ) then exit sub
			node = node->l
		case AST_NODECLASS_VAR
			if( node->sym = NULL ) then exit sub
			dim as longint identity = fbSemanticModelSymbolId(node->sym)
			if( identity <= 0 ) then exit sub
			if( identity >= SEMANTIC_ACCESS_MAX_BINDINGS ) then
				fbSemanticModelFailAt("direct write symbol limit exceeded")
				exit sub
			end if
			dim as integer slot = cint(identity) \ BITS_PER_WRITE_BYTE
			if( slot >= direct_capacity ) then
				dim as integer capacity = hAccessCapacity(direct_capacity, slot)
				dim as ubyte ptr storage = reallocate(direct_writes, cuint(capacity))
				if( storage = NULL ) then
					fbSemanticModelFailAt("direct write bitmap allocation failed")
					exit sub
				end if
				memset(storage + direct_capacity, 0, cuint(capacity - direct_capacity))
				direct_writes = storage
				direct_capacity = capacity
			end if
			direct_writes[slot] = cubyte(bitset(direct_writes[slot], cint(identity) mod BITS_PER_WRITE_BYTE))
			exit sub
		case else
			'' A field, index or dereference writes other storage, not the
			'' containing variable or its pointer value.
			exit sub
		end select
		depth += 1
		if( depth > ACCESS_MAX_WRAPPERS ) then exit sub
	wend
end sub

function fbSemanticModelDirectSourceWrite(byval identity as longint) as integer
	if( (identity < 1) orelse (identity >= SEMANTIC_ACCESS_MAX_BINDINGS) ) then return 0
	dim as integer slot = cint(identity) \ BITS_PER_WRITE_BYTE
	if( slot >= direct_capacity ) then return 0
	'' The transport uses 0 and 1, not the BASIC true mask.
	return (direct_writes[slot] shr (cint(identity) mod BITS_PER_WRITE_BYTE)) and 1
end function

sub fbSemanticModelSetAccess(byval node as ASTNODE ptr, byref role as const string)
	if( fbSemanticModelEnabled( ) = FALSE ) then exit sub
	if( node = NULL ) then exit sub
	if( node->semantic_binding < 0 ) then
		hMacroAccessSet(node->semantic_binding, role)
		exit sub
	end if
	hDirectSourceWrite(node, role)
	'' Transparent address/type wrappers can surround a written lvalue.
	'' Stop at its actual occurrence, so assigning a field does not mark
	'' the containing pointer or the index expression as written too.
	dim as integer depth = 0
	while( node->semantic_binding = 0 )
		select case node->class
		case AST_NODECLASS_CONV, AST_NODECLASS_ADDROF, AST_NODECLASS_NIDXARRAY
			node = node->l
		case else
			exit sub
		end select
		depth += 1
		if( node = NULL ) then exit sub
		if( depth > ACCESS_MAX_WRAPPERS ) then exit sub
	wend
	if( node->semantic_binding < 0 ) then
		hMacroAccessSet(node->semantic_binding, role)
		exit sub
	end if
	dim as longint index = node->semantic_binding - access_base - 1
	if( (index < 0) orelse (index >= access_capacity) ) then exit sub
	hSetRole(access_roles[index], role)
end sub

sub fbSemanticModelExportAccess( )
	hMacroAccessExport( )
	if( fbSemanticExtraFactsEnabled(FB_SEMEXTRA_MACRO_ACCESS) and _
		fbSemanticModelFullEnabled( ) and fbSemanticModelMacroProvenanceEnabled( ) ) then
		fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + _
			fbSemanticModelNumber(fbSemanticModelSymbolId(@symbGetGlobalNamespc( ))) + TABCHAR + _
			"macro-source-access-node-count:" + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + TABCHAR + _
			fbSemanticModelNumber(macro_access_node_count))
	end if
	fbSemanticModelExportMacroCallCount(macro_call_count)
	for binding as longint = access_base + 1 to access_last
		dim as ubyte code = access_roles[binding - access_base - 1]
		if( code = 0 ) then continue for
		if( code > ubound(role_names) ) then
			fbSemanticModelFailAt("invalid source access role")
			exit sub
		end if
		fbSemanticModelAppendProvenance("ACC" + TABCHAR + fbSemanticModelNumber(binding) + TABCHAR + *role_names(code))
	next
end sub

sub fbSemanticModelExportBindingLink(byval node as ASTNODE ptr, byval identity as longint)
	if( node = NULL ) then exit sub
	if( node->semantic_binding = 0 ) then exit sub
	'' Generated variable tags use their independent source-access stream.
	'' They are not selected procedure references, including after AST copies.
	if( node->semantic_binding < 0 ) then
		'' Check the signed tag before negating it, including LONGINT_MIN.
		if( node->semantic_binding < -SEMANTIC_ACCESS_MAX_BINDINGS ) then
			fbSemanticModelFailAt("invalid macro binding identity")
			exit sub
		end if
		dim as longint reference = -node->semantic_binding
		if( reference < macro_access_capacity ) then
			if( macro_access_roles[reference] <> 0 ) then
				'' Preserve the parser's exact occurrence through surviving AST
				'' copies. Cleanup nodes have no source tag and acquire no link.
				if( macro_access_node_count >= SEMANTIC_ACCESS_MAX_BINDINGS ) then
					fbSemanticModelFailAt("macro source access node limit exceeded")
					exit sub
				end if
				fbSemanticModelAppendDetail("K" + TABCHAR + "node" + TABCHAR + fbSemanticModelNumber(identity) + _
					TABCHAR + "macro-source-access-reference" + TABCHAR + fbSemanticModelNumber(reference))
				macro_access_node_count += 1
				exit sub
			end if
		end if
	end if
	if( node->semantic_binding < 0 ) then
		'' Negative tags are exact macro references captured after overload
		'' selection. Never export them as B ordinals or editable locations.
		if( (node->class <> AST_NODECLASS_CALL) orelse _
			(fbSemanticModelFullEnabled( ) = FALSE) orelse _
			(fbSemanticModelMacroProvenanceEnabled( ) = FALSE) orelse _
			(macro_call_count >= SEMANTIC_ACCESS_MAX_BINDINGS) ) then
			fbSemanticModelFailAt("invalid macro source-call association")
			exit sub
		end if
		fbSemanticModelAppendDetail("K" + TABCHAR + "node" + TABCHAR + fbSemanticModelNumber(identity) + _
			TABCHAR + "source-call-macro-reference" + TABCHAR + fbSemanticModelNumber(-node->semantic_binding))
		macro_call_count += 1
		exit sub
	end if
	fbSemanticModelAppendDetail("H" + TABCHAR + "node" + TABCHAR + fbSemanticModelNumber(identity) + _
		TABCHAR + "binding" + TABCHAR + fbSemanticModelNumber(node->semantic_binding) + TABCHAR + "source-binding" + TABCHAR + "0")
end sub

'' end of tooling/semantic-access.bas
