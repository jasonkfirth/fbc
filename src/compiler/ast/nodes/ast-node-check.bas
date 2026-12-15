'' Project: FreeBASIC compiler - typed syntax tree nodes
'' -----------------------------------------
''
'' File: ast/nodes/ast-node-check.bas
''
'' Purpose:
''
''     Build and lower AST bound and null-pointer checking nodes.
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

'' AST bound and null-pointer checking nodes
''
'' chng: sep/2004 written [v1ctor]


#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "backend/ir.bi"
#include once "runtime/rtl.bi"
#include once "ast/ast.bi"
#include once "tooling/semantic-loads.bi"
#include once "lexer/lex.bi"

'':::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::
'' Bounds checking (l = index; r = call to checking func(lb, ub))
'':::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::

function astNewBOUNDCHK _
	( _
		byval l as ASTNODE ptr, _
		byval lb as ASTNODE ptr, _
		byval ub as ASTNODE ptr, _
		byval linenum as integer, _
		byval filename as zstring ptr, _
		byval sym as FBSYMBOL ptr _
	) as ASTNODE ptr

	dim as ASTNODE ptr n = any, arrayexpr = NULL

	'' The parser transfers the index and both bounds to this node.
	'' A dimension check supplies neither bound.
	if( (l = NULL) orelse (sym = NULL) orelse ((lb = NULL) xor (ub = NULL)) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		astDelTree( l )
		astDelTree( lb )
		astDelTree( ub )
		return NULL
	end if

	'' no lower / upper bound? then it's a dimensions check
	if( (lb = NULL) andalso (ub = NULL) ) then
		'' Field? don't check dimension at runtime because
		'' dimension mismatch should have been caught
		'' at compile time
		if( symbIsField( sym )  ) then
			return l
		else
			arrayexpr = astNewNIDXARRAY( astNewVAR( sym ) )
		end if

	else
		'' Partial folding would replace a runtime limit with a constant.
		if( astIsCONST( lb ) <> astIsCONST( ub ) ) then
			errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
			astDelTree( l )
			astDelTree( lb )
			astDelTree( ub )
			return NULL
		end if

		'' CONST l/ubound?
		if( astIsCONST( lb ) ) then
			'' CONST index?
			if( astIsCONST( l ) ) then
				var out_of_bounds = (astConstGetInt( l ) < astConstGetInt( lb )) or _
				                     (astConstGetInt( l ) > astConstGetInt( ub ))
				astDelNode( lb )
				astDelNode( ub )
				if( out_of_bounds ) then
					'' The caller replaces the rejected index during recovery.
					astDelNode( l )
					return NULL
				end if
				return l
			end if

			'' 0? Delete it so rtlArrayBoundsCheck() will use fb_ArraySngBoundChk()
			if( astConstGetInt( lb ) = 0 ) then
				astDelNode( lb )
				lb = NULL
			end if
		end if
	end if

	'' alloc new node
	n = astNewNode( AST_NODECLASS_BOUNDCHK, l->dtype, l->subtype )

	n->l = l

	n->sym = symbAddTempVar( l->dtype, l->subtype )

	'' check must be done using a function because calling ErrorThrow
	'' would spill used regs only if it was called, causing wrong
	'' assumptions after the branches
	n->r = rtlArrayBoundsCheck( astNewVAR( n->sym ), arrayexpr, lb, ub, linenum, filename, sym->id.name )
	return n
end function

'':::::
function astLoadBOUNDCHK _
	( _
		byref n as ASTNODE _
	) as IRVREG ptr

	dim as ASTNODE ptr l = any, r = any, t = any
	dim as FBSYMBOL ptr label = any
	dim as IRVREG ptr vr = any

	l = n.l
	r = n.r

	if( (l = NULL) orelse (r = NULL) ) then
		return NULL
	end if

	'' assign to a temp, can't reuse the same vreg or registers could
	'' be spilled as IR can't handle inter-blocks
	t = astNewASSIGN( astNewVAR( n.sym ), l, AST_OPOPT_ISINI )
	astLoad( t )
	astDelNode( t )

	vr = astLoad( r )
	astDelNode( r )

	if( ast.doemit ) then
		'' handler = boundchk( ... ): if handler <> NULL then handler( )
		label = symbAddLabel( NULL )
		irEmitBOP( AST_OP_EQ, _
		           vr, _
		           irAllocVRIMM( FB_DATATYPE_INTEGER, NULL, 0 ), _
		           NULL, _
		           label, IR_EMITOPT_NONE )
		irEmitJUMPPTR( vr )
		irEmitLABELNF( label )
		fbSemanticModelLoadCheck("bounds-or-dimensions", label)
	end if

	''
	'' re-load, see above
	t = astNewVAR( n.sym )
	vr = astLoad( t )
	astDelNode( t )
	return vr

end function

function astBuildBOUNDCHK _
	( _
		byval expr as ASTNODE ptr, _
		byval lb as ASTNODE ptr, _
		byval ub as ASTNODE ptr, _
		byval sym as FBSYMBOL ptr _
	) as ASTNODE ptr
	function = astNewBOUNDCHK( expr, lb, ub, lexLineNum( ), env.inf.name, sym )
end function

'':::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::
'' null pointer checking (l = index; r = call to checking func)
'':::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::

function astNewPTRCHK _
	( _
		byval l as ASTNODE ptr, _
		byval linenum as integer, _
		byval filename as zstring ptr _
	) as ASTNODE ptr

	dim as ASTNODE ptr n = any
	dim as integer dtype = any
	dim as FBSYMBOL ptr subtype = any

	'' constant? don't break OffsetOf() when used with Const's..
	if( l = NULL ) then return NULL
	if( l->class = AST_NODECLASS_CONST ) then
		return l
	end if

	'' alloc new node
	dtype = astGetFullType( l )
	subtype = l->subtype
	n = astNewNode( AST_NODECLASS_PTRCHK, dtype, subtype )

	n->l = l

	n->sym = symbAddTempVar( dtype, subtype )

	'' check must be done using a function, see bounds checking
	n->r = rtlNullPtrCheck( astNewVAR( n->sym ), linenum, filename )
	return n
end function

'':::::
function astLoadPTRCHK _
	( _
		byref n as ASTNODE _
	) as IRVREG ptr

	dim as ASTNODE ptr l = any, r = any, t = any
	dim as FBSYMBOL ptr label = any
	dim as IRVREG ptr vr = any

	l = n.l
	r = n.r

	if( (l = NULL) orelse (r = NULL) ) then
		return NULL
	end if

	'' assign to a temp, can't reuse the same vreg or registers could
	'' be spilled as IR can't handle inter-blocks.
	'' And don't generate pointer warnings for this internal assignment; as
	'' in the case where datatypes differ by mangle modifier only.
	t = astNewASSIGN( astNewVAR( n.sym ), l, AST_OPOPT_ISINI or AST_OPOPT_DONTCHKPTR )
	astLoad( t )
	astDelNode( t )

	''
	vr = astLoad( r )
	astDelNode( r )

	if( ast.doemit ) then
		'' handler = ptrchk( ... ): if handler <> NULL then handler( )
		label = symbAddLabel( NULL )
		irEmitBOP( AST_OP_EQ, _
		           vr, _
		           irAllocVRIMM( FB_DATATYPE_INTEGER, NULL, 0 ), _
		           NULL, _
		           label, IR_EMITOPT_NONE )
		irEmitJUMPPTR( vr )
		irEmitLABELNF( label )
		fbSemanticModelLoadCheck("null-pointer", label)
	end if

	'' re-load, see above
	t = astNewVAR( n.sym )
	vr = astLoad( t )
	astDelNode( t )
	return vr

end function

function astBuildPTRCHK( byval expr as ASTNODE ptr ) as ASTNODE ptr
	function = astNewPTRCHK( expr, lexLineNum( ), env.inf.name )
end function

'' end of ast/nodes/ast-node-check.bas
