'' Project: FreeBASIC compiler - semantic control flow
'' File: tooling/semantic-flow.bas
'' Purpose: Preserve ordered AST actions and conservative procedure transfers.
'' Responsibilities: Own phase node observations, evaluation order, and CFG edges.
'' Module state ownership: The current phase owns the node index and label bitmap. Phase end
''            releases both arrays. The AST retains ownership of the nodes.
'' This file intentionally does NOT contain: optimization or invented indirect targets.

#include once "tooling/semantic-private.bi"
#include once "runtime/rtl.bi"
#include once "crt/mem.bi"

'' -------------------------------------------------------------------------
'' Checked phase observations
'' -------------------------------------------------------------------------

type SEMANTIC_FLOW_NODE
	astnode as ASTNODE ptr
	identity as longint
	parent as longint
	edge as SEMANTIC_FLOW_EDGE
	left_child as longint
	right_child as longint
	first_auxiliary as longint
	next_auxiliary as longint
end type

const FLOW_INITIAL_CAPACITY = 128
const FLOW_LABEL_BITS = 8

const FLOW_MAX_NODES = 1000000
const FLOW_MAX_DEPTH = 65536
dim shared as SEMANTIC_FLOW_NODE ptr flow_nodes
dim shared as integer flow_count, flow_capacity
dim shared as longint flow_phase, flow_proc, flow_base
'' The phase owns this temporary membership bitmap. Module symbol IDs are
'' contiguous within a one-million-symbol bound, so even sparse phase labels
'' retain at most 125000 bytes. Nested IIF labels are not ordinary root CB targets.
dim shared as ubyte ptr flow_root_labels
dim shared as longint flow_root_label_base, flow_root_label_count

private function hNode(byval identity as longint) as SEMANTIC_FLOW_NODE ptr
	if( (identity <= flow_base) or (identity > flow_base + flow_count) ) then return NULL
	if( flow_nodes[identity - flow_base - 1].identity <> identity ) then return NULL
	return @flow_nodes[identity - flow_base - 1]
end function

function fbSemanticModelPhaseBegin(byval proc as FBSYMBOL ptr, byref phase as const string, byval emitted as integer) as longint
	if( fbSemanticModelFullEnabled( ) = FALSE ) then return 0
	fbSemanticModelPhaseEnd( )
	flow_base = 0
	flow_proc = fbSemanticModelSymbolId(proc)
	flow_phase = fbSemanticModelNextDetailIdentity( )
	fbSemanticModelAppendDetail("PH" + TABCHAR + fbSemanticModelNumber(flow_phase) + TABCHAR + _
		fbSemanticModelNumber(flow_proc) + TABCHAR + phase + TABCHAR + fbSemanticModelNumber(abs(emitted <> FALSE)))
	return flow_phase
end function

sub fbSemanticModelPhaseEnd( )
	deallocate(flow_root_labels)
	flow_root_labels = NULL
	flow_root_label_count = 0
	deallocate(flow_nodes)
	flow_nodes = NULL
	flow_count = 0
	flow_capacity = 0
	flow_phase = 0
end sub

sub fbSemanticModelFlowNode(byval node as ASTNODE ptr, byval identity as longint, byval parent as longint, byval edge as SEMANTIC_FLOW_EDGE)
	if( flow_phase = 0 ) then exit sub
	if( (node = NULL) orelse (identity <= 0) ) then
		fbSemanticModelFailAt("missing semantic flow node")
		exit sub
	end if
	if( flow_count = 0 ) then flow_base = identity - 1
	dim as longint index = identity - flow_base - 1
	if( (index < 0) orelse (index >= FLOW_MAX_NODES) ) then
		fbSemanticModelFailAt("semantic flow node identity out of range")
		exit sub
	end if
	if( index >= flow_capacity ) then
		dim as integer capacity = iif(flow_capacity = 0, FLOW_INITIAL_CAPACITY, flow_capacity)
		do while( index >= capacity )
			capacity *= 2
			if( capacity > FLOW_MAX_NODES ) then capacity = FLOW_MAX_NODES
		loop
		dim as SEMANTIC_FLOW_NODE ptr storage = reallocate(flow_nodes, cuint(capacity) * sizeof(SEMANTIC_FLOW_NODE))
		if( storage = NULL ) then
			fbSemanticModelFailAt("semantic flow node allocation failed")
			exit sub
		end if
		memset(storage + flow_capacity, 0, cuint(capacity - flow_capacity) * sizeof(SEMANTIC_FLOW_NODE))
		flow_nodes = storage
		flow_capacity = capacity
	end if
	'' The serializer allocates child IDs while pushing stack frames, then
	'' visits those frames in LIFO order. Arrival order is therefore different
	'' from identity order. Index by the allocated ID and verify each slot.
	if( flow_nodes[index].identity <> 0 ) then
		fbSemanticModelFailAt("semantic flow duplicate node identity")
		exit sub
	end if
	with flow_nodes[index]
		.astnode = node
		.identity = identity
		.parent = parent
		.edge = edge
		.left_child = 0
		.right_child = 0
		.first_auxiliary = 0
		.next_auxiliary = 0
	end with
	if( index >= flow_count ) then flow_count = cint(index) + 1
	if( edge > FLOW_ROOT ) then
		dim as SEMANTIC_FLOW_NODE ptr owner = hNode(parent)
		if( owner = NULL ) then
			fbSemanticModelFailAt("semantic flow missing parent")
			exit sub
		end if
		if( edge = FLOW_LEFT ) then owner->left_child = identity
		if( edge = FLOW_RIGHT ) then owner->right_child = identity
		if( edge > FLOW_RIGHT ) then
			flow_nodes[index].next_auxiliary = owner->first_auxiliary
			owner->first_auxiliary = identity
		end if
	end if
	fbSemanticModelAppendDetail("NP" + TABCHAR + fbSemanticModelNumber(identity) + TABCHAR + fbSemanticModelNumber(flow_phase))
end sub

'' -------------------------------------------------------------------------
'' Ordered evaluation observed from the AST load contracts
'' -------------------------------------------------------------------------

private sub hOrder(byval parent as longint, byval child as longint, byval ordinal as integer, byref condition as const string)
	if( child = 0 ) then exit sub
	fbSemanticModelAppendDetail("EV" + TABCHAR + fbSemanticModelNumber(parent) + TABCHAR + _
		fbSemanticModelNumber(child) + TABCHAR + fbSemanticModelNumber(ordinal) + TABCHAR + condition)
end sub

private sub hNodeOrder(byref item as SEMANTIC_FLOW_NODE)
	dim byref as ASTNODE node = *item.astnode
	dim as longint identity = item.identity
	select case node.class
	case AST_NODECLASS_ASSIGN
		'' astLoadASSIGN evaluates its RHS before its destination address.
		hOrder(identity, item.right_child, 0, "always")
		hOrder(identity, item.left_child, 1, "always")
	case AST_NODECLASS_CALL
		dim as longint argument = item.right_child
		dim as integer ordinal = 0
		while( argument <> 0 )
			dim as SEMANTIC_FLOW_NODE ptr arg = hNode(argument)
			if( arg = NULL ) then
				fbSemanticModelFailAt("semantic flow missing call argument")
				exit sub
			end if
			hOrder(identity, argument, ordinal, "argument")
			argument = arg->right_child
			ordinal += 1
		wend
		'' Profiling begins after actual argument evaluation; a call through
		'' a pointer evaluates that pointer after arguments and profiling.
		dim as longint auxiliary = item.first_auxiliary
		while( auxiliary <> 0 )
			dim as SEMANTIC_FLOW_NODE ptr action = hNode(auxiliary)
			if( action = NULL ) then
				fbSemanticModelFailAt("semantic flow missing pre-call action")
				exit sub
			end if
			if( action->edge = FLOW_PROFILE_BEGIN ) then hOrder(identity, auxiliary, ordinal, "profile-begin")
			auxiliary = action->next_auxiliary
		wend
		hOrder(identity, item.left_child, ordinal + 1, "call-target")
		auxiliary = item.first_auxiliary
		while( auxiliary <> 0 )
			dim as SEMANTIC_FLOW_NODE ptr action = hNode(auxiliary)
			if( action = NULL ) then
				fbSemanticModelFailAt("semantic flow missing post-call action")
				exit sub
			end if
			if( action->edge = FLOW_PROFILE_END ) then hOrder(identity, auxiliary, ordinal + 2, "profile-end")
			if( action->edge = FLOW_COPYBACK ) then hOrder(identity, auxiliary, ordinal + 3, "copyback")
			auxiliary = action->next_auxiliary
		wend
	case AST_NODECLASS_ARG
		hOrder(identity, item.left_child, 0, "always")
	case AST_NODECLASS_IIF
		dim as SEMANTIC_FLOW_NODE ptr choices = hNode(item.right_child)
		if( choices = NULL ) then exit sub
		dim as SEMANTIC_FLOW_NODE ptr arms = hNode(choices->right_child)
		if( arms = NULL ) then exit sub
		hOrder(identity, choices->left_child, 0, "condition")
		hOrder(identity, arms->left_child, 1, "true")
		hOrder(identity, arms->right_child, 1, "false")
		hOrder(identity, item.left_child, 2, "result")
	case else
		hOrder(identity, item.left_child, 0, "always")
		hOrder(identity, item.right_child, 1, "always")
	end select
end sub

'' -------------------------------------------------------------------------
'' Procedure block membership and conservative transfers
'' -------------------------------------------------------------------------

private sub hEdge(byval source as longint, byval target as longint, byref kind as const string, byval label as FBSYMBOL ptr = NULL)
	fbSemanticModelAppendDetail("CE" + TABCHAR + fbSemanticModelNumber(flow_phase) + TABCHAR + _
		fbSemanticModelNumber(source) + TABCHAR + fbSemanticModelNumber(target) + TABCHAR + kind + _
		TABCHAR + fbSemanticModelNumber(fbSemanticModelSymbolId(label)))
end sub

private function hIndexRootLabels( ) as integer
	flow_root_label_base = -1
	dim as longint last_label = 0
	for index as integer = 0 to flow_count - 1
		with flow_nodes[index]
			if( (.edge <> FLOW_ROOT) orelse (.parent <> flow_proc) orelse (.astnode->class <> AST_NODECLASS_LABEL) ) then continue for
			dim as longint label_id = fbSemanticModelSymbolId(.astnode->sym)
			if( label_id < 1 ) then return FALSE
			if( (flow_root_label_base < 0) orelse (label_id < flow_root_label_base) ) then flow_root_label_base = label_id
			if( label_id > last_label ) then last_label = label_id
		end with
	next
	if( flow_root_label_base < 0 ) then return TRUE
	flow_root_label_count = last_label - flow_root_label_base + 1
	if( flow_root_label_count > FLOW_MAX_NODES ) then return FALSE
	dim as integer byte_count = (cint(flow_root_label_count) + FLOW_LABEL_BITS - 1) \ FLOW_LABEL_BITS
	flow_root_labels = callocate(cuint(byte_count))
	if( flow_root_labels = NULL ) then return FALSE
	for index as integer = 0 to flow_count - 1
		with flow_nodes[index]
			if( (.edge <> FLOW_ROOT) orelse (.parent <> flow_proc) orelse (.astnode->class <> AST_NODECLASS_LABEL) ) then continue for
			dim as longint slot = fbSemanticModelSymbolId(.astnode->sym) - flow_root_label_base
			if( (slot < 0) orelse (slot >= flow_root_label_count) ) then return FALSE
			flow_root_labels[cint(slot) \ FLOW_LABEL_BITS] or= cubyte(1 shl (cint(slot) mod FLOW_LABEL_BITS))
		end with
	next
	return TRUE
end function

'' astLoadLINK loads its left child before its right child. A final BOP/UOP
'' with op.ex branches to that actual label, even when earlier children
'' allocate or destroy temporary strings. Export that edge on the enclosing
'' CB as well as its existing fallthrough. Other nested transfers stay opaque.
private function hSequenceTailBranch(byref root as SEMANTIC_FLOW_NODE) as SEMANTIC_FLOW_NODE ptr
	'' The caller has already selected a LINK. All slots in this phase
	'' have been checked before any root transfer is exported.
	dim as longint child = root.right_child
	for depth as integer = 1 to FLOW_MAX_DEPTH
		dim as SEMANTIC_FLOW_NODE ptr item = hNode(child)
		if( item = NULL ) then return NULL
		dim byref as ASTNODE node = *item->astnode
		select case node.class
		case AST_NODECLASS_LINK
			child = item->right_child
		case AST_NODECLASS_BOP, AST_NODECLASS_UOP
			if( node.op.ex = NULL ) then return NULL
			if( flow_root_labels = NULL ) then return NULL
			dim as longint slot = fbSemanticModelSymbolId(node.op.ex) - flow_root_label_base
			if( (slot < 0) orelse (slot >= flow_root_label_count) ) then return NULL
			dim as integer offset = cint(slot) \ FLOW_LABEL_BITS
			if( bit(flow_root_labels[offset], cint(slot) mod FLOW_LABEL_BITS) ) then return item
			return NULL
		case else
			return NULL
		end select
	next
	fbSemanticModelFailAt("sequence tail branch depth limit")
	return NULL
end function

sub fbSemanticModelExportFlow(byval phase as longint)
	if( (phase = 0) orelse (phase <> flow_phase) ) then exit sub
	if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	for index as integer = 0 to flow_count - 1
		if( (flow_nodes[index].identity = 0) or (flow_nodes[index].astnode = NULL) ) then
			fbSemanticModelFailAt("semantic flow incomplete node set")
			exit sub
		end if
		hNodeOrder(flow_nodes[index])
	next
	if( hIndexRootLabels( ) = FALSE ) then
		fbSemanticModelFailAt("phase root label index allocation or bounds")
		exit sub
	end if
	'' Root order is the AST procedure list, never serializer DFS order.
	'' Nested conditional trees retain separate EV path guards above.
	dim as longint previous = 0, ordinal = 0
	for index as integer = 0 to flow_count - 1
		dim byref as SEMANTIC_FLOW_NODE item = flow_nodes[index]
		if( (item.edge <> FLOW_ROOT) or (item.parent <> flow_proc) ) then continue for
		dim as longint block = fbSemanticModelNextDetailIdentity( )
		fbSemanticModelAppendDetail("CB" + TABCHAR + fbSemanticModelNumber(block) + TABCHAR + fbSemanticModelNumber(phase) + _
			TABCHAR + fbSemanticModelNumber(ordinal))
		fbSemanticModelAppendDetail("CN" + TABCHAR + fbSemanticModelNumber(block) + TABCHAR + fbSemanticModelNumber(item.identity) + TABCHAR + "0")
		if( previous <> 0 ) then hEdge(previous, block, "fallthrough")
		dim byref as ASTNODE node = *item.astnode
		previous = block
		select case node.class
		case AST_NODECLASS_LINK
			dim as SEMANTIC_FLOW_NODE ptr branch = hSequenceTailBranch(item)
			if( branch <> NULL ) then
				fbSemanticModelAppendDetail("K" + TABCHAR + "node" + TABCHAR + fbSemanticModelNumber(item.identity) + _
					TABCHAR + "sequence-tail-branch-node" + TABCHAR + fbSemanticModelNumber(branch->identity))
				hEdge(block, 0, "conditional-label", branch->astnode->op.ex)
			end if
		case AST_NODECLASS_LABEL
			fbSemanticModelAppendDetail("CL" + TABCHAR + fbSemanticModelNumber(phase) + TABCHAR + _
				fbSemanticModelNumber(fbSemanticModelSymbolId(node.sym)) + TABCHAR + fbSemanticModelNumber(block))
		case AST_NODECLASS_BRANCH
			select case node.op.op
			case AST_OP_JMP
				hEdge(block, 0, "label", node.op.ex)
				previous = 0
			case AST_OP_JUMPPTR
				hEdge(block, 0, "unknown-indirect")
				previous = 0
			case AST_OP_RET
				hEdge(block, 0, "subroutine-return")
				previous = 0
			case AST_OP_CALL, AST_OP_CALLPTR
				hEdge(block, 0, "subroutine-call", node.op.ex)
			case else
				hEdge(block, 0, "conditional-label", node.op.ex)
			end select
		case AST_NODECLASS_BOP, AST_NODECLASS_UOP
			if( node.op.ex <> NULL ) then hEdge(block, 0, "conditional-label", node.op.ex)
		case AST_NODECLASS_JMPTB
			if( (node.jmptb.labelcount > 0) andalso (node.jmptb.labels = NULL) ) then
				fbSemanticModelFailAt("flow jump table has no labels")
				exit sub
			end if
			for target as integer = 0 to node.jmptb.labelcount - 1
				hEdge(block, 0, "case-label", node.jmptb.labels[target])
			next
			hEdge(block, 0, "default-label", node.jmptb.deflabel)
			previous = 0
		case AST_NODECLASS_CALL
			dim as string stop_reason
			if( node.sym <> NULL ) then
				if( symbGetProcIsNoReturn(node.sym) ) then
					stop_reason = "known-no-return"
				elseif( (node.l = NULL) and symbGetIsRTL(node.sym) and (node.sym->id.alias <> NULL) ) then
					if( *node.sym->id.alias = FB_RTL_END ) then stop_reason = "runtime-end"
				end if
			end if
			if( len(stop_reason) > 0 ) then
				fbSemanticModelAppendDetail("K" + TABCHAR + "node" + TABCHAR + fbSemanticModelNumber(item.identity) + _
					TABCHAR + "root-flow-stop" + TABCHAR + stop_reason)
				hEdge(block, 0, "procedure-exit")
				previous = 0
			end if
		case AST_NODECLASS_LOAD
			if( node.lod.isres ) then
				fbSemanticModelAppendDetail("K" + TABCHAR + "node" + TABCHAR + fbSemanticModelNumber(item.identity) + _
					TABCHAR + "root-flow-stop" + TABCHAR + "return-value")
				hEdge(block, 0, "procedure-exit")
				previous = 0
			end if
		case AST_NODECLASS_ASM
			hEdge(block, 0, "unknown-assembly")
		end select
		ordinal += 1
	next
	if( previous <> 0 ) then hEdge(previous, 0, "procedure-exit")
end sub

'' end of tooling/semantic-flow.bas
