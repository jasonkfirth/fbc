'' Project: FreeBASIC compiler - symbol and type model
'' -----------------------------------------
''
'' File: symbols/symb-const.bas
''
'' Purpose:
''
''     Manage the symbol table module for constants.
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

'' symbol table module for constants
''
'' chng: sep/2004 written [v1ctor]
''       jan/2005 updated to use real linked-lists [v1ctor]


#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "support/containers/hash.bi"
#include once "support/containers/list.bi"
#include once "backend/ir.bi"
#include once "support/strings/dstr.bi"
#include once "crt/mem.bi"

'':::::
function symbAddConst _
	( _
		byval symbol as zstring ptr, _
		byval dtype as integer, _
		byval subtype as FBSYMBOL ptr, _
		byval value as FBVALUE ptr, _
		byval attrib as FB_SYMBATTRIB _
	) as FBSYMBOL ptr
	if( value = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return NULL
	end if

	dim as FBSYMBOL ptr sym = any

	sym = symbNewSymbol( FB_SYMBOPT_DOHASH, _
	                     NULL, _
	                     NULL, NULL, _
	                     FB_SYMBCLASS_CONST, _
	                     symbol, NULL, _
	                     dtype, subtype, _
	                     attrib, FB_PROCATTRIB_NONE )
	if( sym = NULL ) then
		return NULL
	end if

	sym->val.value = *value
	sym->val.hassuffix = FALSE

	return sym
end function

'' Add new constant unless it already exists
function symbReuseOrAddConst _
	( _
		byval id as zstring ptr, _
		byval dtype as integer, _
		byval subtype as FBSYMBOL ptr, _
		byval value as FBVALUE ptr, _
		byval attrib as FB_SYMBATTRIB _
	) as FBSYMBOL ptr
	if( value = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return NULL
	end if

	var sym = symbAddConst( id, dtype, subtype, value, attrib )

	if( sym = NULL ) then

		'' Duplicate definition; allow it if the existing symbol is
		'' also a CONST and has the same dtype and value.  If it does
		'' not have same dtype and value, allow it anyway if it is a
		'' symbol that may be redefined.
		sym = symbLookupByNameAndClass( symbGetCurrentNamespc( ), id, FB_SYMBCLASS_CONST, FALSE, FALSE )
		if( sym = NULL ) then
			'' There is an existing symbol with that name but it's not a constant, duplicate definition.
			return NULL
		end if

		dim is_same as integer = FALSE

		'' same type?
		if( (sym->typ = dtype) and (sym->subtype = subtype) ) then

			'' same value?
			select case( typeGetDtAndPtrOnly( dtype ) )
			case FB_DATATYPE_STRING, FB_DATATYPE_USTRING, FB_DATATYPE_CHAR, FB_DATATYPE_WCHAR
				'' Compare the string literal symbol (global VAR),
				'' symbAllocStrConst() will have re-used the same symbol if it's the same string.
				is_same = (value->s = sym->val.s)

			case FB_DATATYPE_SINGLE, FB_DATATYPE_DOUBLE
				'' Compare the stored bits so signed zero and NaN payloads
				'' remain distinct. Both operands use FBVALUE.f storage.
				is_same = (memcmp( @value->f, @sym->val.f, sizeof( FBVALUE.f ) ) = 0)

			case else
				'' Only inspect the integer member for integer storage.
				if( typeGetClass( dtype ) = FB_DATACLASS_INTEGER ) then
					is_same = (value->i = sym->val.i)
				end if
			end select
		end if

		'' even if there is a name-type-value collision, may still be allowed
		if( is_same = FALSE ) then
			'' redefinition allowed?
			if( symbGetCanRedef( sym ) ) then
				errReportWarn( FB_WARNINGMSG_REDEFINITIONOFINTRINSIC )
				'' remove from lookup, but not type symbol data, it
				'' may be referenced from elsewhere
				symbDelFromHash( sym )
				'' try again
				sym = symbAddConst( id, dtype, subtype, value, attrib )
			else
				'' duplicate definition
				sym = NULL
			end if
		else
			sym->stats and= not FB_SYMBSTATS_CANREDEFINE
		end if
	end if

	return sym
end function

''
'' Add or lookup a global var for the given value. The value string must
'' uniquely represent the value and the type size, such that we can use it as
'' the internal name for the global var. By re-using an existing global var (if
'' any) we ensure to only add one global var for each value and type size.
''
'' Variables with different dtype size must be treated different from
'' each-other, otherwise there could be buffer overflows in generated code if we
'' expect a 8 byte var and get a 4 byte one. symbAllocFloatConst and
'' symbAllocIntConst ensure this by using either 8 or 16 hex digits (4 or 8 byte
'' var).
''
'' We identify vars only based on the value and the type size, but not based on
'' the dtype. This way a 4 byte integer and a Single are the same, as long as
'' they have the same value (in terms of the in-memory representation), and we
'' avoid unnecessary duplicates.
''
private function hAllocIntOrFloatConst _
	( _
		byref svalue as string, _
		byval dtype as integer _
	) as FBSYMBOL ptr

	static as zstring * FB_MAXINTNAMELEN+1 id
	dim as FBARRAYDIM dTB(0)

	id = "{fbnc}"
	id += svalue

	'' preserve case, 'D', 'd', 'E', 'e' will become 'e' in lexer
	var s = symbLookupByNameAndClass( @symbGetGlobalNamespc( ), @id, FB_SYMBCLASS_VAR, TRUE, FALSE )
	if( s <> NULL ) then
		return s
	end if

	'' it must be declare as SHARED, because even if currently inside an
	'' proc, the global symbol tb should be used, so just one constant
	'' will be ever allocated over the module
	s = symbAddVar( @id, symbUniqueId( ), dtype, NULL, 0, 0, dTB(), _
	                FB_SYMBATTRIB_SHARED or FB_SYMBATTRIB_CONST or FB_SYMBATTRIB_LITERAL, _
	                FB_SYMBOPT_MOVETOGLOB or FB_SYMBOPT_PRESERVECASE or FB_SYMBOPT_NODUPCHECK )
	assert( s )

	s->var_.littext = ZstrAllocate( len( svalue ) )
	*s->var_.littext = svalue

	return s
end function

function symbAllocFloatConst( byval value as double, byval dtype as integer ) as FBSYMBOL ptr
	function = hAllocIntOrFloatConst( hFloatToHex( value, dtype ), dtype )
end function

const CONST_HEX_DIGITS_PER_BYTE = 2

function symbAllocIntConst( byval value as longint, byval dtype as integer ) as FBSYMBOL ptr
	dim as string svalue = "0x"
	if( typeGetSize( dtype ) = sizeof( ulongint ) ) then
		svalue += hex( culngint( value ), sizeof( ulongint ) * CONST_HEX_DIGITS_PER_BYTE )
	else
		'' Using an intermediate uinteger to allow compiling with FB
		'' versions before the overload resolution overhaul
		svalue += hex( cuint( culng( value ) ), sizeof( ulong ) * CONST_HEX_DIGITS_PER_BYTE )
	end if
	function = hAllocIntOrFloatConst( svalue, dtype )
end function

'':::::
function symbAllocStrConst _
	( _
		byval sname as const zstring ptr, _
		byval strlength as integer _
	) as FBSYMBOL ptr

	static as zstring * FB_MAXINTNAMELEN+1 id, id_alias
	static as FBARRAYDIM dTB(0)
	dim as FBSYMBOL ptr s = any

	'' the strlength passed isn't the real one because it doesn't
	'' take into acount the escape characters
	dim as integer internalstrlen = len( *sname )
	if( strlength < 0 ) then
		strlength = internalstrlen
	end if

	'' Keep room for the {fbsc} prefix used to reserve compiler string constants.
	const STRING_CONSTANT_PREFIX = "{fbsc}"
	if( internalstrlen <= FB_MAXNAMELEN - len( STRING_CONSTANT_PREFIX ) ) then
		id = STRING_CONSTANT_PREFIX
		id += *sname
	else
		id = *symbUniqueId( )
	end if

	s = symbLookupByNameAndClass( @symbGetGlobalNamespc( ), @id, FB_SYMBCLASS_VAR, TRUE, FALSE )
	if( s <> NULL ) then
		return s
	end if

	id_alias = *symbUniqueId( )

	'' strlength += the null-char (rtlib wrappers will take it into account)

	'' it must be declare as SHARED, see symbAllocFloatConst()
	var strsize = strlength + 1
	s = symbAddVar( @id, @id_alias, FB_DATATYPE_CHAR, NULL, strsize, 0, dTB(), _
	                FB_SYMBATTRIB_SHARED or FB_SYMBATTRIB_CONST or FB_SYMBATTRIB_LITERAL, _
	                FB_SYMBOPT_MOVETOGLOB or FB_SYMBOPT_PRESERVECASE or FB_SYMBOPT_NODUPCHECK )

	s->var_.littext = ZstrAllocate( internalstrlen )
	*s->var_.littext = *sname

	return s
end function

function symbAllocWStrConst _
	( _
		byval sname as const wstring ptr, _
		byval strlength as integer _
	) as FBSYMBOL ptr

	static as zstring * FB_MAXINTNAMELEN+1 id, id_alias
	static as FBARRAYDIM dTB(0)
	dim as FBSYMBOL ptr s = any

	'' WSTR("") and empty conversion buffers can supply a null pointer.
	'' Use a real terminator for length queries and the owned symbol copy.
	static as wstring * 1 empty_text
	if( sname = NULL ) then sname = @empty_text
	var internalstrlen = len( *sname )
	var wcharlen = fbGetTargetWcharSize( )
	select case wcharlen
	case sizeof( ushort ), sizeof( ulong )
		strlength = hGetTargetWstrLength( sname )
	case sizeof( ubyte )
		if( strlength < 0 ) then strlength = internalstrlen
	case else
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return NULL
	end select

	'' The key encodes each target byte as a backslash and up to three
	'' octal digits. Bound both the encoded input and the output units.
	'' A single UTF-32 host character can expand to two UTF-16 units.
	const WSTRING_CONSTANT_PREFIX = "{fbwc}"
	const ESCAPED_BYTE_LENGTH = len( $"\377" )
	var key_units = (FB_MAXNAMELEN - len( WSTRING_CONSTANT_PREFIX )) \ (ESCAPED_BYTE_LENGTH * wcharlen)
	if( (internalstrlen <= key_units) andalso (strlength <= key_units) ) then
		id = WSTRING_CONSTANT_PREFIX
		if( internalstrlen > 0 ) then
			var escaped = hEscapeW( sname )
			if( escaped = NULL ) then return NULL
			id += *escaped
		end if
	else
		id = *symbUniqueId( )
	end if

	s = symbLookupByNameAndClass( @symbGetGlobalNamespc( ), @id, FB_SYMBCLASS_VAR, TRUE, FALSE )
	if( s <> NULL ) then
		return s
	end if

	id_alias = *symbUniqueId( )

	'' it must be declare as SHARED, see symbAllocFloatConst()
	var strsize = (clngint( strlength ) + 1) * wcharlen
	s = symbAddVar( @id, @id_alias, FB_DATATYPE_WCHAR, NULL, strsize, 0, dTB(), _
	                FB_SYMBATTRIB_SHARED or FB_SYMBATTRIB_CONST or FB_SYMBATTRIB_LITERAL, _
	                FB_SYMBOPT_MOVETOGLOB or FB_SYMBOPT_PRESERVECASE or FB_SYMBOPT_NODUPCHECK )

	s->var_.littextw = WstrAllocate( internalstrlen )
	*s->var_.littextw = *sname

	return s
end function

sub symbDelConst( byval s as FBSYMBOL ptr )
	if( s = NULL ) then
		exit sub
	end if

	'' if it's a string, the symbol attached will be deleted be delVar()
	symbFreeSymbol( s )
end sub

function symbGetConstValueAsStr( byval s as FBSYMBOL ptr ) as string
	if( s = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return ""
	end if
	select case( symbGetType( s ) )
	case FB_DATATYPE_STRING, FB_DATATYPE_USTRING, FB_DATATYPE_FIXSTR, FB_DATATYPE_CHAR
		var lit = symbGetConstStr( s )
		if( (lit = NULL) orelse (symbGetVarLitText( lit ) = NULL) ) then return ""
		return *symbGetVarLitText( lit )

	case FB_DATATYPE_DOUBLE
		return str( symbGetConstFloat( s ) )

	case FB_DATATYPE_SINGLE
		return str( csng( symbGetConstFloat( s ) ) )

	case else
		if( typeIsSigned( s->typ ) ) then
			return str( symbGetConstInt( s ) )
		else
			return str( cunsg( symbGetConstInt( s ) ) )
		end if
	end select
end function

function symbCloneConst( byval sym as FBSYMBOL ptr ) as FBSYMBOL ptr
	if( sym = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return NULL
	end if
	'' no need to make a copy of fbvalue.str, if it's a literal,
	'' it will be a non-local var
	return symbAddConst( NULL, symbGetType( sym ), symbGetSubtype( sym ), _
	                     symbGetConstVal( sym ), symbGetAttrib( sym ) )
end function

private function hUnicodeEscape( byval ch as ulong ) as string
	'' The lexer accepts four hexadecimal digits for a UTF-16 unit or
	'' eight for a complete supplementary code point on a UTF-32 host.
	const MAX_UTF16_UNIT = &hFFFFul
	if( ch > MAX_UTF16_UNIT ) then return $"\U" + hex( ch, sizeof( ulong ) * CONST_HEX_DIGITS_PER_BYTE )
	return $"\u" + hex( ch, sizeof( ushort ) * CONST_HEX_DIGITS_PER_BYTE )
end function

private function hNeedsLiteralEscape( byval ch as uinteger ) as integer
	'' Keep ordinary text short enough to rescan even when the literal
	'' contains a line break. Escape backslashes in the !"" form too.
	select case ch
	case 0, CHAR_CR, CHAR_LF, CHAR_QUOTE, CHAR_RSLASH, FB_INTSCAPECHAR
		return TRUE
	end select
	return FALSE
end function

'' __FB_EVAL__ returns source that the lexer will read again. Double
'' quotes inside a raw literal. Use escapes for line breaks and embedded
'' nulls because neither can appear directly inside a physical token.
function symbGetConstStrAsStr( byval s as FBSYMBOL ptr ) as zstring ptr
	if( s = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return @""
	end if

	assert( (symbGetType( s ) = FB_DATATYPE_CHAR) _
	        or (symbGetType( s ) = FB_DATATYPE_WCHAR) )

	static as DZSTRING res

	DZStrAssign( res, NULL )

	'' ASCII to ASCII
	if( symbGetType( s ) <> FB_DATATYPE_WCHAR ) then
		dim textlen as integer
		dim text as zstring ptr = hUnescape( symbGetVarLitText( s ), textlen )
		if( (len(*text) <> textlen) orelse (instr( *text, any !"\r\n" ) <> 0) ) then
			DZStrConcatAssign( res, "!" + QUOTE )
			for i as integer = 0 to textlen - 1
				var ch = (*text)[i]
				if( hNeedsLiteralEscape( ch ) ) then
					DZStrConcatAssign( res, $"\x" & hex( ch, CONST_HEX_DIGITS_PER_BYTE ) )
				else
					DZStrConcatAssignC( res, ch )
				end if
			next
		else
			DZStrConcatAssign( res, "$" + QUOTE )
			if( instr( *text, QUOTE ) ) then
				DZStrConcatAssign( res, hReplace( text, QUOTE, QUOTE + QUOTE ) )
			else
				DZStrConcatAssign( res, text )
			end if
		end if
		DZStrConcatAssign( res, QUOTE )

	'' WSTRING to ASCII - always escape
	else
		dim textlen as integer
		dim text as wstring ptr = hUnescapeW( symbGetVarLitTextW( s ), textlen )
		DZStrConcatAssign( res, "!" + QUOTE )
		for i as integer = 0 to textlen - 1
			DZStrConcatAssign( res, hUnicodeEscape( culng( (*text)[i] ) ) )
		next
		DZStrConcatAssign( res, QUOTE )
	end if

	return res.data

end function

function symbGetConstStrAsWstr( byval s as FBSYMBOL ptr ) as wstring ptr
	if( s = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return @wstr( "" )
	end if

	assert( (symbGetType( s ) = FB_DATATYPE_CHAR) _
	        or (symbGetType( s ) = FB_DATATYPE_WCHAR) )

	static as DWSTRING res

	DWStrAssign( res, NULL )

	'' WSTRING to WSTRING
	if( symbGetType( s ) = FB_DATATYPE_WCHAR ) then
		dim textlen as integer
		dim text as wstring ptr = hUnescapeW( symbGetVarLitTextW( s ), textlen )
		if( (len(*text) <> textlen) orelse (instr( *text, any wstr( !"\r\n" ) ) <> 0) ) then
			DWStrConcatAssign( res, "!" + QUOTE )
			for i as integer = 0 to textlen - 1
				var ch = culng( (*text)[i] )
				if( hNeedsLiteralEscape( ch ) ) then
					DWStrConcatAssign( res, hUnicodeEscape( ch ) )
				else
					DWStrConcatAssignC( res, ch )
				end if
			next
		else
			DWStrConcatAssign( res, "$" + QUOTE )
			if( instr( *text, wstr( QUOTE ) ) ) then
				DWStrConcatAssign( res, hReplaceW( text, wstr( QUOTE ), wstr( QUOTE + QUOTE ), textlen ) )
			else
				DWStrConcatAssign( res, text )
			end if
		end if
		DWStrConcatAssign( res, QUOTE )

	'' ASCII to WSTRING? escape everything, it's easier.
	else
		dim textlen as integer
		dim text as zstring ptr = hUnescape( symbGetVarLitText( s ), textlen )
		DWStrConcatAssign( res, "!" + QUOTE )
		for i as integer = 0 to textlen - 1
			'' A narrow source byte always fits in a four-digit escape.
			DWStrConcatAssign( res, hUnicodeEscape( (*text)[i] ) )
		next
		DWStrConcatAssign( res, QUOTE )
	end if

	return res.data

end function

'' end of symbols/symb-const.bas
