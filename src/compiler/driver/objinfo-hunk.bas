'' Project: FreeBASIC compiler object metadata
'' File: driver/objinfo-hunk.bas
'' Purpose: Locate .fbctinf in a relocatable Amiga Hunk object.
'' Responsibilities: Decode big-endian records and bound every count and offset.
'' This file intentionally does NOT contain: input ownership, executable loading, or linking.

#include once "driver/objinfo-hunk.bi"

'' Hunk tags and external entry kinds follow the NDK dos/doshunks.h contract.
'' Every scalar and length is big-endian, independently of the compiler host.
private enum HUNK_RECORD
	HUNK_UNIT = 999
	HUNK_NAME = 1000
	HUNK_CODE = 1001
	HUNK_DATA = 1002
	HUNK_BSS = 1003
	HUNK_RELOC32 = 1004
	HUNK_RELOC16 = 1005
	HUNK_RELOC8 = 1006
	HUNK_EXT = 1007
	HUNK_SYMBOL = 1008
	HUNK_DEBUG = 1009
	HUNK_END = 1010
	HUNK_DREL32 = 1015
	HUNK_DREL16 = 1016
	HUNK_DREL8 = 1017
	HUNK_RELOC32SHORT = 1020
	HUNK_RELRELOC32 = 1021
	HUNK_ABSRELOC16 = 1022
end enum

'' External descriptors carry a kind in the high byte and a name length
'' in longwords in the low three bytes. The two common forms include a
'' size before the usual reference count and offsets.
private enum HUNK_EXTERNAL
	EXT_SYMB = 0
	EXT_DEF = 1
	EXT_ABS = 2
	EXT_RES = 3
	EXT_REF32 = 129
	EXT_COMMON = 130
	EXT_RELCOMMON = 137
	EXT_ABSREF8 = 139
end enum

const HUNK_TAG_MASK = &h3ffffffful
const HUNK_NAME_MASK = &hfffffful
const HUNK_BYTE_BITS = 8
const HUNK_KIND_SHIFT = (sizeof(ulong) - 1) * HUNK_BYTE_BITS
const HUNK_METADATA = ".fbctinf"

private function hReadLong _
	( byval buffer as const ubyte ptr, byval byte_count as integer, _
	  byref position as integer, byref value as ulong ) as integer
	if( buffer = 0 ) then return FALSE
	if( (position < 0) orelse (position > byte_count) ) then return FALSE
	if( byte_count - position < sizeof(ulong) ) then return FALSE
	value = 0
	for index as integer = 0 to sizeof(ulong) - 1
		value = culng((value shl HUNK_BYTE_BITS) or buffer[position + index])
	next
	position += sizeof(ulong)
	return TRUE
end function

private function hSkipLongs _
	( byval byte_count as integer, byref position as integer, byval count as ulong ) as integer
	if( (position < 0) orelse (position > byte_count) ) then return FALSE
	if( culngint(count) > culngint((byte_count - position) \ sizeof(ulong)) ) then return FALSE
	position += cint(count) * sizeof(ulong)
	return TRUE
end function

private function hSkipSymbols _
	( byval buffer as const ubyte ptr, byval byte_count as integer, _
	  byref position as integer, byval external_entries as integer ) as integer
	dim as ulong descriptor, entry_kind, count, unused
	do
		if( hReadLong(buffer, byte_count, position, descriptor) = FALSE ) then return FALSE
		if( descriptor = 0 ) then return TRUE
		entry_kind = culng(descriptor shr HUNK_KIND_SHIFT)
		if( external_entries = FALSE ) then
			if( entry_kind <> EXT_SYMB ) then return FALSE
		end if
		if( hSkipLongs(byte_count, position, culng(descriptor and HUNK_NAME_MASK)) = FALSE ) then return FALSE
		select case entry_kind
		case EXT_SYMB to EXT_RES
			if( hSkipLongs(byte_count, position, 1) = FALSE ) then return FALSE
		case EXT_REF32 to EXT_ABSREF8
			if( (entry_kind = EXT_COMMON) orelse (entry_kind = EXT_RELCOMMON) ) then
				if( hReadLong(buffer, byte_count, position, unused) = FALSE ) then return FALSE
			end if
			if( hReadLong(buffer, byte_count, position, count) = FALSE ) then return FALSE
			if( hSkipLongs(byte_count, position, count) = FALSE ) then return FALSE
		case else
			return FALSE
		end select
	loop
end function

private function hSkipShortRelocations _
	( byval buffer as const ubyte ptr, byval byte_count as integer, _
	  byref position as integer ) as integer
	if( buffer = 0 ) then return FALSE
	if( (position < 0) orelse (position > byte_count) ) then return FALSE
	dim as integer count
	do
		if( byte_count - position < sizeof(ushort) ) then return FALSE
		count = (cint(buffer[position]) shl HUNK_BYTE_BITS) or buffer[position + 1]
		position += sizeof(ushort)
		if( count = 0 ) then exit do
		'' One target hunk plus COUNT word-sized relocation offsets.
		if( count + 1 > (byte_count - position) \ sizeof(ushort) ) then return FALSE
		position += (count + 1) * sizeof(ushort)
	loop
	if( (position mod sizeof(ulong)) <> 0 ) then
		if( byte_count - position < sizeof(ushort) ) then return FALSE
		position += sizeof(ushort)
	end if
	return TRUE
end function

function objinfoLoadHunk _
	( byval buffer as const ubyte ptr, byval byte_count as integer, _
	  byref section_data as const ubyte ptr, byref section_size as integer ) as integer
	section_data = 0
	section_size = 0
	if( (buffer = 0) orelse (byte_count < 2 * sizeof(ulong)) ) then return FALSE
	dim as integer position = 0
	dim as ulong tag, count, unused
	if( hReadLong(buffer, byte_count, position, tag) = FALSE ) then return FALSE
	if( tag <> HUNK_UNIT ) then return FALSE '' reject load modules and raw data
	if( hReadLong(buffer, byte_count, position, count) = FALSE ) then return FALSE
	if( hSkipLongs(byte_count, position, count) = FALSE ) then return FALSE
	dim as integer metadata_name = FALSE
	dim as integer metadata_start = -1, metadata_bytes = 0
	do while( position < byte_count )
		if( hReadLong(buffer, byte_count, position, tag) = FALSE ) then return FALSE
		'' Chip/fast placement flags do not change the record payload.
		tag = culng(tag and HUNK_TAG_MASK)
		select case tag
		case HUNK_NAME '' padded to a whole number of longwords
			if( metadata_start >= 0 ) then return FALSE
			if( hReadLong(buffer, byte_count, position, count) = FALSE ) then return FALSE
			dim as integer name_start = position
			if( hSkipLongs(byte_count, position, count) = FALSE ) then return FALSE
			metadata_name = FALSE
			if( position - name_start >= len(HUNK_METADATA) ) then
				metadata_name = TRUE
				for index as integer = 0 to position - name_start - 1
					dim as integer wanted = 0
					if( index < len(HUNK_METADATA) ) then wanted = asc(HUNK_METADATA, index + 1)
					if( buffer[name_start + index] <> wanted ) then
						metadata_name = FALSE
						exit for
					end if
				next
			end if
		case HUNK_CODE, HUNK_DATA
			if( metadata_start >= 0 ) then return FALSE
			if( hReadLong(buffer, byte_count, position, count) = FALSE ) then return FALSE
			dim as integer data_start = position
			if( hSkipLongs(byte_count, position, count) = FALSE ) then return FALSE
			if( metadata_name andalso (tag = HUNK_DATA) andalso (count > 0) ) then
				metadata_start = data_start
				metadata_bytes = position - data_start
			end if
			metadata_name = FALSE
		case HUNK_BSS '' reserves memory but has no bytes in the object
			if( metadata_start >= 0 ) then return FALSE
			if( hReadLong(buffer, byte_count, position, count) = FALSE ) then return FALSE
			metadata_name = FALSE
		case HUNK_RELOC32 to HUNK_RELOC8, HUNK_DREL32 to HUNK_DREL8, _
		     HUNK_RELRELOC32, HUNK_ABSRELOC16
			'' Relocations are count/target/offset groups, terminated by zero.
			do
				if( hReadLong(buffer, byte_count, position, count) = FALSE ) then return FALSE
				if( count = 0 ) then exit do
				if( hReadLong(buffer, byte_count, position, unused) = FALSE ) then return FALSE
				if( hSkipLongs(byte_count, position, count) = FALSE ) then return FALSE
			loop
		case HUNK_EXT, HUNK_SYMBOL
			if( hSkipSymbols(buffer, byte_count, position, tag = HUNK_EXT) = FALSE ) then return FALSE
		case HUNK_DEBUG '' carries a longword count and opaque payload
			if( hReadLong(buffer, byte_count, position, count) = FALSE ) then return FALSE
			if( hSkipLongs(byte_count, position, count) = FALSE ) then return FALSE
		case HUNK_END '' closes the current section
			if( metadata_start >= 0 ) then
				section_data = buffer + metadata_start
				section_size = metadata_bytes
				return TRUE
			end if
			metadata_name = FALSE
		case HUNK_RELOC32SHORT '' uses 16-bit groups and longword padding
			if( hSkipShortRelocations(buffer, byte_count, position) = FALSE ) then return FALSE
		case else
			'' Unsupported records cannot be searched as arbitrary byte strings.
			return FALSE
		end select
	loop
	return FALSE
end function

'' end of driver/objinfo-hunk.bas
