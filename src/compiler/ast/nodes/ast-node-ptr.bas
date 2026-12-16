'' Project: FreeBASIC compiler - typed syntax tree nodes
'' -----------------------------------------
''
'' File: ast/nodes/ast-node-ptr.bas
''
'' Purpose:
''
''     Build and lower AST deref pointer nodes.
''
'' Responsibilities:
''
''     - check operand types and build the node family described below
''     - lower nodes through the common IR and runtime call interfaces
''
'' This file intentionally does NOT contain:
''
''     - token scanning or physical register allocation
''

'' AST deref pointer nodes
'' l = pointer expression; r = NULL
''
'' chng: sep/2004 written [v1ctor]

#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "backend/ir.bi"
#include once "ast/ast.bi"

private sub hRemoveRedundantPtrCheckFromIndex( byval expr as ASTNODE ptr )
	dim as ASTNODE ptr parent = expr

	while( parent->class = AST_NODECLASS_BOP )
		dim as ASTNODE ptr check = parent->l

		if( check->class = AST_NODECLASS_PTRCHK ) then
			dim as ASTNODE ptr baseexpr = check->l

			'' An address-of expression cannot be null. The check can be
			'' discarded even when pointer arithmetic sits between it and
			'' the final dereference.
			if( (baseexpr->class = AST_NODECLASS_ADDROF) or _
			    (baseexpr->class = AST_NODECLASS_OFFSET and baseexpr->ofs.ofs = 0) ) then
				parent->l = baseexpr
				astDelTree( check->r )
				astDelNode( check )
			end if
			exit sub
		end if

		parent = check
	wend
end sub

function astNewDEREF _
	( _
		byval l as ASTNODE ptr, _
		byval dtype as integer, _
		byval subtype as FBSYMBOL ptr, _
		byval ofs as longint _
	) as ASTNODE ptr

	dim as ASTNODE ptr n = any

	if( l <> NULL ) then
		if( dtype = FB_DATATYPE_INVALID ) then
			dtype = typeDeref( astGetFullType( l ) )
			subtype = astGetSubType( l )
		end if

		if( ofs = 0 ) then
			'' skip any casting if they won't do any conversion
			dim as ASTNODE ptr t = astSkipNoConvCAST( l )
			if( t = NULL ) then return NULL

			'' convert *@ to nothing
			dim as integer delchild = any
			select case t->class
			case AST_NODECLASS_ADDROF
				delchild = TRUE

			case AST_NODECLASS_OFFSET
				delchild = (t->ofs.ofs = 0)

			case AST_NODECLASS_PTRCHK

				'' convert *PTRCHK(@expr) to (expr)
				'' Direct address bases are handled here. Pointer-indexing bases
				'' are handled through hRemoveRedundantPtrCheckFromIndex() below.

				if( (t->l <> NULL) andalso _
				    ((t->l->class = AST_NODECLASS_ADDROF) orelse _
				     ((t->l->class = AST_NODECLASS_OFFSET) andalso (t->l->ofs.ofs = 0))) ) then

					'' delete the null ptr check func call
					astDelTree( t->r )

					'' move to ADDROF/OFFSET node
					t = t->l

					delchild = TRUE
				else
					delchild = FALSE
				end if

			case AST_NODECLASS_BOP
				hRemoveRedundantPtrCheckFromIndex( t )
				delchild = FALSE

			case else
				delchild = FALSE
			end select

			''
			if( delchild ) then

				n = t->l

				'' astSkipNoConvCAST() and removing the null pointer check
				'' may have skipped multiple nodes
				'' delete all nodes from L to T (up to but not including N)

				while( l <> n )
					t = l->l
					astDelNode( l )
					l = t
				wend

				astSetType( n, dtype, subtype )
				return n
			end if
		end if

	end if

	'' alloc new node
	n = astNewNode( AST_NODECLASS_DEREF, dtype, subtype )

	n->l = l    '' Can be NULL e.g. if it was a constant
	n->ptr.ofs = ofs

	'' A literal pointer can share the displacement field only when
	'' their sum fits. Keep the original operand on overflow.
	if( (l <> NULL) andalso astIsCONST( l ) ) then
		var delta = astConstGetAsInt64( l )
		if( typeGetSize( FB_DATATYPE_INTEGER ) = typeGetSize( FB_DATATYPE_LONG ) ) then delta = clng( delta )
		if( astIncOffset( n, delta ) ) then
			astDelNode( l )
			n->l = NULL
		end if
	end if

	return n
end function

function astLoadDEREF( byref n as ASTNODE ) as IRVREG ptr
	dim as ASTNODE ptr l = any
	dim as IRVREG ptr v1 = any, vp = any, vr = NULL

	l = n.l
	'' no index? can happen with absolute addresses + ptr typecasting
	if( l = NULL ) then
		if( ast.doemit ) then
			vr = irAllocVRPTR( n.dtype, n.subtype, n.ptr.ofs, NULL )
			vr->vector = n.vector
		end if
		return vr
	end if

	v1 = astLoad( l )

	''
	if( ast.doemit ) then
		'' src is not a reg?
		if( (irIsREG( v1 ) = FALSE) or _
			(typeGetClass(v1->dtype) <> FB_DATACLASS_INTEGER) or _
			(typeGetSize(v1->dtype) <> env.pointersize) ) then

			vp = irAllocVREG( typeAddrOf( n.dtype ), n.subtype )
			irEmitADDR( AST_OP_DEREF, v1, vp )
		else
			vp = v1
		end if

		vr = irAllocVRPTR( n.dtype, n.subtype, n.ptr.ofs, vp )
		vr->vector = n.vector
	end if

	astDelNode( l )

	return vr
end function

'' end of ast/nodes/ast-node-ptr.bas
