'' Project: FreeBASIC compiler - typed syntax tree optimization
'' -----------------------------------------
''
'' File: ast/optimize/ast-vectorize.bas
''
'' Purpose:
''
''     Find and combine compatible AST operations for vector emission.
''
'' Responsibilities:
''
''     - rewrite typed trees while preserving side effects and value types
''     - keep folding and vectorization decisions above instruction emission
''
'' This file intentionally does NOT contain:
''
''     - command line handling or runtime library implementation
''

'' AST vectorization
''
'' chng: june/2008 written [bryan]
'' chng: nov/2008 allow singles/doubles mixed expression [bryan]

#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "ast/ast.bi"

'' Module state: vectorization width is established during analysis.
dim shared as integer           vectorWidth
dim shared as integer           maxVectorWidth          '' 2 if doubles are found anywhere, otherwise 4

'' The x86 SSE emitter packs four Singles or two Doubles in one XMM.
const VECTOR_SINGLES = 4
const VECTOR_DOUBLES = 2
const VECTOR_BYTES = VECTOR_SINGLES * sizeof( single )

private function hNodesMatch _
	( _
		byval vn as ASTNODE ptr, _
		byval n as ASTNODE ptr _
	) as integer

	if( (vn = NULL) orelse (n = NULL) ) then return FALSE
	if( vn->class <> n->class ) then
		return FALSE
	end if

	'' A packed instruction applies the same operation to every lane.
	'' Equal node classes alone would allow a SUB to become an ADD.
	if( vn->dtype <> n->dtype ) then return FALSE
	select case as const vn->class
	case AST_NODECLASS_BOP, AST_NODECLASS_UOP, AST_NODECLASS_ADDROF
		if( vn->op.op <> n->op.op ) then return FALSE
		if( vn->op.options <> n->op.options ) then return FALSE
		if( vn->op.ex <> n->op.ex ) then return FALSE
	case AST_NODECLASS_VAR
		if( vn->sym <> n->sym ) then return FALSE
	case AST_NODECLASS_IDX
		if( vn->idx.mult <> n->idx.mult ) then return FALSE
	case AST_NODECLASS_CALL
		'' A call inside a pointer expression must still run once per lane.
		return FALSE
	end select

	if( astIsCONST( vn ) ) then
		if( astGetDataType( vn ) <> astGetDataType( n ) ) then
			return FALSE
		end if

		if( typeGetClass( vn->dtype ) = FB_DATACLASS_FPOINT ) then
			if( astConstGetFloat( vn ) <> astConstGetFloat( n ) ) then
				return FALSE
			end if
		else
			if( astConstGetInt( vn ) <> astConstGetInt( n ) ) then
				return FALSE
			end if
		end if
	end if

	return TRUE
end function

private function hAllowedInVectorize _
	( _
		byval n as ASTNODE ptr, _
		byval deref as integer _
	) as integer

	dim as integer dtype = any

	if( n = NULL ) then return FALSE
	'' Integer address arithmetic is allowed inside a floating-point load.
	if( deref ) then return TRUE

	'' check if this node could possibly be included in the vectorization
	select case as const n->class
	case AST_NODECLASS_BOP
		select case as const n->op.op
		case AST_OP_ADD, AST_OP_SUB, AST_OP_MUL, AST_OP_DIV, AST_OP_ASSIGN
			return TRUE
		end select

	case AST_NODECLASS_UOP
		if( n->op.op = AST_OP_SWZ_REPEAT ) then return TRUE

	case AST_NODECLASS_ASSIGN, AST_NODECLASS_LOAD
		return TRUE

	case AST_NODECLASS_CONV, AST_NODECLASS_CONST
		dtype = ( n->dtype And FB_DT_TYPEMASK )
		if( dtype = FB_DATATYPE_SINGLE ) then return TRUE
		if( dtype = FB_DATATYPE_DOUBLE ) then
			maxVectorWidth = VECTOR_DOUBLES
			return TRUE
		end if

	case AST_NODECLASS_VAR, AST_NODECLASS_FIELD
		if( n->sym = NULL ) then return FALSE
		dtype = n->sym->typ and FB_DT_TYPEMASK
		select case as const dtype
		case FB_DATATYPE_SINGLE
			return TRUE
		case FB_DATATYPE_DOUBLE
			maxVectorWidth = VECTOR_DOUBLES
			return TRUE
		case FB_DATATYPE_STRUCT
			return (n->class = AST_NODECLASS_VAR)
		end select

	case AST_NODECLASS_DEREF, AST_NODECLASS_ADDROF, AST_NODECLASS_IDX
		return TRUE
	case else
		exit select

	end select

	return FALSE

end function


'' An address can contain another load.  Only the outer displacement may
'' differ.  A different offset on a pointer variable selects a different
'' base address, even if the sum of the offsets looks consecutive.
private function hGetVarDistance _
	( _
		byval vn as ASTNODE ptr, _
		byval n as ASTNODE ptr, _
		byref offset as integer _
	) as integer

	dim as integer have_address = FALSE
	offset = 0
	do while( (vn <> NULL) andalso (n <> NULL) )
		if( vn->class <> n->class ) then return FALSE
		dim as longint first_ofs = any, next_ofs = any
		select case as const vn->class
		case AST_NODECLASS_DEREF
			first_ofs = vn->ptr.ofs
			next_ofs = n->ptr.ofs
		case AST_NODECLASS_IDX
			first_ofs = vn->idx.ofs
			next_ofs = n->idx.ofs
		case AST_NODECLASS_VAR
			first_ofs = vn->var_.ofs
			next_ofs = n->var_.ofs
		case else
			vn = vn->l
			n = n->l
			continue do
		end select

		if( have_address ) then
			if( next_ofs <> first_ofs ) then return FALSE
		else
			'' AST displacements are 64-bit even on a 32-bit host.
			'' Order them before unsigned subtraction to avoid signed overflow.
			if( next_ofs < first_ofs ) then return FALSE
			var distance = culngint( next_ofs ) - culngint( first_ofs )
			if( distance > VECTOR_BYTES ) then return FALSE
			offset = cint( distance )
			have_address = TRUE
		end if
		vn = vn->l
		n = n->l
	loop
	return (vn = n)
end function


'' skip any added nodes, as they couldn't possibly be in the new node
'' possible nodes to check: SWZ_REPEAT and HADD
''::::
private function hSkipNewNodes _
	( _
		byval n as ASTNODE ptr, _
		byval doMerge as integer _
	) as ASTNODE ptr

	dim as ASTNODE ptr oldNode = any

	do while( n <> NULL )
		oldnode = n
		if( n->class = AST_NODECLASS_UOP ) then
			if( ( n->op.op = AST_OP_SWZ_REPEAT ) or ( n->op.op = AST_OP_HADD ) ) then
				if( doMerge ) then
					n->vector = iif( n->vector = 0, 2, n->vector + 1)
				end if
				n = n->l
			end if
		end if
		if( oldnode = n ) then
			exit do
		end if
	loop

	return n

end function


''::::
private function hCheckLoad _
	( _
		byval vn as ASTNODE ptr, _
		byval n as ASTNODE ptr, _
		byval deref as integer _
	) as integer

	'' it's okay if they're both done
	if( ( vn = NULL ) andalso ( n = NULL ) ) then return TRUE

	'' not okay if only one is done
	if( ( vn = NULL ) orelse ( n = NULL ) ) then return FALSE

	vn = hSkipNewNodes( vn, FALSE )
	if( vn = NULL ) then return FALSE

	if( ( vn->class = AST_NODECLASS_DEREF ) or ( vn->class = AST_NODECLASS_IDX ) ) then
		deref = TRUE
	end if

	if( hAllowedInVectorize( vn, deref ) = FALSE ) then
		return FALSE
	end if

	if( hNodesMatch( vn, n ) = FALSE ) then
		return FALSE
	end if


	if( hCheckLoad( vn->l, n->l, deref ) = FALSE ) then return FALSE
	if( hCheckLoad( vn->r, n->r, deref ) = FALSE ) then return FALSE

	return TRUE

end function


''::::
private sub hInsertSwizzle _
	( _
		byval n as ASTNODE ptr _
	)

	dim as ASTNODE ptr swznode = NULL, varNode = NULL

	'' do a swizzle load of the scalar var
	varNode = astNewNode( AST_NODECLASS_NOP, FB_DATATYPE_INVALID, NULL )
	*varNode = *n

	swznode = astNewUOP( AST_OP_SWZ_REPEAT, varNode )
	*n = *swznode
	n->vector = 2

	n->l = varNode
	varNode->vector = 0

	astDelNode( swznode )

end sub


''::::
private function hVectorizeNode _
	( _
		byval n as ASTNODE ptr, _
		byval dist as integer _
	) as ASTNODE ptr

	if( n = NULL ) then return n

	if( (n->class = AST_NODECLASS_UOP) or (n->class = AST_NODECLASS_BOP) or (dist <> 0) ) then
		n->vector = iif( n->vector = 0, 2, n->vector + 1 )
	else
		n->vector = 0
	end if

	return n

end function


'' ::::
'' check if the deref points to a floating-point variable.
'' following the left nodes of the tree, the first variable encountered is the pointer
private function hCheckDerefVar _
	( _
		byval n as ASTNODE ptr, _
		byref dtype as integer _
	) as integer

	do while( n <> NULL )
		select case n->class
		case AST_NODECLASS_CONV
			'' The outer conversion sets the type of the loaded value.
			dtype = n->dtype and FB_DT_TYPEMASK
		case AST_NODECLASS_VAR, AST_NODECLASS_FIELD
			if( n->sym = NULL ) then return FALSE
			dtype = n->sym->typ and FB_DT_TYPEMASK
		case else
			n = n->l
			continue do
		end select
		return (dtype = FB_DATATYPE_SINGLE) or (dtype = FB_DATATYPE_DOUBLE)
	loop
	return FALSE

end function


'' ::::
'' check if the array variable is a floating-point variable
private function hCheckArrayVar _
	( _
		byval n as ASTNODE ptr, _
		byref dtype as integer _
	) as integer

	if( n = NULL ) then return FALSE
	if( n->class <> AST_NODECLASS_VAR ) then return FALSE
	if( n->sym = NULL ) then return FALSE
	dtype = n->sym->typ and FB_DT_TYPEMASK
	return (dtype = FB_DATATYPE_SINGLE) or (dtype = FB_DATATYPE_DOUBLE)
end function


''::::
private function hCheckMemOffset _
	( _
		byval vectorNode as ASTNODE ptr, _
		byval offset as integer, _
		byval dtype as FB_DATATYPE _
	) as integer

	if( vectorNode = NULL ) then return FALSE
	dim as integer needOffset = 0

	'' calc required distance of memory offsets
	if( vectorNode->vector ) then
		if( vectorNode->vector > vectorWidth ) then vectorWidth = vectorNode->vector
		needOffset = ( vectorWidth * typeGetSize( dtype ) )
	else
		needOffset = typeGetSize( dtype )
	end if


	if( ( dtype = FB_DATATYPE_SINGLE ) orelse ( dtype = FB_DATATYPE_DOUBLE ) ) then

		'' if node has already been vectorized, offset must be greater than 0.

		'' advanced swizzling not supported yet
		if( ( vectorNode->vector ) and ( offset = 0 ) ) then
			return FALSE
		end if

		if( ( offset <> needOffset ) andalso ( offset <> 0 ) ) then
			return FALSE
		end if
	end if
	return TRUE
end function


''::::
private function hGetAssignDataType _
	( _
		byval n as ASTNODE ptr _
	) as FB_DATATYPE

	if( n = NULL ) then return 0

	select case n->class
		case AST_NODECLASS_CONV
			return ( n->dtype And FB_DT_TYPEMASK )
		case AST_NODECLASS_VAR, AST_NODECLASS_FIELD
			return ( n->sym->typ And FB_DT_TYPEMASK )

		case else
			return hGetAssignDataType( n->l )
	end select
end function


''::::
'' vectorNode is the (potentially) vectorized tree.
'' n is checked against vectorNode to possibly be removed.

private function hMergeNode _
	( _
		byval vectorNode as ASTNODE ptr, _
		byval n as ASTNODE ptr, _
		byval doMerge as integer _
	) as integer

	'' Arithmetic nodes do not use a memory distance, but still pass it by value.
	dim as integer offset = 0, needOffset = 0
	dim as integer dtype = any

	'' Missing operands must match on both sides.  The second tree
	'' is discarded after a successful merge.
	if( (n = NULL) orelse (vectorNode = NULL) ) then return (n = vectorNode)

	'' ignore any nodes that have been added
	vectorNode = hSkipNewNodes( vectorNode, doMerge )
	if( vectorNode = NULL ) then return FALSE

	if( doMerge = 0 ) then
		if( hNodesMatch( vectorNode, n ) = FALSE ) then
			return FALSE
		end if

		if( hAllowedInVectorize( vectorNode, FALSE ) = FALSE ) then
			return FALSE
		end if
	end if

	'' ASSIGN is usually the starting point in the search of vectorizable trees.
	'' make sure the assigns are in contiguous memory locations
	if( vectorNode->class = AST_NODECLASS_ASSIGN ) then
		dtype = hGetAssignDataType( vectorNode )

		if( hGetVarDistance( vectorNode, n, offset ) = FALSE ) then return FALSE

		if( vectorNode->vector ) then
			if( vectorNode->vector > vectorWidth ) then vectorWidth = vectorNode->vector
			needOffset = ( vectorWidth * typeGetSize( dtype ) )
		else
			needOffset = typeGetSize( dtype )
		end if

		if( offset <> needOffset ) then
			return FALSE
		end if
	end if

	'' cap the vector width
	if( vectorNode->vector = maxVectorWidth ) then
		return FALSE
	end if

	if( vectorNode->class = AST_NODECLASS_FIELD ) then
		if( doMerge = FALSE ) then
			if( hCheckLoad( vectorNode, n, FALSE ) = FALSE ) then
				return FALSE
			end if
		end if

		if( hGetVarDistance( vectorNode, n, offset ) = FALSE ) then return FALSE

		dtype = vectorNode->sym->typ And FB_DT_TYPEMASK
		if( hCheckMemOffset( vectorNode, offset, dtype ) = FALSE ) then
			return FALSE
		end if

		if( doMerge ) then
			if( ( offset = 0 ) andalso ( vectorWidth = 0 ) ) then
				hInsertSwizzle vectorNode
			else
				hVectorizeNode vectorNode, offset
			end if
		end if

		return TRUE
	end if

	if( ( vectorNode->class = AST_NODECLASS_DEREF ) or ( vectorNode->class = AST_NODECLASS_IDX ) ) then
		if( doMerge = FALSE ) then
			if( hCheckLoad( vectorNode, n, TRUE ) = FALSE ) then
				return FALSE
			end if
		end if

		if( vectorNode->class = AST_NODECLASS_DEREF ) then
			'' check if the deref points to a float
			if( hCheckDerefVar( vectorNode->l, dtype ) = FALSE ) then
				return FALSE
			end if
		else
			'' check if the array is of floats
			if( hCheckArrayVar( vectorNode->r, dtype ) = FALSE ) then
				return FALSE
			end if
		end if

		'' it points to a float; get the distance (pointer address) between the pointers
		if( hGetVarDistance( vectorNode, n, offset ) = FALSE ) then return FALSE

		if( hCheckMemOffset( vectorNode, offset, dtype ) = FALSE ) then
			return FALSE
		end if

		if( doMerge ) then
			if( ( offset = 0 ) andalso ( vectorWidth = 0 ) ) then
				hInsertSwizzle vectorNode
			else
				hVectorizeNode vectorNode, offset
			end if
		end if
		return TRUE
	end if

	if( vectorNode->class = AST_NODECLASS_VAR ) then
		if( doMerge = FALSE ) then
			if( hCheckLoad( vectorNode, n, FALSE ) = FALSE ) then
				return FALSE
			end if
		end if

		if( doMerge ) then
			if( vectorWidth = 0 ) then
				hInsertSwizzle vectorNode
			end if
		end if

		return TRUE
	end if

	if( vectorNode->class = AST_NODECLASS_CONST ) then
		dtype = ( n->dtype And FB_DT_TYPEMASK )
		if( ( dtype = FB_DATATYPE_SINGLE ) orelse ( dtype = FB_DATATYPE_DOUBLE ) ) then
			'' constants always get swizzled
			if( doMerge ) then
				if( vectorWidth = 0 ) then
					hInsertSwizzle vectorNode
				end if
			end if
		else
			return FALSE
		end if

		return TRUE
	end if

	if( doMerge ) then
		hVectorizeNode vectorNode, offset
	end if

	if( hMergeNode( vectorNode->l, n->l, doMerge ) = FALSE ) then return FALSE
	if( hMergeNode( vectorNode->r, n->r, doMerge ) = FALSE ) then return FALSE
	return TRUE
end function


''::::
private function hIsVectorizable _
	( _
		byval n as ASTNODE ptr _
	) as integer

	if( n = NULL ) then return FALSE
	return (n->class = AST_NODECLASS_ASSIGN)
end function



''::::
private function astIntraTreeVectorize _
	( _
		byval n as ASTNODE ptr _
	) as integer

	dim as ASTNODE ptr l = any
	dim as integer changed = FALSE

	if( n = NULL ) then return FALSE

	if( n->class = AST_NODECLASS_BOP ) then
		if( n->op.op = AST_OP_ADD ) then

			'' test if nodes can be merged / vectorized
			'' careful, maxVectorWidth & vectorWidth are shared
			maxVectorWidth = VECTOR_SINGLES
			vectorWidth = 0

			if( hMergeNode( n->l, n->r, FALSE ) ) then

				'' go ahead and do the merge / vectorize
				''
				maxVectorWidth = VECTOR_SINGLES
				vectorWidth = 0
				hMergeNode( n->l, n->r, TRUE )

				'' n    = AST_OP_ADD, can be removed
				'' n->l = vectorized node or an existing AST_OP_HADD
				'' n->r = can be discarded

				assert( n->l )

				l = n->l

				'' check for multiple AST_OP_HADD's
				if( l->class = AST_NODECLASS_UOP ) then
					if( l->op.op = AST_OP_HADD ) then

						'' replace the callers node
						*n = *l

						assert( n->l )
						assert( n->l->vector <> 0 )

						'' copy the new value of the vector to AST_OP_HADD node
						n->vector = n->l->vector

						'' remove this node
						astDelNode( l )
						return TRUE
					end if
				end if

				'' n    = AST_OP_ADD, can be replaced
				'' n->l = vectorized node
				'' n->r = can be discarded
				assert( n->l )

				astDelTree( n->r )
				n->r = NULL
				n->class = AST_NODECLASS_UOP
				n->op.op = AST_OP_HADD
				n->vector = n->l->vector

				return TRUE
			end if
		end if
	end if
	if( astIntraTreeVectorize( n->l ) = TRUE ) then
		changed = TRUE
	end if

	if( astIntraTreeVectorize( n->r ) = TRUE ) then
		changed = TRUE
	end if

	return changed
end function


private function hGetNextTree _
	( _
		byval n as ASTNODE ptr _
	) as ASTNODE ptr

	'' A label can be entered without executing the preceding assignment.
	'' Keep each merge inside a straight-line sequence of expressions.
	do while( n <> NULL )
		select case n->class
		case AST_NODECLASS_DBG, AST_NODECLASS_NOP
			n = n->next
		case else
			exit do
		end select
	loop
	return n
end function

''  handle the variable initializer
private function hCheckLink _
	( _
		byval n as ASTNODE ptr _
	) as integer

	if( n = NULL ) then return FALSE
	if( n->class <> AST_NODECLASS_LINK ) then return FALSE
	if( (n->l = NULL) orelse (n->r = NULL) ) then return FALSE
	return (n->l->class = AST_NODECLASS_DECL) and (n->r->class = AST_NODECLASS_ASSIGN)
end function

''::::
'' compare treeA against treeB to see if they can be combined into vector operations.
'' if vectorization can be done, the ops in treeA are turned to vector ops and treeB is deleted.

sub astProcVectorize _
	( _
		byval p as ASTNODE ptr _
	)

	dim as ASTNODE ptr treeA = any, treeB = any, nodeA = any, nodeB = any, prev = any, nxt = any
	dim as integer intraTree = any, parallelA = any, parallelB = any, doNext = any

	treeA = hGetNextTree( p )

	do

		if( treeA = NULL ) then exit do

		nodeA = NULL
		parallelA = FALSE
		if( hCheckLink( treeA ) = TRUE ) then
			nodeA = treeA->r
		elseif( hIsVectorizable( treeA ) = TRUE ) then
			nodeA = treeA
			parallelA = TRUE
		end if

		maxVectorWidth = VECTOR_SINGLES
		vectorWidth = 0

		treeB = treeA
		do

			treeB = hGetNextTree( treeB->next )

			intraTree = FALSE
			parallelB = FALSE
			nodeB = NULL

			if( ( treeB = NULL ) orelse ( parallelA = FALSE ) )then
				intraTree = TRUE
			else
				if( hIsVectorizable( treeB ) = TRUE ) then
					parallelB = TRUE
					nodeB = treeB
				else
					intraTree = TRUE
				end if
			end if

			doNext = TRUE
			if( parallelA and parallelB ) then
				if( hMergeNode( nodeA, nodeB, FALSE ) ) then
					vectorWidth = 0
					hMergeNode( nodeA, nodeB, TRUE )

					prev = treeB->prev
					nxt = treeB->next

					astDelTree treeB
					treeB = astNewNOP()
					treeB->prev = prev
					treeB->next = nxt

					treeB->prev->next = treeB
					if( treeB->next ) then
						treeB->next->prev = treeB
					end if
					doNext = FALSE
				else
					intraTree = TRUE
				end if
			end if

			if( ( intraTree = TRUE ) and ( env.clopt.vectorize >= FB_VECTORIZE_INTRATREE ) ) then
				maxVectorWidth = VECTOR_SINGLES
				vectorWidth = 0
				'' Repeat the pass until it no longer rewrites this expression tree.
				do
					if( astIntraTreeVectorize( nodeA ) = FALSE ) then exit do
				loop
			end if

			if( treeB = NULL ) then exit do, do
			if( doNext ) then
				treeA = treeB
				exit do
			end if
			'' After a merge treeB is the replacement NOP.  The
			'' loop head advances from it to the next candidate.
		loop
	loop

end sub

'' end of ast/optimize/ast-vectorize.bas
