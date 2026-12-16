'' Project: FreeBASIC compiler - symbol and type model
'' -----------------------------------------
''
'' File: symbols/symb-comp.bas
''
'' Purpose:
''
''     Manage the complex/compound/composite symbols helper functions.
''
'' Responsibilities:
''
''     - maintain the symbol family described below and its ownership
''     - resolve identity, visibility, types, layout, or ABI metadata
''
'' This file intentionally does NOT contain:
''
''     - token scanning or instruction text emission
''

'' complex/compound/composite symbols helper functions
''
'' chng: sep/2006 written [v1ctor]

#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "runtime/rtl.bi"
#include once "tooling/semantic-object-model.bi"
#include once "tooling/semantic-object-operations.bi"

type FB_SYMBNEST
	sym             as FBSYMBOL ptr
	symtb           as FBSYMBOLTB ptr           '' prev symbol tb
	hashtb          as FBHASHTB ptr             '' prev hash tb
	ns              as FBSYMBOL ptr             '' prev namespace
end type

sub symbCompInit( )
	for i as integer = 0 to AST_OPCODES-1
		symb.globOpOvlTb(i).head = NULL
	next

	const INITIAL_NESTING_CAPACITY = 16
	stackNew( @symb.neststk, INITIAL_NESTING_CAPACITY, len( FB_SYMBNEST ), FALSE )
end sub

sub symbCompEnd( )
	stackFree( @symb.neststk )
end sub

sub symbUdtAllocExt( byval udt as FBSYMBOL ptr )
	if( udt = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if
	assert( symbIsStruct( udt ) )
	if( udt->udt.ext = NULL ) then
		udt->udt.ext = xcallocate( sizeof( FB_STRUCTEXT ) )
	end if
end sub

''::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::
'' default ctors
''::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::

private function hDeclareProc _
	( _
		byval udt as FBSYMBOL ptr, _
		byval op as AST_OP, _
		byval rhsdtype as integer, _
		byval attrib as FB_SYMBATTRIB, _
		byval pattrib as FB_PROCATTRIB, _
		byval mode as FB_FUNCMODE _
	) as FBSYMBOL ptr

	dim as FBSYMBOL ptr proc = any

	'' Into the UDT namespace
	symbNestBegin( udt, TRUE )

	proc = symbPreAddProc( NULL )

	'' add "this"
	symbAddProcInstanceParam( udt, proc )

	'' add right-side hand param?
	if( rhsdtype <> FB_DATATYPE_INVALID ) then
		'' byref __FB_RHS__ as const UDT
		'' (must be CONST to allow const objects to be passed)
		assert( symbIsStruct( udt ) )
		symbAddProcParam( proc, "__FB_RHS__", rhsdtype, udt, _
		                  0, FB_PARAMMODE_BYREF, FB_SYMBATTRIB_NONE, FB_PROCATTRIB_NONE )
	end if

	attrib or= FB_SYMBATTRIB_PRIVATE
	pattrib or= FB_PROCATTRIB_METHOD

	'' cons|destructor?
	if( op = INVALID ) then
		proc = symbAddCtor( proc, NULL, attrib, pattrib, _
		                    mode, FB_SYMBOPT_DECLARING )
	'' op..
	else
		proc = symbAddOperator( proc, op, NULL, FB_DATATYPE_VOID, NULL, attrib, pattrib, _
		                        mode, FB_SYMBOPT_DECLARING )
	end if

	'' Close the namespace again
	symbNestEnd( TRUE )

	if( proc <> NULL ) then
		dim as longint semantic_operation = fbSemanticModelObjectOperationBegin("generated-member-declaration", udt, proc, proc, pattrib, op)
		fbSemanticModelObjectOperationEnd(semantic_operation, NULL, "complete")
	end if
	function = proc
end function

private sub hSetMinimumVtableSize( byref ext as FB_STRUCTEXT )
	'' vtables always have at least 2 elements (following GCC):
	''    index 0: a NULL pointer
	''    index 1: the pointer to this type's RTTI table
	'' Slots for the pointers for virtual methods start at index 2.
	''
	'' Note: A vtable must be generated even if there are no virtuals,
	'' to support RTTI. In that case it will only have the first two
	'' elements (null and rtti pointers).

	if( ext.vtableelements = 0 ) then
		ext.vtableelements = VTABLE_HEADER_SLOTS
	end if
end sub

private sub hReBuildRtti( byval udt as FBSYMBOL ptr, byref semantic_state as const string )
	dim as ASTNODE ptr initree = any, rttibase = any
	dim as FBSYMBOL ptr rtti = any, fld = any
	if udt then
		fld = udt->udt.ext->vtable
		if fld then
			symbResetIsUnusedVtable( fld )
		end if

		rtti = udt->udt.ext->rtti
		if rtti then
			symbResetIsUnusedVtable( rtti )
			' initializer
			initree = astTypeIniBegin( FB_DATATYPE_STRUCT, symb.rtti.fb_rtti, FALSE, 0 )
			astTypeIniScopeBegin( initree, rtti, FALSE )

			'' stdlibvtable = NULL
			fld = symbUdtGetFirstField( symb.rtti.fb_rtti )
			astTypeIniAddAssign( initree, astNewCONSTi( 0, typeAddrOf( FB_DATATYPE_VOID ), NULL ), fld )

			'' id = @"mangled name"
			fld = symbUdtGetNextInitableField( fld )
			astTypeIniAddAssign( initree, astNewADDROF( astNewVAR( symbAllocStrConst( symbGetMangledName( udt ), -1 ) ) ), fld )

			'' rttibase = @(base's RTTI data) or NULL if there is no base
			fld = symbUdtGetNextInitableField( fld )
			if( udt->udt.base ) then
				rttibase = astNewADDROF( astNewVAR( udt->udt.base->subtype->udt.ext->rtti ) )
			else
				rttibase = astNewCONSTi( 0, typeAddrOf( FB_DATATYPE_VOID ) )
			end if
			astTypeIniAddAssign( initree, rttibase, fld )

			astTypeIniScopeEnd( initree, rtti )
			astTypeIniEnd( initree, TRUE )

			symbSetTypeIniTree( rtti, initree )
			fbSemanticModelObjectRtti(udt, rtti, semantic_state, initree)
		endif
	endif
end sub

private function hBuildRtti( byref owner as FBSYMBOL ) as integer
	var udt = @owner
	static as FBARRAYDIM dTB(0)
	dim as ASTNODE ptr initree = any
	dim as SYMBDEFAULTMEMBERS default = any
	dim as FBSYMBOL ptr rtti = any, baseudt = any

	'' static shared UDT.rtti as fb_RTTI$
	'' (real identifier given later during mangling)
	symbNestBegin( udt, TRUE )
	rtti = symbAddVar( NULL, NULL, FB_DATATYPE_STRUCT, symb.rtti.fb_rtti, 0, 0, dTB(), _
	                   FB_SYMBATTRIB_CONST or FB_SYMBATTRIB_STATIC or FB_SYMBATTRIB_SHARED or FB_SYMBATTRIB_INTERNAL, _
	                   FB_SYMBOPT_PRESERVECASE )
	symbNestEnd( TRUE )
	if( rtti = NULL ) then
		if( errGetCount() = 0 ) then errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return FALSE
	end if
	rtti->stats or= FB_SYMBSTATS_RTTITABLE
	owner.udt.ext->rtti = rtti

	if OptimizePureAbstractTypes( udt ) then
		' No Operation(Placeholder). After that, if the structure is used,
		' the specific initialization code will be regenerated.
		symbSetIsUnusedVtable( rtti )
		symbSetTypeIniTree( rtti, astNewNOP() )
		fbSemanticModelObjectRtti(udt, rtti, "deferred", symbGetTypeIniTree(rtti))
		return FALSE
	else ' Not a pure abstract function type
		hReBuildRtti( udt, "initialized" )
		baseudt = udt
		do while baseudt->udt.base <> NULL
			baseudt = baseudt->udt.base->subtype
			' Whether the base type is initialized.
			if OptimizePureAbstractTypes( baseudt ) = FALSE then
				' Not a pure abstract function type, initialization has been completed.
				exit do
			end if

			'It is a pure abstract function type and needs to be initialized.
			rtti = baseudt->udt.ext->rtti
			if rtti andalso symbGetIsUnusedVtable( rtti ) then
				if ( baseudt <> symb.rtti.fb_object ) then
					initree = symbGetTypeIniTree( rtti )
					if initree then
						astDelNode( initree )
						symbSetTypeIniTree( rtti, NULL )
					end if
					hReBuildRtti( baseudt, "activated" )

					default.defctor = baseudt->udt.ext->defctor
					default.copyctor = baseudt->udt.ext->copyctor
					default.copyctorconst = baseudt->udt.ext->copyctorconst
					default.copyletopconst = baseudt->udt.ext->copyletopconst
					default.dtor1 = baseudt->udt.ext->dtor1
					default.dtor0 = baseudt->udt.ext->dtor0
					symbImplementDefaultMembers( default, baseudt )
				end if
			end if
		loop
		return TRUE
	endif
end function

private sub hBuildVtable( byval udt as FBSYMBOL ptr )
	static as FBARRAYDIM dTB(0)
	dim as ASTNODE ptr initree = any, basevtableinitree = any
	dim as FBSYMBOL ptr member = any, rtti = any, vtable = any
	dim as integer i = any, basevtableelements = any
	dim as integer semantic_copied_elements = 0

	'' The vtable is an array of pointers:
	''    0. null pointer (why? just following GCC...)
	''    1. rtti pointer
	''    2. and following: procptrs corresponding to virtual methods
	''                      in the order they were parsed.

	if( (udt = NULL) orelse (udt->udt.ext = NULL) orelse (udt->udt.base = NULL) orelse _
	    (udt->udt.base->subtype = NULL) orelse (udt->udt.base->subtype->udt.ext = NULL) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if
	assert( udt->udt.ext->vtableelements >= VTABLE_HEADER_SLOTS )

	'' static shared UDT.vtable(0 to elements-1) as any ptr
	'' (real identifier given later during mangling)
	symbNestBegin( udt, TRUE )
	dTB(0).upper = udt->udt.ext->vtableelements - 1
	vtable = symbAddVar( NULL, NULL, typeAddrOf( FB_DATATYPE_VOID ), NULL, 0, 1, dTB(), _
	                     FB_SYMBATTRIB_CONST or FB_SYMBATTRIB_STATIC or FB_SYMBATTRIB_SHARED or FB_SYMBATTRIB_INTERNAL, _
	                     FB_SYMBOPT_PRESERVECASE )
	symbNestEnd( TRUE )
	if( vtable = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if
	vtable->stats or= FB_SYMBSTATS_VTABLE

	'' Find information about the base UDT's vtable:
	''    the number of elements,
	''    and the initree (so it can be copied into the new vtable)
	''
	'' - If the base has no virtuals, vtableelements will be 2
	''   (due to hSetMinimumVtableSize())
	'' - If the base is OBJECT, the vtable is hidden in the rtlib,
	''   thus there is no initree for us to use. Luckily we don't need it
	''   anyways, since OBJECT doesn't have any virtuals.
	assert( symbIsField( udt->udt.base ) )
	assert( symbGetType( udt->udt.base ) = FB_DATATYPE_STRUCT )
	assert( symbIsStruct( udt->udt.base->subtype ) )

	if OptimizePureAbstractTypes( udt ) then
		symbSetIsUnusedVtable( vtable )
	end if

	if OptimizePureAbstractTypes(udt->udt.base->subtype) then
		'It has been optimized and cannot be copied.
		basevtableelements = 0
	else
		basevtableelements = udt->udt.base->subtype->udt.ext->vtableelements
	end if
	'' Any virtuals (more than the default 2 elements)?
	if( basevtableelements > VTABLE_HEADER_SLOTS ) then
		assert( symbIsVar( udt->udt.base->subtype->udt.ext->vtable ) )
		basevtableinitree = udt->udt.base->subtype->udt.ext->vtable->var_.initree
	else
		basevtableinitree = NULL
	end if

	'' {
	initree = astTypeIniBegin( typeAddrOf( FB_DATATYPE_VOID ), NULL, FALSE, 0 )
	astTypeIniScopeBegin( initree, vtable, TRUE )

	'' 0. null pointer = NULL
	astTypeIniAddAssign( initree, astNewCONSTi( 0, typeAddrOf( FB_DATATYPE_VOID ) ), vtable )

	'' 1. rtti pointer = @rtti
	rtti = udt->udt.ext->rtti
	astTypeIniAddAssign( initree, astNewADDROF( astNewVAR( rtti ) ), vtable )

	'' initialize inherited procptrs, to the same expression as in the
	'' base vtable's initializer
	i = VTABLE_HEADER_SLOTS
	if( basevtableinitree ) then
		'' Copy the typeini assigns from the base vtable's initializer,
		'' except the first 2 (they are set above already)
		astTypeIniCopyElements( initree, basevtableinitree, VTABLE_HEADER_SLOTS )
		assert( basevtableelements > VTABLE_HEADER_SLOTS )
		semantic_copied_elements = basevtableelements - VTABLE_HEADER_SLOTS
		i = basevtableelements
	end if

	'' Fill new vtable entries with NULLs first, to be safe, and also to
	'' initialize any new unimplemented pure-virtual slots.
	'' We could let them point to __cxa_pure_virtual() like gcc,
	'' but with a NULL pointer crash instead of the abort() we'll actually
	'' get a more useful run-time error under -exx.
	while( i <= dTB(0).upper )
		astTypeIniAddAssign( initree, astNewCONSTi( 0, typeAddrOf( FB_DATATYPE_VOID ) ), vtable )
		i += 1
	wend

	'' }
	astTypeIniScopeEnd( initree, vtable )
	astTypeIniEnd( initree, TRUE )

	symbSetTypeIniTree( vtable, initree )

	'' 1. new (and not inherited) entries for ...
	''  - virtuals: must be set to point to their bodies for now.
	''    (not yet overridden)
	''  - abstracts: are set to NULL, so if they're not overridden, a NULL
	''    pointer crash will happen when they're called, which is handled by
	''    -exx error checking (see also astBuildVtableLookup()).
	''    (GCC sets it to point to __cxa_pure_virtual(), which shows a
	''    run-time error message and aborts the program)
	''
	'' 2. any entries for inherited virtuals/abstracts that were overridden
	''    by a normal method must be updated to point to the normal method.

	'' For each member of this UDT (does not include inherited members)
	member = symbGetCompSymbTb( udt ).head
	while( member )
		'' procedure?
		if( symbIsProc( member ) ) then
			i = symbProcGetVtableIndex( member )
			if( (i > 0) and (not symbIsAbstract( member )) ) then
				astTypeIniReplaceElement( initree, i, astBuildProcAddrof( member ) )
			end if
		end if
		member = member->next
	wend

	udt->udt.ext->vtable = vtable
	fbSemanticModelObjectVtable(udt, vtable, basevtableelements, semantic_copied_elements, initree)
end sub

private function hArrayDescPtr _
	( _
		byval descexpr as ASTNODE ptr, _
		byval dtype as integer, _
		byval subtype as FBSYMBOL ptr _
	) as ASTNODE ptr

	descexpr = astNewADDROF( descexpr )
	descexpr = astNewBOP( AST_OP_ADD, descexpr, astNewCONSTi( symb.fbarray_ptr ) )
	'' The descriptor holds a pointer to the first element. Its slot
	'' therefore has the address of an element pointer.
	const ELEMENT_SLOT_INDIRECTIONS = 2
	descexpr = astNewCONV( typeMultAddrOf( dtype, ELEMENT_SLOT_INDIRECTIONS ), subtype, descexpr, AST_CONVOPT_DONTCHKPTR )
	descexpr = astNewDEREF( descexpr )

	function = descexpr
end function

'' Queries must not allocate the optional extension of a plain UDT.
private function hGetUdtExt( byval sym as FBSYMBOL ptr ) as FB_STRUCTEXT ptr
	if( sym = NULL ) then return NULL
	if( symbIsStruct( sym ) = FALSE ) then return NULL
	return sym->udt.ext
end function

'' Generated assignment normally uses the member's LET operator. A member
'' with a copy constructor and destructor can own resources even if it
'' has no LET. Replace that member through its lifetime operations.
private function hAssignMember _
	( _
		byref fld as FBSYMBOL, _
		byval lhs as ASTNODE ptr, _
		byval rhs as ASTNODE ptr, _
		byval source_is_const as integer _
	) as ASTNODE ptr

	if( (lhs = NULL) orelse (rhs = NULL) ) then return NULL
	if( symbIsRef( @fld ) or (astGetDataType( lhs ) <> FB_DATATYPE_STRUCT) ) then
		return astNewASSIGN( lhs, rhs )
	end if

	var subtype = astGetSubtype( lhs )
	var ext = hGetUdtExt( subtype )
	if( (ext = NULL) orelse (ext->dtor1 = NULL) orelse symbCompHasCopyLetOps( subtype ) ) then
		return astNewASSIGN( lhs, rhs )
	end if

	var dtor = ext->dtor1
	var ctor = ext->copyctorconst
	if( ctor = NULL andalso source_is_const = FALSE ) then
		ctor = ext->copyctor
	end if
	'' Generated members are built even if they're never used. Use the
	'' lifetime operations only where the containing type may call them.
	if( ctor = NULL orelse (symbCheckAccess( ctor ) = FALSE) orelse _
	    (symbCheckAccess( dtor ) = FALSE) ) then
		return astNewASSIGN( lhs, rhs )
	end if

	'' Both operands are stable generated member accesses. Preserve the
	'' live object when the source and destination name the same member.
	var done = symbAddLabel( NULL )
	var tree = astNewBOP( AST_OP_EQ, astNewADDROF( astCloneTree( lhs ) ), _
	                     astNewADDROF( astCloneTree( rhs ) ), done, AST_OPOPT_NONE )
	tree = astNewLINK( tree, astBuildDtorCall( subtype, astCloneTree( lhs ) ), AST_LINK_RETURN_NONE )
	tree = astNewLINK( tree, astBuildCall( ctor, lhs, rhs ), AST_LINK_RETURN_NONE )
	return astNewLINK( tree, astNewLABEL( done ), AST_LINK_RETURN_NONE )
end function

'' The generated LET has one pair of operands. Array elements may need
'' a mutable view of the source even when the parameter is const.
type LETOPERANDS
	this_     as FBSYMBOL ptr
	rhs       as FBSYMBOL ptr
	is_const  as integer
end type

'' Copying over a dynamic array, needed for the automatically-generated implicit
'' LET overloads for UDTs containing dynamic array fields.
private sub hAssignDynamicArray _
	( _
		byref fld as FBSYMBOL, _
		byref args as LETOPERANDS _
	)

	dim as integer dtype = fld.typ
	dim as FBSYMBOL ptr subtype = fld.subtype
	dim as FBSYMBOL ptr dst = any, src = any, limit = any
	dim as FBSYMBOL ptr looplabel = any, exitlabel = any

	'' 1. REDIM dest to same size as source (will call dtors/ctors as needed)
	astAdd( rtlArrayRedimTo( astBuildVarField( args.this_, @fld ), _
	                         astBuildVarField( args.rhs, @fld ), _
	                         dtype, subtype ) )

	'' 2. Loop over all elements (if any) and copy them over 1 by 1, using
	''    astNewASSIGN(), that will call let overloads as needed, and handle
	''    strings.
	dtype = typeAddrOf( dtype )
	looplabel = symbAddLabel( NULL )
	exitlabel = symbAddLabel( NULL )
	dst = symbAddTempVar( dtype, subtype )
	src = symbAddTempVar( dtype, subtype )
	limit = symbAddTempVar( dtype, subtype )

	'' dst   = this.arraydesc.ptr
	'' src   = rhs.arraydesc.ptr
	'' limit = src + rhs.arraydesc.size
	astAdd( astBuildVarAssign( dst, astBuildDerefAddrOf( astBuildVarField( args.this_, @fld ), _
			symb.fbarray_ptr, dtype, subtype ), AST_OPOPT_ISINI ) )

	'' Keep REDIMTO's allocation error, but do not access missing storage
	'' when runtime error checking is disabled or execution has resumed.
	astAdd( astBuildBranch( astNewBOP( AST_OP_EQ, astNewVAR( dst ), _
		astNewCONSTi( 0, dtype, subtype ) ), exitlabel, TRUE ) )

	astAdd( astBuildVarAssign( src, astBuildDerefAddrOf( astBuildVarField( args.rhs, @fld ), _
			symb.fbarray_ptr, dtype, subtype ), AST_OPOPT_ISINI ) )
	astAdd( astBuildBranch( astNewBOP( AST_OP_EQ, astNewVAR( src ), _
		astNewCONSTi( 0, dtype, subtype ) ), exitlabel, TRUE ) )
	astAdd( astBuildVarAssign( _
		limit, _
		astNewBOP( AST_OP_ADD, _
			astNewVAR( src ), _
			astBuildDerefAddrOf( astBuildVarField( args.rhs, @fld ), symb.fbarray_size, FB_DATATYPE_UINT, NULL ) ), _
		AST_OPOPT_ISINI ) )

	'' looplabel:
	astAdd( astNewLABEL( looplabel ) )

	'' if src >= limit then goto exitlabel
	astAdd( astBuildBranch( astNewBOP( AST_OP_GE, astNewVAR( src ), astNewVAR( limit ) ), exitlabel, TRUE ) )

	'' *dst = *src
	astAdd( hAssignMember( fld, astBuildVarDeref( dst ), astBuildVarDeref( src ), args.is_const ) )

	'' dst += 1  (astBuildVarInc() does pointer arithmetic)
	'' src += 1
	astAdd( astBuildVarInc( dst, 1 ) )
	astAdd( astBuildVarInc( src, 1 ) )

	'' goto looplabel
	astAdd( astNewBRANCH( AST_OP_JMP, looplabel ) )

	'' exitlabel:
	astAdd( astNewLABEL( exitlabel ) )

end sub

'':::::
private sub hAssignList _
	( _
		byref fld as FBSYMBOL, _
		byref args as LETOPERANDS _
	)

	dim as FBSYMBOL ptr cnt, label, dst, src
	dim as FBSYMBOL ptr subtype = fld.subtype

	cnt = symbAddTempVar( FB_DATATYPE_INTEGER )
	label = symbAddLabel( NULL )
	dst = symbAddTempVar( typeAddrOf( typeUnsetIsConst( fld.typ ) ), subtype )
	'' Ordinary copies read the source elements. A mutable LET overload
	'' needs the existing mutable view so overload selection stays unchanged.
	dim as integer srcdtype = fld.typ
	dim as integer const_source = args.is_const
	if( typeGetDtAndPtrOnly( srcdtype ) = FB_DATATYPE_STRUCT ) then
		var ext = hGetUdtExt( subtype )
		if( (ext <> NULL) andalso (ext->copyletop <> NULL) ) then
			const_source = FALSE
			srcdtype = typeUnsetIsConst( srcdtype )
		end if
	end if
	if( const_source ) then srcdtype = typeSetIsConst( srcdtype )
	fbSemanticModelObjectOperationChoice("copy-source", iif(const_source, "const", "mutable"))
	src = symbAddTempVar( typeAddrOf( srcdtype ), subtype )

	'' dst = @this.arrayfield(0)
	astAdd( astBuildVarAssign( dst, astNewADDROF( astBuildVarField( args.this_, @fld ) ), AST_OPOPT_ISINI ) )
	'' src = @rhs.arrayfield(0)
	astAdd( astBuildVarAssign( src, astNewADDROF( astBuildVarField( args.rhs, @fld ) ), AST_OPOPT_ISINI ) )

	'' for cnt = 0 to symbGetArrayElements( dst )-1
	astAdd( astBuildForBegin( NULL, cnt, label, 0 ) )

	'' *dst = *src
	astAdd( hAssignMember( fld, astBuildVarDeref( dst ), astBuildVarDeref( src ), const_source ) )

	'' dst += 1
	astAdd( astBuildVarInc( dst, 1 ) )
	'' src += 1
	astAdd( astBuildVarInc( src, 1 ) )

	'' next
	astAdd( astBuildForEnd( NULL, cnt, label, astNewCONSTi( symbGetArrayElements( @fld ) ) ) )

end sub

'':::::
private function hCopyUnionFields _
	( _
		byref base_fld as FBSYMBOL, _
		byref args as LETOPERANDS _
	) as FBSYMBOL ptr

	dim as FBSYMBOL ptr fld = any
	dim as longint bytes = any, lgt = any, base_ofs = any

	dim as longint semantic_operation = fbSemanticModelObjectOperationBegin("generated-union-copy", symbGetSubtype(args.this_), @base_fld)

	'' merge all union fields
	fld = @base_fld
	bytes = 0
	base_ofs = symbGetOfs( @base_fld )

	do
		fbSemanticModelObjectOperationSymbolChoice("union-member", fld)
		lgt = symbGetRealSize( fld ) + (symbGetOfs( fld ) - base_ofs)
		if( lgt > bytes ) then
			bytes = lgt
		end if

		'' Visit following union fields (but not any methods/static member vars/etc.)
		fld = fld->next
	loop while( fld andalso symbIsField( fld ) andalso symbGetIsUnionField( fld ) )

	'' copy all them at once
	fbSemanticModelObjectOperationNumberChoice("union-bytes", bytes)
	dim as ASTNODE ptr semantic_tree = astAdd( astNewMEM( AST_OP_MEMMOVE, _
				astBuildVarField( args.this_, @base_fld ), _
				astBuildVarField( args.rhs, @base_fld ), _
				bytes ) )

	fbSemanticModelObjectOperationEnd(semantic_operation, semantic_tree, iif(semantic_tree = NULL, "empty", "built"))
	function = fld
end function

'' Generated copy constructors and LET operators both take (this, rhs).
'' astProcBegin creates their parameter variables. Check the pair before
'' generating any field accesses, including the implicit base assignment.
const COPY_MEMBER_PARAMS = 2

private function hGetCopyOperands( byref proc as FBSYMBOL, byref args as LETOPERANDS ) as integer
	if( symbGetProcParams( @proc ) <> COPY_MEMBER_PARAMS ) then return FALSE
	var instance = symbGetProcHeadParam( @proc )
	var source = symbGetProcTailParam( @proc )
	if( (instance = NULL) orelse (source = NULL) orelse (instance = source) ) then return FALSE

	args.this_ = symbGetParamVar( instance )
	args.rhs = symbGetParamVar( source )
	if( (args.this_ = NULL) orelse (args.rhs = NULL) ) then return FALSE
	args.is_const = typeIsConst( symbGetFullType( args.rhs ) )
	return TRUE
end function

private sub hCopyFields( byref owner as FBSYMBOL, byref args as LETOPERANDS )
	dim as integer do_copy = any
	'' Object operation flags distinguish assignment exclusions from
	'' fields skipped during construction.
	const EXCLUDED_FROM_ASSIGNMENT = 2

	''
	'' Copy each field
	''
	'' - except dynamic array field descriptors. Instead, the fake dynamic
	''   array field will be handled in order to copy the dynamic array.
	''
	'' - except the OBJECT base class containing the vptr, because we don't
	''   want to overwrite this.vptr with rhs.vptr. The this object doesn't
	''   change its type or size, so its vptr must stay the same.
	''
	''   This only applies if this UDT actually is directly derived from
	''   OBJECT. For UDTs that are only indirectly derived from OBJECT, we
	''   do want to copy the base. Doing so will call the base's Let
	''   overload, which then takes care of not overwriting the vptr.
	''
	var fld = symbGetCompSymbTb( @owner ).head
	while( fld )
		do_copy = symbIsField( fld ) and (not symbIsDescriptor( fld ))
		if( owner.udt.base ) then
			do_copy and= (fld <> owner.udt.base) or _
				(owner.udt.base->subtype <> symb.rtti.fb_object)
		end if

		if( do_copy ) then
			'' part of an union?
			if( symbGetIsUnionField( fld ) ) then
				fld = hCopyUnionFields( *fld, args )
				continue while
			end if

			dim as longint semantic_field = fbSemanticModelObjectOperationBegin("generated-assignment-field", @owner, fld)
			'' Dynamic array field?
			if( symbIsDynamic( fld ) ) then
				fbSemanticModelObjectOperationChoice("copy-route", "dynamic-array")
				hAssignDynamicArray( *fld, args )
			else
				if( symbGetArrayDimensions( fld ) = 0 ) then
					fbSemanticModelObjectOperationChoice("copy-route", "scalar")
					'' this.field = rhs.field
					astAdd( hAssignMember( *fld, astBuildVarField( args.this_, fld ), _
					                       astBuildVarField( args.rhs, fld ), args.is_const ) )
				else
					fbSemanticModelObjectOperationChoice("copy-route", "fixed-array")
					hAssignList( *fld, args )
				end if
			end if
			fbSemanticModelObjectOperationEnd(semantic_field, NULL, "complete")
		else
			dim as longint semantic_field = fbSemanticModelObjectOperationBegin("field-exclusion", @owner, fld, NULL, EXCLUDED_FROM_ASSIGNMENT)
			fbSemanticModelObjectOperationEnd(semantic_field, NULL, "skipped")
		end if

		fld = fld->next
	wend
end sub

enum DEFAULT_BODY
	DEFAULT_BODY_IMPLICIT
	DEFAULT_BODY_COPY_CTOR
	DEFAULT_BODY_LET
end enum

private sub hAddDefaultBody( byref owner as FBSYMBOL, byval proc as FBSYMBOL ptr, _
                             byval kind as DEFAULT_BODY = DEFAULT_BODY_IMPLICIT )
	'' Missing entries are ordinary for types that need no such member.
	if( proc = NULL ) then exit sub
	if( (symbIsProc( proc ) = FALSE) orelse (symbGetSymbtb( proc ) <> @symbGetCompSymbTb( @owner )) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	var is_copyctor = (kind = DEFAULT_BODY_COPY_CTOR)
	dim as longint semantic_operation = fbSemanticModelObjectOperationBegin("generated-member-body", @owner, proc, proc, abs(is_copyctor))
	symbNestBegin( @owner, TRUE )
	astProcBegin( proc, FALSE )

	'' The AST supplies base/field construction and destruction. Only
	'' copy members need explicit statements in the generated body.
	if( kind <> DEFAULT_BODY_IMPLICIT ) then
		dim as LETOPERANDS args
		if( hGetCopyOperands( *proc, args ) = FALSE ) then
			errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		elseif( is_copyctor ) then
			astAdd( astNewASSIGN( astBuildVarField( args.this_ ), astBuildVarField( args.rhs ) ) )
		else
			hCopyFields( owner, args )
		end if
	end if

	astProcEnd( FALSE )
	symbNestEnd( TRUE )
	fbSemanticModelObjectOperationEnd( semantic_operation, NULL, "complete" )
	symbSetCantUndef( @owner )
end sub

'' Declare any implicit/default UDT members without implementing them.
sub symbUdtDeclareDefaultMembers _
	( _
		byref default as SYMBDEFAULTMEMBERS, _
		byval udt as FBSYMBOL ptr, _
		byval mode as FB_FUNCMODE _
	)

	if( udt = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	dim as integer missing_base_defctor = any

	''
	'' If this UDT has fields with ctors, we have to make sure to add
	'' default and copy ctors aswell as a dtor and a Let operator to the
	'' parent, if the user didn't do that yet. This ensures the fields'
	'' ctors/dtors will be called and also that they will be copied
	'' correctly: In case they have Let overloads themselves, we can't just
	'' do the default memcpy(). (If the parent already has a Let overload,
	'' we can assume it's correct already)
	''
	'' Besides that, in case there were any field initializers specified,
	'' we want to add a default constructor if there isn't any constructor
	'' yet, to ensure the field initializers are getting used.
	''
	'' For the copy constructors and Let overloads, we usually only need to
	'' add BYREF AS CONST UDT versions. That allows copying from const or
	'' non-const objects.
	''
	'' For backwards compatibility we may need to add a BYREF AS UDT copy
	'' constructor though: In case the user created only a non-const LET
	'' overload, and we need to create a copy constructor that's going to
	'' call that LET overload. Since it's non-const, the copy constructor's
	'' parameter must be non-const aswell.
	''

	'' Derived?
	if( udt->udt.base ) then
		assert( symbIsField( udt->udt.base ) )
		assert( symbGetType( udt->udt.base ) = FB_DATATYPE_STRUCT )
		assert( symbIsStruct( udt->udt.base->subtype ) )
		'' No default ctor, but others? Then the base needs to be
		'' initialized with a manual constructor call. In user-defined
		'' constructors this is done by using the BASE() initializer
		'' syntax, but in our implicitly generated constructors we can't
		'' do that because we don't know what arguments to supply.
		missing_base_defctor = _
			(symbGetCompDefCtor( udt->udt.base->subtype ) = NULL) and _
			(symbGetCompCtorHead( udt->udt.base->subtype ) <> NULL)
	else
		missing_base_defctor = FALSE
	end if

	default.defctor = NULL
	default.copyctor = NULL
	default.copyctorconst = NULL
	default.copyletopconst = NULL
	default.dtor1 = NULL
	default.dtor0 = NULL

	'' Ctor/inited fields and no ctor yet?
	if( (symbGetUDTHasCtorField( udt ) or symbGetUDTHasInitedField( udt )) and _
	    (symbGetCompCtorHead( udt ) = NULL) ) then
		if( missing_base_defctor ) then
			'' Cannot implicitly generate a default ctor,
			'' show a nicer error message than astProcEnd() would.
			'' It would report the missing BASE() initializer,
			'' but from here we can show a more useful error.
			errReport( FB_ERRMSG_NEEDEXPLICITDEFCTOR )
		else
			'' Add default ctor
			default.defctor = hDeclareProc _
				( _
					udt, _
					INVALID, _
					FB_DATATYPE_INVALID, _
					FB_SYMBATTRIB_INTERNAL, _
					FB_PROCATTRIB_OVERLOADED or FB_PROCATTRIB_CONSTRUCTOR, _
					mode _
				)
		end if
	end if

	if( symbGetUDTHasCtorField( udt ) ) then
		symbUdtAllocExt( udt )

		'' LET overloads must be declared before the copy ctors because
		'' they're called by the current copy ctor implementation.

		if( udt->udt.ext->copyletopconst = NULL ) then
			'' declare operator let( byref rhs as const UDT )
			default.copyletopconst = hDeclareProc _
				( _
					udt, _
					AST_OP_ASSIGN, _
					typeSetIsConst( FB_DATATYPE_STRUCT ), _
					FB_SYMBATTRIB_INTERNAL, _
					FB_PROCATTRIB_OVERLOADED or FB_PROCATTRIB_OPERATOR, _
					mode _
				)
			symbProcCheckOverridden( default.copyletopconst, TRUE )
		end if

		if( udt->udt.ext->copyctorconst = NULL ) then
			'' declare constructor( byref rhs as const UDT )
			if( missing_base_defctor ) then
				'' Cannot implicitly generate a copy ctor,
				'' same as with default ctor above.
				errReport( FB_ERRMSG_NEEDEXPLICITCOPYCTORCONST )
			else
				default.copyctorconst = hDeclareProc _
					( _
						udt, _
						INVALID, _
						typeSetIsConst( FB_DATATYPE_STRUCT ), _
						FB_SYMBATTRIB_INTERNAL, _
						FB_PROCATTRIB_OVERLOADED or FB_PROCATTRIB_CONSTRUCTOR, _
						mode _
					)
			end if
		end if

		'' Add a non-const copy ctor for backwards compatibility,
		'' if the user provided a non-const LET overload (see above).
		if( (udt->udt.ext->copyletop <> NULL) and (udt->udt.ext->copyctor = NULL) ) then
			'' declare constructor( byref rhs as UDT )
			if( missing_base_defctor ) then
				'' Cannot implicitly generate a copy ctor,
				'' same as with default ctor above.
				errReport( FB_ERRMSG_NEEDEXPLICITCOPYCTOR )
			else
				default.copyctor = hDeclareProc _
					( _
						udt, _
						INVALID, _
						FB_DATATYPE_STRUCT, _
						FB_SYMBATTRIB_INTERNAL, _
						FB_PROCATTRIB_OVERLOADED or FB_PROCATTRIB_CONSTRUCTOR, _
						mode _
					)
			end if
		end if
	end if

	'' has fields with dtors?
	if( symbGetUDTHasDtorField( udt ) ) then
		symbUdtAllocExt( udt )

		'' no default dtor explicitly defined?
		if( udt->udt.ext->dtor1 = NULL ) then

			'' if we didn't have the complete dtor then we shouln't have the deleting dtor either
			'' because there is no way to explicitly define the deleting dtor
			assert( udt->udt.ext->dtor0 = NULL )

			'' Complete dtor
			default.dtor1 = hDeclareProc _
				( _
					udt, _
					INVALID, _
					FB_DATATYPE_INVALID, _
					FB_SYMBATTRIB_INTERNAL, _
					FB_PROCATTRIB_DESTRUCTOR1, _
					mode _
				)

			'' c++? we may need other dtors too...
			if( symbGetMangling( udt ) = FB_MANGLING_CPP ) then
				'' Deleting dtor
				default.dtor0 = hDeclareProc _
					( _
						udt, _
						INVALID, _
						FB_DATATYPE_INVALID, _
						FB_SYMBATTRIB_INTERNAL, _
						FB_PROCATTRIB_DESTRUCTOR0, _
						mode _
					)
			end if

			'' Don't allow the implicit dtor to override a FINAL dtor from the base
			symbProcCheckOverridden( default.dtor1, TRUE )

		end if

	end if

end sub

'' Implement the implicit members declared by symbUdtDeclareDefaultMembers(),
'' add other implicit code (vtable/rtti global vars).
sub symbImplementDefaultMembers _
	( _
		byref default as SYMBDEFAULTMEMBERS, _
		byval udt as FBSYMBOL ptr _
	)
	if( (udt = NULL) orelse (symbIsStruct( udt ) = FALSE) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	'' A copy constructor can call the generated LET operator.
	hAddDefaultBody( *udt, default.defctor )
	hAddDefaultBody( *udt, default.copyletopconst, DEFAULT_BODY_LET )
	hAddDefaultBody( *udt, default.copyctorconst, DEFAULT_BODY_COPY_CTOR )
	hAddDefaultBody( *udt, default.copyctor, DEFAULT_BODY_COPY_CTOR )
	hAddDefaultBody( *udt, default.dtor1 )
	hAddDefaultBody( *udt, default.dtor0 )
end sub

sub symbUdtImplementDefaultMembers _
	( _
		byref default as SYMBDEFAULTMEMBERS, _
		byval udt as FBSYMBOL ptr _
	)

	if( udt = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	''
	'' Add vtable and rtti global variables
	''
	'' - The vtable can only be created once all methods are known,
	''   how many virtuals there are, which method overrides virtuals
	''   from the base, etc.
	''   Even the implicit destructor (if any) must be declared before
	''   the vtable is added, in case it should override a virtual dtor.
	''
	'' - Creating the vtable depends on FBSYMBOL.udt.ext->rtti being set,
	''   because the vtable includes a pointer to the rtti table,
	''   thus the rtti table should be added before the vtable.
	''
	'' - Any constructor body depends on FBSYMBOL.udt.ext->vtable being set,
	''   so the vtable must be added before any constructor bodies.
	''
	if( symbGetHasRTTI( udt ) ) then
		symbUdtAllocExt( udt )
		hSetMinimumVtableSize( *udt->udt.ext )

		'' only if it isn't FB's own Object base super class
		'' (for which the rtlib already contains these declarations)
		if( udt <> symb.rtti.fb_object ) then
			var implement_members = hBuildRtti( *udt )
			'' A deferred abstract type still needs its vtable, but a
			'' failed RTTI declaration cannot supply the header pointer.
			if( udt->udt.ext->rtti = NULL ) then exit sub
			hBuildVtable( udt )
			if( implement_members = FALSE ) then exit sub
		end if
	end if

	symbImplementDefaultMembers(default, udt)

end sub

''::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::
'' getters/setters
''::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::

'' Resolve a copy parameter once. A forward reference is compatible only
'' when its name matches the containing type and its qualifiers are intact.
private function hByrefSelfType( byval proc as FBSYMBOL ptr, byref owner as const FBSYMBOL ) as integer
	if( proc = NULL ) then return FB_DATATYPE_INVALID
	dim as FBSYMBOL ptr param = symbGetProcTailParam( proc )
	if( param = NULL ) then return FB_DATATYPE_INVALID
	if( symbGetParamMode( param ) <> FB_PARAMMODE_BYREF ) then return FB_DATATYPE_INVALID

	dim as integer dtype = param->typ
	dim as FBSYMBOL ptr subtype = param->subtype
	if( typeGetDtOnly( dtype ) = FB_DATATYPE_FWDREF ) then
		if( subtype = NULL ) then return FB_DATATYPE_INVALID
		if( subtype->class <> FB_SYMBCLASS_FWDREF ) then return FB_DATATYPE_INVALID
		if( subtype->hash.index <> owner.hash.index ) then return FB_DATATYPE_INVALID
		if( (subtype->hash.item = NULL) orelse (owner.hash.item = NULL) ) then return FB_DATATYPE_INVALID
		if( (subtype->hash.item->name = NULL) orelse (owner.hash.item->name = NULL) ) then return FB_DATATYPE_INVALID
		if( *subtype->hash.item->name <> *owner.hash.item->name ) then return FB_DATATYPE_INVALID
		dtype = typeJoinDtOnly( dtype, FB_DATATYPE_STRUCT )
	elseif( subtype <> @owner ) then
		return FB_DATATYPE_INVALID
	end if
	return dtype
end function

'' Check whether UDT doesn't have either of dtor/copy ctor/virtual methods
'' (UDTs that have any of these are handled specially by BYVAL params and
'' function results. For example, BYVAL params do copy construction, and use
'' this function to check whether there is a copyctor and whether a temp copy
'' to be passed byref must be used or not)
function symbCompIsTrivial( byval sym as FBSYMBOL ptr ) as integer
	if( sym = NULL ) then return FALSE
	assert( symbIsStruct( sym ) )
	if( symbGetHasRTTI( sym ) ) then return FALSE
	dim as FB_STRUCTEXT ptr ext = sym->udt.ext
	if( ext = NULL ) then return TRUE
	return (ext->copyctorconst = NULL) andalso (ext->copyctor = NULL) andalso (ext->dtor1 = NULL)
end function

'' The first declaration fixes the head of a special member family.
'' Validate the owner before indexing the UDT extension, since constructor
'' and destructor symbols use the same representation as the UDT itself.
private function hMemberExtension( byref owner as FBSYMBOL, byval proc as FBSYMBOL ptr, _
                                  byval kind as FB_PROCATTRIB ) as FB_STRUCTEXT ptr
	if( (proc = NULL) orelse (symbIsStruct( @owner ) = FALSE) ) then return NULL
	if( (symbIsProc( proc ) = FALSE) orelse ((proc->pattrib and kind) = 0) orelse _
	    (symbGetSymbtb( proc ) <> @symbGetCompSymbTb( @owner )) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return NULL
	end if
	symbUdtAllocExt( @owner )
	return owner.udt.ext
end function

sub symbSetCompCtorHead( byval sym as FBSYMBOL ptr, byval proc as FBSYMBOL ptr )
	if( sym = NULL ) then exit sub
	var ext = hMemberExtension( *sym, proc, FB_PROCATTRIB_CONSTRUCTOR )
	if( (ext <> NULL) andalso (ext->ctorhead = NULL) ) then ext->ctorhead = proc
end sub

sub symbCheckCompCtor( byval sym as FBSYMBOL ptr, byval proc as FBSYMBOL ptr )
	if( (sym = NULL) orelse (proc = NULL) ) then exit sub
	if( symbIsStruct( sym ) = FALSE ) then exit sub
	symbUdtAllocExt( sym )
	dim byref ext as FB_STRUCTEXT = *sym->udt.ext
	dim as integer params = symbGetProcParams( proc )
	select case params
	case 1
		'' A ctor with only THIS takes precedence over optional overloads.
		ext.defctor = proc
	case COPY_MEMBER_PARAMS
		select case hByrefSelfType( proc, *sym )
		case FB_DATATYPE_STRUCT
			if( ext.copyctor = NULL ) then ext.copyctor = proc
		case typeSetIsConst( FB_DATATYPE_STRUCT )
			if( ext.copyctorconst = NULL ) then ext.copyctorconst = proc
		end select
	end select

	if( (ext.defctor = NULL) andalso (symbGetProcOptParams( proc ) = params - 1) ) then
		ext.defctor = proc
	end if
end sub

sub symbSetCompDtor1( byval sym as FBSYMBOL ptr, byval proc as FBSYMBOL ptr )
	if( sym = NULL ) then exit sub
	var ext = hMemberExtension( *sym, proc, FB_PROCATTRIB_DESTRUCTOR1 )
	if( (ext <> NULL) andalso (ext->dtor1 = NULL) ) then ext->dtor1 = proc
end sub

sub symbSetCompDtor0( byval sym as FBSYMBOL ptr, byval proc as FBSYMBOL ptr )
	if( sym = NULL ) then exit sub
	var ext = hMemberExtension( *sym, proc, FB_PROCATTRIB_DESTRUCTOR0 )
	if( (ext <> NULL) andalso (ext->dtor0 = NULL) ) then ext->dtor0 = proc
end sub

function symbGetCompCtorHead( byval sym as FBSYMBOL ptr ) as FBSYMBOL ptr
	dim as FB_STRUCTEXT ptr ext = hGetUdtExt( sym )
	if( ext = NULL ) then return NULL
	return ext->ctorhead
end function

function symbGetCompDefCtor( byval sym as FBSYMBOL ptr ) as FBSYMBOL ptr
	dim as FB_STRUCTEXT ptr ext = hGetUdtExt( sym )
	if( ext = NULL ) then return NULL
	return ext->defctor
end function

function symbGetCompDtor1( byval sym as FBSYMBOL ptr ) as FBSYMBOL ptr
	dim as FB_STRUCTEXT ptr ext = hGetUdtExt( sym )
	if( ext = NULL ) then return NULL
	return ext->dtor1
end function

function symbGetCompDtor0( byval sym as FBSYMBOL ptr ) as FBSYMBOL ptr
	dim as FB_STRUCTEXT ptr ext = hGetUdtExt( sym )
	if( ext = NULL ) then return NULL
	return ext->dtor0
end function

sub symbCheckCompLetOp( byval sym as FBSYMBOL ptr, byval proc as FBSYMBOL ptr )
	if( sym = NULL ) then exit sub
	if( symbIsStruct( sym ) = FALSE ) then exit sub
	select case hByrefSelfType( proc, *sym )
	case FB_DATATYPE_STRUCT
		symbUdtAllocExt( sym )
		sym->udt.ext->copyletop = proc
	case typeSetIsConst( FB_DATATYPE_STRUCT )
		symbUdtAllocExt( sym )
		sym->udt.ext->copyletopconst = proc
	end select
end sub

function symbCompHasCopyLetOps( byval udt as FBSYMBOL ptr ) as integer
	dim as FB_STRUCTEXT ptr ext = hGetUdtExt( udt )
	if( ext = NULL ) then return FALSE
	return (ext->copyletop <> NULL) orelse (ext->copyletopconst <> NULL)
end function

function symbGetCompOpOvlHead _
	( _
		byval sym as FBSYMBOL ptr, _
		byval op as AST_OP _
	) as FBSYMBOL ptr

	'' Global overloads have no owning UDT.
	if( astGetOpIsSelf( op ) = FALSE ) then return symb.globOpOvlTb(op).head
	dim as FB_STRUCTEXT ptr ext = hGetUdtExt( sym )
	if( ext = NULL ) then return NULL
	return ext->opovlTb(op - AST_OP_SELFBASE)
end function

'':::::
sub symbSetCompOpOvlHead _
	( _
		byval sym as FBSYMBOL ptr, _
		byval proc as FBSYMBOL ptr _
	)

	if( proc = NULL ) then exit sub
	dim as AST_OP op = symbGetProcOpOvl( proc )

	'' self?
	if( astGetOpIsSelf( op ) ) then
		if( sym = NULL ) then exit sub
		if( symbIsStruct( sym ) ) then
			symbUdtAllocExt( sym )
			symbGetUDTOpOvlTb(sym)(op - AST_OP_SELFBASE) = proc
		end if

		'' assign?
		if( op = AST_OP_ASSIGN ) then
			symbCheckCompLetOp( sym, proc )
		end if
	'' not self..
	else
		symb.globOpOvlTb(op).head = proc
	end if

end sub

'' Returns vtable index for new virtual method
function symbCompAddVirtual( byval udt as FBSYMBOL ptr ) as integer
	if( udt = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return INVALID
	end if
	'' Virtuals require the vptr, i.e. the UDT must extend OBJECT
	assert( symbGetHasRTTI( udt ) )

	symbUdtAllocExt( udt )

	hSetMinimumVtableSize( *udt->udt.ext )

	var slot = udt->udt.ext->vtableelements
	udt->udt.ext->vtableelements += 1
	return slot
end function

function symbCompGetAbstractCount( byval udt as FBSYMBOL ptr ) as integer
	dim as FB_STRUCTEXT ptr ext = hGetUdtExt( udt )
	if( ext = NULL ) then return 0
	return ext->abstractcount
end function

function OptimizePureAbstractTypes( byval udt as FBSYMBOL ptr ) as integer
	if( env.clopt.optabstract = FALSE ) then return FALSE
	dim as FB_STRUCTEXT ptr ext = hGetUdtExt( udt )
	if( ext = NULL ) then return FALSE
	'' Every slot after the ABI header must be abstract.
	return (ext->abstractcount > 0) andalso _
	       (ext->vtableelements - VTABLE_HEADER_SLOTS = ext->abstractcount)
end function

''::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::
'' nesting
''::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::

/'private sub hDumpHashTb
	dim as FBHASHTB ptr hashtb = symb.hashlist.tail
	do
		dim as zstring ptr id = symbGetName( hashtb->owner )
		hashtb = hashtb->prev

		print *iif( id, id, @"main" );
		if( hashtb = NULL ) then
			exit do
		end if
		print ,
	loop

	print
end sub'/

'':::::
private function hNamespaceExt( byval ns as FBSYMBOL ptr ) as FBNAMESPC_EXT ptr
	if( ns = NULL ) then return NULL
	if( symbGetCompExt( ns ) = NULL ) then
		symbGetCompExt( ns ) = symbCompAllocExt( )
	end if
	return symbGetCompExt( ns )
end function

'' A nested namespace takes precedence over any USING that exposes
'' the same names. Restore its import list entry on leaving the scope.
private sub hInsertNested( byref ns as FBSYMBOL, byval childtb as FBHASHTB ptr )
	var ext = hNamespaceExt( @ns )
	if( ext = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	ext->cnt += 1
	if( ext->cnt <> 1 ) then symbHashListRemoveNamespace( @ns )

	if( childtb = NULL ) then
		symbHashListAdd( @symbGetCompHashTb( @ns ) )
	else
		symbHashListAddBefore( childtb, @symbGetCompHashTb( @ns ) )
	end if
end sub

private sub hRemoveNested( byref ns as FBSYMBOL )
	var ext = symbGetCompExt( @ns )
	if( (ext = NULL) orelse (ext->cnt <= 0) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	ext->cnt -= 1
	symbHashListDel( @symbGetCompHashTb( @ns ) )
	if( ext->cnt <> 0 ) then
		symbHashListInsertNamespace( @ns, symbGetCompSymbTb( @ns ).head )
	end if
end sub

'' An out-of-line method may need several enclosing namespaces.
'' Insert each parent before its child, stopping at the namespace
'' which was already active when the method was entered.
private sub hNestParents _
	( _
		byval child as FBSYMBOL ptr, _
		byval adding as integer, _
		byval base_ns as FBSYMBOL ptr _
	)
	do while( child <> NULL )
		if( symbGetHashtb( child ) = NULL ) then exit do
		var ns = symbGetNamespace( child )
		if( ns = base_ns ) then exit sub
		if( ns = NULL ) then exit do

		if( adding ) then
			hInsertNested( *ns, @symbGetCompHashTb( child ) )
		else
			hRemoveNested( *ns )
		end if
		child = ns
	loop

	errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
end sub

'':::::
private sub hInsertImported _
	( _
		byval sym as FBSYMBOL ptr _
	)

	if( (sym = NULL) orelse (symbGetCompExt( sym ) = NULL) ) then
		exit sub
	end if

	dim as FBSYMBOL ptr imp_ = symbGetCompImportHead( sym )
	do while( imp_ <> NULL )
		dim as FBSYMBOL ptr ns = symbGetImportNamespc( imp_ )

		if( ns <> NULL ) then
			symbGetCompExt( ns )->cnt += 1
			if( symbGetCompExt( ns )->cnt = 1 ) then
				'' add to import hash tb list
				symbHashListInsertNamespace( ns, _
					symbGetCompSymbTb( ns ).head )
			end if
		end if

		imp_ = symbGetImportNext( imp_ )
	loop

end sub

'':::::
private sub hRemoveImported _
	( _
		byval sym as FBSYMBOL ptr _
	)

	if( (sym = NULL) orelse (symbGetCompExt( sym ) = NULL) ) then
		exit sub
	end if

	dim as FBSYMBOL ptr imp_ = symbGetCompImportHead( sym )
	do while( imp_ <> NULL )
		dim as FBSYMBOL ptr ns = symbGetImportNamespc( imp_ )

		if( ns <> NULL ) then
			symbGetCompExt( ns )->cnt -= 1
			if( symbGetCompExt( ns )->cnt = 0 ) then
				'' remove from import hash tb list
				symbHashListRemoveNamespace( ns )
			end if
		end if

		imp_ = symbGetImportNext( imp_ )
	loop

end sub

'':::::
sub symbNestBegin _
	( _
		byval sym as FBSYMBOL ptr, _
		byval insert_chain as integer _
	)

	if( sym = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	dim as FB_SYMBNEST ptr n = any
	dim as FBHASHTB ptr hashtb = any
	dim as FBSYMBOLTB ptr symbtb = any

	n = stackPush( @symb.neststk )
	if( n = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	n->sym = sym
	n->symtb = symbGetCurrentSymTb( )
	n->hashtb = symbGetCurrentHashTb( )

	if( symbGetClass( sym ) = FB_SYMBCLASS_PROC ) then
		symbtb = @symbGetProcSymbTb( sym )
		hashtb = NULL
	else
		symbtb = @symbGetCompSymbTb( sym )
		hashtb = @symbGetCompHashTb( sym )
	end if

	symbSetCurrentSymTb( symbtb )

	if( hashtb <> NULL ) then
		n->ns = symbGetCurrentNamespc( )
		symbSetCurrentNamespc( sym )

		symbSetCurrentHashTb( hashtb )

		hInsertNested( *sym, NULL )
		if( insert_chain ) then hNestParents( sym, TRUE, n->ns )

		'' add all USING's
		hInsertImported( sym )
	end if

end sub

'':::::
sub symbNestEnd _
	( _
		byval remove_chain as integer _
	)

	dim as FB_SYMBNEST ptr n = any
	dim as FBSYMBOL ptr sym = any

	n = stackGetTOS( @symb.neststk )
	if( n = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	sym = n->sym
	if( sym = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	symbSetCurrentSymTb( n->symtb )

	'' Procedures switch only the symbol table in symbNestBegin().
	if( symbIsProc( sym ) = FALSE ) then
		'' removed all USING's
		hRemoveImported( sym )

		if( remove_chain ) then hNestParents( sym, FALSE, n->ns )
		hRemoveNested( *sym )

		symbSetCurrentHashTb( n->hashtb )

		symbSetCurrentNamespc( n->ns )
	end if

	stackPop( @symb.neststk )

end sub

''::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::
'' import and export lists (USING stuff)
''::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::

'':::::
'' A USING record links two namespaces. Its import links belong to the
'' destination and its export links to the source. During teardown the
'' source may already have been detached, so removals never allocate.
sub symbCompAddToImportList( byval imp_ as FBSYMBOL ptr )
	if( imp_ = NULL ) then exit sub
	dim as FBNAMESPC_EXT ptr ext = hNamespaceExt( symbGetExportNamespc( imp_ ) )
	if( ext = NULL ) then exit sub

	dim byref links as FBSYMLIST = ext->implist
	if( links.tail <> NULL ) then
		links.tail->nsimp.imp_next = imp_
	else
		links.head = imp_
	end if
	imp_->nsimp.imp_prev = links.tail
	imp_->nsimp.imp_next = NULL
	links.tail = imp_
end sub

sub symbCompDelFromImportList( byval imp_ as FBSYMBOL ptr )
	if( imp_ = NULL ) then exit sub
	dim as FBSYMBOL ptr ns = symbGetExportNamespc( imp_ )
	if( (ns = NULL) orelse (symbGetCompExt( ns ) = NULL) ) then exit sub

	dim byref links as FBSYMLIST = symbGetCompExt( ns )->implist
	dim as FBSYMBOL ptr previous = imp_->nsimp.imp_prev
	dim as FBSYMBOL ptr following = imp_->nsimp.imp_next
	if( previous = NULL ) then
		links.head = following
	else
		previous->nsimp.imp_next = following
	end if
	if( following = NULL ) then
		links.tail = previous
	else
		following->nsimp.imp_prev = previous
	end if
end sub

sub symbCompAddToExportList( byval imp_ as FBSYMBOL ptr )
	if( imp_ = NULL ) then exit sub
	dim as FBNAMESPC_EXT ptr ext = hNamespaceExt( symbGetImportNamespc( imp_ ) )
	if( ext = NULL ) then exit sub

	dim byref links as FBSYMLIST = ext->explist
	if( links.tail <> NULL ) then
		links.tail->nsimp.exp_next = imp_
	else
		links.head = imp_
	end if
	imp_->nsimp.exp_prev = links.tail
	imp_->nsimp.exp_next = NULL
	links.tail = imp_
end sub

sub symbCompDelFromExportList( byval imp_ as FBSYMBOL ptr )
	if( imp_ = NULL ) then exit sub
	dim as FBSYMBOL ptr ns = symbGetImportNamespc( imp_ )
	if( (ns = NULL) orelse (symbGetCompExt( ns ) = NULL) ) then exit sub

	dim byref links as FBSYMLIST = symbGetCompExt( ns )->explist
	dim as FBSYMBOL ptr previous = imp_->nsimp.exp_prev
	dim as FBSYMBOL ptr following = imp_->nsimp.exp_next
	if( previous = NULL ) then
		links.head = following
	else
		previous->nsimp.exp_next = following
	end if
	if( following = NULL ) then
		links.tail = previous
	else
		following->nsimp.exp_prev = previous
	end if
end sub

sub symbCompDelImportList _
	( _
		byval sym as FBSYMBOL ptr _
	)

	if( (sym = NULL) orelse (symbGetCompExt( sym ) = NULL) ) then
		exit sub
	end if

	'' for each namespace importing this ns (because one ns, when
	'' re-implemented, can include another ns that will be removed
	'' first)
	dim as FBSYMBOL ptr exp_ = symbGetCompExportHead( sym )
	do while( exp_ <> NULL )

		symbCompDelFromImportList( exp_ )

		dim as FBSYMBOL ptr nxt = symbGetExportNext( exp_ )
		symbCompDelFromExportList( exp_ )

		'' not a type, that's to tell NamespaceRemove() to not remove the same ns again
		symbGetImportNamespc( exp_ ) = NULL

		exp_ = nxt
	loop

end sub

''::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::
'' RTTI
''::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::

sub symbCompRTTIInit( )
	dim as FBSYMBOL ptr rttitype = any, objtype = any, objrtti = any, ctor = any

	static as FBARRAYDIM dTB(0)

	'' type fb_RTTI$
	'' (using fb_RTTI$ instead of $fb_RTTI to prevent gdb/stabs confusion,
	'' where leading $ has special meaning)
	rttitype = symbStructBegin( NULL, NULL, NULL, "fb_RTTI$", "fb_RTTI$", FALSE, 0, FALSE, 0, 0 )
	symb.rtti.fb_rtti = rttitype

	'' stdlibvtable as any ptr
	symbAddField( rttitype, "stdlibvtable", 0, dTB(), typeAddrOf( FB_DATATYPE_VOID ), NULL, 0, 0, 0 )

	'' RTTI names are immutable literals. Match FB_RTTI.id in fb_oop.h so
	'' generated C keeps that contract without casting away const.
	symbAddField( rttitype, "id", 0, dTB(), typeAddrOf( typeSetIsConst( FB_DATATYPE_CHAR ) ), NULL, 0, 0, 0 )

	'' dim rttibase as fb_RTTI$ ptr
	symbAddField( rttitype, "rttibase", 0, dTB(), typeAddrOf( FB_DATATYPE_STRUCT ), rttitype, 0, 0, 0 )

	'' end type
	symbStructEnd( rttitype )

	'' type object
	dim as const zstring ptr ptypename = any
	if( fbLangIsSet( FB_LANG_QB ) ) then
		ptypename = @"__OBJECT"
	else
		ptypename = @"OBJECT"
	end if
	'' (using fb_Object$ instead of $fb_Object - ditto)
	objtype = symbStructBegin( NULL, NULL, NULL, ptypename, "fb_Object$", FALSE, 0, FALSE, 0, 0 )
	symb.rtti.fb_object = objtype
	symbSetHasRTTI( objtype )
	symbSetIsUnique( objtype )
	symbNestBegin( objtype, FALSE )

	'' vptr as any ptr
	'' (using vptr$ instead of $vptr - ditto)
	symbAddField( objtype, "vptr$", 0, dTB(), typeAddrOf( FB_DATATYPE_VOID ), NULL, 0, 0, 0 )

	dim mode as FB_FUNCMODE = FB_FUNCMODE_CDECL

	'' OBJECT's constructors are implemented by the C runtime as
	'' _ZN10fb_Object$C1Ev() and _ZN10fb_Object$C1ERKS_(). Their C prototypes
	'' use the platform's ordinary calling convention, including on 32-bit
	'' Windows. The names use C++ mangling, but the ABI must remain CDECL.

	'' declare constructor( )
	ctor = symbPreAddProc( NULL )
	symbAddProcInstanceParam( objtype, ctor )
	symbAddCtor( ctor, NULL, FB_SYMBATTRIB_NONE, _
	                         FB_PROCATTRIB_METHOD or FB_PROCATTRIB_CONSTRUCTOR or FB_PROCATTRIB_OVERLOADED, _
	                         mode )

	'' declare constructor( byref __FB_RHS__ as const object )
	'' (must have a BYREF AS CONST parameter so it can copy from CONST objects too)
	ctor = symbPreAddProc( NULL )
	symbAddProcInstanceParam( objtype, ctor )
	symbAddProcParam( ctor, "__FB_RHS__", typeSetIsConst( FB_DATATYPE_STRUCT ), objtype, _
			0, FB_PARAMMODE_BYREF, FB_SYMBATTRIB_NONE, FB_PROCATTRIB_NONE )
	symbAddCtor( ctor, NULL, FB_SYMBATTRIB_NONE, _
	                         FB_PROCATTRIB_METHOD or FB_PROCATTRIB_CONSTRUCTOR or FB_PROCATTRIB_OVERLOADED, _
	                         mode )

	'' end type
	symbStructEnd( objtype, TRUE )

	'' declare extern shared as fb_RTTI$ __fb_ZTS6Object (the Object class RTTI instance created in C)
	objrtti = symbAddVar( NULL, "__fb_ZTS6Object", FB_DATATYPE_STRUCT, symb.rtti.fb_rtti, 0, 0, dTB(), _
	                      FB_SYMBATTRIB_EXTERN or FB_SYMBATTRIB_SHARED, FB_SYMBOPT_PRESERVECASE )

	'' update the obj struct RTTI (used to create the link with base classes)
	symbUdtAllocExt( objtype )
	objtype->udt.ext->rtti = objrtti
end sub

'' end of symbols/symb-comp.bas
