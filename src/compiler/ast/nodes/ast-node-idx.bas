'' Project: FreeBASIC compiler - typed syntax tree nodes
'' -----------------------------------------
''
'' File: ast/nodes/ast-node-idx.bas
''
'' Purpose:
''
''     Build and lower AST array index nodes.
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

'' AST array index nodes
'' l = index expression; r = var expression
''
'' chng: sep/2004 written [v1ctor]


#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "backend/ir.bi"
#include once "ast/ast.bi"

function astNewIDX( byval var_ as ASTNODE ptr, byval idx as ASTNODE ptr ) as ASTNODE ptr
	if( var_ = NULL ) then return NULL
	assert( astIsVAR( var_ ) )

	'' alloc new node
	var n = astNewNode( AST_NODECLASS_IDX, var_->dtype, var_->subtype )

	n->l = idx
	n->r = var_
	n->sym = var_->sym
	n->idx.mult = 1
	n->idx.ofs = 0

	return n
end function

function astLoadIDX( byref n as ASTNODE ) as IRVREG ptr
	dim as ASTNODE ptr var_ = any, idx = any
	dim as IRVREG ptr vidx = any, vr = NULL
	dim as FBSYMBOL ptr s = any
	dim as longint ofs = any

	var_ = n.r
	if( var_ = NULL ) then
		return NULL
	end if

	if( var_->sym = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return NULL
	end if

	idx = n.l
	if( idx <> NULL ) then
		vidx = astLoad( idx )
	else
		vidx = NULL
	end if

	if( ast.doemit ) then
		'' ofs * length + difference (non-base 0 indexes) + offset (UDT's offset)
		s = var_->sym

		symbSetIsAccessed( s )

		ofs = n.idx.ofs
		if( symbGetIsDynamic( s ) = FALSE ) then
			ofs += symbGetArrayDiff( s ) + symbGetOfs( s ) + var_->var_.ofs
		else
			s = NULL
		end if

		if( vidx <> NULL ) then
			'' not a reg already? load
			if( irIsREG( vidx ) = FALSE ) then
				irEmitLOAD( vidx )
			end if

			vr = irAllocVRIDX( n.dtype, n.subtype, s, ofs, n.idx.mult, vidx )
		else
			vr = irAllocVRVAR( n.dtype, n.subtype, s, ofs )
		end if

		vr->vector = n.vector
	end if

	astDelNode( idx )
	astDelNode( var_ )

	return vr
end function

'' end of ast/nodes/ast-node-idx.bas
