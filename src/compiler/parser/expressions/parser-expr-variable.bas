'' Project: FreeBASIC compiler - BASIC expression grammar
'' -----------------------------------------
''
'' File: parser/expressions/parser-expr-variable.bas
''
'' Purpose:
''
''     Parse variable parsing (scalars, arrays, fields and anything between).
''
'' Responsibilities:
''
''     - parse expressions at the required precedence level
''     - resolve symbols and construct typed AST expressions
''
'' This file intentionally does NOT contain:
''
''     - token buffer allocation or machine instruction encoding
''

'' variable parsing (scalars, arrays, fields and anything between)
''
'' chng: sep/2004 written [v1ctor]
''       oct/2004 arrays on fields [v1c]


#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "parser/parser.bi"

declare sub fbSemanticModelStringIndex(byval result as ASTNODE ptr, _
	byval operand_id as longint, byval index_id as longint, byval selected_id as longint, _
	byref source_start as LEX_LOCATION, byval nonphysical_start as longint)

#include once "ast/ast.bi"
#include once "tooling/semantic-hooks.bi"
declare function fbSemanticModelMacroAccessBinding( ) as longint
#include once "tooling/semantic-expressions.bi"
#include once "tooling/semantic-diagnostics.bi"
#include once "tooling/semantic-variable-names.bi"
#include once "tooling/semantic-recovery.bi"

declare sub fbSemanticModelExportCurrentExpressionPrefix(byval expr as ASTNODE ptr)
declare sub fbSemanticModelExportCurrentDerefPrefix(byval expr as ASTNODE ptr, byval plain_member as integer)
declare sub fbSemanticModelExportCurrentMemberPrefix _
    (byval expr as ASTNODE ptr, byval fld as FBSYMBOL ptr, _
     byval receiver_dtype as integer, byval receiver_subtype as FBSYMBOL ptr)
declare sub fbSemanticModelExportMemberBinding _
	( byval sym as FBSYMBOL ptr, byval receiver as FBSYMBOL ptr, _
	  byref source as LEX_LOCATION, byval is_type as integer )
declare sub fbSemanticModelExportBinding _
	( _
		byval sym as FBSYMBOL ptr, _
		byref source as LEX_LOCATION, _
		byval is_declaration as integer _
	)

declare function cDynamicArrayIndex _
	( _
		byref sym as FBSYMBOL, _
		byval descexpr as ASTNODE ptr, _
		semantic_indices() as longint, semantic_selected_indices() as longint, byref semantic_rank as integer _
	) as ASTNODE ptr

private function hIndexExpr( ) as ASTNODE ptr
	dim as ASTNODE ptr expr = any

	expr = cExpressionWithNIDXARRAY( FALSE )
	if( expr = NULL ) then
		errReport( FB_ERRMSG_EXPECTEDEXPRESSION )
		'' error recovery: faken an expr
		expr = fbSemanticModelRecoveryNode( _
			astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
			"parser/expressions/parser-expr-variable.bas", __LINE__)
	end if

	function = expr
end function

private function hCheckIntegerIndex( byval expr as ASTNODE ptr ) as ASTNODE ptr
	'' if index isn't an integer, convert
	select case( typeGet( astGetDataType( expr ) ) )
	case FB_DATATYPE_INTEGER
		exit select

	case FB_DATATYPE_POINTER
		'' Disallow pointers explicitly, because they can be converted
		'' to integer fine, but we don't want to allow pointers as indices.
		errReport( FB_ERRMSG_INVALIDARRAYINDEX, TRUE )
		'' error recovery: fake an expr
		expr = fbSemanticModelRecoveryNode( _
			astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
			"parser/expressions/parser-expr-variable.bas", __LINE__)

	case else
		expr = astNewCONV( FB_DATATYPE_INTEGER, NULL, expr )
		if( expr = NULL ) then
			errReport( FB_ERRMSG_INVALIDARRAYINDEX, TRUE )
			'' error recovery: fake an expr
			expr = fbSemanticModelRecoveryNode( _
				astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
				"parser/expressions/parser-expr-variable.bas", __LINE__)
		end if
	end select

	function = expr
end function

''
'' FixedSizeArrayIndex = '(' Expression (',' Expression)* ')'
''
'' Difference to cDynamicArrayIndex(): Here for static (i.e. fixed-size) arrays
'' we can do compile-time bounds checking, and don't need to have an array
'' descriptor.
''
private function cFixedSizeArrayIndex _
	( byref sym as FBSYMBOL, semantic_indices() as longint, _
	  semantic_selected_indices() as longint, byref semantic_rank as integer ) as ASTNODE ptr
	dim as ASTNODE ptr expr = any, dimexpr = any
	dim as integer dimension = any
	dim as longint lower = any, upper = any

	dimension = -1
	expr = NULL
	do
		dimension += 1

		'' Too many indices given?
		if( dimension >= symbGetArrayDimensions( @sym ) ) then
			errReport( FB_ERRMSG_WRONGDIMENSIONS )
			astDelTree( expr )
			'' error recovery: fake an expr
			return fbSemanticModelRecoveryNode( _
				astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
				"parser/expressions/parser-expr-variable.bas", __LINE__)
		end if

		lower = symbArrayLbound( @sym, dimension )
		upper = symbArrayUbound( @sym, dimension )

		'' Expression
		dim as LEX_LOCATION semantic_index_start = lexGetCurrentLocation( )
		dim as longint semantic_index_nonphysical = lexGetNonphysicalTokenCount( )
		dimexpr = hIndexExpr( )
		dim as LEX_LOCATION semantic_index_end = lexGetLastLocation( )
		dim as longint semantic_index_nonphysical_end = lexGetNonphysicalTokenCount( )
		if( dimension < FB_MAXARRAYDIMS ) then
			semantic_indices(dimension) = fbSemanticModelOriginalExpression _
				(dimexpr, semantic_index_start, semantic_index_nonphysical, _
				 semantic_index_end, semantic_index_nonphysical_end)
			semantic_rank = dimension + 1
		end if
		dimexpr = hCheckIntegerIndex( dimexpr )
		if( dimension < FB_MAXARRAYDIMS ) then _
			semantic_selected_indices(dimension) = fbSemanticModelSelectedArrayIndex _
				(dimexpr, semantic_index_start, semantic_index_end, _
				 semantic_index_nonphysical, semantic_index_nonphysical_end)

		'' bounds checking
		if( env.clopt.arrayboundchk ) then
			dimexpr = astBuildBOUNDCHK( dimexpr, astNewCONSTi( lower ), astNewCONSTi( upper ), @sym )
			if( dimexpr = NULL ) then
				errReport( FB_ERRMSG_ARRAYOUTOFBOUNDS )
				'' error recovery: fake an expr
				dimexpr = fbSemanticModelRecoveryNode( _
					astNewCONSTi( lower ), "replacement-constant", __FUNCTION__, _
					"parser/expressions/parser-expr-variable.bas", __LINE__)
			end if
		end if

		if( expr = NULL ) then
			expr = dimexpr
		else
			expr = astNewBOP( AST_OP_MUL, expr, astNewCONSTi( upper - lower + 1 ) )
			expr = astNewBOP( AST_OP_ADD, expr, dimexpr )
		end if

		'' ','?
	loop while( hMatch( CHAR_COMMA ) )

	'' Not enough indices given?
	if( dimension < (symbGetArrayDimensions( @sym ) - 1) ) then
		errReport( FB_ERRMSG_WRONGDIMENSIONS )
	end if

	'' times length
	expr = astNewBOP( AST_OP_MUL, expr, astNewCONSTi( symbGetSizeOf( @sym ) ) )

	return expr
end function

private function hBuildField _
	( _
		byval varexpr as ASTNODE ptr, _
		byval offsetexpr as ASTNODE ptr, _
		byval fld as FBSYMBOL ptr, _
		byval dtype as integer, _
		byval subtype as FBSYMBOL ptr _
	) as ASTNODE ptr

	varexpr = astNewBOP( AST_OP_ADD, varexpr, offsetexpr )
	varexpr = astNewDEREF( varexpr, dtype, subtype )
	varexpr = astNewFIELD( varexpr, fld )

	function = varexpr
end function

''
'' Plain field access (bitfields are handled later):
''    foo.bar     ->  *cptr( dtype ptr, @foo + offsetof(bar) )
''
'' Fixed-size array fields:
''    foo.bar(i)  ->  *cptr( dtype ptr, @foo + offsetof(bar) + ((i + diff) * sizeof(bar)) )
''
'' Dynamic array fields:
''    foo.bar(i)  ->  descexpr->data[i + descexpr->diff]
''    foo.bar(i)  ->  *cptr( dtype ptr,
''                            *cptr( FB_ARRAYDESC ptr, @foo + offsetof(bar) + offsetof(bar.data) ) +
''                       (i + *cptr( FB_ARRAYDESC ptr, @foo + offsetof(bar) + offsetof(bar.diff) )) )
''
private function hFieldAccess _
	( _
		byval varexpr as ASTNODE ptr, _
		byref fld as FBSYMBOL, _
		byval dtype as integer, _
		byval subtype as FBSYMBOL ptr, _
		byval check_array as integer _
	) as ASTNODE ptr

	dim as ASTNODE ptr offsetexpr = any, indexexpr = any, tree = any
	dim as FBSYMBOL ptr desc = any
	dim as longint semantic_indices(0 to FB_MAXARRAYDIMS - 1)
	dim as longint semantic_selected_indices(0 to FB_MAXARRAYDIMS - 1)
	dim as integer semantic_rank = 0
	dim as LEX_LOCATION semantic_array_start = lexGetLastLocation( )
	dim as longint semantic_array_nonphysical = lexGetNonphysicalTokenCount( )
	dim as longint semantic_receiver = 0

	offsetexpr = astNewCONSTi( symbGetOfs( @fld ) )

	'' If it's an array, then either there must be an index that needs to
	'' be parsed, or we must return NIDXARRAY.
	if( symbGetArrayDimensions( @fld ) <> 0 ) then
		semantic_receiver = fbSemanticModelArrayReceiver(@fld, varexpr)
		'' No '('?
		if( (lexGetToken( ) <> CHAR_LPRNT) or fbGetIdxInParensOnly( ) ) then
			if( check_array ) then
				errReport( FB_ERRMSG_EXPECTEDINDEX )
			end if
			varexpr = astNewNIDXARRAY( hBuildField( varexpr, offsetexpr, @fld, dtype, subtype ) )
			fbSemanticModelArrayStoragePrefix(varexpr, @fld, semantic_receiver, semantic_array_start, semantic_array_nonphysical)
			return varexpr
		end if

		'' '('
		lexSkipToken( )

		'' ')'?
		if( lexGetToken() = CHAR_RPRNT ) then

			'' ')'
			lexSkipToken( )

			varexpr = astNewNIDXARRAY( hBuildField( varexpr, offsetexpr, @fld, dtype, subtype ) )
			fbSemanticModelArrayStoragePrefix(varexpr, @fld, semantic_receiver, semantic_array_start, semantic_array_nonphysical)
			return varexpr
		end if

		if( symbIsDynamic( @fld ) ) then
			'' Dynamic array field; access the descriptor field (same offset)
			desc = symbGetArrayDescriptor( @fld )
			if( desc = NULL ) then
				errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
				astDelTree( offsetexpr )
				astDelTree( varexpr )
				return NULL
			end if
			varexpr = astNewBOP( AST_OP_ADD, varexpr, offsetexpr )
			varexpr = astNewCONV( typeAddrOf( symbGetFullType( desc ) ), symbGetSubtype( desc ), varexpr, AST_CONVOPT_DONTCHKPTR or AST_CONVOPT_DONTWARNCONST )

			tree = NULL
			if( astHasSideFx( varexpr ) ) then
				tree = astNewLINK( tree, astRemSideFx( varexpr ), AST_LINK_RETURN_RIGHT )
			end if

			indexexpr = cDynamicArrayIndex( fld, astNewDEREF( astCloneTree( varexpr ) ), semantic_indices(), semantic_selected_indices(), semantic_rank )

			'' *cptr( dtype ptr, var->descriptor.data + index )
			varexpr = astNewBOP( AST_OP_ADD, varexpr, astNewCONSTi( symb.fbarray_data ) )
			varexpr = astNewCONV( typeMultAddrOf( dtype, 2 ), subtype, varexpr, AST_CONVOPT_DONTCHKPTR or AST_CONVOPT_DONTWARNCONST )
			varexpr = astNewDEREF( varexpr )
			varexpr = astNewBOP( AST_OP_ADD, varexpr, indexexpr )
			varexpr = astNewDEREF( varexpr )

			varexpr = astNewLINK( tree, varexpr, AST_LINK_RETURN_RIGHT )
		else
			'' index + diff
			indexexpr = cFixedSizeArrayIndex( fld, semantic_indices(), semantic_selected_indices(), semantic_rank )
			indexexpr = astNewBOP( AST_OP_ADD, indexexpr, astNewCONSTi( symbGetArrayDiff( @fld ) ) )
			offsetexpr = astNewBOP( AST_OP_ADD, offsetexpr, indexexpr )

			varexpr = hBuildField( varexpr, offsetexpr, @fld, dtype, subtype )
		end if

		'' ')'
		if( hMatch( CHAR_RPRNT ) = FALSE ) then
			errReport( FB_ERRMSG_EXPECTEDRPRNT )
			'' error recovery: skip until next ')'
			hSkipUntil( CHAR_RPRNT, TRUE )
		end if
		fbSemanticModelArraySubscripts(varexpr, @fld, semantic_indices(), semantic_selected_indices(), semantic_rank, semantic_array_start, semantic_array_nonphysical, semantic_receiver)
	else
		varexpr = hBuildField( varexpr, offsetexpr, @fld, dtype, subtype )
	end if

	return varexpr
end function

'':::::
'' MemberId       =   ID ArrayIdx?
''
private function hMemberId( byval parent as FBSYMBOL ptr, byval allow_inner as integer ) as FBSYMBOL ptr
	dim as FBSYMBOL ptr res = any
	dim as LEX_LOCATION semantic_site = lexGetCurrentLocation( )

	if( parent = NULL ) then
		errReport( FB_ERRMSG_EXPECTEDUDT, TRUE )
		'' no error recovery: caller will take care
		return NULL
	end if

	'' ID?
	select case as const lexGetClass( )
	case FB_TKCLASS_IDENTIFIER, FB_TKCLASS_KEYWORD, FB_TKCLASS_QUIRKWD
		exit select

	case else
		errReport( FB_ERRMSG_EXPECTEDIDENTIFIER )
		'' no error recovery: caller will take care
		return NULL
	end select

	res = NULL

	select case( lexGetToken( ) )
	case FB_TK_CONSTRUCTOR
		res = symbGetCompCtorHead( parent )
	case FB_TK_DESTRUCTOR
		res = symbGetCompDtor1( parent )
	end select

	if( res ) then
		if( allow_inner ) then fbSemanticModelExportMemberBinding(res, parent, semantic_site, TRUE)
		return res
	end if

	dim as FBSYMCHAIN ptr chain_ = symbLookupCompField( parent, lexGetText( ) )
	if( (chain_ = NULL) orelse (chain_->sym = NULL) ) then
		errReportUndef( FB_ERRMSG_ELEMENTNOTDEFINED, lexGetText( ) )
		'' no error recovery: caller will take care
		lexSkipToken( )
		return NULL
	end if

	'' symbLookupCompField()) which calls symbLookupAt() was
	'' called with an explicit parent, so we should expect
	'' that locals and params and any other symbols that shouldn't
	'' be access through parent are already filtered out.  So
	'' we can just return the first symbol found without searching
	'' through any extra symbols or chains.

	dim as FBSYMBOL ptr sym = chain_->sym

	select case as const symbGetClass( sym )
	'' field, static members, or inner types?
	case FB_SYMBCLASS_FIELD, FB_SYMBCLASS_VAR, _
	     FB_SYMBCLASS_CONST, FB_SYMBCLASS_ENUM

		'' Check visibility of member
		if( symbCheckAccess( sym ) = FALSE ) then
			errReport( FB_ERRMSG_ILLEGALMEMBERACCESS )
		end if

	case FB_SYMBCLASS_STRUCT, FB_SYMBCLASS_TYPEDEF, FB_SYMBCLASS_FWDREF
		if( allow_inner = FALSE ) then
			errReportUndef( FB_ERRMSG_ELEMENTNOTDEFINED, lexGetText( ) )
			'' no error recovery: caller will take care
			lexSkipToken( )
			return NULL
		end if

	'' method?
	case FB_SYMBCLASS_PROC
		exit select

	case else
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return NULL
	end select

	if( allow_inner or ((symbGetClass(sym) <> FB_SYMBCLASS_VAR) and _
	    (symbGetClass(sym) <> FB_SYMBCLASS_PROC)) ) then
		'' ALLOW_INNER identifies the type-member grammar, independently of
		'' whether the same field also appears in an enclosing expression.
		fbSemanticModelExportMemberBinding(sym, parent, semantic_site, allow_inner)
	end if
	return sym

end function

'':::::
'' UdtMember       =   MemberId ('.' MemberId)*
''
function cUdtMember _
	( _
		byval dtype as integer, _
		byval subtype as FBSYMBOL ptr, _
		byval varexpr as ASTNODE ptr, _
		byval check_array as integer, _
		byval options as FB_PARSEROPT, _
		byval export_prefixes as integer _
	) as ASTNODE ptr

	'' note: assuming a pointer is being passed to this function
	dim as integer is_ptr = TRUE
	dim as integer mask = typeGetConstMask( dtype )
	dim as integer export_semantics = fbSemanticModelEnabled( ) and export_prefixes

	do
		dim as LEX_LOCATION semantic_member_site = lexGetCurrentLocation( )
		dim as longint semantic_member_nonphysical = lexGetNonphysicalTokenCount( )
		dim as longint semantic_binding_before = fbSemanticModelBindingCount( )
	dim as longint semantic_macro_before = fbSemanticModelMacroAccessBinding( )
        '' Field lookup can select an inherited declaration. Keep the
        '' actual record type before dtype/subtype become the selected field.
        dim as integer semantic_receiver_dtype = dtype
        dim as FBSYMBOL ptr semantic_receiver_subtype = subtype
		dim as FBSYMBOL ptr fld = hMemberId( subtype, FALSE )
		dim as longint semantic_binding = fbSemanticModelBindingCount( )
		if( semantic_binding = semantic_binding_before ) then semantic_binding = 0
	if( fbSemanticModelMacroAccessBinding( ) <> semantic_macro_before ) then semantic_binding = fbSemanticModelMacroAccessBinding( )
		if( fld = NULL ) then
			return NULL
		end if

		select case as const symbGetClass( fld )
		'' const? (enum elmts too), exit
		case FB_SYMBCLASS_CONST
			lexSkipToken( LEXCHECK_POST_SUFFIX )

			astDeltree( varexpr )
			varexpr = astBuildConst( fld )
			fbSemanticModelConstantExpression(varexpr, fld, semantic_member_site, semantic_member_nonphysical)
			if( export_semantics ) then
				fbSemanticModelExportCurrentExpressionPrefix(varexpr)
			end if
			return varexpr

		'' enum?
		case FB_SYMBCLASS_ENUM
			lexSkipToken( LEXCHECK_POST_SUFFIX )

			astDeltree( varexpr )
			varexpr = NULL

			'' '.'?
			if( lexGetToken( ) <> CHAR_DOT ) then
				return NULL
			end if

		'' field?
		case FB_SYMBCLASS_FIELD
			lexSkipToken( LEXCHECK_POST_SUFFIX )

			'' make sure the field inherits the parent's constant mask
			dtype = symbGetFullType( fld ) or mask
			subtype = symbGetSubType( fld )

			if( is_ptr = FALSE ) then
				varexpr = astNewADDROF( varexpr )
			end if

			varexpr = hFieldAccess( varexpr, *fld, dtype, subtype, check_array )
			if( varexpr = NULL ) then return NULL
			varexpr->semantic_binding = semantic_binding
			if( export_semantics ) then
				fbSemanticModelExportCurrentMemberPrefix(varexpr, fld, semantic_receiver_dtype, semantic_receiver_subtype)
			end if

			'' Only continue if the field was an UDT and there's a '.' following
			if( (typeGetDtAndPtrOnly( dtype ) <> FB_DATATYPE_STRUCT) or _
			    (lexGetToken( ) <> CHAR_DOT) or _
			    astIsNIDXARRAY( varexpr ) ) then
				return varexpr
			end if

			is_ptr = FALSE

		'' static var?
		case FB_SYMBCLASS_VAR
			astDelTree( varexpr )
			varexpr = cVariableEx( fld, check_array, subtype )
			if( export_semantics ) then
				fbSemanticModelExportCurrentExpressionPrefix(varexpr)
			end if

			'' make sure the field inherits the parent's constant mask
			dtype = symbGetFullType( fld ) or mask
			subtype = symbGetSubType( fld )

			select case typeGet( dtype )
			case FB_DATATYPE_STRUCT ', FB_DATATYPE_CLASS
				if( lexGetToken( ) <> CHAR_DOT ) then
					return varexpr
				end if

			case else
				return varexpr
			end select

			is_ptr = FALSE

		'' method?
		case FB_SYMBCLASS_PROC
			if( is_ptr ) then
				varexpr = astNewDEREF( varexpr, dtype, subtype )
			end if

			varexpr = cMethodCall( fld, varexpr, options )
			if( export_semantics ) then
				fbSemanticModelExportCurrentExpressionPrefix(varexpr)
			end if
			return varexpr

		case else
			errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
			return NULL
		end select

		lexSkipToken( LEXCHECK_NOPERIOD or LEXCHECK_POST_SUFFIX )
	loop

	return varexpr
end function

'':::::
'' UdtTypeMember       =   ('.' MemberId)*
''
sub cUdtTypeMember _
	( _
		byref dtype as integer, _
		byref subtype as FBSYMBOL ptr, _
		byref lgt as longint, _
		byref is_fixlenstr as integer, _
		byref ret_sym as FBSYMBOL ptr _
	)

	'' UDT type followed by '.'?
	while( lexGetToken( ) = CHAR_DOT )
		if( typeGetDtOnly( dtype ) <> FB_DATATYPE_STRUCT ) then
			exit while
		end if

		'' '.'
		lexSkipToken( LEXCHECK_NOPERIOD )

		'' check member field, See also hLenSizeof()
		dim sym as FBSYMBOL ptr = hMemberId( subtype, TRUE )

		if( sym ) then
			'' ID
			lexSkipToken( LEXCHECK_POST_SUFFIX )

			ret_sym = sym

			'' Struct? must be a type and could be followed by '.' member access
			if( symbGetClass( sym ) = FB_SYMBCLASS_STRUCT ) then
				subtype = sym
			else
				dtype = symbGetFullType( sym )
				subtype = symbGetSubType( sym )
			end if

			lgt = symbGetSizeOf( sym )
			is_fixlenstr = symbGetIsFixLenStr( sym )

			'' const string? get the size from the constant string value
			if( symbGetClass( sym ) = FB_SYMBCLASS_CONST ) then
				select case( typeGetDtAndPtrOnly( dtype ) )
				case FB_DATATYPE_WCHAR, FB_DATATYPE_CHAR, FB_DATATYPE_STRING, FB_DATATYPE_USTRING, FB_DATATYPE_FIXSTR
					is_fixlenstr = TRUE
					lgt = symbGetSizeOf( symbGetConstStr( sym ) )
					exit while
				end select
			end if
		else
			exit while

		end if
	wend
end sub

'':::::
function cMemberAccess _
	( _
		byval dtype as integer, _
		byval subtype as FBSYMBOL ptr, _
		byval expr as ASTNODE ptr _
	) as ASTNODE ptr

	'' proc call?
	if( astIsCALL( expr ) ) then
		expr = astBuildCallResultUdt( expr )
	end if

	'' build: cast( udt ptr, (cast( byte ptr, @udt) + fldexpr))->field
	function = cUdtMember( dtype, subtype, astNewADDROF( expr ), TRUE )

end function

'':::::
private function hStrIndexing _
	( _
		byval dtype as integer, _
		byval varexpr as ASTNODE ptr, _
		byval idxexpr as ASTNODE ptr _
	) as ASTNODE ptr

	'' string concatenation is delayed because optimizations..
	varexpr = astUpdStrConcat( varexpr )

	if( typeGet( dtype ) = FB_DATATYPE_USTRING ) then
		var indexed = astNewNode( AST_NODECLASS_USTRINDEX, typeJoin( dtype, FB_DATATYPE_ULONG ) )
		indexed->l = varexpr
		indexed->r = idxexpr
		return indexed
	end if

	'' function deref?
	if( astIsCALL( varexpr ) ) then
		'' not allowed, STRING and WCHAR results are temporary
		errReport( FB_ERRMSG_SYNTAXERROR, TRUE )
	end if

	if( typeIsDynamicString( typeGet( dtype ) ) ) then
		'' deref
		varexpr = astBuildStrPtr( varexpr )
	else
		'' address of
		varexpr = astNewADDROF( varexpr )
	end if

	'' add index
	if( typeGet( dtype ) = FB_DATATYPE_WCHAR ) then
		'' times sizeof( wchar ) if it's wstring
		idxexpr = astNewBOP( AST_OP_MUL, idxexpr, _
		                     astNewCONSTi( typeGetSize( env.target.wchar ) ) )
	end if

	'' null pointer checking
	if( env.clopt.arrayboundchk ) then
		varexpr = astBuildPTRCHK( varexpr )
	end if

	varexpr = astNewBOP( AST_OP_ADD, varexpr, idxexpr )

	'' wstring?
	if( typeGet( dtype ) = FB_DATATYPE_WCHAR ) then
		dtype = typeJoin( dtype, env.target.wchar )
	else
		dtype = typeJoin( dtype, FB_DATATYPE_UBYTE )
	end if

	'' make a pointer
	return astNewDEREF( varexpr, dtype, NULL )

end function

'' '*'*
private function hMultiDeref( ) as integer
	dim as integer derefs
	while( lexGetToken( ) = FB_TK_DEREFCHAR )
		lexSkipToken( LEXCHECK_NOPERIOD )
		derefs += 1
	wend
	function = derefs
end function

'':::::
''MemberDeref   =   (('->' DREF* | '[' Expression ']' '.'?) UdtMember)* .
''
'' Member dereference is one left-to-right grammar pass over shared chain state.
''
function cMemberDeref _
	( _
		byval dtype as integer, _
		byval subtype as FBSYMBOL ptr, _
		byval varexpr as ASTNODE ptr, _
		byval check_array as integer _
	) as ASTNODE ptr

	dim as integer derefcnt = any
	dim as longint lgt = any
	dim as ASTNODE ptr idxexpr = any
	dim as integer export_semantics = fbSemanticModelEnabled( )

	function = NULL

	do
		idxexpr = NULL
		dim as longint semantic_pointer = 0, semantic_index = 0
		dim as integer plain_member = FALSE
		dim as LEX_LOCATION semantic_index_start = lexGetLastLocation( )
		dim as longint semantic_index_nonphysical = lexGetNonphysicalTokenCount( )
		dim as LEX_LOCATION semantic_index_value_start, semantic_index_value_end
		dim as longint semantic_index_value_nonphysical_start = 0
		dim as longint semantic_index_value_nonphysical_end = 0
		dim as longint semantic_selected_index = 0

		select case( lexGetToken( ) )
		'' ('->' DREF* UdtMember)*
		case FB_TK_FIELDDEREF
			derefcnt = 0

			if( typeIsPtr( dtype ) ) then
				'' '->'
				lexSkipToken( LEXCHECK_NOPERIOD )
				dtype = typeDeref( dtype )

				select case( typeGetDtAndPtrOnly( dtype ) )
				'' incomplete type?
				case FB_DATATYPE_VOID, FB_DATATYPE_FWDREF
					errReport( FB_ERRMSG_INCOMPLETETYPE, TRUE )
					dtype = FB_DATATYPE_INTEGER
					subtype = NULL

				case FB_DATATYPE_STRUCT ', FB_DATATYPE_CLASS
					exit select

				case else
					errReport( FB_ERRMSG_INVALIDDATATYPES, TRUE )
					dtype = FB_DATATYPE_INTEGER
					subtype = NULL
				end select

				if( env.clopt.nullptrchk ) then
					varexpr = astBuildPTRCHK( varexpr )
				end if

				'' DREF*
				derefcnt += hMultiDeref( )

				'' UdtMember
				varexpr = cUdtMember(dtype, subtype, varexpr, check_array, 0, _
					derefcnt = 0)
				plain_member = (derefcnt = 0)
			else
				'' check op overloading
				if( symb.globOpOvlTb(AST_OP_FLDDEREF).head = NULL ) then
					errReport( FB_ERRMSG_EXPECTEDPOINTER, TRUE )
					exit do
				end if

				dim as FBSYMBOL ptr proc = any
				dim as FB_ERRMSG err_num = FB_ERRMSG_OK

				proc = symbFindUopOvlProc( AST_OP_FLDDEREF, varexpr, @err_num )
				if( proc = NULL ) then
					errReport( FB_ERRMSG_EXPECTEDPOINTER, TRUE )
					exit do
				end if

				'' build a proc call
				varexpr = astBuildCall( proc, varexpr )
				if( varexpr = NULL ) then
					exit function
				end if

				'' '->'
				lexSkipToken( LEXCHECK_NOPERIOD )

				'' DREF*
				derefcnt += hMultiDeref( )

				'' MemberAccess
				varexpr = cMemberAccess( astGetFullType( varexpr ), _
				                         astGetSubType( varexpr ), varexpr )
			end if

			if( varexpr = NULL ) then
				exit function
			end if

			'' non-indexed array?
			if( astIsNIDXARRAY( varexpr ) ) then
				if( derefcnt > 0 ) then
					errReport( FB_ERRMSG_EXPECTEDPOINTER, TRUE )
				end if

				exit do
			end if

			dtype = astGetFullType( varexpr )
			subtype = astGetSubType( varexpr )

			if( derefcnt > 0 ) then
				varexpr = astBuildMultiDeref( derefcnt, varexpr, dtype, subtype )
				if( varexpr = NULL ) then
					exit function
				end if

				dtype = astGetFullType( varexpr )
				subtype = astGetSubType( varexpr )
			end if

		'' '['
		case CHAR_LBRACKET
			if( export_semantics andalso ((typeGetDtAndPtrOnly(dtype) = FB_DATATYPE_STRUCT) orelse typeIsPtr( dtype ) orelse _
				(typeGetDtAndPtrOnly(dtype) = FB_DATATYPE_STRING) orelse _
				(typeGetDtAndPtrOnly(dtype) = FB_DATATYPE_USTRING) orelse _
				(typeGetDtAndPtrOnly(dtype) = FB_DATATYPE_FIXSTR) orelse _
				(typeGetDtAndPtrOnly(dtype) = FB_DATATYPE_CHAR) orelse _
				(typeGetDtAndPtrOnly(dtype) = FB_DATATYPE_WCHAR)) ) then
				semantic_pointer = fbSemanticModelPointerIndexPrefix(varexpr, _
					semantic_index_start, semantic_index_nonphysical)
			end if
			lexSkipToken( )

			'' Expression
			semantic_index_value_start = lexGetCurrentLocation( )
			semantic_index_value_nonphysical_start = lexGetNonphysicalTokenCount( )
			idxexpr = hIndexExpr( )
			semantic_index_value_end = lexGetLastLocation( )
			semantic_index_value_nonphysical_end = lexGetNonphysicalTokenCount( )

			'' ']'
			if( lexGetToken( ) <> CHAR_RBRACKET ) then
				errReport( FB_ERRMSG_SYNTAXERROR )
				'' error recovery: skip until next ']'
				hSkipUntil( CHAR_RBRACKET, TRUE )
			else
				lexSkipToken( )
			end if

			select case( typeGetDtAndPtrOnly( dtype ) )
			'' string, fixstr, w|zstring? In that case '[]' means string indexing, not MemberDeref.
			case FB_DATATYPE_STRING, FB_DATATYPE_USTRING, FB_DATATYPE_FIXSTR, _
			     FB_DATATYPE_CHAR, FB_DATATYPE_WCHAR
				'' Capture the typed written index before hCheckIntegerIndex
				'' and hStrIndexing consume it. String indexing is a separate
				'' family from pointer arithmetic, despite its lowered address.
				if( export_semantics ) then
					semantic_index = fbSemanticModelOriginalExpression _
						(idxexpr, semantic_index_value_start, semantic_index_value_nonphysical_start, _
						 semantic_index_value_end, semantic_index_value_nonphysical_end)
				end if
				idxexpr = hCheckIntegerIndex( idxexpr )
				if( export_semantics ) then
					semantic_selected_index = fbSemanticModelSelectedArrayIndex(idxexpr, _
						semantic_index_value_start, semantic_index_value_end, _
						semantic_index_value_nonphysical_start, semantic_index_value_nonphysical_end)
				end if
				varexpr = hStrIndexing( dtype, varexpr, idxexpr )
				if( export_semantics ) then
					fbSemanticModelPointerIndexPrefix(varexpr, semantic_index_start, semantic_index_nonphysical)
					fbSemanticModelStringIndex(varexpr, semantic_pointer, semantic_index, semantic_selected_index, _
						semantic_index_start, semantic_index_nonphysical)
					fbSemanticModelIndexConversion(varexpr, "string", semantic_index, semantic_selected_index, 0, 1)
				end if
				semantic_pointer = 0: semantic_index = 0
				idxexpr = NULL

				dtype = astGetFullType( varexpr )
				subtype = astGetSubType( varexpr )

			'' [] overloaded for UDT?
			case FB_DATATYPE_STRUCT
				dim as longint semantic_container_receiver = semantic_pointer
				'' A UDT operator is not built-in pointer arithmetic. Its native
				'' receiver identity belongs only to the accessor observation.
				semantic_pointer = 0
				dim as FB_ERRMSG err_num = FB_ERRMSG_OK
				var proc = symbFindSelfBopOvlProc( AST_OP_PTRINDEX, varexpr, idxexpr, @err_num )
				if( proc ) then
					dim as string semantic_data_pointer
					if( export_semantics ) then
						semantic_index = fbSemanticModelOriginalExpression _
							(idxexpr, semantic_index_value_start, semantic_index_value_nonphysical_start, _
							 semantic_index_value_end, semantic_index_value_nonphysical_end)
						semantic_data_pointer = fbSemanticModelContainerDataPointerCandidate(varexpr, proc, semantic_container_receiver, semantic_index)
					end if
					varexpr = astBuildCall( proc, varexpr, idxexpr )
					if( varexpr = NULL ) then
						exit function
					end if
					if( export_semantics ) then
						fbSemanticModelPointerIndexPrefix(varexpr, semantic_index_start, semantic_index_nonphysical)
						fbSemanticModelContainerDataPointerResult(varexpr, semantic_data_pointer, semantic_container_receiver, semantic_index)
					end if
				else
					if( err_num = FB_ERRMSG_OK ) then
						errReport( FB_ERRMSG_EXPECTEDPOINTER, TRUE )
					end if
				end if

				'' '.'?
				if( lexGetToken( ) = CHAR_DOT ) then
					lexSkipToken( LEXCHECK_NOPERIOD )

					'' member access on overloaded []'s return type must be UDT
					if( astGetDataType( varexpr ) <> FB_DATATYPE_STRUCT ) then
						errReport( FB_ERRMSG_EXPECTEDUDT, TRUE )
						exit function
					end if

					'' MemberAccess
					varexpr = cMemberAccess( astGetFullType( varexpr ), _
					                         astGetSubType( varexpr ), varexpr )
					if( varexpr = NULL ) then
						exit function
					end if

					'' non-indexed array?
					if( astIsNIDXARRAY( varexpr ) ) then
						exit do
					end if
				end if

				dtype = astGetFullType( varexpr )
				subtype = astGetSubType( varexpr )

			case else
				select case( typeGetDtAndPtrOnly( dtype ) )
				'' Incomplete type? (nicer error message)
				case FB_DATATYPE_VOID, FB_DATATYPE_FWDREF
					errReport( FB_ERRMSG_INCOMPLETETYPE, TRUE )
					dtype = typeAddrOf( FB_DATATYPE_INTEGER )
					subtype = NULL

				case else
					if( typeIsPtr( dtype ) = FALSE ) then
						errReport( FB_ERRMSG_EXPECTEDPOINTER, TRUE )
						exit do
					end if
				end select

				'' Determine sizeof(...)
				dtype = typeDeref( dtype )
				lgt = symbCalcLen( dtype, subtype )
				if( lgt = 0 ) then
					errReport( FB_ERRMSG_INCOMPLETETYPE, TRUE )
					dtype = FB_DATATYPE_INTEGER
					subtype = NULL
					lgt = typeGetSize( FB_DATATYPE_INTEGER )
				end if

				'' For the normal ptr[index] operation, the index must be an INTEGER
				if( export_semantics ) then
					semantic_index = fbSemanticModelOriginalExpression _
						(idxexpr, semantic_index_value_start, semantic_index_value_nonphysical_start, _
						 semantic_index_value_end, semantic_index_value_nonphysical_end)
					fbSemanticModelSubscriptReplacement(varexpr, idxexpr, semantic_pointer, semantic_index)
				end if
				idxexpr = hCheckIntegerIndex( idxexpr )
				if( export_semantics ) then
					semantic_selected_index = fbSemanticModelSelectedArrayIndex(idxexpr, _
						semantic_index_value_start, semantic_index_value_end, _
						semantic_index_value_nonphysical_start, semantic_index_value_nonphysical_end)
				end if

				'' null pointer checking
				if( env.clopt.nullptrchk ) then
					varexpr = astBuildPTRCHK( varexpr )
				end if

				'' ptr[index]  =>  ptr + (index * sizeof(*ptr))
				'' (DEREF added later below, so we can pass the pointer to cUdtMember() first if needed)
				varexpr = astNewBOP( AST_OP_ADD, varexpr, _
				                     astNewBOP( AST_OP_MUL, idxexpr, astNewCONSTi( lgt ) ) )

				'' '.'?
				if( lexGetToken( ) = CHAR_DOT ) then
					'' A . member access can only follow a [] ptr index operation if the type now is a UDT
					if( typeGetDtAndPtrOnly( dtype ) <> FB_DATATYPE_STRUCT ) then
						errReport( FB_ERRMSG_INVALIDDATATYPES )
						exit do
					end if
					lexSkipToken( LEXCHECK_NOPERIOD )

					varexpr = cUdtMember( dtype, subtype, varexpr, check_array )
					if( varexpr = NULL ) then
						exit function
					end if

					'' non-indexed array?
					if( astIsNIDXARRAY( varexpr ) ) then
						exit do
					end if

					dtype = astGetFullType( varexpr )
					subtype = astGetSubType( varexpr )
				else
					varexpr = astNewDEREF( varexpr, dtype, subtype )
				end if

			end select

		'' '.'?
		case CHAR_DOT
			if( typeIsPtr( dtype ) ) then
				errReport( FB_ERRMSG_EXPECTEDUDT, TRUE )
			end if

			exit do

		'' Only processing -> and [] here...
		case else
			exit do
		end select

		if( export_semantics ) then
			if( (semantic_pointer > 0) andalso (semantic_index > 0) ) then
				fbSemanticModelPointerIndexPrefix(varexpr, semantic_index_start, semantic_index_nonphysical)
				fbSemanticModelPointerIndex(varexpr, semantic_pointer, semantic_index)
				fbSemanticModelIndexConversion(varexpr, "pointer", semantic_index, semantic_selected_index, 0, 1)
			else
				fbSemanticModelExportCurrentDerefPrefix(varexpr, plain_member)
			end if
		end if
	loop

	function = varexpr
end function

'':::::
''FuncPtrOrDeref    =   FuncPtr '(' Args? ')'
''                  |   MemberDeref .
''
function cFuncPtrOrMemberDeref _
	( _
		byval dtype as integer, _
		byval subtype as FBSYMBOL ptr, _
		byval expr as ASTNODE ptr, _
		byval isfuncptr as integer, _
		byval checkarray as integer _
	) as ASTNODE ptr

	''
	if( isfuncptr = FALSE ) then
		'' MemberDeref?
		expr =  cMemberDeref( dtype, subtype, expr, checkarray )
		if( expr = NULL ) then
			return NULL
		end if

		dtype = astGetDataType( expr )
		subtype = astGetSubType( expr )

		'' check for functions called through pointers
		if( lexGetToken( ) = CHAR_LPRNT ) then
			if( dtype = typeAddrOf( FB_DATATYPE_FUNCTION ) ) then
				isfuncptr = TRUE
			end if
		end if
	end if

	'' function pointer dref? call it
	if( isfuncptr = FALSE ) then
		return expr
	end if
	if( subtype = NULL ) then
		errReport( FB_ERRMSG_INCOMPLETETYPE )
		astDelTree( expr )
		return NULL
	end if
	fbSemanticModelSetAccess(expr, "callee")

	'' null pointer checking
	if( env.clopt.nullptrchk ) then
		expr = astBuildPTRCHK( expr )
	end if

	'' function?
	if( symbGetType( subtype ) <> FB_DATATYPE_VOID ) then
		expr = cFunctionCall( NULL, subtype, expr )
		if( expr = NULL ) then
			return NULL
		end if

	'' sub..
	else
		if( fbGetIsExpression( ) = FALSE ) then
			expr = cProcCall( NULL, subtype, expr )
		else
			errReport( FB_ERRMSG_SYNTAXERROR )
			'' error recovery: fake an expr
			expr = fbSemanticModelRecoveryNode( _
				astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
				"parser/expressions/parser-expr-variable.bas", __LINE__)
		end if
	end if

	return expr

end function

'' DynamicArrayIndex = '(' Expression (',' Expression)* ')'
private function cDynamicArrayIndex _
	( _
		byref sym as FBSYMBOL, _
		byval descexpr as ASTNODE ptr, _
		semantic_indices() as longint, semantic_selected_indices() as longint, byref semantic_rank as integer _
	) as ASTNODE ptr

	dim as ASTNODE ptr expr = any, dimexpr = any
	dim as integer dimension = any
	dim as longint dimoffset = any

	assert( astHasSideFx( descexpr ) = FALSE )

	dimension = -1
	expr = NULL
	do
		dimension += 1
		dimoffset = symb.fbarray_dimtb + (dimension * symbGetSizeOf( symb.fbarraydim ))

		'' Expression
		dim as LEX_LOCATION semantic_index_start = lexGetCurrentLocation( )
		dim as longint semantic_index_nonphysical = lexGetNonphysicalTokenCount( )
		dimexpr = hIndexExpr( )
		dim as LEX_LOCATION semantic_index_end = lexGetLastLocation( )
		dim as longint semantic_index_nonphysical_end = lexGetNonphysicalTokenCount( )
		if( dimension < FB_MAXARRAYDIMS ) then
			semantic_indices(dimension) = fbSemanticModelOriginalExpression _
				(dimexpr, semantic_index_start, semantic_index_nonphysical, _
				 semantic_index_end, semantic_index_nonphysical_end)
			semantic_rank = dimension + 1
		end if
		dimexpr = hCheckIntegerIndex( dimexpr )
		if( dimension < FB_MAXARRAYDIMS ) then _
			semantic_selected_indices(dimension) = fbSemanticModelSelectedArrayIndex _
				(dimexpr, semantic_index_start, semantic_index_end, _
				 semantic_index_nonphysical, semantic_index_nonphysical_end)

		'' bounds checking
		if( env.clopt.arrayboundchk ) then
			dimexpr = astBuildBOUNDCHK( dimexpr, _
			                            astBuildDerefAddrOf( astCloneTree( descexpr ), dimoffset + symb.fbarraydim_lbound, FB_DATATYPE_INTEGER, NULL ), _
			                            astBuildDerefAddrOf( astCloneTree( descexpr ), dimoffset + symb.fbarraydim_ubound, FB_DATATYPE_INTEGER, NULL ), @sym )
			assert( dimexpr )
		end if

		if( expr = NULL ) then
			expr = dimexpr
		else
			'' times desc(i).elements
			expr = astNewBOP( AST_OP_MUL, expr, astBuildDerefAddrOf( astCloneTree( descexpr ), dimoffset, FB_DATATYPE_INTEGER, NULL ) )
			expr = astNewBOP( AST_OP_ADD, expr, dimexpr )
		end if

		'' ','?
	loop while( hMatch( CHAR_COMMA ) )

	'' times length
	expr = astNewBOP( AST_OP_MUL, expr, astNewCONSTi( symbGetSizeOf( @sym ) ) )

	'' Dimensions Checking
	if( env.clopt.arraydimschk ) then
		'' mismatched dimensions on array fields should be caught at compile time
		'' therefore, only perform the dimension check if array is not a field
		if( symbIsField( @sym ) = FALSE ) then
			dimexpr = astNewCONSTI( dimension + 1 )
			dimexpr = astBuildBOUNDCHK( dimexpr, NULL, NULL, @sym )
			expr = astNewLINK( dimexpr, expr, AST_LINK_RETURN_RIGHT )
		end if
	end if

	'' No longer needed, all places using it should have cloned
	astDelTree( descexpr )

	if( symbGetIsDynamic( @sym ) ) then
		symbCheckDynamicArrayDimensions( @sym, dimension + 1 )
	end if

	function = expr
end function

'':::::
private function hVarAddUndecl _
	( _
		byval id as zstring ptr, _
		byval dtype as integer _
	) as FBSYMBOL ptr

	dim as FBSYMBOL ptr s = any
	dim as FBARRAYDIM dTB(0) = any
	dim as integer attrib = any, options = any
	dim as ASTNODE ptr var_ = any

	function = NULL

	if( symbGetProcStaticLocals( parser.currproc ) ) then
		attrib = FB_SYMBATTRIB_STATIC
	else
		attrib = 0

		'' inside a namespace but outside a proc?
		if( symbIsGlobalNamespc( ) = FALSE ) then
			if( fbIsModLevel( ) ) then
				if( (attrib and (FB_SYMBATTRIB_SHARED or _
				                 FB_SYMBATTRIB_COMMON or _
				                 FB_SYMBATTRIB_PUBLIC or _
				                 FB_SYMBATTRIB_EXTERN)) = 0 ) then

					'' they are never allocated on stack..
					attrib or= FB_SYMBATTRIB_STATIC
				end if
			end if
		end if

	end if

	'' no suffix?
	if( dtype = FB_DATATYPE_INVALID ) then
		dtype = symbGetDefType( id )
	else
		attrib or= FB_SYMBATTRIB_SUFFIXED
	end if

	options = 0

	'' respect scopes?
	if( fbLangOptIsSet( FB_LANG_OPT_SCOPE ) ) then
		'' deprecated quirk: not inside an explicit SCOPE .. END SCOPE block?
		if( fbGetIsScope( ) = FALSE ) then
			options or= FB_SYMBOPT_UNSCOPE
		end if

	'' no scopes..
	else
		options or= FB_SYMBOPT_UNSCOPE
	end if

	s = symbAddVar( id, NULL, dtype, NULL, 0, 0, dTB(), attrib, options )
	if( s = NULL ) then
		errReportEx( FB_ERRMSG_DUPDEFINITION, id )
		'' error recovery: fake an id
		s = symbAddVar( symbUniqueLabel( ), NULL, dtype, NULL, 0, 0, dTB(), attrib, options )
	else
		var_ = astNewDECL( s, TRUE )

		'' move to function scope?
		if( (options and FB_SYMBOPT_UNSCOPE) <> 0 ) then
			astAddUnscoped( var_ )
		'' respect the scope..
		else
			astAdd( var_ )
		end if
	end if

	function = s
end function

private function hMakeArrayIdx( byref sym as FBSYMBOL ) as ASTNODE ptr
	'' argument passed by descriptor?
	if( symbIsParamVarByDesc( @sym ) ) then
		'' return descriptor->data
		return astNewDEREF( astNewVAR( @sym, 0, FB_DATATYPE_INTEGER ), _
		                    FB_DATATYPE_INTEGER, NULL, symb.fbarray_data )
	end if

	'' dynamic array? (this will handle common's too)
	if( symbIsDynamic( @sym ) ) then
		'' return descriptor.data
		return astNewVAR( symbGetArrayDescriptor( @sym ), _
		                  symb.fbarray_data, FB_DATATYPE_INTEGER )
	end if

	'' static array, return lbound( array )
	assert( symbGetArrayDimensions( @sym ) > 0 )
	return astNewCONSTi( symbArrayLbound( @sym, 0 ) )
end function

private function hRedimArrayIndexHasFieldSuffix( ) as integer
	dim as integer depth = 0

	'' REDIM bounds are normally hidden from the expression parser.  An
	'' indexed dynamic array must be the exception only when its closing ')'
	'' is followed by a field access.  This keeps 'this.array(l to u)' on the
	'' existing REDIM-bound path while allowing 'items(0, 0).values(...)'.
	if( lexGetToken( ) <> CHAR_LPRNT ) then
		return FALSE
	end if

	dim as integer has_field = FALSE
	dim as LEX_PROBE_CTX probe
	lexProbeBegin( probe )

	do
		select case lexGetToken( )
		case CHAR_LPRNT
			depth += 1

		case CHAR_RPRNT
			if( depth = 0 ) then
				exit do
			end if
			depth -= 1
			if( depth = 0 ) then
				lexSkipToken( )
				if( lexGetToken( LEXCHECK_NOPERIOD ) = CHAR_DOT ) then
					has_field = TRUE
				end if
				exit do
			end if

		case FB_TK_EOL, FB_TK_EOF
			exit do
		end select
		lexSkipToken( )
	loop

	'' This was only a probe.  The actual expression parser must see the
	'' original current token and source position.
	lexProbeEnd( probe )
	return has_field
end function

'':::::
''Variable        =   ID ArrayIdx? UdtMember? FuncPtrOrMemberDeref? .
''
function cVariableEx overload _
	( _
		byval sym as FBSYMBOL ptr, _
		byval check_array as integer, _
		byval semantic_receiver as FBSYMBOL ptr _
	) as ASTNODE ptr

	dim as ASTNODE ptr varexpr = any, idxexpr = any, descexpr = any
	dim as integer is_byref = any, is_funcptr = any, is_array = any
	dim as longint semantic_indices(0 to FB_MAXARRAYDIMS - 1)
	dim as longint semantic_selected_indices(0 to FB_MAXARRAYDIMS - 1)
	dim as integer semantic_rank = 0

	if( sym = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return NULL
	end if
	assert( symbIsVar( sym ) )
	dim as LEX_LOCATION semantic_site = lexGetCurrentLocation( )
	dim as longint semantic_array_nonphysical = lexGetNonphysicalTokenCount( )
	dim as longint semantic_binding_before = fbSemanticModelBindingCount( )
	dim as longint semantic_macro_before = fbSemanticModelMacroAccessBinding( )
	if( semantic_receiver <> NULL ) then
		fbSemanticModelExportMemberBinding(sym, semantic_receiver, semantic_site, FALSE)
	else
		fbSemanticModelExportBinding(sym, semantic_site, FALSE)
	end if
	dim as longint semantic_binding = fbSemanticModelBindingCount( )
	if( semantic_binding = semantic_binding_before ) then semantic_binding = 0
	if( fbSemanticModelMacroAccessBinding( ) <> semantic_macro_before ) then semantic_binding = fbSemanticModelMacroAccessBinding( )

	'' Check visibility of the variable
	if( symbCheckAccess( sym ) = FALSE ) then
		errReport( FB_ERRMSG_ILLEGALMEMBERACCESS )
	end if

	'' ID
	lexSkipToken( LEXCHECK_POST_LANG_SUFFIX )

	is_byref = symbIsParamVarByRef( sym ) or symbIsImport( sym ) or symbIsRef( sym )
	is_array = symbIsArray( sym )
	is_funcptr = FALSE

	varexpr = NULL
	idxexpr = NULL

	dim as integer check_fields = TRUE, is_nidxarray = TRUE
	dim as integer allow_redim_array_index = FALSE

	'' check for '()', it's not an array, just passing bydesc
	''
	'' REDIM expression parsing suppresses the index on the final dynamic
	'' array field so the declaration can consume its bounds.  The containing
	'' variable still needs to consume its own indices, for example in
	'' 'redim items(0, 0).values(0 to 2)'.
	allow_redim_array_index = is_array and symbGetIsDynamic( sym ) andalso _
		hRedimArrayIndexHasFieldSuffix( )
	if( (lexGetToken( ) = CHAR_LPRNT) and _
		((not fbGetIdxInParensOnly( )) or allow_redim_array_index) ) then
		if( lexGetLookAhead( 1 ) <> CHAR_RPRNT ) then
			'' ArrayIdx?
			if( is_array ) then
				'' '('
				lexSkipToken( )

				'' dynamic/bydescparam array var?
				if( symbGetIsDynamic( sym ) ) then
					if( symbIsParamVarBydesc( sym ) ) then
						'' Build a VAR access with the BYDESC param's real dtype
						descexpr = astNewVAR( sym )
						assert( symbIsStruct( sym->var_.array.desctype ) and symbIsDescriptor( sym->var_.array.desctype ) )
						astSetType( descexpr, typeAddrOf( FB_DATATYPE_STRUCT ), sym->var_.array.desctype )

						'' And DEREF to get to the descriptor
						descexpr = astNewDEREF( descexpr )
					else
						descexpr = astNewVAR( symbGetArrayDescriptor( sym ) )
					end if

					idxexpr = cDynamicArrayIndex( *sym, astCloneTree( descexpr ), semantic_indices(), semantic_selected_indices(), semantic_rank )

					'' plus desc.data (= ptr + diff)
					idxexpr = astNewBOP( AST_OP_ADD, idxexpr, _
					                     astBuildDerefAddrOf( descexpr, symb.fbarray_data, FB_DATATYPE_INTEGER, NULL ) )
				else
					idxexpr = cFixedSizeArrayIndex( *sym, semantic_indices(), semantic_selected_indices(), semantic_rank )
				end if

				if( idxexpr ) then
					is_nidxarray = FALSE
				end if

				'' ')'
				if( hMatch( CHAR_RPRNT ) = FALSE ) then
					errReport( FB_ERRMSG_EXPECTEDRPRNT )
					'' error recovery: skip until next ')'
					hSkipUntil( CHAR_RPRNT, TRUE )
				end if
			else
				'' check if calling functions through pointers
				is_funcptr = (symbGetType( sym ) = typeAddrOf( FB_DATATYPE_FUNCTION ))

				'' using (...) with scalars?
				if( (is_array = FALSE) andalso (is_funcptr = FALSE) ) then
					errReport( FB_ERRMSG_ARRAYNOTALLOCATED, TRUE )
					'' error recovery: skip the index
					lexSkipToken( )
					hSkipUntil( CHAR_RPRNT, TRUE )
				end if
			end if
		else
			'' array? could be a func ptr call too..
			if( is_array ) then
				check_fields = FALSE
			end if
		end if
	else
		'' array and no index?
		if( is_array ) then
			if( check_array ) then
				errReport( FB_ERRMSG_EXPECTEDINDEX, TRUE )
				'' error recovery: fake an index
				idxexpr = hMakeArrayIdx( *sym )
			else
				check_fields = FALSE
			end if
		end if
	end if

	varexpr = astNewVAR( sym )

	if( varexpr = NULL ) then
		astDelTree( idxexpr )
		return NULL
	end if
	assert( varexpr->dtype = iif( is_byref, typeAddrOf( sym->typ ), sym->typ ) )
	assert( varexpr->subtype = sym->subtype )

	'' array or index?
	if( idxexpr <> NULL ) then
		'' byref or imports are already pointers
		if( is_byref ) then
			varexpr = astNewBOP( AST_OP_ADD, varexpr, idxexpr )
		elseif( astIsVAR( varexpr ) = FALSE ) then
			'' Runtime TLS supplies a computed address, not the plain VAR
			'' required by IDX. Apply the fixed array's byte bias to that
			'' storage once, retaining the normal index and bounds checks.
			idxexpr = astNewBOP( AST_OP_ADD, idxexpr, astNewCONSTi( symbGetArrayDiff( sym ) ) )
			varexpr = astBuildDerefAddrOf( varexpr, idxexpr, sym->typ, sym->subtype )
		else
			varexpr = astNewIDX( varexpr, idxexpr )
		end if
	end if

	'' check arguments passed by reference (implicit pointers)
	if( is_byref ) then
		varexpr = astNewDEREF( varexpr )
	end if

	if( varexpr = NULL ) then return NULL
	assert( varexpr->dtype = sym->typ )
	assert( varexpr->subtype = sym->subtype )
	varexpr->semantic_binding = semantic_binding
	fbSemanticModelArraySubscripts(varexpr, sym, semantic_indices(), semantic_selected_indices(), semantic_rank, semantic_site, semantic_array_nonphysical)

	if( is_funcptr = FALSE ) then
		if( check_fields ) then
			'' ('.' UdtMember)?
			if( lexGetToken( ) = CHAR_DOT ) then

				if( astGetDataType( varexpr ) <> FB_DATATYPE_STRUCT ) then
					errReport( FB_ERRMSG_EXPECTEDUDT, TRUE )
					hSkipStmt( )
					return varexpr
				end if

				lexSkipToken( LEXCHECK_NOPERIOD )

				varexpr = cUdtMember( varexpr->dtype, varexpr->subtype, astNewADDROF( varexpr ), check_array )
				if( varexpr = NULL ) then
					return NULL
				end if

				'' non-indexed array?
				if( astIsNIDXARRAY( varexpr ) ) then
					return varexpr
				end if

				'' check if calling functions through pointers
				if( lexGetToken( ) = CHAR_LPRNT ) then
					is_funcptr = (astGetDataType( varexpr ) = typeAddrOf( FB_DATATYPE_FUNCTION ))
				end if

			end if
		end if
	end if

	if( check_fields ) then
		'' FuncPtrOrMemberDeref?
		varexpr = cFuncPtrOrMemberDeref( varexpr->dtype, varexpr->subtype, varexpr, is_funcptr, check_array )
	else
		if( is_nidxarray ) then
			varexpr = astNewNIDXARRAY( varexpr )

			if( check_array ) then
				''  and (not fbGetIdxInParensOnly( )) ) then
				if( lexGetToken( ) = CHAR_LPRNT ) then
					if( lexGetLookAhead( 1 ) <> CHAR_RPRNT ) then
						errReport( FB_ERRMSG_EXPECTEDARRAY )
					else
						lexSkipToken()
						lexSkipToken()
					end if
				else
					errReport( FB_ERRMSG_EXPECTEDARRAY )
				end if
			end if

		end if
	end if

	if( varexpr <> NULL ) then
		'' This occurrence is the whole variable only when no field selected
		'' a more specific written lvalue. Member receivers remain reads.
		select case varexpr->class
		case AST_NODECLASS_VAR, AST_NODECLASS_IDX, AST_NODECLASS_NIDXARRAY, AST_NODECLASS_FIELD
			if( varexpr->semantic_binding = 0 ) then varexpr->semantic_binding = semantic_binding
		case AST_NODECLASS_DEREF
			'' A BYREF variable has the declared type after its implicit
			'' dereference. In p[i] the extra dereference reads p even if
			'' the caller writes the element. Keep the binding on the base.
			if( (varexpr->semantic_binding = 0) andalso _
			    (typeGetPtrCnt(varexpr->dtype) = typeGetPtrCnt(sym->typ)) ) then
				varexpr->semantic_binding = semantic_binding
			end if
		end select
	end if
	return varexpr

end function

'':::::
''Variable        =   ID .
''
function cVariableEx _
	( _
		byval chain_ as FBSYMCHAIN ptr, _
		byval check_array as integer _
	) as ASTNODE ptr

	dim as zstring ptr id = any
	dim as integer suffix = any
	dim as FBSYMBOL ptr sym = any

	id = lexGetText( )
	suffix = lexGetType( )

	if( env.clopt.lang = FB_LANG_QB ) then
		'' keyword with no suffix?  Then it can't be a variable
		if( lexGetClass( ) = FB_TKCLASS_KEYWORD ) then
			if( suffix = FB_DATATYPE_INVALID ) then
				return NULL
			end if
		end if
	end if

	if( fbLangOptIsSet( FB_LANG_OPT_SUFFIX ) ) then
		'' no suffix? lookup the default type (last DEF###) in the
		'' case symbol could not be found..
		if( suffix = FB_DATATYPE_INVALID ) then
			sym = symbFindVarByDefType( chain_, symbGetDefType( id ) )
		else
			sym = symbFindVarBySuffix( chain_, suffix )
		end if

	else
		if( suffix <> FB_DATATYPE_INVALID ) then
			lexCheckToken( LEXCHECK_POST_LANG_SUFFIX )
			suffix = lexGetType()
		end if

		sym = symbFindByClass( chain_, FB_SYMBCLASS_VAR )
	end if

	if( sym = NULL ) then
		if( env.opt.explicit ) then
			'' The failed lookup belongs to this identifier, not the preceding
			'' expression token. Generated names retain a written invocation
			'' point only when the lexer actually observed one.
			dim as LEX_LOCATION diagnostic_site = lexGetCurrentLocation( )
			if( diagnostic_site.is_physical = FALSE ) then
				dim as LEX_LOCATION preceding_site = lexGetLastLocation( )
				if( preceding_site.is_physical ) then diagnostic_site = preceding_site
			end if
			fbSemanticDiagnosticsPoint(diagnostic_site)
			errReportUndef( FB_ERRMSG_VARIABLENOTDECLARED, id )
			fbSemanticDiagnosticsContext("")
			'' Error recovery in -lang fb: don't declare the variable implicitly;
			'' hVarAddUndecl() assumes other dialects by using FB_SYMBOPT_UNSCOPE.
			return NULL
		end if

		'' don't allow explicit namespaces
		if( chain_ <> NULL ) then
			if( fbLangOptIsSet( FB_LANG_OPT_SUFFIX ) ) then
				'' variable?
				sym = symbFindByClass( chain_, FB_SYMBCLASS_VAR )
				if( sym <> NULL ) then
					'' from a different namespace?
					if( symbGetNamespace( sym ) <> symbGetCurrentNamespc( ) ) then
						errReport( FB_ERRMSG_DECLOUTSIDENAMESPC )
					end if
				end if
			end if
		end if

		'' add undeclared variable
		sym = hVarAddUndecl( id, suffix )
		if( sym = NULL ) then
			return NULL
		end if
		dim as LEX_LOCATION declaration_site = lexGetCurrentLocation( )
		fbSemanticModelExportBinding(sym, declaration_site, TRUE)
		fbSemanticModelExportDeclaration(sym, declaration_site, "implicit-variable", *id)
		fbSemanticModelVariableDeclarationSpelling(sym, id, "implicit", declaration_site)

		'' show warning if inside an expression (ie: var was never set)
		if( fbGetIsExpression( ) ) then
			if( fbLangOptIsSet( FB_LANG_OPT_SCOPE ) ) then
				if( env.opt.explicit = FALSE ) then
					errReportWarn( FB_WARNINGMSG_IMPLICITALLOCATION, id )
				end if
			end if
		end if

	end if

	return cVariableEx( sym, check_array )

end function

private function hImpField _
	( _
		byval this_ as FBSYMBOL ptr, _
		byval dtype as integer, _
		byval subtype as FBSYMBOL ptr, _
		byval check_array as integer, _
		byval is_ptr as integer, _
		byval options as FB_PARSEROPT _
	) as ASTNODE ptr

	dim as ASTNODE ptr varexpr = any

	if( is_ptr ) then
		varexpr = astNewVAR( this_, , typeAddrOf( dtype ), subtype )
	else
		varexpr = astNewADDROF( astNewVAR( this_, , dtype, subtype ) )
	end if

	varexpr = cUdtMember( dtype, subtype, varexpr, check_array, options )

	if( varexpr = NULL ) then
		return NULL
	end if

	'' non-indexed array?
	if( astIsNIDXARRAY( varexpr ) ) then
		return varexpr
	end if

	dtype = astGetFullType( varexpr )
	subtype = astGetSubType( varexpr )

	'' check if calling functions through pointers
	dim as integer is_funcptr = FALSE
	if( lexGetToken( ) = CHAR_LPRNT ) then
		is_funcptr = (typeGetDtAndPtrOnly( dtype ) = typeAddrOf( FB_DATATYPE_FUNCTION ))
	end if

	'' FuncPtrOrMemberDeref?
	return cFuncPtrOrMemberDeref( dtype, subtype, varexpr, is_funcptr, check_array )

end function

''  WithVariable  = '.' UdtMember FuncPtrOrMemberDeref? .
function cWithVariable( byval check_array as integer ) as ASTNODE ptr
	dim as FBSYMBOL ptr sym = any
	dim as integer dtype = any

	'' '.'
	lexSkipToken( LEXCHECK_NOPERIOD )

	if( parser.stmt.with = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return NULL
	end if
	sym = parser.stmt.with->with.sym
	if( sym = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return NULL
	end if
	dtype = symbGetFullType( sym )
	if( parser.stmt.with->with.is_ptr ) then
		dtype = typeDeref( dtype )
	end if

	return hImpField( sym, dtype, symbGetSubtype( sym ), check_array, _
	                  parser.stmt.with->with.is_ptr, 0 )
end function

'':::::
''Variable        =   '.'? ID ArrayIdx? UdtMember? FuncPtrOrMemberDeref? .
''
function cVariable _
	( _
		byval chain_ as FBSYMCHAIN ptr, _
		byval check_array as integer _
	) as ASTNODE ptr

	'' ID
	select case lexGetClass( )
	case FB_TKCLASS_IDENTIFIER, FB_TKCLASS_QUIRKWD
		return cVariableEx( chain_, check_array )

	case else
		if( parser.stmt.with = NULL ) then
			return NULL
		end if

		'' '.'?
		if( lexGetToken( ) <> CHAR_DOT ) then
			return NULL
		end if

		return cWithVariable( check_array )
	end select

end function

'':::::
''ImplicitDataMember    =   UdtMember? FuncPtrOrMemberDeref? .
''
function cImplicitDataMember _
	( _
		byval base_parent as FBSYMBOL ptr, _
		byval chain_ as FBSYMCHAIN ptr, _
		byval check_array as integer, _
		byval options as FB_PARSEROPT _
	) as ASTNODE ptr

	dim as FBSYMBOL ptr this_ = NULL

	dim as FBSYMBOL ptr param = symbGetProcHeadParam( parser.currproc )
	if( symbIsMethod( parser.currproc ) andalso (param <> NULL) ) then
		this_ = symbGetParamVar( param )
	end if

	if( this_ = NULL ) then
		errReport( FB_ERRMSG_STATICMEMBERHASNOINSTANCEPTR )
		return NULL
	end if

	if( base_parent = NULL ) then
		base_parent = symbGetSubtype( this_ )
	End If

	return hImpField( this_, symbGetFullType( this_ ), base_parent, _
	                      check_array, TRUE, options )

end function

'' cVarOrDeref = Deref | PtrTypeCasting | AddrOf | Variable
function cVarOrDeref _
	( _
		byval options as FB_VAREXPROPT _
	) as ASTNODE ptr

	dim as integer last_isexpr = any, previous_check_array = any

	'' Capture parser state before entering nested expression parsing.
	last_isexpr = fbGetIsExpression( )
	if( options and FB_VAREXPROPT_ISEXPR ) then
		fbSetIsExpression( TRUE )
	end if
	previous_check_array = fbGetCheckArray( )
	fbSetCheckArray( ((options and FB_VAREXPROPT_NOARRAYCHECK) = 0) )

	dim as ASTNODE ptr expr = cHighestPrecExpr( NULL, NULL )

	fbSetCheckArray( previous_check_array )
	if( options and FB_VAREXPROPT_ISEXPR ) then
		fbSetIsExpression( last_isexpr )
	end if

	if( expr <> NULL ) then
		dim as ASTNODE ptr t = any
		if( options and FB_VAREXPROPT_ALLOWALLCASTS ) then
			'' Allow all casts - used for function calls where result is ignored
			t = astSkipCASTs( expr )
		else
			'' Allow noconv casts on the lhs of assignments.
			t = astSkipNoConvCAST( expr )
		end if

		dim as integer complain = TRUE

		select case as const astGetClass( t )
		case AST_NODECLASS_VAR, AST_NODECLASS_IDX, _
		     AST_NODECLASS_FIELD, AST_NODECLASS_DEREF, AST_NODECLASS_USTRINDEX
			complain = FALSE

		case AST_NODECLASS_CALL, AST_NODECLASS_NIDXARRAY
			complain = ((options and FB_VAREXPROPT_ISASSIGN) <> 0)

		end select

		if( complain ) then
			errReport( FB_ERRMSG_INVALIDDATATYPES )
			astDelTree( expr )
			expr = NULL
			'' no error recovery: caller will take care
		end if
	end if

	function = expr

end function

'' end of parser/expressions/parser-expr-variable.bas
