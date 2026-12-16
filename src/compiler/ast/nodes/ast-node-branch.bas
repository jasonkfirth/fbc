'' Project: FreeBASIC compiler - typed syntax tree nodes
'' -----------------------------------------
''
'' File: ast/nodes/ast-node-branch.bas
''
'' Purpose:
''
''     Build and lower AST branch nodes (including jump tables).
''
'' Responsibilities:
''
''     - check operand types and build the node family described below
''     - lower nodes through the common IR and runtime call interfaces
''
'' Ownership:
''
''     Returned AST trees belong to the caller. Child nodes attached to a branch,
''     loop, or jump table are owned by that node. Jump-table values and labels
''     are copied into the node and released after loading or when discarded.

'' This file intentionally does NOT contain:
''
''     - token scanning or physical register allocation
''

'' AST branch nodes (including jump tables)
''
'' chng: sep/2004 written [v1ctor]


#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "backend/ir.bi"
#include once "ast/ast.bi"

'':::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::
'' branches (l = link to the stream to be also flushed, if any; r = NULL)
'':::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::

'':::::
function astNewBRANCH _
	( _
		byval op as integer, _
		byval label as FBSYMBOL ptr, _
		byval l as ASTNODE ptr _
	) as ASTNODE ptr

	dim as ASTNODE ptr n = any
	dim as integer dtype = any

	if( l = NULL ) then
		dtype = FB_DATATYPE_INVALID
	else
		dtype = astGetFullType( l )
	end if

	'' alloc new node
	n = astNewNode( AST_NODECLASS_BRANCH, dtype )
	function = n

	n->l = l
	n->op.op = op
	n->op.ex = label
	n->op.options = AST_OPOPT_ALLOCRES
	n->op.semantic_scope_exit = 0

end function

'':::::
function astLoadBRANCH _
	( _
		byref n as ASTNODE _
	) as IRVREG ptr

	dim as ASTNODE ptr l = any
	dim as IRVREG ptr vr = any

	l  = n.l

	if( l <> NULL ) then
		vr = astLoad( l )
		astDelNode( l )
	else
		vr = NULL
	end if

	if( ast.doemit ) then
		'' pointer?
		if( n.op.ex = NULL ) then
			'' jump or call?
			select case n.op.op
			case AST_OP_JUMPPTR
				irEmitJUMPPTR( vr )
			case AST_OP_RET
				irEmitRETURN( 0 )
			case else
				errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
			end select
		else
			irEmitBRANCH( n.op.op, n.op.ex )
		end if
	end if

	function = vr

end function

function astCopyJumpTable _
	( _
		byref table as AST_NODE_JMPTB, _
		byval values as ulongint ptr, _
		byval labels as FBSYMBOL ptr ptr _
	) as integer

	'' A shallow node copy still points at its source arrays. Detach
	'' both pointers before validating, including on a failed clone.
	table.values = NULL
	table.labels = NULL

	'' CASE ELSE alone has no entries and needs no allocation.
	if( table.labelcount = 0 ) then return TRUE
	if( (values = NULL) orelse (labels = NULL) ) then return FALSE

	'' xcallocate takes a signed host-sized byte count.
	const maxbytes as integer = (not cuint( 0 )) shr 1
	if( (table.labelcount < 0) orelse _
	    (table.labelcount > maxbytes \ sizeof( *values )) orelse _
	    (table.labelcount > maxbytes \ sizeof( *labels )) ) then return FALSE

	'' Dense emitters walk the keys just once. Each offset must name
	'' exactly one slot, and holes are filled with the default label.
	for i as integer = 0 to table.labelcount - 1
		if( (labels[i] = NULL) orelse (values[i] > table.span) ) then return FALSE
		if( (i > 0) andalso (values[i] <= values[i - 1]) ) then return FALSE
	next

	table.values = xcallocate( sizeof( *values ) * table.labelcount )
	table.labels = xcallocate( sizeof( *labels ) * table.labelcount )
	for i as integer = 0 to table.labelcount - 1
		table.values[i] = values[i]
		table.labels[i] = labels[i]
	next
	return TRUE
end function

function astLoadJMPTB( byref n as ASTNODE ) as IRVREG ptr
	dim as IRVREG ptr v1 = any

	v1 = astLoad( n.l )
	astDelNode( n.l )

	if( ast.doemit ) then
		irEmitJMPTB( v1, n.sym, n.jmptb.values, n.jmptb.labels, _
		             n.jmptb.labelcount, n.jmptb.deflabel, _
		             n.jmptb.bias, n.jmptb.span )
	end if

	function = NULL
end function

'' The constant constructor stores signed LONGINT bits. The selector's
'' unsigned type controls arithmetic, including biases above 2^63 - 1.
'' Pre-calculate -bias * sizeof(ptr) as Long value, because the offset in an
'' x86 IDX expression is signed 32bit.
private function hPrecalcBiasOffset( byval bias as ulongint, byval dtype as integer ) as longint
	astBeginHideWarnings( )
	var t = astNewCONSTi( clngint( bias ), dtype )
	t = astNewUOP( AST_OP_NEG, t )
	t = astNewBOP( AST_OP_MUL, t, astNewCONSTi( env.pointersize, dtype ) )
	function = astConstFlushToInt( t, FB_DATATYPE_LONG )
	astEndHideWarnings( )
end function

function astBuildJMPTB _
	( _
		byval tempvar as FBSYMBOL ptr, _
		byval values1 as ulongint ptr, _
		byval labels1 as FBSYMBOL ptr ptr, _
		byval labelcount as integer, _
		byval deflabel as FBSYMBOL ptr, _
		byval bias as ulongint, _
		byval span as ulongint _
	) as ASTNODE ptr

	dim as ASTNODE ptr tree = any
	static as FBARRAYDIM dTB(0)
	dim as FBSYMBOL ptr tbsym = any

	if( (tempvar = NULL) orelse (deflabel = NULL) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return NULL
	end if
	var dtype = symbGetType( tempvar )
	assert( (dtype = FB_DATATYPE_UINT) or _
	        (dtype = FB_DATATYPE_ULONGINT) )

	tree = NULL

	'' C and GAS64 consume the selector temporary even for an empty table.
	if( (labelcount = 0) andalso _
	    ((env.clopt.backend = FB_BACKEND_GAS) or (env.clopt.backend = FB_BACKEND_LLVM)) ) then
		return astNewBRANCH( AST_OP_JMP, deflabel )
	end if

	dim as AST_NODE_JMPTB table
	table.labelcount = labelcount
	table.deflabel = deflabel
	table.bias = bias
	table.span = span
	if( astCopyJumpTable( table, values1, labels1 ) = FALSE ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return NULL
	end if

	''
	'' For the ASM backend, the checks and the jump are emitted separately,
	'' so the normal x86 backend code generation & register allocation
	'' can be re-used.
	''
	'' For the C and LLVM backends, the irEmitJMPTB() handles it all,
	'' because for C it's easy to enough to implement the checks "manually"
	'' and for the LLVM backend the LLVM instructions do it already anyways.
	''
	'' This means for the ASM backend we need to add a symbol representing
	'' the jump table, so we can do a VAR access on it. It won't be emitted
	'' like normal vars though, it just makes the jump table's label name
	'' available/known to the AST. This wouldn't be needed if the x86
	'' backend generated the checking code automatically, because then the
	'' jump table's name would be needed there (internally) only, not here
	'' in the AST.
	''
	if( env.clopt.backend = FB_BACKEND_GAS ) then
		tbsym = symbAddVar( symbUniqueLabel( ), NULL, _
		                    typeAddrOf( FB_DATATYPE_VOID ), NULL, 0, _
		                    0, dTB(), FB_SYMBATTRIB_SHARED )

		'' Prevent the jumptb symbol from being emitted
		symbSetIsJumpTb( tbsym )

		'' It shouldn't have an array descriptor, because it would never be used
		assert( symbGetArrayDescriptor( tbsym ) = NULL )

		'' if( expr < minval or expr > maxval ) then goto deflabel
		'' optimised to:
		'' if( cunsg(expr - bias) > (span) ) then goto deflabel
		tree = astNewLINK( tree, _
			astNewBOP( AST_OP_GT, _
				astNewBOP( AST_OP_SUB, _
					astNewVAR( tempvar ), _
					astNewCONSTi( clngint( bias ), dtype ) ), _
				astNewCONSTi( clngint( span ), dtype ), _
				deflabel, AST_OPOPT_NONE ), AST_LINK_RETURN_NONE )

		'' Do
		''    goto table[expr - bias]
		'' by using an IDX
		''    goto [table  +  expr * sizeof(ptr)  +  -bias * sizeof(ptr)]
		''    goto [table + expr*4 + 16]
		''    goto [table + expr*4 - 16]
		'' instead of DEREF-BOP-ADDROF (IDX gives better code currently).
		tree = astNewLINK( tree, _
			astNewBRANCH( AST_OP_JUMPPTR, NULL, _
				astNewIDX( _
					astNewVAR( tbsym, hPrecalcBiasOffset( bias, dtype ) ), _
					astNewBOP( AST_OP_MUL, _
						astNewVAR( tempvar ), _
						astNewCONSTi( env.pointersize, dtype ) ) ) ), AST_LINK_RETURN_NONE )
	else
		tbsym = NULL
	end if

	var selector = astNewVAR( tempvar )
	var node = astNewNode( AST_NODECLASS_JMPTB, FB_DATATYPE_INVALID )
	node->l = selector
	node->sym = tbsym
	node->jmptb = table
	return astNewLINK( tree, node, AST_LINK_RETURN_NONE )
end function

function astNewLOOP _
	( _
		byval label as FBSYMBOL ptr, _
		byval tree as ASTNODE ptr _
	) as ASTNODE ptr

	dim as ASTNODE ptr n = any

	n = astNewNode( AST_NODECLASS_LOOP, FB_DATATYPE_INVALID )
	function = n

	n->l = tree
	n->op.ex = label

	'' just faking something, so it's safe to handle LOOPs in the same
	'' context like BRANCH nodes
	n->op.op = AST_OP_FOR
	n->op.options = 0

end function

function astLoadLOOP( byref n as ASTNODE ) as IRVREG ptr
	astLoad( n.l )
	astDelNode( n.l )
	function = NULL
end function

'' end of ast/nodes/ast-node-branch.bas
