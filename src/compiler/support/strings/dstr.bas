'' Project: FreeBASIC compiler - compiler character buffers and literal encoding
'' -----------------------------------------
''
'' File: support/strings/dstr.bas
''
'' Purpose:
''
''     Own and grow compiler byte and wide character buffers.
''
'' Responsibilities:
''
''     - manage compiler-owned byte and wide character text
''     - provide explicit conversion, escaping, and buffer operations
''
'' This file intentionally does NOT contain:
''
''     - the language-level STRING, ZSTRING, or WSTRING runtime ABI
''

'' dynamic zstring helpers
''
'' Ownership: Each DSTRING owns its allocated character buffer.  The helper
'' routines replace or release that buffer; callers retain the DSTRING itself.
''


#include once "support/common.bi"
#include once "support/strings/dstr.bi"

declare sub hRealloc _
	( _
		byref buffer as DSTRING, _
		byval chars as integer, _
		byval charsize as integer, _
		byval dopreserve as boolean _
	)


'':::::
'' Length and capacity count characters, including for DWSTRING.
'' Only the allocator converts those counts to bytes.
const SINGLE_CHAR = 1

#macro ALLOC_SETUP(dst, chars, _type)
	if( chars = 0 ) then
		if( dst.data <> NULL ) then
			deallocate( dst.data )
			dst.data = NULL
			dst.len  = 0
			dst.size = 0
		end if
		exit sub
	end if

	if( dst.len <> chars ) then
		hRealloc( *cast( DSTRING ptr, @dst ), _
				  chars, _
				  len( _type ), _
				  FALSE )
	end if
#endmacro

'':::::
#macro REALLOC_SETUP(dst, chars, _type)
	if( chars = 0 ) then
		exit sub
	end if

	hRealloc( *cast( DSTRING ptr, @dst ),  _
			  xcheckedAdd(dst.len, chars), _
			  len( _type ), _
			  TRUE )
#endmacro

'':::::
#define CALC_LEN( p ) (iif( (p) <> NULL, len( *(p) ), 0 ))

''::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::
'' dynamic zstrings
''::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::

'':::::
sub DZstrZero _
	( _
		byref dst as DZSTRING _
	)

	dst.data = NULL
	dst.len = 0
	dst.size = 0

end sub

'':::::
sub DZstrAllocate _
	( _
		byref dst as DZSTRING, _
		byval chars as integer _
	)

	ALLOC_SETUP( dst, chars, zstring )

end sub

'':::::
sub DZstrReset _
	( _
		byref dst as DZSTRING _
	)

	if( dst.data <> NULL ) then
		*dst.data = 0
	end if

	dst.len = 0

end sub

'':::::
sub DZstrAssign _
	( _
		byref dst as DZSTRING, _
		byval src as const zstring ptr _
	)

	dim as integer src_len = CALC_LEN( src )

	ALLOC_SETUP( dst, src_len, zstring )

	if( dst.data <> NULL ) then
		*dst.data = *src
	end if

end sub

'':::::
sub DZstrAssignW _
	( _
		byref dst as DZSTRING, _
		byval src as const wstring ptr _
	)

	dim as integer src_len = CALC_LEN( src )

	ALLOC_SETUP( dst, src_len, zstring )

	if( dst.data <> NULL ) then
		*dst.data = *src
	end if

end sub

'':::::
sub DZstrAssignC _
	( _
		byref dst as DZSTRING, _
		byval src as uinteger _
	)


	DZstrAllocate( dst, SINGLE_CHAR )

	if( dst.data <> NULL ) then
		(*dst.data)[0] = cast( typeof( (*dst.data)[0] ), src )
		(*dst.data)[1] = 0
	end if

end sub

'':::::
sub DZstrConcatAssign _
	( _
		byref dst as DZSTRING, _
		byval src as const zstring ptr _
	)

	dim as integer src_len = CALC_LEN( src )
	dim as integer dst_len = dst.len

	REALLOC_SETUP( dst, src_len, zstring )

	if( dst.data <> NULL ) then
		*(dst.data + dst_len) = *src
	end if

end sub

'':::::
sub DZstrConcatAssignW _
	( _
		byref dst as DZSTRING, _
		byval src as const wstring ptr _
	)

	dim as integer src_len = CALC_LEN( src )
	dim as integer dst_len = dst.len

	REALLOC_SETUP( dst, src_len, zstring )

	if( dst.data <> NULL ) then
		*(dst.data + dst_len) = *src
	end if

end sub

'':::::
sub DZstrConcatAssignC _
	( _
		byref dst as DZSTRING, _
		byval src as uinteger _
	)

	dim as integer dst_len = dst.len

	hRealloc( *cast( DSTRING ptr, @dst ), xcheckedAdd( dst_len, SINGLE_CHAR ), sizeof( zstring ), TRUE )

	if( dst.data <> NULL ) then
		(*dst.data)[dst_len] = cast( typeof( (*dst.data)[0] ), src )
		(*dst.data)[dst_len + 1] = 0
	end if

end sub

''::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::
'' dynamic wstrings
''::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::

'':::::
sub DWstrZero _
	( _
		byref dst as DWSTRING _
	)

	dst.data = NULL
	dst.len = 0
	dst.size = 0

end sub

'':::::
sub DWstrAllocate _
	( _
		byref dst as DWSTRING, _
		byval chars as integer _
	)

	ALLOC_SETUP( dst, chars, wstring )

end sub

'':::::
sub DWstrReset _
	( _
		byref dst as DWSTRING _
	)

	if( dst.data <> NULL ) then
		*dst.data = 0
	end if

	dst.len = 0

end sub

'':::::
sub DWstrAssign _
	( _
		byref dst as DWSTRING, _
		byval src as const wstring ptr _
	)

	dim as integer src_len = CALC_LEN( src )

	ALLOC_SETUP( dst, src_len, wstring )

	if( dst.data <> NULL ) then
		*dst.data = *src
	end if

end sub

'':::::
sub DWstrAssignA _
	( _
		byref dst as DWSTRING, _
		byval src as const zstring ptr _
	)

	dim as integer src_len = CALC_LEN( src )

	ALLOC_SETUP( dst, src_len, wstring )

	if( dst.data <> NULL ) then
		*dst.data = *src
	end if

end sub

'':::::
sub DWstrAssignC _
	( _
		byref dst as DWSTRING, _
		byval src as uinteger _
	)


	DWstrAllocate( dst, SINGLE_CHAR )

	if( dst.data <> NULL ) then
		(*dst.data)[0] = cast( typeof( (*dst.data)[0] ), src )
		(*dst.data)[1] = 0
	end if

end sub

'':::::
sub DWstrConcatAssign _
	( _
		byref dst as DWSTRING, _
		byval src as const wstring ptr _
	)

	dim as integer src_len = CALC_LEN( src )
	dim as integer dst_len = dst.len

	REALLOC_SETUP( dst, src_len, wstring )

	if( dst.data <> NULL ) then
		*(dst.data + dst_len) = *src
	end if

end sub

'':::::
sub DWstrConcatAssignA _
	( _
		byref dst as DWSTRING, _
		byval src as const zstring ptr _
	)

	dim as integer src_len = CALC_LEN( src )
	dim as integer dst_len = dst.len

	REALLOC_SETUP( dst, src_len, wstring )

	if( dst.data <> NULL ) then
		*(dst.data + dst_len) = *src
	end if

end sub

'':::::
sub DWstrConcatAssignC _
	( _
		byref dst as DWSTRING, _
		byval src as uinteger _
	)

	dim as integer dst_len = dst.len

	hRealloc( *cast( DSTRING ptr, @dst ), xcheckedAdd( dst_len, SINGLE_CHAR ), sizeof( wstring ), TRUE )

	if( dst.data <> NULL ) then
		(*dst.data)[dst_len] = cast( typeof( (*dst.data)[0] ), src )
		(*dst.data)[dst_len + 1] = 0
	end if

end sub

'':::::
private sub hRealloc _
	( _
		byref buffer as DSTRING, _
		byval chars as integer, _
		byval charsize as integer, _
		byval dopreserve as boolean _
	)

	const CAPACITY_ALIGNMENT = 16
	const GROWTH_DIVISOR = 4
	const SHRINK_SHIFT = 3  '' Replace below seven eighths of capacity.

	'' Appending to a buffer with spare room never needs to shrink it.
	'' This also lets a reset buffer reuse its allocation on the next line.
	if( dopreserve andalso (chars <= buffer.size) andalso (buffer.data <> NULL) ) then
		buffer.len = chars
		exit sub
	end if

	var capacity = xcheckedAlign( chars, CAPACITY_ALIGNMENT )
	if( (buffer.data <> NULL) andalso (chars <= buffer.size) ) then
		if( capacity >= buffer.size - (buffer.size shr SHRINK_SHIFT) ) then
			buffer.len = chars
			exit sub
		end if
	end if

	'' Repeated single-character appends used to reallocate every 16
	'' characters. Allow a quarter of the old capacity for further growth.
	'' Optional headroom must never prevent an otherwise valid allocation.
	if( dopreserve andalso (buffer.size > 0) ) then
		var growth = buffer.size \ GROWTH_DIVISOR
		var maxchars = (XALLOC_MAX_SIZE \ charsize) - 1
		if( buffer.size <= maxchars - growth - (CAPACITY_ALIGNMENT - 1) ) then
			var target = buffer.size + growth
			if( target > capacity ) then
				capacity = xcheckedAlign( target, CAPACITY_ALIGNMENT )
			end if
		end if
	end if

	var bytes = xcheckedMultiply( xcheckedAdd( capacity, 1 ), charsize )
	if( dopreserve ) then
		'' realloc leaves the old buffer intact on failure. Retry with
		'' only the requested characters and the trailing zero.
		var resized = reallocate( buffer.data, cuint( bytes ) )
		if( resized = NULL ) then
			capacity = chars
			resized = xreallocate( buffer.data, xcheckedMultiply( xcheckedAdd( chars, 1 ), charsize ) )
		end if
		buffer.data = resized
	else
		if( buffer.data <> NULL ) then
			deallocate( buffer.data )
		end if
		buffer.data = allocate( cuint( bytes ) )
		if( buffer.data = NULL ) then
			capacity = chars
			buffer.data = xallocate( xcheckedMultiply( xcheckedAdd( chars, 1 ), charsize ) )
		end if
	end if
	buffer.size = capacity
	buffer.len = chars
end sub

'' end of support/strings/dstr.bas
