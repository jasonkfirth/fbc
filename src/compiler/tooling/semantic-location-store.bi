'' Project: FreeBASIC compiler - semantic source locations
'' File: tooling/semantic-location-store.bi
'' Purpose: Retain lexer locations in movable arrays without a path per entry.
'' Responsibilities: Define the stored fields and the lifetime of interned text.
'' Parsing and physical edit eligibility belong to the lexer and model.

#ifndef __FB_SEMANTIC_LOCATION_STORE_BI__
#define __FB_SEMANTIC_LOCATION_STORE_BI__

#include once "lexer/lex.bi"
#include once "support/containers/hash.bi"

'' A store belongs to one module-local array. All strings are immutable.
'' Discard the array before resetting its store, including on error paths.
type SEMANTIC_LOCATION_STORE
	names as TSTRSET
	last_file as const zstring ptr
end type

'' A LEX_LOCATION embeds an entire path buffer. Keep one copy of each
'' path per store, but preserve every occurrence's physical, remapped and
'' macro coordinates. A #line directive can change the spelling without
'' changing the source context. Neither one is a substitute for the other.
type SEMANTIC_STORED_LOCATION
	filename as const zstring ptr
	start_line as integer
	start_column as integer
	end_line as integer
	end_column as integer
	is_physical as integer
	macro_identity as longint
	macro_start_unit as longint
	macro_unit_valid as integer
	source_context as longint
	raw_start_line as integer
	raw_start_column as integer
	raw_end_line as integer
	raw_end_column as integer
	raw_valid as integer
end type

declare sub fbSemanticResetLocationStore( byref store as SEMANTIC_LOCATION_STORE )
declare function fbSemanticKeepText _
	( byref store as SEMANTIC_LOCATION_STORE, byref text as const string ) as const zstring ptr
declare function fbSemanticSaveLocation _
	( byref store as SEMANTIC_LOCATION_STORE, byref site as SEMANTIC_STORED_LOCATION, _
	  byref source as const LEX_LOCATION ) as integer
declare sub fbSemanticRestoreLocation _
	( byref dst as LEX_LOCATION, byref site as const SEMANTIC_STORED_LOCATION )

#endif

'' end of tooling/semantic-location-store.bi
