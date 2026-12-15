'' Project: FreeBASIC compiler - semantic sidecar
'' File: tooling/semantic-nodes.bas
'' Purpose: Describe typed AST node payloads without exposing union layouts.
'' Responsibilities: Export stable node kinds, values, calls, and branch targets.
'' This file intentionally does NOT contain: AST construction or code generation.

#include once "tooling/semantic-private.bi"
#include once "tooling/semantic-blocks.bi"
#include once "tooling/semantic-lifetimes.bi"
#include once "tooling/semantic-temporaries.bi"
#include once "tooling/semantic-loads.bi"
#include once "tooling/semantic-object-operations.bi"

declare sub fbSemanticModelObserveArgumentInput()
declare sub fbSemanticModelObserveCallTargetInput()

'' -------------------------------------------------------------------------
'' Stable node names
'' -------------------------------------------------------------------------

private function hNodeKind(byval kind as AST_NODECLASS) as string
	select case kind
	case AST_NODECLASS_NOP: return "nop"
	case AST_NODECLASS_LOAD: return "load"
	case AST_NODECLASS_ASSIGN: return "assignment"
	case AST_NODECLASS_BOP: return "binary-operator"
	case AST_NODECLASS_UOP: return "unary-operator"
	case AST_NODECLASS_CONV: return "conversion"
	case AST_NODECLASS_ADDROF: return "address-of"
	case AST_NODECLASS_BRANCH: return "branch"
	case AST_NODECLASS_JMPTB: return "jump-table"
	case AST_NODECLASS_CALL: return "call"
	case AST_NODECLASS_CALLCTOR: return "construction"
	case AST_NODECLASS_STACK: return "stack"
	case AST_NODECLASS_MEM: return "memory"
	case AST_NODECLASS_LOOP: return "loop"
	case AST_NODECLASS_COMP: return "comparison"
	case AST_NODECLASS_LINK: return "sequence"
	case AST_NODECLASS_CONST: return "constant"
	case AST_NODECLASS_VAR: return "variable"
	case AST_NODECLASS_IDX: return "index"
	case AST_NODECLASS_FIELD: return "field"
	case AST_NODECLASS_DEREF: return "dereference"
	case AST_NODECLASS_LABEL: return "label"
	case AST_NODECLASS_ARG: return "argument"
	case AST_NODECLASS_OFFSET: return "offset"
	case AST_NODECLASS_DECL: return "declaration"
	case AST_NODECLASS_NIDXARRAY: return "array"
	case AST_NODECLASS_IIF: return "conditional"
	case AST_NODECLASS_LIT: return "literal-text"
	case AST_NODECLASS_ASM: return "assembly"
	case AST_NODECLASS_DATASTMT: return "data"
	case AST_NODECLASS_DBG: return "debug"
	case AST_NODECLASS_BOUNDCHK: return "bounds-check"
	case AST_NODECLASS_PTRCHK: return "pointer-check"
	case AST_NODECLASS_SCOPEBEGIN: return "scope-begin"
	case AST_NODECLASS_SCOPEEND: return "scope-end"
	case AST_NODECLASS_SCOPE_BREAK: return "scope-exit"
	case AST_NODECLASS_TYPEINI: return "initializer"
	case AST_NODECLASS_TYPEINI_PAD: return "initializer-padding"
	case AST_NODECLASS_TYPEINI_ASSIGN: return "initializer-assignment"
	case AST_NODECLASS_TYPEINI_CTORCALL: return "initializer-construction"
	case AST_NODECLASS_TYPEINI_CTORLIST: return "initializer-construction-list"
	case AST_NODECLASS_TYPEINI_SCOPEINI: return "initializer-scope-begin"
	case AST_NODECLASS_TYPEINI_SCOPEEND: return "initializer-scope-end"
	case AST_NODECLASS_PROC: return "procedure"
	case AST_NODECLASS_MACRO: return "runtime-macro"
	case AST_NODECLASS_USTRINDEX: return "unicode-index"
	case else: return "unknown"
	end select
end function

'' A node can emit several K rows. Keep their common wire prefix local
'' to this export so nested observations cannot overwrite the caller's id.
private sub hProperty(byref prefix as const string, byref key as const string, byref value as const string)
	fbSemanticModelAppendDetail(prefix + key + TABCHAR + fbSemanticModelEscape(value))
end sub

private sub hNumber(byref prefix as const string, byref key as const string, byval value as longint)
	'' The decimal formatter emits only a sign and digits.
	fbSemanticModelAppendDetail(prefix + key + TABCHAR + fbSemanticModelNumber(value))
end sub

'' -------------------------------------------------------------------------
'' Class-specific payloads
'' -------------------------------------------------------------------------

private sub hExportPayload(byref node as ASTNODE, byval nodeid as longint, byref prefix as const string)
	'' Bound traversal of both token chains and sparse jump tables.
	const MAX_NODE_ITEMS = 1000000
	if( node.vector <> 0 ) then hNumber(prefix, "vector-width", node.vector)
	'' Read only the union member belonging to this node class. In particular,
	'' conversion flags are not an operator and CALLCTOR is not AST_NODE_CALL.
	select case node.class
	case AST_NODECLASS_CONST
		fbSemanticModelExportValue("node", nodeid, node.dtype, @node.val.value)
		hNumber(prefix, "literal-suffix", abs(node.val.hassuffix <> FALSE))
	case AST_NODECLASS_LOAD
		hNumber(prefix, "result-load", abs(node.lod.isres <> FALSE))
	case AST_NODECLASS_ASM
		'' The parser has already distinguished BASIC symbols from assembler
		'' text. Preserve that sequence without interpreting instructions or
		'' treating registers and assembler-local labels as BASIC references.
		dim as ASTASMTOK ptr token = node.asm.tokhead
		dim as longint ordinal = 0
		do while( (token <> NULL) andalso fbSemanticModelFullEnabled( ) )
			if( ordinal >= MAX_NODE_ITEMS ) then
				fbSemanticModelFailAt("semantic-nodes.bas:98")
				exit sub
			end if
			dim as string token_kind, token_text
			dim as longint token_symbol = 0
			select case token->type
			case AST_ASMTOK_TEXT
				token_kind = "text"
				if( token->text <> NULL ) then token_text = *token->text
			case AST_ASMTOK_SYMB
				token_kind = "symbol"
				token_symbol = fbSemanticModelSymbolId(token->sym)
				if( token_symbol = 0 ) then
					fbSemanticModelFailAt("semantic-nodes.bas:111")
					exit sub
				end if
			case else
				fbSemanticModelFailAt("semantic-nodes.bas:115")
				exit sub
			end select
			fbSemanticModelAppendDetail("ASM" + TABCHAR + fbSemanticModelNumber(nodeid) + _
				TABCHAR + fbSemanticModelNumber(ordinal) + TABCHAR + token_kind + _
				TABCHAR + fbSemanticModelNumber(token_symbol) + TABCHAR + fbSemanticModelEscape(token_text))
			ordinal += 1
			token = token->next
		loop
		hNumber(prefix, "assembly-token-count", ordinal)
		hProperty(prefix, "assembly-effects", "unknown-memory-registers-control")
	case AST_NODECLASS_ASSIGN
		hNumber(prefix, "operator-options", node.op.options)
		hNumber(prefix, "initialization", abs((node.op.options and AST_OPOPT_ISINI) <> 0))
	case AST_NODECLASS_CALL
		dim as string call_kind = "direct"
		if( node.l <> NULL ) then
			if( node.call.semantic_target <> NULL ) then
				call_kind = "virtual"
				fbSemanticModelExportRelation("node", nodeid, node.call.semantic_target, "static-target")
			else
				call_kind = "indirect"
			end if
		elseif( node.call.isrtl ) then
			call_kind = "runtime"
		end if
		hProperty(prefix, "call-kind", call_kind)
		if( call_kind = "indirect" ) then
			'' Preserve the written callee before source snapshots are traversed.
			'' Zero explicitly denotes a lowered target without a source identity.
			hNumber(prefix, "call-pointer-expression", node.l->semantic_expression)
			fbSemanticModelObserveCallTargetInput()
		end if
		hNumber(prefix, "argument-count", node.call.args)
		fbSemanticModelExportRelation("node", nodeid, node.call.tmpres, "result-temporary")
	case AST_NODECLASS_ARG
		'' Passing convention and omitted source arguments are independent.
		'' Capture omission before the optional initializer is cloned, because
		'' its lowered value can be identical to an explicitly supplied value.
		hNumber(prefix, "default-argument", abs(node.arg.semantic_defaulted <> FALSE))
		if( (node.semantic_expression > 0) and (node.arg.semantic_defaulted = FALSE) ) then
			hNumber(prefix, "call-argument-expression", node.semantic_expression)
			fbSemanticModelObserveArgumentInput()
		end if
		select case node.arg.mode
		case FB_PARAMMODE_BYVAL: hProperty(prefix, "passing-mode", "byval")
		case FB_PARAMMODE_BYREF: hProperty(prefix, "passing-mode", "byref")
		case FB_PARAMMODE_BYDESC: hProperty(prefix, "passing-mode", "bydesc")
		case else: hProperty(prefix, "passing-mode", "default")
		end select
		hNumber(prefix, "bytes", node.arg.lgt)
	case AST_NODECLASS_CONV
		hNumber(prefix, "conversion", abs(node.cast.doconv <> FALSE))
		hNumber(prefix, "float-narrowing", abs(node.cast.do_convfd2fs <> FALSE))
		hNumber(prefix, "const-conversion", abs(node.cast.convconst <> FALSE))
	case AST_NODECLASS_VAR
		hNumber(prefix, "byte-offset", node.var_.ofs)
	case AST_NODECLASS_IDX
		hNumber(prefix, "byte-offset", node.idx.ofs)
		hNumber(prefix, "index-scale", node.idx.mult)
	case AST_NODECLASS_DEREF
		hNumber(prefix, "byte-offset", node.ptr.ofs)
	case AST_NODECLASS_OFFSET
		hNumber(prefix, "byte-offset", node.ofs.ofs)
	case AST_NODECLASS_BOP, AST_NODECLASS_UOP, AST_NODECLASS_BRANCH
		hNumber(prefix, "operator-options", node.op.options)
		hNumber(prefix, "left-pointer-arithmetic", abs((node.op.options and AST_OPOPT_LPTRARITH) <> 0))
		hNumber(prefix, "right-pointer-arithmetic", abs((node.op.options and AST_OPOPT_RPTRARITH) <> 0))
		hNumber(prefix, "inverse-branch", abs((node.op.options and AST_OPOPT_DOINVERSE) <> 0))
		'' ADDROF initializes the operator number only. Its unused ex slot
		'' can still contain a previous pool node's payload, not a symbol.
		fbSemanticModelExportRelation("node", nodeid, node.op.ex, "branch-target")
		if( node.class = AST_NODECLASS_BRANCH ) then
			if( node.op.semantic_scope_exit > 0 ) then hNumber(prefix, "native-scope-exit", node.op.semantic_scope_exit)
			select case node.op.op
			case AST_OP_JMP: hProperty(prefix, "branch-kind", "unconditional")
			case AST_OP_JEQ: hProperty(prefix, "branch-kind", "equal")
			case AST_OP_JNE: hProperty(prefix, "branch-kind", "not-equal")
			case AST_OP_JGT: hProperty(prefix, "branch-kind", "greater-than")
			case AST_OP_JLT: hProperty(prefix, "branch-kind", "less-than")
			case AST_OP_JGE: hProperty(prefix, "branch-kind", "greater-or-equal")
			case AST_OP_JLE: hProperty(prefix, "branch-kind", "less-or-equal")
			case AST_OP_CALL: hProperty(prefix, "branch-kind", "subroutine-call")
			case AST_OP_RET: hProperty(prefix, "branch-kind", "subroutine-return")
			case AST_OP_JUMPPTR: hProperty(prefix, "branch-kind", "indirect")
			case AST_OP_CALLPTR: hProperty(prefix, "branch-kind", "indirect-call")
			case else: hProperty(prefix, "branch-kind", "unknown")
			end select
		end if
	case AST_NODECLASS_JMPTB
		fbSemanticModelExportRelation("node", nodeid, node.jmptb.deflabel, "default-target")
		hProperty(prefix, "jump-bias", ltrim(str(node.jmptb.bias)))
		hProperty(prefix, "jump-span", ltrim(str(node.jmptb.span)))
		'' Sparse table pairs are compiler-resolved labels and unsigned values.
		'' Preserve the pairs rather than inventing source IF/CASE expressions.
		if( (node.jmptb.labelcount < 0) orelse (node.jmptb.labelcount > MAX_NODE_ITEMS) ) then
			fbSemanticModelFailAt("semantic-nodes.bas:204")
			exit sub
		end if
		if( (node.jmptb.labelcount > 0) andalso _
			((node.jmptb.values = NULL) orelse (node.jmptb.labels = NULL)) ) then
			fbSemanticModelFailAt("semantic-nodes.bas:209")
			exit sub
		end if
		for index as integer = 0 to node.jmptb.labelcount - 1
			fbSemanticModelAppendDetail("J" + TABCHAR + fbSemanticModelNumber(nodeid) + _
				TABCHAR + fbSemanticModelNumber(index) + TABCHAR + _
				ltrim(str(node.jmptb.values[index])) + TABCHAR + _
				fbSemanticModelNumber(fbSemanticModelSymbolId(node.jmptb.labels[index])))
		next
	case AST_NODECLASS_MEM
		hNumber(prefix, "bytes", node.mem.bytes)
		hNumber(prefix, "fill-byte", node.mem.fillchar)
		select case node.mem.op
		case AST_OP_MEMMOVE: hProperty(prefix, "memory-operation", "move")
		case AST_OP_MEMSWAP: hProperty(prefix, "memory-operation", "swap")
		case AST_OP_MEMFILL: hProperty(prefix, "memory-operation", "fill")
		case AST_OP_STKCLEAR: hProperty(prefix, "memory-operation", "stack-clear")
		case else: hProperty(prefix, "memory-operation", "unknown")
		end select
	case AST_NODECLASS_STACK
		select case node.stack.op
		case AST_OP_PUSH: hProperty(prefix, "stack-operation", "push")
		case AST_OP_POP: hProperty(prefix, "stack-operation", "pop")
		case AST_OP_PUSHUDT: hProperty(prefix, "stack-operation", "push-aggregate")
		case AST_OP_STACKALIGN: hProperty(prefix, "stack-operation", "align")
		case else: hProperty(prefix, "stack-operation", "unknown")
		end select
	case AST_NODECLASS_MACRO
		select case node.op.op
		case AST_OP_VA_START: hProperty(prefix, "macro-operation", "va-start")
		case AST_OP_VA_END: hProperty(prefix, "macro-operation", "va-end")
		case AST_OP_VA_COPY: hProperty(prefix, "macro-operation", "va-copy")
		case AST_OP_VA_ARG: hProperty(prefix, "macro-operation", "va-arg")
		case else: hProperty(prefix, "macro-operation", "unknown")
		end select
	case AST_NODECLASS_LINK
		select case node.link.ret
		case AST_LINK_RETURN_LEFT: hProperty(prefix, "result-edge", "left")
		case AST_LINK_RETURN_RIGHT: hProperty(prefix, "result-edge", "right")
		case else: hProperty(prefix, "result-edge", "none")
		end select
	case AST_NODECLASS_IIF
		fbSemanticModelExportRelation("node", nodeid, node.iif.falselabel, "false-target")
	case AST_NODECLASS_TYPEINI, AST_NODECLASS_TYPEINI_PAD, AST_NODECLASS_TYPEINI_ASSIGN, _
		AST_NODECLASS_TYPEINI_CTORCALL, AST_NODECLASS_TYPEINI_CTORLIST
		hNumber(prefix, "byte-offset", node.typeini.ofs)
		if( node.class = AST_NODECLASS_TYPEINI_CTORLIST ) then
			hNumber(prefix, "element-count", node.typeini.elements)
		else
			hNumber(prefix, "bytes", node.typeini.bytes)
		end if
	case AST_NODECLASS_TYPEINI_SCOPEINI
		hNumber(prefix, "byte-offset", node.typeiniscope.ofs)
		hNumber(prefix, "bytes", node.typeiniscope.bytes)
		hNumber(prefix, "array-initializer", abs(node.typeiniscope.is_array <> FALSE))
	case AST_NODECLASS_TYPEINI_SCOPEEND
		hNumber(prefix, "byte-offset", node.typeiniscope.ofs)
		hNumber(prefix, "bytes", node.typeiniscope.bytes)
	case AST_NODECLASS_LIT
		if( node.lit.text <> NULL ) then hProperty(prefix, "text", *node.lit.text)
	end select
end sub

sub fbSemanticModelExportNodeDetails(byval node as ASTNODE ptr, byval nodeid as longint)
	if( (fbSemanticModelFullEnabled( ) = FALSE) orelse (node = NULL) ) then exit sub
	dim as string prefix = "K" + TABCHAR + "node" + TABCHAR + fbSemanticModelNumber(nodeid) + TABCHAR
	hProperty(prefix, "kind", hNodeKind(node->class))
	fbSemanticModelLoadOrigin(node, nodeid)
	fbSemanticModelCleanupNode(node, nodeid)
	fbSemanticModelLexicalCleanupNode(node, nodeid)
	fbSemanticModelTemporaryNode(node, nodeid)
	fbSemanticModelObjectOperationNode(node, nodeid)
	hExportPayload(*node, nodeid, prefix)
end sub

'' end of tooling/semantic-nodes.bas
