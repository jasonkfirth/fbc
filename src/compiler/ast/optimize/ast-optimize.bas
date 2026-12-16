'' Project: FreeBASIC compiler - typed syntax tree optimization
'' -----------------------------------------
''
'' File: ast/optimize/ast-optimize.bas
''
'' Purpose:
''
''     Simplify typed expression trees while preserving evaluation effects.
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

'' AST optimizations
''
'' chng: sep/2004 written [v1ctor]


#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "backend/ir.bi"
#include once "runtime/rtl.bi"
#include once "ast/ast.bi"
#include once "support/hlp.bi"
#include once "tooling/semantic-expressions.bi"


'':::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::
'' constant folding optimizations
'':::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::

private sub hOptConstRemNeg( byval n as ASTNODE ptr )

	dim as ASTNODE ptr l = any, r = any, ll = any

	'' walk
	if( n = NULL ) then exit sub
	l = n->l
	if( l <> NULL ) then
		hOptConstRemNeg( l )
	end if

	r = n->r
	if( r <> NULL ) then
		hOptConstRemNeg( r )
	end if

	''
	''    -var + const        ->     const - var
	''
	''         BOP(+)                  BOP(-)
	''         /     \                 /   \
	''     UOP(-)    CONST    ->    CONST  VAR
	''      /
	''    VAR
	''

	if( (l = NULL) orelse (r = NULL) ) then exit sub
	if( astIsBOP( n, AST_OP_ADD ) = FALSE ) then exit sub
	if( astIsUOP( l, AST_OP_NEG ) andalso astIsCONST( r ) ) then
		ll = l->l
		if( (ll <> NULL) andalso astIsVAR( ll ) ) then
			n->op.op = AST_OP_SUB
			n->l = r
			n->r = ll
			astDelNode( l )
		end if
	end if

end sub

'' Only complete arithmetic trees can be regrouped. String addition
'' preserves concatenation order, and a change in floating-point grouping
'' can change rounding even if the constants themselves are exact.
private function hCanRegroup( byref n as ASTNODE ) as boolean
	if( n.class <> AST_NODECLASS_BOP ) then return FALSE
	if( (n.l = NULL) orelse (n.r = NULL) ) then return FALSE
	select case astGetDataType( @n )
	case FB_DATATYPE_STRING, FB_DATATYPE_USTRING, FB_DATATYPE_FIXSTR, FB_DATATYPE_WCHAR
		return FALSE
	end select
	if( env.clopt.fpmode = FB_FPMODE_PRECISE ) then
		if( astGetDataClass( @n ) = FB_DATACLASS_FPOINT ) then return FALSE
	end if
	return TRUE
end function

private function hConstAccumADDSUB _
	( _
		byval n as ASTNODE ptr, _
		byref accumval as ASTNODE ptr, _
		byval sign as integer _
	) as ASTNODE ptr

	if( n = NULL ) then return NULL
	if( hCanRegroup( *n ) = FALSE ) then return n
	var rsign = sign
	select case n->op.op
	case AST_OP_SUB
		rsign = -sign
	case AST_OP_ADD
		'' Both sides inherit the sign of this sum.
	case else
		return n
	end select

	var l = n->l
	var r = n->r
	if( astIsCONST( r ) = FALSE ) then
		n->l = hConstAccumADDSUB( l, accumval, sign )
		n->r = hConstAccumADDSUB( r, accumval, rsign )
		return n
	end if

	'' rsign already includes this node's subtraction. Apply it once,
	'' whether this is the first constant or a later term in the sum.
	if( accumval <> NULL ) then
		var op = iif( rsign < 0, AST_OP_SUB, AST_OP_ADD )
		accumval = astNewBOP( op, accumval, r )
	elseif( rsign < 0 ) then
		accumval = astNewUOP( AST_OP_NEG, r )
	else
		accumval = r
	end if

	'' Both children survive. Only the old parent has been consumed.
	astDelNode( n )
	return hConstAccumADDSUB( l, accumval, sign )
end function

'' Factor collection follows only products. Distribution uses the same
'' walk to extract constant addends and stops at a subtraction.
private function hCollectTerms _
	( _
		byval n as ASTNODE ptr, _
		byref accumval as ASTNODE ptr, _
		byval op as integer _
	) as ASTNODE ptr

	if( n = NULL ) then return NULL
	if( hCanRegroup( *n ) = FALSE ) then return n
	if( n->op.op <> op ) then return n

	var l = n->l
	var r = n->r
	if( astIsCONST( r ) = FALSE ) then
		n->l = hCollectTerms( l, accumval, op )
		n->r = hCollectTerms( r, accumval, op )
		return n
	end if

	if( accumval <> NULL ) then
		accumval = astNewBOP( op, accumval, r )
	else
		accumval = r
	end if
	astDelNode( n )
	return hCollectTerms( l, accumval, op )
end function

private function hOptConstAccum( byval n as ASTNODE ptr, byval constant_rhs as boolean ) as ASTNODE ptr
	if( n = NULL ) then return NULL
	if( n->l <> NULL ) then n->l = hOptConstAccum( n->l, constant_rhs )
	if( n->r <> NULL ) then n->r = hOptConstAccum( n->r, constant_rhs )
	if( hCanRegroup( *n ) = FALSE ) then return n

	'' The first pass folds a + 1 + b + 2 - 3. The second can then
	'' collect constants from both branches of a sum or product.
	if( constant_rhs ) then
		if( astIsCONST( n->r ) = FALSE ) then return n
	elseif( n->op.op = AST_OP_SUB ) then
		return n
	end if

	dim as ASTNODE ptr accumval = NULL
	var op = n->op.op
	select case op
	case AST_OP_ADD, AST_OP_SUB
		n = hConstAccumADDSUB( n, accumval, 1 )
		op = AST_OP_ADD
	case AST_OP_MUL
		n = hCollectTerms( n, accumval, AST_OP_MUL )
	end select
	if( accumval <> NULL ) then n = astNewBOP( op, n, accumval )
	return n
end function

private function hOptConstDistMUL( byval n as ASTNODE ptr ) as ASTNODE ptr
	dim as ASTNODE ptr accumval = any

	if( n = NULL ) then
		return NULL
	end if

	'' walk, bottom-up, to optimize children first, potentially making the
	'' transformation possible here.
	if( n->l ) then
		n->l = hOptConstDistMUL( n->l )
	end if

	if( n->r ) then
		n->r = hOptConstDistMUL( n->r )
	end if

	''
	'' Multiplication is distributive, i.e.
	''
	''      (a + b) * c
	''    = a * c + b * c
	''
	'' This optimization does exactly that transformation,
	'' but only for constant summands:
	''
	''      (a + 3 + b) * 2
	''    = (a + b) * 2 + 3 * 2
	''    = (a + b) * 2 + 6
	''
	''      (1 + a + 2 + b) * 3
	''    = (a + b) * 3 + (1 + 2) * 3
	''    = (a + b) * 3 + 3 * 3
	''    = (a + b) * 3 + 9
	''
	'' i.e. constant summands are pulled out of the inner expression,
	'' then multiplicated with the constant factor of the MUL, and then
	'' that value is ADDed back on top. The MUL is left in to handle the
	'' part of the expression with non-constant summands.
	'' (We know there are non-constant summands, because any fully constant
	'' ADD BOPs were precalculated by astNewBOP()'s constant folding)
	''
	'' This transformation can open up further optimization possibilities,
	'' for example, this:
	''      (a * 2 + 3) * 2
	''    = a * 2 * 2 + 3 * 2
	''    = a * 2 * 2 + 6
	'' will be turned into
	''    = a * 4 + 6
	'' by the constant accumulation optimizations.
	''
	'' Or, as another example, this:
	''      ((a + 1) * 2) * 3
	''    = (a * 2 + 1 * 2) * 3
	''    = (a * 2 + 2) * 3
	'' allows for the same transformation to be applied again, as a result
	'' of applying it the first time, to get:
	''    = a * 2 * 3 + 2 * 3
	''    = a * 2 * 3 + 6
	'' which will be turned into
	''    = a * 6 + 6
	'' by the constant accumulation optimizations.
	'' Applying this transformation repeatedly on the same tree however
	'' can only work when walking the tree bottom-up.
	''

	if( hCanRegroup( *n ) = FALSE ) then return n
	if( n->op.op <> AST_OP_MUL ) then return n
	if( astIsCONST( n->r ) = FALSE ) then return n

	accumval = NULL
	n->l = hCollectTerms( n->l, accumval, AST_OP_ADD )
	if( accumval <> NULL ) then
		accumval = astNewBOP( AST_OP_MUL, accumval, astCloneTree( n->r ) )
		n = astNewBOP( AST_OP_ADD, n, accumval )
	end if
	return n
end function

'' x86 addresses have one index scaled by a power of two up to eight.
'' A global leaves the base register free, so the same register can
'' also supply an unscaled copy of the index (3x, 5x or 9x).
private function hIsAddressScale( byval value as longint ) as boolean
	const X86_MAX_SCALE = 8
	if( (value < 1) orelse (value > X86_MAX_SCALE) ) then return FALSE
	return (value and (value - 1)) = 0
end function

private function hCanScaleIndex( byref n as ASTNODE, byval scale as longint ) as boolean
	if( n.idx.mult <> 1 ) then return FALSE
	if( irGetOption( IR_OPT_ADDRCISC ) = FALSE ) then return FALSE
	if( hIsAddressScale( scale ) ) then return TRUE
	if( (scale <= 1) orelse (hIsAddressScale( scale - 1 ) = FALSE) ) then return FALSE

	if( n.r = NULL ) then return FALSE
	var s = astGetSymbol( n.r )
	if( (s = NULL) orelse symbIsParamVar( s ) ) then return FALSE
	return (symbIsLocal( s ) = FALSE) orelse symbIsStatic( s )
end function

private sub hOptConstIdxMult( byref n as ASTNODE )
	var index_expr = n.l
	if( index_expr = NULL ) then exit sub
	if( astIsBOP( index_expr, AST_OP_MUL ) ) then
		var value = index_expr->l
		var factor = index_expr->r
		if( (value <> NULL) andalso (factor <> NULL) andalso astIsCONST( factor ) ) then
			'' Check the full constant before narrowing it to the IR scale.
			var scale = astConstGetInt( factor )
			if( hCanScaleIndex( n, scale ) ) then
				n.idx.mult = cint( scale )
				n.l = value
				astDelNode( factor )
				astDelNode( index_expr )
				index_expr = value
			end if
		end if
	end if

	if( (astGetDataClass( index_expr ) <> FB_DATACLASS_INTEGER) orelse _
	    (typeGetSize( astGetDataType( index_expr ) ) <> env.pointersize) ) then
		n.l = astNewCONV( FB_DATATYPE_INTEGER, NULL, index_expr )
	end if
end sub

'' Constant folding is optional. Leave the original address expression in
'' place when its displacement would overflow the AST's signed field.
const AST_OFFSET_MAX = &h7FFFFFFFFFFFFFFFLL
const AST_OFFSET_MIN = -AST_OFFSET_MAX - 1

private function hAddOffset( byref value as longint, byval delta as longint ) as integer
	if( delta > 0 ) then
		if( value > AST_OFFSET_MAX - delta ) then return FALSE
	elseif( delta < 0 ) then
		if( value < AST_OFFSET_MIN - delta ) then return FALSE
	end if
	value += delta
	return TRUE
end function

function astIncOffset( byval n as ASTNODE ptr, byval ofs as longint ) as integer
	if( n = NULL ) then return FALSE
	select case as const n->class
	case AST_NODECLASS_VAR
		return hAddOffset( n->var_.ofs, ofs )

	case AST_NODECLASS_OFFSET
		return hAddOffset( n->ofs.ofs, ofs )

	case AST_NODECLASS_IDX
		return hAddOffset( n->idx.ofs, ofs )

	case AST_NODECLASS_DEREF
		return hAddOffset( n->ptr.ofs, ofs )

	case AST_NODECLASS_LINK
		select case n->link.ret
		case AST_LINK_RETURN_LEFT
			return astIncOffset( n->l, ofs )
		case AST_LINK_RETURN_RIGHT
			return astIncOffset( n->r, ofs )
		case else
			'' A LINK without a result child has no address to adjust.
			return FALSE
		end select

	case AST_NODECLASS_FIELD, AST_NODECLASS_IIF
		return astIncOffset( n->l, ofs )

	case AST_NODECLASS_CONV
		'' There can be CONV nodes here, in cases like:
		''      dim as integer i(0 to 1)
		''      print *(@cast(long, i(0)) + offset)
		''
		'' (when 1. the cast() is added because it's a different dtype,
		'' and 2. the @ accepts the cast() because it's doconv = FALSE
		'' because the dtypes are similar enough/have the same size,
		'' and 3. the offset is <> 0)
		''
		'' but also field access after upcasting of derived UDTs:
		''      print cast(BaseUDT, udt).foo
		'' if foo's offset is <> 0.

		if (n->cast.doconv = FALSE) then
			return astIncOffset( n->l, ofs )
		else
			return FALSE
		end if

	case else
		return FALSE
	end select
end function

private function hOptDerefAddr( byval n as ASTNODE ptr ) as ASTNODE ptr
	if( n = NULL ) then return NULL
	dim as ASTNODE ptr l = n->l
	if( (l = NULL) orelse (l->l = NULL) ) then return n
	dim as longint ofs = 0

	select case l->class
	case AST_NODECLASS_OFFSET
		'' newBOP() will optimize ofs + const nodes, but we can't use the full
		'' ofs.ofs value because it has computed already the child's (var/idx) ofs
		'' Subtract without negating LONGINT_MIN.
		var childofs = astGetOFFSETChildOfs( l->l )
		ofs = l->ofs.ofs
		if( childofs = AST_OFFSET_MIN ) then return n
		if( hAddOffset( ofs, -childofs ) = FALSE ) then return n

	case AST_NODECLASS_ADDROF
		exit select

	case else
		return n
	end select

	assert( astIsDEREF(n) )
	if( hAddOffset( ofs, n->ptr.ofs ) = FALSE ) then return n

	'' DEREF(ADDROF(VAR(x, ofs=A)       ), ofs=B)    =>    VAR(x, ofs=A+B)
	'' DEREF(OFFSET(VAR(x, ofs=A), ofs=C), ofs=B)    =>    VAR(x, ofs=A+B+C)
	'' (also, astIncOffset() handles more than just VARs)

	'' If the deref uses an <> 0 offset then try to include that into
	'' any child var/idx/deref nodes. If that's not possible, then this
	'' optimization can't be done.
	'' Note: we must do this check even if ofs = 0, to ensure it's ok to
	'' do the astSetType() below.
	if( astIncOffset( l->l, ofs ) = FALSE ) then
		return n
	end if

	dim as integer dtype = astGetFullType( n )
	dim as FBSYMBOL ptr subtype = n->subtype

	astDelNode( n )
	n = l->l
	astDelNode( l )

	astSetType( n, dtype, subtype )

	return n
end function

'' Try the displacement without consuming the constant. On overflow
'' the expression stays executable with the target's address width.
private function hFoldDisplacement( byref n as ASTNODE, byref term as ASTNODE ) as boolean
	if( astIsCONST( @term ) = FALSE ) then return FALSE
	if( astGetDataClass( @term ) <> FB_DATACLASS_INTEGER ) then return FALSE
	var delta = astConstGetInt( @term )
	'' Match the target INTEGER conversion used by pointer indexing.
	if( typeGetSize( FB_DATATYPE_INTEGER ) = typeGetSize( FB_DATATYPE_LONG ) ) then delta = clng( delta )

	if( n.class = AST_NODECLASS_IDX ) then
		var scale = n.idx.mult
		if( scale <= 0 ) then return FALSE
		if( (delta > AST_OFFSET_MAX \ scale) orelse (delta < AST_OFFSET_MIN \ scale) ) then return FALSE
		delta *= scale
	end if
	return astIncOffset( @n, delta )
end function

private function hOptConstIDX( byval n as ASTNODE ptr ) as ASTNODE ptr
	if( n = NULL ) then return NULL
	if( n->l <> NULL ) then n->l = hOptConstIDX( n->l )
	if( n->r <> NULL ) then n->r = hOptConstIDX( n->r )

	if( (n->class <> AST_NODECLASS_IDX) andalso (n->class <> AST_NODECLASS_DEREF) ) then return n
	if( n->l = NULL ) then return n

	'' Collect offsets before extracting an x86 index multiplier.
	dim as ASTNODE ptr accumval = NULL
	n->l = hConstAccumADDSUB( n->l, accumval, 1 )
	if( accumval <> NULL ) then
		if( hFoldDisplacement( *n, *accumval ) = FALSE ) then
			n->l = astNewBOP( AST_OP_ADD, n->l, accumval )
			return n
		end if
		astDelNode( accumval )
	end if

	if( n->l = NULL ) then return n
	if( astIsCONST( n->l ) ) then
		if( hFoldDisplacement( *n, *n->l ) ) then
			astDelNode( n->l )
			n->l = NULL
		end if
	elseif( n->class = AST_NODECLASS_IDX ) then
		hOptConstIdxMult( *n )
	else
		n = hOptDerefAddr( n )
	end if
	return n
end function

'':::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::
'' arithmetic association optimizations
'':::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::

private function hMatchesGroup( byref n as ASTNODE, byval op as integer ) as boolean
	if( hCanRegroup( n ) = FALSE ) then return FALSE
	if( n.op.op = op ) then return TRUE
	return (op = AST_OP_ADD) andalso (n.op.op = AST_OP_SUB)
end function

private function hOptAssoc( byval n as ASTNODE ptr, byval op as integer ) as ASTNODE ptr
	if( n = NULL ) then return NULL

	'' Reassociate a + (b - c) as (a + b) - c, or a * (b * c)
	'' as (a * b) * c. Only subtraction reverses the last sign.
	if( hMatchesGroup( *n, op ) ) then
		var r = n->r
		if( (r <> NULL) andalso hMatchesGroup( *r, op ) ) then
			var lastop = r->op.op
			if( n->op.op = AST_OP_SUB ) then
				lastop = iif( lastop = AST_OP_ADD, AST_OP_SUB, AST_OP_ADD )
			end if

			'' All three operands are reused, in source order.
			var first = astNewBOP( n->op.op, n->l, r->l )
			var result = astNewBOP( lastop, first, r->r )
			astDelNode( r )
			astDelNode( n )
			n = result
			if( n = NULL ) then return NULL
		end if
	end if

	if( n->l <> NULL ) then n->l = hOptAssoc( n->l, op )
	if( n->r <> NULL ) then n->r = hOptAssoc( n->r, op )
	return n
end function


'':::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::
'' other optimizations
'':::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::

private function hDivToShift_Signed _
	( _
		byref n as ASTNODE, _
		byval const_val as integer _
	) as ASTNODE ptr

	dim as ASTNODE ptr l = any, l_cpy = any, prefix = NULL
	dim as integer dtype = any, bits = any

	l = n.l

	'' The shift form references the dividend twice. Materialize non-variable
	'' expressions once so calls and other side effects are not duplicated.
	if( l->class <> AST_NODECLASS_VAR ) then
		prefix = astRemSideFx( l )
		n.l = l
	end if

	dtype = astGetFullType( l )

	bits = typeGetBits( dtype ) - 1
	'' bytes are converted to int's..
	if( bits = typeGetBits( FB_DATATYPE_BYTE ) - 1 ) then
		bits = typeGetBits( FB_DATATYPE_INTEGER ) - 1
	end if

	l_cpy = astCloneTree( l )

	if( const_val = 1 ) then
		'' n + ( cunsg(n) shr bits )
		n.l = astNewCONV( dtype, NULL, _
				astNewBOP( AST_OP_ADD, _
					l_cpy, _
					astNewBOP( AST_OP_SHR, _
						astNewCONV( typeToUnsigned( dtype ), NULL, l, AST_CONVOPT_SIGNCONV ), _
						astNewCONSTi( bits ) ) ), _
				AST_CONVOPT_SIGNCONV )
	else
		'' n + ( (n shr bits) and (1 shl const_val - 1) )
		n.l = astNewCONV( dtype, NULL, _
				astNewBOP( AST_OP_ADD, _
					l_cpy, _
					astNewBOP( AST_OP_AND, _
						astNewBOP( AST_OP_SHR, _
							l, _
							astNewCONSTi( bits ) ), _
						astNewCONSTi( clngint( (1ull shl const_val) - 1ull ), dtype ) ) ), _
				AST_CONVOPT_SIGNCONV )
	end if

	n.op.op = AST_OP_SHR
	astConstGetInt( n.r ) = const_val

	if( prefix <> NULL ) then
		function = astNewLINK( prefix, @n, AST_LINK_RETURN_RIGHT )
	else
		function = @n
	end if
end function

private function hToPow2( byval v as ulongint ) as integer
	'' A signed AST constant can hold the top bit of an unsigned operand.
	if( v < 2 ) then return 0
	if( (v and (v - 1ull)) <> 0 ) then return 0

	dim as integer exponent = 0
	do
		v shr= 1
		exponent += 1
	loop while( v > 1 )
	return exponent
end function

private function hOptToShift( byval n as ASTNODE ptr ) as ASTNODE ptr
	dim as ASTNODE ptr l = any, r = any
	dim as integer op = any, exponent = any
	dim as longint value = any

	if( n = NULL ) then
		return NULL
	end if

	'' convert '     a  *  pow2 imm' to 'a SHL pow2',
	''         'unsg(a) \  pow2 imm' to 'a SHR pow2',
	''         'sign(a) \  pow2 imm' to '((a SHR 31) + a) SAR pow2',
	''         '     a MOD pow2 imm' to 'a AND pow2-1'
	if( n->class = AST_NODECLASS_BOP ) then
		op = n->op.op

		select case op
		case AST_OP_MUL, AST_OP_INTDIV, AST_OP_MOD
			r = n->r
			if( (r = NULL) orelse (n->l = NULL) ) then exit select

			'' BOP result must be an integer, so no floats are involved
			if( typeGetClass( n->dtype ) <> FB_DATACLASS_INTEGER ) then
				exit select
			end if

			'' The rhs must be an integer constant > 0
			'' (doesn't matter whether it's signed or unsigned)
			if( astIsCONST( r ) = FALSE ) then
				exit select
			end if
			value = astConstGetInt( r )
			if( (value = 0) or _
			    ((value < 0) and typeIsSigned( astGetFullType( r ) )) ) then
				exit select
			end if

			'' Get the exponent if it's a power of 2
			exponent = hToPow2( culngint( value ) )
			if( exponent <= 0 ) then
				exit select
			end if

			select case op
			case AST_OP_MUL
				if( exponent > typeGetBits( n->l->dtype ) ) then
					exit select, select
				end if

				n->op.op = AST_OP_SHL
				astConstGetInt( r ) = exponent

			case AST_OP_INTDIV
				if( exponent > typeGetBits( n->l->dtype ) ) then
					exit select, select
				end if

				if( typeIsSigned( n->l->dtype ) = FALSE ) then
					n->op.op = AST_OP_SHR
					astConstGetInt( r ) = exponent
				else
					n = hDivToShift_Signed( *n, exponent )
				end if

			case AST_OP_MOD
				'' unsigned types only
				if( typeIsSigned( astGetDataType( n->l ) ) ) then
					exit select, select
				end if

				n->op.op = AST_OP_AND
				astConstGetInt( r ) -= 1
			end select
		end select
	end if

	'' walk
	l = n->l
	if( l <> NULL ) then
		n->l = hOptToShift( l )
	end if

	r = n->r
	if( r <> NULL ) then
		n->r = hOptToShift( r )
	end if

	return n
end function

'' The 64-bit assembler can use a shorter instruction when all values
'' needed by the operation fit in a LONG or ULONG. Inspect only integer
'' extensions. A conversion from a float or a pointer has other semantics.
private function hDwordInput( byval operand as ASTNODE ptr ) as ASTNODE ptr
	if( operand = NULL ) then return NULL
	select case astGetDataType( operand )
	case FB_DATATYPE_LONG, FB_DATATYPE_ULONG
		return operand
	case FB_DATATYPE_INTEGER, FB_DATATYPE_UINT, FB_DATATYPE_LONGINT, FB_DATATYPE_ULONGINT
		if( operand->class <> AST_NODECLASS_CONV ) then return NULL
		operand = operand->l
		if( operand = NULL ) then return NULL
	case else
		return NULL
	end select
	select case astGetDataType( operand )
	case FB_DATATYPE_BYTE, FB_DATATYPE_UBYTE, FB_DATATYPE_SHORT, FB_DATATYPE_USHORT, _
	     FB_DATATYPE_LONG, FB_DATATYPE_ULONG
		return operand
	end select
	return NULL
end function

private function hDwordType( byref value as ASTNODE ) as FB_DATATYPE
	return iif( typeIsSigned( astGetDataType( @value ) ), FB_DATATYPE_LONG, FB_DATATYPE_ULONG )
end function

private sub hUseDwordInput( byref operand as ASTNODE ptr, byval dtype as FB_DATATYPE )
	'' hDwordInput validated the source below the widening conversion.
	'' A smaller source still needs its sign or zero extension.
	if( astGetDataType( operand ) = dtype ) then exit sub
	if( astGetDataType( operand->l ) = dtype ) then
		var castnode = operand
		operand = operand->l
		astDelNode( castnode )
	else
		operand->dtype = typeJoin( operand->dtype, dtype )
	end if
end sub

private function hOptBOP32( byval n as ASTNODE ptr ) as ASTNODE ptr
	if( n = NULL ) then return NULL
	if( irGetOption( IR_OPT_32BITBOPS ) = FALSE ) then return n

	if( n->l <> NULL ) then n->l = hOptBOP32( n->l )
	if( n->r <> NULL ) then n->r = hOptBOP32( n->r )

	'' Only a truncating integer conversion lets SHL discard high bits.
	'' The shift count itself is masked to the operand width on x86.
	'' A count of 32 wraps to zero on a 32-bit instruction.
	if( n->class = AST_NODECLASS_CONV ) then
		select case astGetDataType( n )
		case FB_DATATYPE_LONG, FB_DATATYPE_ULONG
			var shift = n->l
			if( (shift = NULL) orelse (astIsBOP( shift, AST_OP_SHL ) = FALSE) ) then return n
			if( typeGetSize( astGetDataType( shift ) ) <= typeGetSize( FB_DATATYPE_LONG ) ) then return n
			var amount = shift->r
			if( (amount = NULL) orelse (astIsCONST( amount ) = FALSE) ) then return n
			if( (astConstGetInt( amount ) < 0) orelse _
			    (astConstGetInt( amount ) >= typeGetBits( FB_DATATYPE_LONG )) ) then return n

			var value = hDwordInput( shift->l )
			if( value = NULL ) then return n
			var dtype = hDwordType( *value )
			if( dtype <> astGetDataType( n ) ) then return n
			hUseDwordInput( shift->l, dtype )
			shift->dtype = typeJoin( shift->dtype, dtype )
			astDelNode( n )
			return shift
		end select
		return n
	end if

	if( n->class <> AST_NODECLASS_BOP ) then return n
	if( (n->op.op <> AST_OP_INTDIV) andalso (n->op.op <> AST_OP_MOD) ) then return n
	var result_type = astGetDataType( n )
	select case result_type
	case FB_DATATYPE_INTEGER, FB_DATATYPE_UINT, FB_DATATYPE_LONGINT, FB_DATATYPE_ULONGINT
		if( typeGetSize( result_type ) <= typeGetSize( FB_DATATYPE_LONG ) ) then return n
	case else
		return n
	end select

	var dividend = hDwordInput( n->l )
	var divisor = hDwordInput( n->r )
	if( (dividend = NULL) orelse (divisor = NULL) ) then return n
	var dtype = hDwordType( *dividend )
	if( dtype <> hDwordType( *divisor ) ) then return n

	'' Extending a negative LONG to UINTEGER changes the quotient and
	'' remainder. Do not infer the operation's signedness from the input.
	if( typeIsSigned( dtype ) <> typeIsSigned( result_type ) ) then return n
	'' IDIV traps on LONG_MIN / -1, even if only the remainder is used.
	'' Leave a full-width signed dividend to the backend's guarded path.
	if( typeIsSigned( dtype ) andalso (astGetDataType( dividend ) = FB_DATATYPE_LONG) ) then return n

	hUseDwordInput( n->l, dtype )
	hUseDwordInput( n->r, dtype )
	n->dtype = typeJoin( n->dtype, dtype )
	return astNewCONV( result_type, NULL, n )
end function

''::::
private function hOptConstCONV _
	( _
		byval n as ASTNODE ptr _
	) as ASTNODE ptr

	'' hOptNullOp() has already visited both children. Fold only an
	'' integer zero whose conversion has no remaining side effects.
	if( (n = NULL) orelse (n->class <> AST_NODECLASS_CONV) ) then return n
	var l = n->l
	if( (l = NULL) orelse (astIsCONST( l ) = FALSE) ) then return n
	if( typeGetClass( astGetDataType( n ) ) <> FB_DATACLASS_INTEGER ) then return n
	if( typeGetClass( astGetDataType( l ) ) <> FB_DATACLASS_INTEGER ) then return n
	if( astConstGetInt( l ) <> 0 ) then return n

	var result = astNewCONSTi( 0, n->dtype, n->subtype )
	astDelNode( l )
	astDelNode( n )
	return result

end function

''::::
private function hOptNullOp _
	( _
		byval n as ASTNODE ptr _
	) as ASTNODE ptr

	dim as ASTNODE ptr l = any, r = any
	dim as integer op = any
	dim as longint v = any
	dim as integer keep_l = any, keep_r = any

	if( n = NULL ) then
		return NULL
	end if

	'' Eliminate nops in child nodes first, then perhaps we can eliminate
	'' the current (parent) one too.
	n->l = hOptNullOp( n->l )
	n->r = hOptNullOp( n->r )

	'' convert 'a * 0'    to '0'**
	''         'a MOD 1'  to '0'*
	''         'a MOD -1' to '0'*
	''         'a * 1'    to 'a'
	''         'a \ 1'    to 'a'
	''         'a + 0'    to 'a'
	''         'a - 0'    to 'a'
	''         'a SHR 0'  to 'a'
	''         'a SHL 0'  to 'a'
	''         'a IMP -1' to '-1'*
	''         'a OR -1'  to '-1'*
	''         'a OR 0'   to 'a'
	''         'a XOR 0'  to 'a'
	''         'a AND -1' to 'a'
	''         'a AND 0'  to '0'*

	''         '0 * a'    to '0'*
	''         '0 \ a'    to '0'*
	''         '0 MOD a'  to '0'*
	''         '0 SHR a'  to '0'*
	''         '0 SHL a'  to '0'*

	''*  'a' can't be deleted if it has side-effects
	''** convert 'a * 0' to 'a AND 0' to optimize speed without changing side-effects

	if( n->class = AST_NODECLASS_BOP ) then
		op = n->op.op
		l = n->l
		r = n->r
		if( (l = NULL) orelse (r = NULL) ) then return n

		'' don't allow exprs with side-effects to be deleted
		keep_l = astHasSideFx( l )
		keep_r = astHasSideFx( r )

		if( typeGetClass( astGetDataType( n ) ) = FB_DATACLASS_INTEGER ) then
			if( astIsCONST( r ) ) then
				v = astConstGetInt( r )

				select case as const op
				case AST_OP_MUL
					if( v = 0 ) then
						if( keep_l = FALSE ) then
							astDelTree( l )
							astDelNode( n )
							return r
						else
							'' optimize '* 0' to 'AND 0'
							n->op.op = AST_OP_AND
						end if
					elseif( v = 1 ) then
						astDelNode( r )
						astDelNode( n )
						return l
					end if

				case AST_OP_MOD
					if( ( v = 1 ) or ( ( v = -1 ) and ( typeIsSigned( astGetDataType( r ) ) <> FALSE ) ) ) then
						if( keep_l = FALSE ) then
							astConstGetInt( r ) = 0
							astDelTree( l )
							astDelNode( n )
							return r
						end if

					end if

				case AST_OP_INTDIV
					if( v = 1 ) then
						'' Pointer distance lowers to integer division by the
						'' element size. Removing a one-byte divisor must retain
						'' the parsed subtraction's link to its surviving SUB.
						fbSemanticModelTransferExpressionLinks( n, l )
						astDelNode( r )
						astDelNode( n )
						return l
					end if

				case AST_OP_ADD, AST_OP_SUB, _
					 AST_OP_SHR, AST_OP_SHL, _
					 AST_OP_XOR
					if( v = 0 ) then
						astDelNode( r )
						astDelNode( n )
						return l
					end if

				case AST_OP_IMP
					if( v = -1 ) then
						if( keep_l = FALSE ) then
							astDelTree( l )
							astDelNode( n )
							return r
						end if
					end if

				case AST_OP_OR
					if( v = 0 ) then
						astDelNode( r )
						astDelNode( n )
						return l
					elseif( v = -1 ) then
						if( keep_l = FALSE ) then
							astDelTree( l )
							astDelNode( n )
							return r
						end if
					end if

				case AST_OP_AND
					if( v = -1 ) then
						astDelNode( r )
						astDelNode( n )
						return l
					elseif( v = 0 ) then
						if( keep_l = FALSE ) then
							astDelTree( l )
							astDelNode( n )
							return r
						end if
					end if

				end select

			elseif( astIsCONST( l ) ) then
				v = astConstGetInt( l )

				select case as const op
				case AST_OP_MUL, AST_OP_INTDIV, AST_OP_MOD, _
				     AST_OP_SHR, AST_OP_SHL
					if( v = 0 ) then
						if( keep_r = FALSE ) then
							astDelTree( r )
							astDelNode( n )
							return l
						end if
					end if

				end select
			end if
		end if
	end if

	return hOptConstCONV( n )
end function

''::::
private function hOptLogic _
	( _
		byval n as ASTNODE ptr _
	) as ASTNODE ptr

	dim as ASTNODE ptr m = any
	dim as ASTNODE ptr l = any, r = any
	dim as integer op = any
	dim as longint v = any

	if( n = NULL ) then
		return n
	end if

	'' walk
	l = n->l
	if( l <> NULL ) then
		n->l = hOptLogic( l )
		l = n->l
	end if

	r = n->r
	if( r <> NULL ) then
		n->r = hOptLogic( r )
		r = n->r
	end if

	if( typeGetClass( astGetDataType( n ) ) = FB_DATACLASS_INTEGER ) then
		if( astIsUOP( n, AST_OP_NOT ) ) then
			if( astIsUOP( l, AST_OP_NOT ) ) then
				'' convert NOT NOT x to x
				m = l->l
				astDelNode( l )
				astDelNode( n )
				n = hOptLogic( m )
			elseif( astIsBOP( l, AST_OP_XOR ) ) then
				if( typeGetClass( astGetDataType( n ) ) = FB_DATACLASS_INTEGER ) then
					if( astIsCONST( l->l ) ) then
						'' convert:
						'' not (const xor x)    to    (not const) xor x
						astConstGetInt( l->l ) = not astConstGetInt( l->l )
						astDelNode( n )
						n = hOptLogic( l )
					elseif( astIsCONST( l->r ) ) then
						'' convert:
						'' not (x xor const)    to    x xor (not const)
						astConstGetInt( l->r ) = not astConstGetInt( l->r )
						astDelNode( n )
						n = hOptLogic( l )
					end if
				end if
			end if
		elseif( n->class = AST_NODECLASS_BOP ) then
			if( typeGetClass( astGetDataType( n ) ) = FB_DATACLASS_INTEGER ) then
				op = n->op.op
				select case op
				case AST_OP_OR, AST_OP_AND, AST_OP_XOR

					if( op = AST_OP_AND ) then
						op = AST_OP_OR
					elseif( op = AST_OP_OR ) then
						op = AST_OP_AND
					end if

					'' convert:
					'' (not x) and (not y)      to        not (x or  y)
					'' (not x) or  (not y)      to        not (x and y)
					'' (not x) xor (not y)      to        x xor y

					''  (op)           NOT (for AND/OR)
					''  /   \     =>    |
					'' NOT  NOT        (op) (opposite for AND/OR)
					''  |    |         /  \
					''  x    y        x    y

					if( astIsUOP(l, AST_OP_NOT) and astIsUOP(r, AST_OP_NOT) ) then

						l = hOptLogic( l->l )
						r = hOptLogic( r->l )

						m = astNewBOP( op, l, r )

						if( op <> AST_OP_XOR ) then
							m = astNewUOP( AST_OP_NOT, m )
						end if

						astDelNode( n->l )
						astDelNode( n->r )
						astDelNode( n )

						n = m

					'' pull out NOTs inside BOPs involving constants to allow further optimization
					'' (removal of NOT NOT, etc.)

					'' also, XOR involving const and NOT expr can be reduced to NOT on the const
					'' (instead of the other expr) to allow compile-time evaluation
					'' since x XOR y is equivalent to (not x) XOR (not y)

					elseif( astIsCONST( l ) and astisUOP(r, AST_OP_NOT) ) then
						'' convert:
						'' const and (not x)    to    not ((not const) or  x)
						'' const or  (not x)    to    not ((not const) and x)
						'' const xor (not x)    to    (not const) xor x

						v = astConstGetInt( l )
						m = astNewBOP( op, l, r->l )
						astConstGetInt( l ) = not v

						if( op <> AST_OP_XOR ) then
							m = astNewUOP( AST_OP_NOT, m )
						end if

						astDelNode( r )
						astDelNode( n )
						n = m

					elseif( astIsConst( r ) and astIsUOP(l, AST_OP_NOT) ) then
						'' convert:
						'' (not x) and const    to    not (x or  (not const))
						'' (not x) or  const    to    not (x and (not const))
						'' (not x) xor const    to    x xor (not const)

						v = astConstGetInt( r )
						m = astNewBOP( op, l->l, r )
						astConstGetInt( r ) = not v

						if( op <> AST_OP_XOR ) then
							m = astNewUOP( AST_OP_NOT, m )
						end if

						astDelNode( l )
						astDelNode( n )
						n = m

					elseif( (op = AST_OP_XOR) and astIsUOP(l, AST_OP_NOT) ) then
						'' convert:
						'' (not x) xor y    to    not (x xor y)
						m = astNewUOP( AST_OP_NOT, n )
						n->l = l->l
						astDelNode( l )
						n = m
					elseif( (op = AST_OP_XOR) and astIsUOP(r, AST_OP_NOT) ) then
						'' convert:
						'' x xor (not y)    to    not (x xor y)
						m = astNewUOP( AST_OP_NOT, n)
						n->r = r->l
						astDelNode( r )
						n = m
					end if
				end select
			end if
		end if
	end if

	return n
end function

private function hDoOptRemConv( byval n as ASTNODE ptr ) as ASTNODE ptr
	dim as ASTNODE ptr l = any, r = any

	if( n = NULL ) then
		return NULL
	end if

	'' convert l{float} op cast(float, r{var}) to l op r
	''
	'' For example:
	''    dim f as single, i as integer
	''    print f + cast( single, i )
	''
	'' The cast can be optimized out, because the x86 FPU's fiadd, fisub,
	'' fimul, fidiv instructions can work with integer operands directly,
	'' so we don't need to convert integer to float first and then do
	'' regular float+float BOPs afterwards.
	''
	'' Apparently these instructions only support 16bit and 32bit memory
	'' operands though, thus BYTEs and LONGINTs have to be disallowed below.
	''
	'' This all is only useful for the ASM backend since it's making
	'' assumptions about the x86 FPU. For the other backends, we can aswell
	'' do the cast, ensure we're getting the behaviour we want, and let
	'' gcc/llvm worry about good code generation.

	if( (n->class = AST_NODECLASS_BOP) andalso (n->l <> NULL) ) then
		select case astGetDataType( n )
		case FB_DATATYPE_SINGLE, FB_DATATYPE_DOUBLE
			r = n->r
			if( (r = NULL) orelse (r->class <> AST_NODECLASS_CONV) ) then exit select
			if( n->l->class = AST_NODECLASS_CONV ) then exit select
			select case astGetDataType( r )
			case FB_DATATYPE_SINGLE, FB_DATATYPE_DOUBLE
				l = r->l
				if( l = NULL ) then exit select
				'' Keep no-op sign casts. Looking through one could make an
				'' unsigned operand appear suitable for a signed x87 load.
				select case l->class
				case AST_NODECLASS_VAR, AST_NODECLASS_IDX, AST_NODECLASS_FIELD, AST_NODECLASS_DEREF
					var dtype = astGetDataType( l )
					if( typeIsSigned( dtype ) ) then
						select case typeGetSize( dtype )
						case sizeof(short), sizeof(long)
							n->r = l
							astDelNode( r )
						end select
					end if
				end select
			end select
		end select
	end if

	'' walk
	n->l = hDoOptRemConv( n->l )
	n->r = hDoOptRemConv( n->r )

	return n
end function

'':::::
private function hOptStrMultConcat _
	( _
		byval lnk as ASTNODE ptr, _
		byval dst as ASTNODE ptr, _
		byval n as ASTNODE ptr, _
		byval is_wstr as integer, _
		byval is_ini as integer = FALSE _
	) as ASTNODE ptr

	if( n = NULL ) then
		return NULL
	end if

	''     +
	''    / \           f(:=) --> f(+=) --> f(+=)
	''   +   d   =>    /  \      / \       / \
	''  / \           a    b    a   c     a   d
	'' b   c

	'' lowest node first..
	if( n->l <> NULL ) then
		if( n->l->class = AST_NODECLASS_BOP ) then
			lnk = hOptStrMultConcat( lnk, dst, n->l, is_wstr, is_ini )
			n->l = NULL
		end if
	end if

	'' concat?
	if( n->class = AST_NODECLASS_BOP ) then
		if( n->l <> NULL ) then
			'' first concatenation? do an assignment..
			if( lnk = NULL ) then
				if( is_wstr = FALSE ) then
					lnk = rtlStrAssign( astCloneTree( dst ), n->l, is_ini )
				else
					lnk = rtlWstrAssign( astCloneTree( dst ), n->l, is_ini )
				end if
			else
				if( is_wstr = FALSE ) then
					lnk = astNewLINK( lnk, _
						rtlStrConcatAssign( astCloneTree( dst ), _
						n->l ), AST_LINK_RETURN_NONE )
				else
					lnk = astNewLINK( lnk, _
						rtlWstrConcatAssign( astCloneTree( dst ), _
						n->l ), AST_LINK_RETURN_NONE )
				end if
			end if
		end if

		if( n->r <> NULL ) then
			if( is_wstr = FALSE ) then
				lnk = astNewLINK( lnk, _
					rtlStrConcatAssign( astCloneTree( dst ), _
					n->r ), AST_LINK_RETURN_NONE )
			else
				lnk = astNewLINK( lnk, _
					rtlWstrConcatAssign( astCloneTree( dst ), _
					n->r ), AST_LINK_RETURN_NONE )
			end if
		end if

		astDelNode( n )

	'' string..
	else
		if( lnk = NULL ) then
			if( is_wstr = FALSE ) then
				lnk = rtlStrAssign( astCloneTree( dst ), n, is_ini )
			else
				lnk = rtlWstrAssign( astCloneTree( dst ), n, is_ini )
			end if
		else
			if( is_wstr = FALSE ) then
				lnk = astNewLINK( lnk, _
					rtlStrConcatAssign( astCloneTree( dst ), _
					n ), AST_LINK_RETURN_NONE )
			else
				lnk = astNewLINK( lnk, _
					rtlWstrConcatAssign( astCloneTree( dst ), _
					n ), AST_LINK_RETURN_NONE )
			end if
		end if
	end if

	return lnk

end function

''::::
'' Check the destination once for the two string rewrites below.
'' A chain of appends must be independent of the whole source tree.
'' For a = a + b, the repeated first operand is expected and only b
'' must be independent. A dereference also needs the runtime alias check.
private function hCanConcatInPlace _
	( _
		byval l as ASTNODE ptr, _
		byval r as ASTNODE ptr, _
		byval self_append as integer, _
		byref is_byref as integer _
	) as integer

	if( (l = NULL) orelse (r = NULL) orelse (r->class <> AST_NODECLASS_BOP) ) then return FALSE
	if( (r->l = NULL) orelse (r->r = NULL) ) then return FALSE

	dim as FBSYMBOL ptr sym
	is_byref = FALSE
	select case l->class
	case AST_NODECLASS_VAR, AST_NODECLASS_IDX
		sym = astGetSymbol( l )
		if( (sym = NULL) orelse symbIsParamVarBydescOrByref( sym ) ) then return FALSE

	case AST_NODECLASS_DEREF
		if( (self_append = FALSE) orelse (l->l = NULL) ) then return FALSE
		if( typeIsDynamicString( astGetDataType( l ) ) = FALSE ) then return FALSE
		sym = astGetSymbol( l->l )
		is_byref = TRUE

	case AST_NODECLASS_FIELD, AST_NODECLASS_IIF
		if( l->l = NULL ) then return FALSE
		select case l->l->class
		case AST_NODECLASS_VAR, AST_NODECLASS_IDX
			sym = astGetSymbol( l )
			is_byref = typeIsDynamicString( astGetDataType( l ) )
		case else
			return FALSE
		end select

	case else
		return FALSE
	end select

	if( sym = NULL ) then return FALSE
	if( self_append ) then
		if( astIsTreeEqual( l, r->l ) = FALSE ) then return FALSE
		r = r->r
	end if
	return astIsSymbolOnTree( sym, r ) = FALSE
end function

private function hIsMultStrConcat( byval l as ASTNODE ptr, byval r as ASTNODE ptr ) as integer
	dim as integer unused
	return hCanConcatInPlace( l, r, FALSE, unused )
end function

private function hOptStrAssignment( byval n as ASTNODE ptr ) as ASTNODE ptr
	if( n = NULL ) then return NULL
	dim as ASTNODE ptr result = any
	var l = n->l
	var r = n->r
	dim as integer is_byref = FALSE
	dim as integer is_wstr = (astGetDataType( n ) = FB_DATATYPE_WCHAR)

	if( hCanConcatInPlace( l, r, TRUE, is_byref ) ) then
		astDelNode( n )
		n = r
		astDelTree( l )
		l = n->l
		r = n->r

		if( hIsMultStrConcat( l, r ) ) then
			result = hOptStrMultConcat( l, l, r, is_wstr )
		else
			''  =            f() -- concatassign | concatbyref
			'' / \           / \
			''a   +    =>   a   expr
			''   / \
			''  a   expr
			if( is_wstr = FALSE ) then
				result = rtlStrConcatAssign( l, astUpdStrConcat( r ), is_byref )
			else
				result = rtlWstrConcatAssign( l, astUpdStrConcat( r ) )
			end if
		end if
	else
		if( hIsMultStrConcat( l, r ) ) then
			if( astGetDataType( l ) = FB_DATATYPE_FIXSTR ) then
				'' Repeated concat-assign directly into a fixed string would
				'' pad the first fragment before appending the next one. Build
				'' in a dynamic temporary, then truncate and pad only once.
				dim as FBSYMBOL ptr tmp = symbAddTempVar( FB_DATATYPE_STRING )
				astDtorListAdd( tmp )

				dim as ASTNODE ptr concat_tree = _
					hOptStrMultConcat( NULL, astNewVAR( tmp ), r, FALSE, TRUE )

				n->l = NULL
				n->r = NULL
				astDelNode( n )

				return astNewLINK( concat_tree, _
					rtlStrAssign( l, astNewVAR( tmp ) ), _
					AST_LINK_RETURN_NONE )
			end if

			'' convert "a = b + c + d" to "a = b: a += c: a += d"
			result = hOptStrMultConcat( NULL, l, r, is_wstr )
		else
			''  =            f() -- assign
			'' / \           / \
			''a   +    =>   a   f() -- concat (done by UpdStrConcat)
			''   / \           / \
			''  b   expr      b   expr
			if( is_wstr = FALSE ) then
				result = rtlStrAssign( l, astUpdStrConcat( r ) )
			else
				result = rtlWstrAssign( l, astUpdStrConcat( r ) )
			end if
		end if
	end if

	astDelNode( n )
	return result
end function

function astOptAssignment( byval n as ASTNODE ptr ) as ASTNODE ptr
	dim as ASTNODE ptr l = any, r = any
	dim as integer dtype = any, dclass = any

	if( n = NULL ) then
		return n
	end if

	'' try to convert "foo = foo op expr" to "foo op= expr" (including unary ops)

	select case n->class
	'' there's just one assignment per tree (always at top), so, just check this node
	case AST_NODECLASS_ASSIGN

	'' SelfBOP and TypeIniFlush will create links to emit trees
		exit select
	case AST_NODECLASS_LINK, AST_NODECLASS_LOOP
		n->l = astOptAssignment( n->l )
		n->r = astOptAssignment( n->r )
		return n

	case else
		return n
	end select

	l = n->l
	r = n->r
	if( (l = NULL) orelse (r = NULL) ) then exit function

	dtype = astGetFullType( n )

	'' strings?
	select case typeGet( dtype )
	case FB_DATATYPE_STRING, FB_DATATYPE_USTRING, FB_DATATYPE_FIXSTR, _
		 FB_DATATYPE_WCHAR
		return hOptStrAssignment( n )
	end select

	dclass = typeGetClass( dtype )
	if( dclass = FB_DATACLASS_INTEGER ) then
		if( irGetOption( IR_OPT_CPUSELFBOPS ) = FALSE ) then
			return n
		end if
	else
		if( irGetOption( IR_OPT_FPUSELFBOPS ) = FALSE ) then
			'' try to optimize if a constant is being assigned to a float var
			if( astIsCONST( r ) ) then
				if( dclass = FB_DATACLASS_FPOINT ) then
					if( typeGetClass( astGetDataType( r ) ) <> FB_DATACLASS_FPOINT ) then
						n->r = astNewCONV( dtype, NULL, r )
					end if
				end if
			end if

			return n
		end if
	end if

	'' can't be byte either, as BOP will do cint(byte) op cint(byte)
	if( typeGetSize( dtype ) = 1 ) then
		return n
	end if

	'' is left side a var, idx or ptr?

	'' We can do the optimization even if there are casts, but only if they are no-conv casts
	''    dim i as integer = ...
	'' rhs cast examples (common):
	''    i = cbyte(i + 1)   <- should not just become i += 1
	''    i = clng(i + 1)    <- this is a noconv cast on 32bit, but not 64bit
	''    i = cuint(i + 1)   <- noconv cast
	'' lhs cast examples (uncommon):
	''    cbyte(i) = i + 1   <- syntax error
	''    cuint(i) = i + 1   <- allowed noconv cast
	''    clng(i) = i + 1    <- allowed noconv cast on 32bit, syntax error on 64bit
	var lnocast = astSkipNoConvCAST( l )
	var rnocast = astSkipNoConvCAST( r )

	select case as const lnocast->class
	case AST_NODECLASS_VAR, AST_NODECLASS_IDX, AST_NODECLASS_DEREF, _
	     AST_NODECLASS_IIF

	case AST_NODECLASS_FIELD
		'' isn't it a bitfield?
		if( symbFieldIsBitfield( lnocast->sym ) ) then
			return n
		end if

	case else
		return n
	end select

	'' is right side an unary or binary operation?
	select case rnocast->class
	case AST_NODECLASS_UOP
		exit select

	case AST_NODECLASS_BOP
		'' can't be a relative op -- unless EMIT is changed to not assume
		'' the res operand is a reg
		if( astOpIsRelational( rnocast->op.op ) ) then
			return n
		end if

	case else
		return n
	end select

	'' node result is an integer too?
	if( typeGetClass( astGetDataType( rnocast ) ) <> FB_DATACLASS_INTEGER ) then
		return n
	end if

	'' is the UOP/BOP's lhs operand the same as the ASSIGN's lhs?
	'' There may be a noconv cast here too, for example:
	''    i = cuint(i) + 1
	if( astIsTreeEqual( lnocast, astSkipNoConvCAST( rnocast->l ) ) = FALSE ) then
		return n
	end if

	'' delete assign node and alert UOP/BOP to not allocate a result (IR is aware)
	rnocast->op.options and= not AST_OPOPT_ALLOCRES

	''  =             o
	'' / \           / \
	''d   o     =>  d   expr
	''   / \
	''  d   expr

	astDelNode( n )
	astDelTree( l )
	if( r <> rnocast ) then
		'' If r had a noconv cast, delete that too, so the UOP/BOP ends up at toplevel
		astDelNode( r )
		r = rnocast
	end if

	return r

end function

''::::
function hOptSelfAssign _
	( _
		byval n as ASTNODE ptr _
	) as ASTNODE ptr

	''  =           NOP
	'' / \   =>
	'' d  d

	dim as ASTNODE ptr l = any, r = any

	function = n

	if( n = NULL ) then
		exit function
	end if

	if n->class <> AST_NODECLASS_ASSIGN then
		exit function
	end if

	l = n->l
	r = n->r

	if( astIsTreeEqual( l, r ) = FALSE ) then
		exit function
	end if

	astDelNode( n )
	astDelTree( l )
	astDelTree( r )

	function = astNewNOP( )
end function

''::::
function hOptSelfCompare _
	( _
		byval n as ASTNODE ptr _
	) as ASTNODE ptr

	dim as ASTNODE ptr l = any, r = any

	function = n

	if( n = NULL ) then
		exit function
	end if

	if n->class <> AST_NODECLASS_BOP then
		exit function
	end if

	l = n->l
	r = n->r

	if( astIsTreeEqual( l, r ) = FALSE ) then
		exit function
	end if

	'' take care, trees are equal, but if either tree has side effects
	'' like function calls that mutate state, we optimize those calls out

	'' don't optimize if we want precise math and operands are floating point
	if( env.clopt.fpmode = FB_FPMODE_PRECISE ) then
		if( (typeGetClass( astGetDataType( l ) ) = FB_DATACLASS_FPOINT) or _
			(typeGetClass( astGetDataType( r ) ) = FB_DATACLASS_FPOINT) ) then
			exit function
		end if
	end if

	dim as integer c

	select case as const n->op.op
	case AST_OP_EQ, AST_OP_LE, AST_OP_GE
		if( (n->op.options and AST_OPOPT_DOINVERSE) <> 0 ) then
			c = 0
		else
			c = -1
		end if
	case AST_OP_NE, AST_OP_GT, AST_OP_LT
		if( (n->op.options and AST_OPOPT_DOINVERSE) <> 0 ) then
			c = -1
		else
			c = 0
		end if
	case else
		exit function
	end select

	astDelNode( n )
	astDelTree( l )
	astDelTree( r )

	function = astNewCONSTi( c )
end function

'':::::
private function hOptReciprocal _
	( _
		byval n as ASTNODE ptr _
	) as ASTNODE ptr

	dim as ASTNODE ptr l = any, r = any

	if( n = NULL ) then
		return NULL
	end if

	'' first check if the op is a divide
	if( astIsBOP( n, AST_OP_DIV ) ) then
		l = n->l
		if( (l <> NULL) andalso astIsCONST( l ) ) then
			if( (astGetDataType( l ) = FB_DATATYPE_SINGLE) andalso (astConstGetFloat( l ) = 1.0) ) then
				r = n->r
				if( r = NULL ) then return n
				select case as const astGetDataClass( r )
				case FB_DATACLASS_INTEGER, FB_DATACLASS_FPOINT
					if( astIsUOP( r, AST_OP_SQRT ) ) then
						'' change this to a rsqrt
						*n = *r
						n->class = AST_NODECLASS_UOP
						n->op.op = AST_OP_RSQRT
						astDelNode( r )
						astDelNode( l )
					elseif( astGetDataType( r ) = FB_DATATYPE_SINGLE ) then
						'' change this to a rcp
						astDelNode( n )
						n = astNewUOP( AST_OP_RCP, r )
						astDelNode( l )
					end if
				end select
			end if
		end if
	end if

	'' walk
	l = n->l
	if( l <> NULL ) then
		n->l = hOptReciprocal( l )
	end if

	r = n->r
	if( r <> NULL ) then
		n->r = hOptReciprocal( r )
	end if

	return n

end function

function astOptimizeTree( byval n as ASTNODE ptr ) as ASTNODE ptr
	'' The order of calls below matters!

	astBeginHideWarnings( )

	n = hOptAssoc( n, AST_OP_ADD )

	n = hOptAssoc( n, AST_OP_MUL )

	n = hOptConstDistMUL( n )

	n = hOptConstAccum( n, TRUE )

	n = hOptConstAccum( n, FALSE )

	hOptConstRemNeg( n )

	n = hOptConstIDX( n )

	n = hOptToShift( n )

	n = hOptBOP32( n )

	n = hOptLogic( n )

	n = hOptNullOp( n )

	n = hOptSelfAssign( n )

	n = hOptSelfCompare( n )

	if( (irGetOption( IR_OPT_FPUCONV ) = FALSE) and _
	    (env.clopt.backend = FB_BACKEND_GAS) ) then
		n = hDoOptRemConv( n )
	end if

	'' (not even checking irSupportsOp() here, because neither
	'' C/LLVM backends support reciprocal ops)
	if( irGetOption( IR_OPT_MISSINGOPS ) = FALSE ) then
		if( env.clopt.fpmode = FB_FPMODE_FAST ) then
			n = hOptReciprocal( n )
		end if
	end if

	astEndHideWarnings( )

	function = n
end function

'' end of ast/optimize/ast-optimize.bas
