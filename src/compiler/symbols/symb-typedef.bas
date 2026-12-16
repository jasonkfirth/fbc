'' Project: FreeBASIC compiler - symbol and type model
'' -----------------------------------------
''
'' File: symbols/symb-typedef.bas
''
'' Purpose:
''
''     Manage the symbol table module for typedef's.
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

'' symbol table module for typedef's
''
'' chng: sep/2004 written [v1ctor]
''       jan/2005 updated to use real linked-lists [v1ctor]


#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "tooling/semantic-hooks.bi"
#include once "parser/parser.bi"
#include once "support/containers/hash.bi"
#include once "support/containers/list.bi"

'':::::
sub symbFwdRefInit( )

	listInit( @symb.fwdlist, FB_INITFWDREFNODES, len( FBFWDREF ), LIST_FLAGS_NOCLEAR )

	symb.fwdrefcnt = 0

end sub

'':::::
sub symbFwdRefEnd( )

	listEnd( @symb.fwdlist )

end sub

'':::::
sub symbAddToFwdRef( byref ref as FBSYMBOL )
	var fwd = ref.subtype
	if( (fwd = NULL) orelse (symbGetClass( fwd ) <> FB_SYMBCLASS_FWDREF) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	'' Add a symbol (ref) to the fwdref's list of references/users. The symbol
	'' uses the fwdref as its subtype, and will need patching later when the
	'' fwdref's actual type is known and can be filled in.

	dim as FBFWDREF ptr n = listNewNode( @symb.fwdlist )

	n->ref = @ref
	n->prev = fwd->fwd.tail
	fwd->fwd.tail = n

end sub

'':::::
sub symbRemoveFromFwdRef( byref ref as FBSYMBOL )
	var fwd = ref.subtype
	if( (fwd = NULL) orelse (symbGetClass( fwd ) <> FB_SYMBCLASS_FWDREF) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	dim as FBFWDREF ptr n = fwd->fwd.tail
	dim as FBFWDREF ptr nxt = NULL
	while( n <> NULL )
		if( n->ref = @ref ) then
			if( nxt = NULL ) then
				fwd->fwd.tail = n->prev
			else
				nxt->prev = n->prev
			end if
			listDelNode( @symb.fwdlist, n )
			exit sub
		end if
		nxt = n
		n = n->prev
	wend

	'' The forward type still identifies this symbol as a user.
	'' A missing link must be diagnosed even with assertions disabled.
	errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
end sub

private sub symbReplaceForwardRef _
	( _
		byref s as FBSYMBOL, _
		byval dtype as integer, _
		byval subtype as FBSYMBOL ptr _
	)

	assert( typeGetDtOnly( symbGetFullType( @s ) ) = FB_DATATYPE_FWDREF )

	'' If it's a parameter, fix up its initializer too (if any)
	if( (s.class = FB_SYMBCLASS_PARAM) andalso symbParamIsOptional( @s ) ) then
		'' Replace old subtype by new subtype
		astReplaceFwdref( s.param.optexpr, s.subtype, dtype, subtype )
	end if

	dtype = typeMerge( symbGetFullType( @s ), dtype )
	symbSetType( @s, dtype, subtype )

end sub

'':::::
private sub hFixForwardRef _
	( _
		byref fwd as FBSYMBOL, _
		byref sym as FBSYMBOL _
	)

	dim as FBFWDREF ptr node = any, prev = any
	dim as FBSYMBOL ptr subtype = any
	dim as integer dtype = any

	'' Replace all uses of this forward ref <fwd> with its actual
	'' enum/struct/typedef replacement <sym>.
	'' All symbols that use this fwdref were added to the fwdref's list of
	'' references and now they can be updated.

	'' This is exactly what cSymbolType() is doing too:
	select case as const symbGetClass( @sym )
	case FB_SYMBCLASS_STRUCT
		dtype = FB_DATATYPE_STRUCT
		subtype = @sym

	case FB_SYMBCLASS_ENUM
		dtype = FB_DATATYPE_ENUM
		subtype = @sym

	case else
		assert(symbIsTypedef(@sym))

		'' For an enum/struct the dtype will simply be FB_DATATYPE_ENUM/STRUCT,
		'' but for a typedef, it can contain PTR's and CONST's, and the type
		'' can be anything, even another FB_DATATYPE_FWDREF.
		dtype = symbGetFullType( @sym )

		'' For a typedef, its subtype (and not the typedef itself) is used to
		'' replace the fwdref. Afterall there is no typedef data type.
		subtype = symbGetSubtype( @sym )

	end select

	'' Cycle through the forward ref's list of users
	node = fwd.fwd.tail
	do while( node <> NULL )

		if( node->ref = NULL ) then
			errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
			exit sub
		end if
		symbReplaceForwardRef( *node->ref, dtype, subtype )

		'' No list link should refer to a slot returned to the pool.
		prev = node->prev
		fwd.fwd.tail = prev
		listDelNode( @symb.fwdlist, node )
		node = prev
	loop

	'' Delete the forward ref symbol -- since it's no longer used anywhere
	fbSemanticModelExportSymbolReplacement(@fwd, @sym)
	symbFreeSymbol( @fwd )

	symb.fwdrefcnt -= 1

end sub

'':::::
sub symbCheckFwdRef _
	( _
		byval sym as FBSYMBOL ptr _
	)

	if( sym = NULL ) then exit sub

	'' Find the fwdref that can be resolved with this <sym> (the new typedef/enum/type).

	'' to tail
	dim as FBSYMBOL ptr fwd = sym->hash.next
	do while( fwd <> NULL )
		if( fwd->class = FB_SYMBCLASS_FWDREF ) then
			hFixForwardRef( *fwd, *sym )
			exit sub
		end if

		fwd = fwd->hash.next
	loop

	'' to head
	fwd = sym->hash.prev
	do while( fwd <> NULL )

		if( fwd->class = FB_SYMBCLASS_FWDREF ) then
			hFixForwardRef( *fwd, *sym )
			exit sub
		end if

		fwd = fwd->hash.prev
	loop

end sub

'':::::
'' symbNewSymbol() copies the name into its own pool before returning.
'' The caller's spelling is borrowed read-only during this operation.
function symbAddTypedef _
	( _
		byval id as const zstring ptr, _
		byval dtype as integer, _
		byval subtype as FBSYMBOL ptr, _
		byval lgt as longint _
	) as FBSYMBOL ptr

	dim as FBSYMBOL ptr t = any

	'' allocate new node
	t = symbNewSymbol( FB_SYMBOPT_DOHASH, _
	                   NULL, _
	                   NULL, NULL, _
	                   FB_SYMBCLASS_TYPEDEF, _
	                   id, NULL, _
	                   dtype, subtype, FB_SYMBATTRIB_NONE, FB_PROCATTRIB_NONE )
	if( t = NULL ) then
		return NULL
	end if

	t->lgt = lgt

	'' check for forward references
	if( symb.fwdrefcnt > 0 ) then
		symbCheckFwdRef( t )
	end if

	''
	return t

end function

'':::::
function symbAddFwdRef _
	( _
		byval id as zstring ptr _
	) as FBSYMBOL ptr

	dim as FBSYMBOL ptr f = any

	'' note: assuming id is already upper-cased

	'' allocate a new node
	f = symbNewSymbol( FB_SYMBOPT_DOHASH or FB_SYMBOPT_PRESERVECASE, _
	                   NULL, _
	                   NULL, NULL, _
	                   FB_SYMBCLASS_FWDREF, _
	                   id, NULL, _
	                   FB_DATATYPE_INVALID, NULL, FB_SYMBATTRIB_NONE, FB_PROCATTRIB_NONE )
	if( f = NULL ) then
		return NULL
	end if

	f->fwd.tail = NULL

	''
	symb.fwdrefcnt += 1

	return f

end function

'' end of symbols/symb-typedef.bas
