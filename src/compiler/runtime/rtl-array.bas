'' Project: FreeBASIC compiler - compiler runtime call lowering
'' -----------------------------------------
''
'' File: runtime/rtl-array.bas
''
'' Purpose:
''
''     Declare and lower intrinsic runtime lib array functions (REDIM, ERASE,
''     LBOUND, ...).
''
'' Responsibilities:
''
''     - declare and select the runtime intrinsic family described below
''     - build typed AST calls and describe required argument conventions
''
'' This file intentionally does NOT contain:
''
''     - the runtime functions implemented under src/rtlib or graphics libraries
''

'' intrinsic runtime lib array functions (REDIM, ERASE, LBOUND, ...)
''
'' chng: oct/2004 written [v1ctor]

#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "ast/ast.bi"
#include once "lexer/lex.bi"
#include once "runtime/rtl.bi"

	dim shared as const FB_RTL_PROCDEF funcdata( 0 to ... ) = _
	{ _
		/' function fb_ArrayRedimEx cdecl _
			( _
				array() as any, _
				byval elementlen as const uinteger, _
				byval doclear as const long, _
				byval isvarlen as const long, _
				byval dimensions as const uinteger, _
				... _
			) as long '/ _
		( _
			@FB_RTL_ARRAYREDIM, NULL, _
			FB_DATATYPE_LONG, FB_FUNCMODE_CDECL, _
			NULL, FB_RTL_OPT_NONE, _
			6, _
			{ _
				( FB_DATATYPE_VOID, FB_PARAMMODE_BYDESC, FALSE ), _
				( typeSetIsConst( FB_DATATYPE_UINT ), FB_PARAMMODE_BYVAL, FALSE ), _
				( typeSetIsConst( FB_DATATYPE_LONG ), FB_PARAMMODE_BYVAL, FALSE ), _
				( typeSetIsConst( FB_DATATYPE_LONG ), FB_PARAMMODE_BYVAL, FALSE ), _
				( typeSetIsConst( FB_DATATYPE_UINT ), FB_PARAMMODE_BYVAL, FALSE ), _
				( typeSetIsConst( FB_DATATYPE_INVALID ), FB_PARAMMODE_VARARG, FALSE ) _
			} _
		), _
		/' function fb_ArrayRedimPresvEx cdecl _
			( _
				array() as any, _
				byval elementlen as const uinteger, _
				byval doclear as const long, _
				byval isvarlen as const long, _
				byval dimensions as const uinteger, _
				... _
			) as integer '/ _
		( _
			@FB_RTL_ARRAYREDIMPRESV, NULL, _
			FB_DATATYPE_LONG, FB_FUNCMODE_CDECL, _
			NULL, FB_RTL_OPT_NONE, _
			6, _
			{ _
				( FB_DATATYPE_VOID, FB_PARAMMODE_BYDESC, FALSE ), _
				( typeSetIsConst( FB_DATATYPE_UINT ), FB_PARAMMODE_BYVAL, FALSE ), _
				( typeSetIsConst( FB_DATATYPE_LONG ), FB_PARAMMODE_BYVAL, FALSE ), _
				( typeSetIsConst( FB_DATATYPE_LONG ), FB_PARAMMODE_BYVAL, FALSE ), _
				( typeSetIsConst( FB_DATATYPE_UINT ), FB_PARAMMODE_BYVAL, FALSE ), _
				( typeSetIsConst( FB_DATATYPE_INVALID ), FB_PARAMMODE_VARARG, FALSE ) _
			} _
		), _
		/' function fb_ArrayRedimObj cdecl _
			( _
				array() as any, _
				byval elementlen as const uinteger, _
				byval ctor as sub cdecl( byval this_ as any ptr), _
				byval dtor as sub cdecl( byval this_ as any ptr), _
				byval dimensions as const uinteger, _
				... _
			) as long '/ _
		( _
			@FB_RTL_ARRAYREDIM_OBJ, NULL, _
			FB_DATATYPE_LONG, FB_FUNCMODE_CDECL, _
			NULL, FB_RTL_OPT_NONE, _
			6, _
			{ _
				( FB_DATATYPE_VOID, FB_PARAMMODE_BYDESC, FALSE ), _
				( typeSetIsConst( FB_DATATYPE_UINT ), FB_PARAMMODE_BYVAL, FALSE ), _
				( typeAddrOf( FB_DATATYPE_VOID ), FB_PARAMMODE_BYVAL, FALSE ), _
				( typeAddrOf( FB_DATATYPE_VOID ), FB_PARAMMODE_BYVAL, FALSE ), _
				( typeSetIsConst( FB_DATATYPE_UINT ), FB_PARAMMODE_BYVAL, FALSE ), _
				( FB_DATATYPE_INVALID, FB_PARAMMODE_VARARG, FALSE ) _
			} _
		), _
		/' function fb_ArrayRedimPresvObj cdecl _
			( _
				array() as any, _
				byval elementlen as const uinteger, _
				byval ctor as sub cdecl( ), _
				byval dtor as sub cdecl( ), _
				byval dimensions as const uinteger, _
				... _
			) as long '/ _
		( _
			@FB_RTL_ARRAYREDIMPRESV_OBJ, NULL, _
			FB_DATATYPE_LONG, FB_FUNCMODE_CDECL, _
			NULL, FB_RTL_OPT_NONE, _
			6, _
			{ _
				( FB_DATATYPE_VOID, FB_PARAMMODE_BYDESC, FALSE ), _
				( typeSetIsConst( FB_DATATYPE_UINT ), FB_PARAMMODE_BYVAL, FALSE ), _
				( typeAddrOf( FB_DATATYPE_VOID ), FB_PARAMMODE_BYVAL, FALSE ), _
				( typeAddrOf( FB_DATATYPE_VOID ), FB_PARAMMODE_BYVAL, FALSE ), _
				( typeSetIsConst( FB_DATATYPE_UINT ), FB_PARAMMODE_BYVAL, FALSE ), _
				( FB_DATATYPE_INVALID, FB_PARAMMODE_VARARG, FALSE ) _
			} _
		), _
		/' function fb_ArrayRedimTo _
			( _
				dest() as any, _
				source() as any, _
				byval isvarlen as const long, _
				byval ctor as sub cdecl( byval this_ as any ptr), _
				byval dtor as sub cdecl( byval this_ as any ptr) _
			) as long '/ _
		( _
			@FB_RTL_ARRAYREDIMTO, NULL, _
			FB_DATATYPE_LONG, FB_FUNCMODE_FBCALL, _
			NULL, FB_RTL_OPT_NONE, _
			5, _
			{ _
				( FB_DATATYPE_VOID, FB_PARAMMODE_BYDESC, FALSE ), _
				( FB_DATATYPE_VOID, FB_PARAMMODE_BYDESC, FALSE ), _
				( typeSetIsConst( FB_DATATYPE_LONG ), FB_PARAMMODE_BYVAL, FALSE ), _
				( typeAddrOf( FB_DATATYPE_VOID ), FB_PARAMMODE_BYVAL, FALSE ), _
				( typeAddrOf( FB_DATATYPE_VOID ), FB_PARAMMODE_BYVAL, FALSE ) _
			} _
		), _
		( _
			@FB_RTL_ARRAYCOPYDESC, NULL, _
			FB_DATATYPE_LONG, FB_FUNCMODE_FBCALL, _
			NULL, FB_RTL_OPT_NONE, _
			3, _
			{ _
				( typeAddrOf( FB_DATATYPE_VOID ), FB_PARAMMODE_BYVAL, FALSE ), _
				( typeAddrOf( FB_DATATYPE_VOID ), FB_PARAMMODE_BYVAL, FALSE ), _
				( FB_DATATYPE_LONG, FB_PARAMMODE_BYVAL, FALSE ) _
			} _
		), _
		/' sub fb_ArrayDestructObj( array() as any, byval dtor as sub cdecl( ) ) '/ _
		( _
			@FB_RTL_ARRAYDESTRUCTOBJ, NULL, _
			FB_DATATYPE_VOID, FB_FUNCMODE_FBCALL, _
			NULL, FB_RTL_OPT_NONE, _
			2, _
			{ _
				( FB_DATATYPE_VOID, FB_PARAMMODE_BYDESC, FALSE ), _
				( typeAddrOf( FB_DATATYPE_VOID ), FB_PARAMMODE_BYVAL, FALSE ) _
			} _
		), _
		/' sub fb_ArrayDestructStr( array() as any ) '/ _
		( _
			@FB_RTL_ARRAYDESTRUCTSTR, NULL, _
			FB_DATATYPE_VOID, FB_FUNCMODE_FBCALL, _
			NULL, FB_RTL_OPT_NONE, _
			1, _
			{ _
				( FB_DATATYPE_VOID, FB_PARAMMODE_BYDESC, FALSE ) _
			} _
		), _
		/' function fb_ArrayClear( array() as any ) as long '/ _
		( _
			@FB_RTL_ARRAYCLEAR, NULL, _
			FB_DATATYPE_LONG, FB_FUNCMODE_FBCALL, _
			NULL, FB_RTL_OPT_NONE, _
			1, _
			{ _
				( FB_DATATYPE_VOID, FB_PARAMMODE_BYDESC, FALSE ) _
			} _
		), _
		/' function fb_ArrayFill( array() as any, byval value as const long ) as long '/ _
		( _
			@FB_RTL_ARRAYFILL, NULL, _
			FB_DATATYPE_LONG, FB_FUNCMODE_FBCALL, _
			NULL, FB_RTL_OPT_NONE, _
			2, _
			{ _
				( FB_DATATYPE_VOID, FB_PARAMMODE_BYDESC, FALSE ), _
				( typeSetIsConst( FB_DATATYPE_LONG ), FB_PARAMMODE_BYVAL, FALSE ) _
			} _
		), _
		/' function fb_ArrayClearObj _
			( _
				array() as any, _
				byval ctor as sub cdecl( ), _
				byval dtor as sub cdecl( ) _
			) as long '/ _
		( _
			@FB_RTL_ARRAYCLEAROBJ, NULL, _
			FB_DATATYPE_LONG, FB_FUNCMODE_FBCALL, _
			NULL, FB_RTL_OPT_NONE, _
			3, _
			{ _
				( FB_DATATYPE_VOID, FB_PARAMMODE_BYDESC, FALSE ), _
				( typeAddrOf( FB_DATATYPE_VOID ), FB_PARAMMODE_BYVAL, FALSE ), _
				( typeAddrOf( FB_DATATYPE_VOID ), FB_PARAMMODE_BYVAL, FALSE ) _
			} _
		), _
		/' function fb_ArrayErase( array() as any ) as long '/ _
		( _
			@FB_RTL_ARRAYERASE, NULL, _
			FB_DATATYPE_LONG, FB_FUNCMODE_FBCALL, _
			NULL, FB_RTL_OPT_NONE, _
			1, _
			{ _
				( FB_DATATYPE_VOID, FB_PARAMMODE_BYDESC, FALSE ) _
			} _
		), _
		/' function fb_ArrayEraseObj _
			( _
				array() as any, _
				byval ctor as sub cdecl( ), _
				byval dtor as sub cdecl( ) _
			) as long '/ _
		( _
			@FB_RTL_ARRAYERASEOBJ, NULL, _
			FB_DATATYPE_LONG, FB_FUNCMODE_FBCALL, _
			NULL, FB_RTL_OPT_NONE, _
			3, _
			{ _
				( FB_DATATYPE_VOID, FB_PARAMMODE_BYDESC, FALSE ), _
				( typeAddrOf( FB_DATATYPE_VOID ), FB_PARAMMODE_BYVAL, FALSE ), _
				( typeAddrOf( FB_DATATYPE_VOID ), FB_PARAMMODE_BYVAL, FALSE ) _
			} _
		), _
		/' sub fb_ArrayStrErase( array() as any ) '/ _
		( _
			@FB_RTL_ARRAYERASESTR, NULL, _
			FB_DATATYPE_VOID, FB_FUNCMODE_FBCALL, _
			NULL, FB_RTL_OPT_NONE, _
			1, _
			{ _
				( FB_DATATYPE_VOID, FB_PARAMMODE_BYDESC, FALSE ) _
			} _
		), _
		/' function fb_ArrayLBound( array() as any, byval dimension as const integer ) as integer '/ _
		( _
			@FB_RTL_ARRAYLBOUND, NULL, _
			FB_DATATYPE_INTEGER, FB_FUNCMODE_FBCALL, _
			NULL, FB_RTL_OPT_NONE, _
			2, _
			{ _
				( typeSetIsConst( FB_DATATYPE_VOID ), FB_PARAMMODE_BYDESC, FALSE ), _
				( typeSetIsConst( FB_DATATYPE_INTEGER ), FB_PARAMMODE_BYVAL, FALSE ) _
			} _
		), _
		/' function fb_ArrayUBound( array() as any, byval dimension as const integer ) as integer '/ _
		( _
			@FB_RTL_ARRAYUBOUND, NULL, _
			FB_DATATYPE_INTEGER, FB_FUNCMODE_FBCALL, _
			NULL, FB_RTL_OPT_NONE, _
			2, _
			{ _
				( typeSetIsConst( FB_DATATYPE_VOID ), FB_PARAMMODE_BYDESC, FALSE ), _
				( typeSetIsConst( FB_DATATYPE_INTEGER ), FB_PARAMMODE_BYVAL, FALSE ) _
			} _
		), _
		/' function fb_ArraySngBoundChkEx _
			( _
				byval idx as const uinteger, _
				byval ubound as const uinteger, _
				byval linenum as const long, _
				byval fname as const zstring ptr _
			) as any ptr '/ _
		( _
			@FB_RTL_ARRAYSNGBOUNDCHK, NULL, _
			typeAddrOf( FB_DATATYPE_VOID ), FB_FUNCMODE_FBCALL, _
			NULL, FB_RTL_OPT_CANBECLONED, _
			5, _
			{ _
				( typeSetIsConst( FB_DATATYPE_UINT ), FB_PARAMMODE_BYVAL, FALSE ), _
				( typeSetIsConst( FB_DATATYPE_UINT ), FB_PARAMMODE_BYVAL, FALSE ), _
				( typeSetIsConst( FB_DATATYPE_LONG ), FB_PARAMMODE_BYVAL, FALSE ), _
				( typeAddrOf( typeSetIsConst( FB_DATATYPE_CHAR ) ), FB_PARAMMODE_BYVAL, FALSE, 0 ), _
				( typeAddrOf( typeSetIsConst( FB_DATATYPE_CHAR ) ), FB_PARAMMODE_BYVAL, FALSE, 0 ) _
			} _
		), _
		/' function fb_ArrayBoundChkEx _
			( _
				byval idx as const integer, _
				byval lbound as const integer, _
				byval ubound as const integer, _
				byval linenum as const long, _
				byval fname as const zstring ptr _
			) as any ptr '/ _
		( _
			@FB_RTL_ARRAYBOUNDCHK, NULL, _
			typeAddrOf( FB_DATATYPE_VOID ), FB_FUNCMODE_FBCALL, _
			NULL, FB_RTL_OPT_CANBECLONED, _
			6, _
			{ _
				( typeSetIsConst( FB_DATATYPE_INTEGER ), FB_PARAMMODE_BYVAL, FALSE ), _
				( typeSetIsConst( FB_DATATYPE_INTEGER ), FB_PARAMMODE_BYVAL, FALSE ), _
				( typeSetIsConst( FB_DATATYPE_INTEGER ), FB_PARAMMODE_BYVAL, FALSE ), _
				( typeSetIsConst( FB_DATATYPE_LONG ), FB_PARAMMODE_BYVAL, FALSE ), _
				( typeAddrOf( typeSetIsConst( FB_DATATYPE_CHAR ) ), FB_PARAMMODE_BYVAL, FALSE, 0 ), _
				( typeAddrOf( typeSetIsConst( FB_DATATYPE_CHAR ) ), FB_PARAMMODE_BYVAL, FALSE, 0 ) _
			} _
		), _
		/' function fb_ArrayDimensionChk _
			( _
				byval dimensions as const long
				byval array() as any, _
				byval linenum as const long, _
				byval fname as const zstring ptr, _
				byval variablename as const zstring ptr _
			) as any ptr '/ _
		( _
			@FB_RTL_ARRAYDIMENSIONCHK, NULL, _
			typeAddrOf( FB_DATATYPE_VOID ), FB_FUNCMODE_FBCALL, _
			NULL, FB_RTL_OPT_CANBECLONED, _
			5, _
			{ _
				( typeSetIsConst( FB_DATATYPE_INTEGER ), FB_PARAMMODE_BYVAL, FALSE ), _
				( typeSetIsConst( FB_DATATYPE_VOID ), FB_PARAMMODE_BYDESC, FALSE ), _
				( typeSetIsConst( FB_DATATYPE_LONG ), FB_PARAMMODE_BYVAL, FALSE ), _
				( typeAddrOf( typeSetIsConst( FB_DATATYPE_CHAR ) ), FB_PARAMMODE_BYVAL, FALSE, 0 ), _
				( typeAddrOf( typeSetIsConst( FB_DATATYPE_CHAR ) ), FB_PARAMMODE_BYVAL, FALSE, 0 ) _
			} _
		), _
		/' EOL '/ _
		( _
			NULL _
		) _
	}

sub rtlArrayModInit( )
	rtlAddIntrinsicProcs( @funcdata(0), FALSE, FALSE, FB_RTL_DOMAIN_ARRAY )
end sub

'' A failed runtime call has no consumer. Delete all the arguments
'' already linked to it. Callers must return or clear their own handle
'' on FALSE before disposing of any remaining arguments.
private function hAddArrayArg _
	( _
		byval proc as ASTNODE ptr, _
		byval expr as ASTNODE ptr, _
		byval dtype as integer = FB_DATATYPE_INVALID _
	) as boolean

	if( astAddOwnedArg( proc, expr, dtype ) ) then return TRUE
	astDelTree( proc )
	return FALSE
end function

private function hBuildProcPtr(byval proc as FBSYMBOL ptr) as ASTNODE ptr
	if( proc = NULL ) then
		return astNewCONSTi( 0 )
	end if
	return astBuildProcAddrof( proc )
end function

'' CLEAR, ERASE and REDIM all pass the element's default constructor
'' and destructor to the runtime. A missing default constructor must
'' already have a diagnostic or be reported before building the call.
private sub hGetArrayMethods _
	( _
		byval dtype as integer, _
		byval subtype as FBSYMBOL ptr, _
		byref ctor as FBSYMBOL ptr, _
		byref dtor as FBSYMBOL ptr _
	)

	ctor = NULL
	dtor = NULL
	if( typeGetDtAndPtrOnly( dtype ) <> FB_DATATYPE_STRUCT ) then exit sub
	if( subtype = NULL ) then exit sub

	ctor = symbGetCompDefCtor( subtype )
	dtor = symbGetCompDtor1( subtype )
	if( (ctor = NULL) andalso (symbGetCompCtorHead( subtype ) <> NULL) ) then
		if( errGetCount( ) = 0 ) then errReport( FB_ERRMSG_NODEFAULTCTORDEFINED )
	end if
end sub

private sub hCheckDefCtor _
	( _
		byval ctor as FBSYMBOL ptr, _
		byval check_access as boolean, _
		byval is_erase as integer _
	)

	if( ctor = NULL ) then exit sub

	assert( symbIsConstructor( ctor ) )

	if( check_access ) then
		'' Check visibility of the default constructor
		if( symbCheckAccess( ctor ) = FALSE ) then
			errReport( FB_ERRMSG_NOACCESSTODEFAULTCTOR )
		end if
	end if

	'' Check whether the given default ctor matches the rtlib's FB_DEFCTOR
	if( symbGetProcMode( ctor ) <> FB_FUNCMODE_CDECL ) then
		errReport( iif( is_erase, FB_ERRMSG_ERASECTORMUSTBECDEL, _
		                          FB_ERRMSG_REDIMCTORMUSTBECDEL ) )
	end if

	'' Must have only the THIS ptr parameter
	if( symbGetProcParams( ctor ) <> 1 ) then
		errReport( iif( is_erase, FB_ERRMSG_ERASECTORMUSTHAVEONEPARAM, _
		                          FB_ERRMSG_REDIMCTORMUSTHAVEONEPARAM ) )
	end if

end sub

private sub hCheckDtor _
	( _
		byval dtor as FBSYMBOL ptr, _
		byval check_access as boolean, _
		byval is_erase as integer _
	)

	if( dtor = NULL ) then exit sub

	assert( symbIsDestructor1( dtor ) )

	if( check_access ) then
		'' Check visibility of the default destructor
		if( symbCheckAccess( dtor ) = FALSE ) then
			errReport( FB_ERRMSG_NOACCESSTODTOR )
		end if
	end if

	'' Check whether the given dtor matches the rtlib's FB_DEFCTOR
	if( symbGetProcMode( dtor ) <> FB_FUNCMODE_CDECL ) then
		errReport( iif( is_erase, FB_ERRMSG_ERASEDTORMUSTBECDEL, _
		                          FB_ERRMSG_REDIMDTORMUSTBECDEL ) )
	end if

	assert( symbGetProcParams( dtor ) = 1 )

end sub

'' fb_ArrayClear*
'' destruct elements if needed and then re-initialize
''
'' fb_ArrayClear* rtlib functions are called when it is known at
'' compile time that array is static (fixed length).  If it is unknown
'' at compile time, then rtlArrayErase() should be used instead and
'' the runtime library will do a run time check on the array's
'' descriptor flags to determine if it is static or dynamic.
''
function rtlArrayClear( byval arrayexpr as ASTNODE ptr ) as ASTNODE ptr
	if( arrayexpr = NULL ) then return NULL
	var dtype = astGetDataType( arrayexpr )
	var subtype = astGetSubtype( arrayexpr )
	dim as FBSYMBOL ptr ctor, dtor, rtlproc
	hGetArrayMethods( dtype, subtype, ctor, dtor )

	dim as long fillchar = 0
	if( (ctor <> NULL) orelse (dtor <> NULL) ) then
		hCheckDefCtor( ctor, TRUE, TRUE )
		hCheckDtor( dtor, TRUE, TRUE )
		rtlproc = PROCLOOKUP( ARRAYCLEAROBJ )
	elseif( typeIsDynamicString( dtype ) ) then
		'' Destructing each string also resets its descriptor.
		rtlproc = PROCLOOKUP( ARRAYDESTRUCTSTR )
	else
		fillchar = symbDefaultFillByte( dtype, subtype )
		if( fillchar <> 0 ) then
			rtlproc = PROCLOOKUP( ARRAYFILL )
		else
			rtlproc = PROCLOOKUP( ARRAYCLEAR )
		end if
	end if

	var proc = astNewCALL( rtlproc )
	if( hAddArrayArg( proc, arrayexpr, dtype ) = FALSE ) then return NULL
	if( (ctor <> NULL) orelse (dtor <> NULL) ) then
		if( hAddArrayArg( proc, hBuildProcPtr( ctor ) ) = FALSE ) then return NULL
		if( hAddArrayArg( proc, hBuildProcPtr( dtor ) ) = FALSE ) then return NULL
	elseif( fillchar <> 0 ) then
		if( hAddArrayArg( proc, astNewCONSTi( fillchar ) ) = FALSE ) then return NULL
	end if
	return proc
end function

'' fb_ArrayErase* or fb_ArrayDestruct*
'' destruct elements, and free array if it's dynamic
''
'' if it is unknown at compile time if the array is
'' dynamic or static, the rtlib will do a run time
'' check on the array descriptor flags to determine
'' if the array is to be freed, or cleared only
''
function rtlArrayErase _
	( _
		byval arrayexpr as ASTNODE ptr, _
		byval is_dynamic as integer, _
		byval check_access as integer _
	) as ASTNODE ptr

	if( arrayexpr = NULL ) then return NULL
	var dtype = astGetDataType( arrayexpr )
	dim as FBSYMBOL ptr ctor, dtor, rtlproc
	hGetArrayMethods( dtype, astGetSubtype( arrayexpr ), ctor, dtor )
	if( (ctor <> NULL) orelse (dtor <> NULL) ) then
		hCheckDtor( dtor, check_access, TRUE )
		if( is_dynamic ) then
			rtlproc = PROCLOOKUP( ARRAYERASEOBJ )
		else
			rtlproc = PROCLOOKUP( ARRAYDESTRUCTOBJ )
		end if
	elseif( typeIsDynamicString( dtype ) ) then
		if( is_dynamic ) then
			rtlproc = PROCLOOKUP( ARRAYERASESTR )
		else
			rtlproc = PROCLOOKUP( ARRAYDESTRUCTSTR )
		end if
	elseif( is_dynamic ) then
		rtlproc = PROCLOOKUP( ARRAYERASE )
	else
		'' No storage to release for a fixed array of plain elements.
		astDelTree( arrayexpr )
		return NULL
	end if

	var proc = astNewCALL( rtlproc )
	if( hAddArrayArg( proc, arrayexpr, dtype ) = FALSE ) then return NULL
	if( (ctor <> NULL) orelse (dtor <> NULL) ) then
		'' Erasing a dynamic array may clear static storage when a
		'' descriptor is passed by reference. Only this form needs a ctor.
		if( is_dynamic ) then
			if( hAddArrayArg( proc, hBuildProcPtr( ctor ) ) = FALSE ) then return NULL
		end if
		if( hAddArrayArg( proc, hBuildProcPtr( dtor ) ) = FALSE ) then return NULL
	end if
	return proc
end function

'' Build the fixed arguments before transferring the variable-length
'' bounds list. The object form receives callbacks in place of flags.
private function hNewRedimCall _
	( _
		byval arrayexpr as ASTNODE ptr, _
		byval dimensions as integer, _
		byval dopreserve as boolean, _
		byval doclear as integer, _
		byref ctor as FBSYMBOL ptr _
	) as ASTNODE ptr

	dim as FBSYMBOL ptr f = any, dtor = any
	if( arrayexpr = NULL ) then return NULL
	var sym = astGetSymbol( arrayexpr )
	if( sym = NULL ) then
		astDelTree( arrayexpr )
		return NULL
	end if
	var dtype = symbGetFullType( sym )
	var elementlen = symbGetSizeOf( sym )

	hGetArrayMethods( dtype, symbGetSubtype( sym ), ctor, dtor )

	if( (ctor = NULL) andalso (dtor = NULL) ) then
		if( dopreserve = FALSE ) then
			f = PROCLOOKUP( ARRAYREDIM )
		else
			f = PROCLOOKUP( ARRAYREDIMPRESV )
		end if
	else
		if( dopreserve = FALSE ) then
			f = PROCLOOKUP( ARRAYREDIM_OBJ )
		else
			f = PROCLOOKUP( ARRAYREDIMPRESV_OBJ )
		end if
	end if

	var proc = astNewCALL( f )

	'' array() as ANY
	if( hAddArrayArg( proc, arrayexpr ) = FALSE ) then return NULL

	'' byval element_len as integer
	if( hAddArrayArg( proc, astNewCONSTi( elementlen ) ) = FALSE ) then return NULL

	if( (ctor = NULL) andalso (dtor = NULL) ) then
		'' byval doclear as integer

		if( doclear ) then
			'' Preserve the runtime's zero-initialization flag unless
			'' the entire element requires a nonzero fill.
			var fillchar = symbDefaultFillByte( dtype, symbGetSubtype( sym ) )
			if( fillchar <> 0 ) then doclear = fillchar
		end if

		if( hAddArrayArg( proc, astNewCONSTi( doclear ) ) = FALSE ) then return NULL

		'' byval isvarlen as integer
		if( hAddArrayArg( proc, astNewCONSTi( typeIsDynamicString( dtype ) ) ) = FALSE ) then return NULL
	else
		hCheckDefCtor( ctor, TRUE, FALSE )
		hCheckDtor( dtor, TRUE, FALSE )

		'' byval ctor as sub cdecl( )
		if( hAddArrayArg( proc, hBuildProcPtr( ctor ) ) = FALSE ) then return NULL

		'' byval dtor as sub cdecl( )
		if( hAddArrayArg( proc, hBuildProcPtr( dtor ) ) = FALSE ) then return NULL
	end if

	'' byval dimensions as integer
	if( hAddArrayArg( proc, astNewCONSTi( dimensions ) ) = FALSE ) then return NULL

	return proc
end function

function rtlArrayRedim _
	( _
		byval arrayexpr as ASTNODE ptr, _
		byval dimensions as integer, _
		exprTB() as ASTNODE ptr, _
		byval dopreserve as integer, _
		byval doclear as integer, _
		byval selected_ctor as FBSYMBOL ptr ptr _
	) as ASTNODE ptr

	'' no const filtering needed... dynamic arrays can't be const

	'' Only the source parser requests this selection. Generated field setup
	'' uses the default NULL output and must not invent another source REDIM.
	if( selected_ctor <> NULL ) then *selected_ctor = NULL

	if( (dimensions < 1) orelse (dimensions > FB_MAXARRAYDIMS) ) then
		errReportEx( FB_ERRMSG_INTERNAL, "invalid number of REDIM dimensions" )
		astDelTree( arrayexpr )
		return NULL
	end if

	dim as FBSYMBOL ptr ctor = NULL
	var proc = hNewRedimCall( arrayexpr, dimensions, dopreserve, doclear, ctor )

	'' The runtime consumes each lower bound immediately before its
	'' upper bound. Clear the caller's slots as ownership passes to the
	'' call. If a bound fails, discard the rest without evaluating them.
	for i as integer = 0 to dimensions - 1
		for side as integer = 0 to 1
			var expr = exprTB(i, side)
			exprTB(i, side) = NULL
			if( proc = NULL ) then
				astDelTree( expr )
			elseif( expr = NULL ) then
				errReportEx( FB_ERRMSG_INTERNAL, "missing REDIM bound" )
				astDelTree( proc )
				proc = NULL
			else
				if( astGetDataType( expr ) <> FB_DATATYPE_INTEGER ) then
					var converted = astNewCONV( FB_DATATYPE_INTEGER, NULL, expr )
					if( converted = NULL ) then
						astDelTree( expr )
						astDelTree( proc )
						proc = NULL
						continue for
					end if
					expr = converted
				end if
				if( hAddArrayArg( proc, expr ) = FALSE ) then proc = NULL
			end if
		next
	next
	if( proc = NULL ) then return NULL

	dim as ASTNODE ptr result = rtlErrorCheck( proc )
	if( (result <> NULL) andalso (selected_ctor <> NULL) ) then
		*selected_ctor = ctor
	end if
	return result
end function

function rtlArrayRedimTo _
	( _
		byval dstexpr as ASTNODE ptr, _
		byval srcexpr as ASTNODE ptr, _
		byval dtype as integer, _
		byval subtype as FBSYMBOL ptr _
	) as ASTNODE ptr

	dim as ASTNODE ptr proc = any
	dim as FBSYMBOL ptr ctor = any, dtor = any

	hGetArrayMethods( dtype, subtype, ctor, dtor )

	proc = astNewCALL( PROCLOOKUP( ARRAYREDIMTO ) )

	'' dest() as any
	if( hAddArrayArg( proc, dstexpr ) = FALSE ) then
		astDelTree( srcexpr )
		return NULL
	end if

	'' source() as any
	if( hAddArrayArg( proc, srcexpr ) = FALSE ) then return NULL

	'' byval isvarlen as long
	if( hAddArrayArg( proc, astNewCONSTi( _
	    (typeIsDynamicString( typeGetDtAndPtrOnly( dtype ) )) ) ) = FALSE ) then return NULL

	hCheckDefCtor( ctor, FALSE, FALSE )
	hCheckDtor( dtor, FALSE, FALSE )

	'' byval ctor as sub cdecl( )
	if( hAddArrayArg( proc, hBuildProcPtr( ctor ) ) = FALSE ) then return NULL

	'' byval dtor as sub cdecl( )
	if( hAddArrayArg( proc, hBuildProcPtr( dtor ) ) = FALSE ) then return NULL

	return rtlErrorCheck( proc )
end function

function rtlArrayCopyDesc _
	( _
		byval dest as ASTNODE ptr, _
		byval source as ASTNODE ptr, _
		byval copy_bytes as integer _
	) as ASTNODE ptr

	function = astBuildCall( PROCLOOKUP( ARRAYCOPYDESC ), dest, source, astNewCONSTi( copy_bytes ) )
end function

function rtlArrayBound _
	( _
		byval arrayexpr as ASTNODE ptr, _
		byval dimexpr as ASTNODE ptr, _
		byval islbound as integer _
	) as ASTNODE ptr

	dim as ASTNODE ptr proc = any

	proc = astNewCALL( iif( islbound, _
	                   PROCLOOKUP( ARRAYLBOUND ), _
	                   PROCLOOKUP( ARRAYUBOUND ) ) )

	'' array() as ANY
	if( hAddArrayArg( proc, arrayexpr ) = FALSE ) then
		astDelTree( dimexpr )
		return NULL
	end if

	'' byval dimension as integer
	if( hAddArrayArg( proc, dimexpr ) = FALSE ) then return NULL

	return proc
end function

'':::::
function rtlArrayBoundsCheck _
	( _
		byval idx as ASTNODE ptr, _
		byval arrayexpr as ASTNODE ptr, _
		byval lb as ASTNODE ptr, _
		byval ub as ASTNODE ptr, _
		byval linenum as integer, _
		byval module as zstring ptr, _
		byval variablename as zstring ptr _
	) as ASTNODE ptr

	dim as ASTNODE ptr proc = NULL
	dim as FBSYMBOL ptr f = any

	'' array expression? use descriptor
	if( arrayexpr ) then
		f = PROCLOOKUP( ARRAYDIMENSIONCHK )

	'' lbound 0? do a single check
	elseif( lb = NULL ) then
		f = PROCLOOKUP( ARRAYSNGBOUNDCHK )
	else
		f = PROCLOOKUP( ARRAYBOUNDCHK )
	end if

	var converted = astNewCONV( FB_DATATYPE_INTEGER, NULL, idx, AST_CONVOPT_DONTWARNCONST )
	if( converted = NULL ) then
		astDelTree( idx )
	else
		proc = astNewCALL( f )
		if( hAddArrayArg( proc, converted ) = FALSE ) then proc = NULL
	end if
	if( proc = NULL ) then
		astDelTree( arrayexpr )
		astDelTree( lb )
		astDelTree( ub )
		return NULL
	end if

	if( arrayexpr <> NULL ) then
		if( hAddArrayArg( proc, arrayexpr ) = FALSE ) then return NULL
	else
		if( lb <> NULL ) then
			if( hAddArrayArg( proc, lb, FB_DATATYPE_INTEGER ) = FALSE ) then
				astDelTree( ub )
				return NULL
			end if
		end if
		if( hAddArrayArg( proc, ub, FB_DATATYPE_INTEGER ) = FALSE ) then return NULL
	end if

	if( hAddArrayArg( proc, astNewCONSTi( linenum ) ) = FALSE ) then return NULL
	if( hAddArrayArg( proc, astNewCONSTstr( module ) ) = FALSE ) then return NULL
	if( hAddArrayArg( proc, astNewCONSTstr( variablename ) ) = FALSE ) then return NULL
	return proc
end function

'' end of runtime/rtl-array.bas
