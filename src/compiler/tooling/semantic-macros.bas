'' Project: FreeBASIC compiler - semantic macro provenance
'' File: tooling/semantic-macros.bas
'' Ownership: The module owns definition and invocation tables until semantic reset.
'' Purpose: Preserve the compiler's selected definitions and actual expansions.
'' Responsibilities: Serialize identities, arguments, pieces, results, and origins.
'' This file intentionally does NOT contain: name lookup or callback execution.

#include once "tooling/semantic-extra-facts.bi"
#include once "tooling/semantic-private.bi"
#include once "tooling/semantic-source.bi"
#include once "tooling/semantic-preprocessor.bi"
#include once "tooling/semantic-macros.bi"
#include once "tooling/semantic-coordinates.bi"
#include once "tooling/semantic-location-store.bi"
#include once "preprocessor/pp.bi"
#include once "crt/string.bi"

'' -------------------------------------------------------------------------
'' Module-local definition snapshots and active loaders
'' -------------------------------------------------------------------------

dim shared as longint semantic_math_constant_count

type SEMANTIC_MACRO_SLOT
	allocation as ulongint
	definition as longint
end type

'' Each bounded ledger doubles from a small first page. Definition lookup
'' uses a power-of-two table and grows before the load exceeds one half.
const SEMANTIC_MACRO_MAX_DEFINITIONS = 1048576
const SEMANTIC_MACRO_GROWTH = 2
'' Replacement offsets use the signed 32-bit range on every host.
const SEMANTIC_MACRO_MAX_OFFSET = &h7FFFFFFF
const SEMANTIC_MACRO_INITIAL_CAPACITY = 128
const SEMANTIC_MACRO_INITIAL_NUMBERS = 64
const SEMANTIC_MACRO_INITIAL_COORDINATES = 256
const SEMANTIC_MACRO_ORIGIN_DEPTH = 64
dim shared as SEMANTIC_MACRO_SLOT ptr semantic_macro_slots
dim shared as integer semantic_macro_capacity, semantic_macro_count
dim shared as longint semantic_macro_loader
dim shared as string semantic_macro_phase

type SEMANTIC_MACRO_TOKEN
	previous as integer
	counter as longint
	expansion as longint
end type
dim shared as SEMANTIC_MACRO_TOKEN ptr semantic_macro_tokens
dim shared as integer semantic_macro_token_count, semantic_macro_token_capacity

'' Replacement tokens do not form a physical source range. Retain the actual
'' invocation names so typed observations can use a valid logical anchor.
'' IDs are appended in increasing order; lookup does not scan every expansion.
type SEMANTIC_MACRO_INVOCATION
	identity as longint
	parent as longint
	source as SEMANTIC_STORED_LOCATION
	units as integer
	resume_length as integer
	has_output as integer
	numeric_head as integer
end type
dim shared as SEMANTIC_LOCATION_STORE invocation_names
dim shared as SEMANTIC_MACRO_INVOCATION ptr semantic_macro_invocations
dim shared as integer semantic_macro_invocation_count, semantic_macro_invocation_capacity
'' A hostile expansion must not multiply nested lookup work without a bound.
const SEMANTIC_MACRO_LOCATION_WORK_LIMIT = 8388608
dim shared as longint semantic_macro_location_work

'' Invocation indices remain stable while this module's append-only array grows.
'' Repeated token-origin queries usually revisit a small set of active loaders.
'' A fixed, power-of-two cache avoids repeating their binary searches. Validate
'' the stored identity on every hit and still charge the lookup work budget.
const SEMANTIC_MACRO_LOOKUP_CACHE_SIZE = 256
dim shared as longint semantic_macro_lookup_ids(0 to SEMANTIC_MACRO_LOOKUP_CACHE_SIZE - 1)
dim shared as integer semantic_macro_lookup_indices(0 to SEMANTIC_MACRO_LOOKUP_CACHE_SIZE - 1)

'' A canonical symbol can be revisited by several declaration parser routes.
'' The same expansion-to-symbol observation is one relationship, not one
'' relationship per visit. Keep a bounded set without changing symbol lookup.
type SEMANTIC_MACRO_SYMBOL_ORIGIN
	subject as longint
	expansion as longint
	next_origin as integer
end type
const SEMANTIC_MACRO_ORIGIN_BUCKETS = 4096
dim shared as integer macro_origin_buckets(0 to SEMANTIC_MACRO_ORIGIN_BUCKETS - 1)
dim shared as SEMANTIC_MACRO_SYMBOL_ORIGIN ptr macro_symbol_origins
dim shared as integer macro_symbol_origin_count, macro_symbol_origin_capacity

'' Numeric observations share module ownership with the expansion graph. An
'' integer handle survives token lookahead, argument-list reuse and reallocation;
'' no compiler symbol or lexer token owns an observation pointer. Each payload
'' is bounded by the existing 1024-character original-number contract. Links
'' contain replacement-buffer units, not physical byte or display coordinates.
type SEMANTIC_MACRO_NUMBER
	token_class as integer
	argument_source as integer
	coordinate_slot as integer
	text as zstring * (FB_MAXNUMSPELLING + 1)
	length as integer
	digits as integer
	dot as integer
	exponent as integer
	leading_zeros as integer
	source_context as longint
	start_line as integer
	start_column as integer
	end_line as integer
	end_column as integer
end type
type SEMANTIC_MACRO_NUMBER_LINK
	payload as integer
	offset as integer
	units as integer
	previous as integer
end type
const SEMANTIC_MACRO_NUMBER_LIMIT = 65536
const SEMANTIC_MACRO_NUMBER_LINK_LIMIT = 262144
const SEMANTIC_MACRO_NUMBER_WORK_LIMIT = 8388608
dim shared as SEMANTIC_MACRO_NUMBER ptr macro_numbers
dim shared as integer macro_number_count, macro_number_capacity
dim shared as SEMANTIC_MACRO_NUMBER_LINK ptr macro_number_links
dim shared as integer macro_number_link_count, macro_number_link_capacity
dim shared as longint macro_number_work
dim shared as string macro_number_coordinates()
dim shared as integer macro_number_coordinate_count

sub fbSemanticModelResetMacros( )
	semantic_math_constant_count = 0
	deallocate(macro_numbers)
	macro_numbers = NULL
	macro_number_count = 0
	erase macro_number_coordinates
	macro_number_coordinate_count = 0
	macro_number_capacity = 0
	deallocate(macro_number_links)
	macro_number_links = NULL
	macro_number_link_count = 0
	macro_number_link_capacity = 0
	macro_number_work = SEMANTIC_MACRO_NUMBER_WORK_LIMIT
	deallocate(macro_symbol_origins)
	macro_symbol_origins = NULL
	macro_symbol_origin_count = 0
	macro_symbol_origin_capacity = 0
	for bucket as integer = 0 to SEMANTIC_MACRO_ORIGIN_BUCKETS - 1
		macro_origin_buckets(bucket) = 0
	next
	deallocate(semantic_macro_slots)
	semantic_macro_slots = NULL
	semantic_macro_capacity = 0
	semantic_macro_count = 0
	semantic_macro_loader = 0
	semantic_macro_phase = ""
	deallocate(semantic_macro_tokens)
	semantic_macro_tokens = NULL
	semantic_macro_token_count = 0
	semantic_macro_token_capacity = 0
	deallocate(semantic_macro_invocations)
	semantic_macro_invocations = NULL
	fbSemanticResetLocationStore(invocation_names)
	semantic_macro_invocation_count = 0
	semantic_macro_invocation_capacity = 0
	semantic_macro_location_work = SEMANTIC_MACRO_LOCATION_WORK_LIMIT
	erase semantic_macro_lookup_ids
	erase semantic_macro_lookup_indices
	for depth as integer = 0 to FB_MAXINCRECLEVEL
		lex.ctxTB(depth).semantic_last_macro_token = -1
	next
end sub

private function hHash( byval allocation as ulongint ) as uinteger
	allocation xor= allocation shr 32
	allocation xor= allocation shr 16
	return cuint(allocation)
end function

private function hGrowDefinitions( ) as integer
	if( (semantic_macro_capacity <> 0) and (semantic_macro_count < semantic_macro_capacity \ 2) ) then return TRUE
	if( semantic_macro_count >= SEMANTIC_MACRO_MAX_DEFINITIONS ) then
		fbSemanticModelFailAt("macro definition limit exceeded")
		return FALSE
	end if
	dim as integer capacity = iif(semantic_macro_capacity = 0, SEMANTIC_MACRO_INITIAL_CAPACITY, semantic_macro_capacity * SEMANTIC_MACRO_GROWTH)
	dim as SEMANTIC_MACRO_SLOT ptr storage = callocate(cuint(capacity), sizeof(SEMANTIC_MACRO_SLOT))
	if( storage = NULL ) then
		fbSemanticModelFailAt("macro definition table allocation")
		return FALSE
	end if
	for index as integer = 0 to semantic_macro_capacity - 1
		if( semantic_macro_slots[index].allocation = 0 ) then continue for
		dim as uinteger slot = hHash(semantic_macro_slots[index].allocation) and cuint(capacity - 1)
		while( storage[slot].allocation <> 0 )
			slot = (slot + 1) and cuint(capacity - 1)
		wend
		storage[slot] = semantic_macro_slots[index]
	next
	deallocate(semantic_macro_slots)
	semantic_macro_slots = storage
	semantic_macro_capacity = capacity
	return TRUE
end function

private function hWideText( byval value as const wstring ptr, byval units as integer = -1 ) as string
	if( value = NULL ) then return ""
	if( units < 0 ) then units = len(*value)
	return fbSemanticModelWideText(value, units)
end function

private function hLocation( byref source as LEX_LOCATION ) as string
	return fbSemanticModelNumber(fbSemanticModelLocationIsPhysical(source)) + TABCHAR + _
		fbSemanticModelEscape(source.source_file) + TABCHAR + fbSemanticModelNumber(source.start_line) + TABCHAR + _
		fbSemanticModelNumber(source.start_column) + TABCHAR + fbSemanticModelNumber(source.end_line) + TABCHAR + _
		fbSemanticModelNumber(source.end_column)
end function

#include once "tooling/semantic-macro-replacement-impl.bi"

private function hDefinition( byval sym as FBSYMBOL ptr ) as longint
	if( sym = NULL ) then return 0
	if( symbIsDefine(sym) = FALSE ) then return 0
	fbSemanticModelInitializeSymbol(sym)
	if( hGrowDefinitions( ) = FALSE ) then return 0
	dim as ulongint allocation = sym->semantic_model_identity
	if( allocation = 0 ) then return 0
	dim as uinteger slot = hHash(allocation) and cuint(semantic_macro_capacity - 1)
	while( semantic_macro_slots[slot].allocation <> 0 )
		if( semantic_macro_slots[slot].allocation = allocation ) then return semantic_macro_slots[slot].definition
		slot = (slot + 1) and cuint(semantic_macro_capacity - 1)
	wend
	dim as longint symbolid = fbSemanticModelSymbolId(sym)
	dim as longint contextid = fbSemanticModelCurrentContext( )
	dim as longint identity = fbSemanticModelNextDetailIdentity( )
	dim as integer token_macro = (sym->typ and FB_DATATYPE_INVALID) <> 0
	dim as integer callback = sym->def.dprocz <> NULL
	if( token_macro ) then callback or= (sym->def.mprocw <> NULL)
	dim as string kind = iif(token_macro, "tokens", "text")
	if( callback ) then kind = iif(token_macro, "macro-callback", "define-callback")
	fbSemanticModelAppendProvenance("MD" + TABCHAR + fbSemanticModelNumber(identity) + TABCHAR + _
		fbSemanticModelNumber(symbolid) + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + _
		TABCHAR + fbSemanticModelNumber(contextid) + TABCHAR + fbSemanticModelEscape(*sym->id.name) + TABCHAR + kind + _
		TABCHAR + fbSemanticModelNumber(sym->def.params) + TABCHAR + fbSemanticModelNumber(sym->def.flags) + _
		TABCHAR + fbSemanticModelNumber(abs(sym->def.isargless <> FALSE)))
	semantic_macro_slots[slot].allocation = allocation
	semantic_macro_slots[slot].definition = identity
	semantic_macro_count += 1
	hMacroReplacementInputs(*sym, identity, symbolid)
	dim as string prefix = "MT" + TABCHAR + fbSemanticModelNumber(identity) + TABCHAR
	dim as FB_DEFPARAM ptr param = sym->def.paramhead
	while( param <> NULL )
		fbSemanticModelAppendProvenance(prefix + fbSemanticModelNumber(param->num) + TABCHAR + _
			"parameter" + TABCHAR + fbSemanticModelEscape(*param->name) + TABCHAR + "0")
		param = param->next
	wend
	if( callback ) then return identity
	if( token_macro = FALSE ) then
		dim as string value
		dim as string text_kind = "text"
		if( sym->typ = FB_DATATYPE_WCHAR ) then
			value = hWideText(sym->def.textw)
			text_kind = "wide-text"
		elseif( sym->def.text <> NULL ) then
			value = *sym->def.text
		end if
		fbSemanticModelAppendProvenance(prefix + "0" + TABCHAR + text_kind + TABCHAR + fbSemanticModelEscape(value) + TABCHAR + "0")
		return identity
	end if
	dim as integer ordinal = 0
	dim as FB_DEFTOK ptr token = sym->def.tokhead
	while( token <> NULL )
		dim as string value, text_kind
		select case token->type
		case FB_DEFTOK_TYPE_PARAM
			text_kind = "parameter-reference"
			value = fbSemanticModelNumber(token->paramnum)
		case FB_DEFTOK_TYPE_PARAMSTR
			text_kind = "stringify-reference"
			value = fbSemanticModelNumber(token->paramnum)
		case FB_DEFTOK_TYPE_TEX
			text_kind = "text"
			if( token->text <> NULL ) then value = *token->text
		case FB_DEFTOK_TYPE_TEXW
			text_kind = "wide-text"
			value = hWideText(token->textw)
		end select
		fbSemanticModelAppendProvenance(prefix + fbSemanticModelNumber(ordinal) + TABCHAR + text_kind + TABCHAR + _
			fbSemanticModelEscape(value) + TABCHAR + fbSemanticModelNumber(abs(token->semantic_paste_before <> FALSE)))
		ordinal += 1
		token = token->next
	wend
	return identity
end function

'' -------------------------------------------------------------------------
'' Expansion and producer observations
'' -------------------------------------------------------------------------

private function hInvocationIndex( byval identity as longint ) as integer
	if( identity <= 0 ) then return -1
	semantic_macro_location_work -= 1
	if( semantic_macro_location_work < 0 ) then
		fbSemanticModelFailAt("macro invocation lookup work limit exceeded")
		return -1
	end if
	dim as integer cache_slot = cint(identity and (SEMANTIC_MACRO_LOOKUP_CACHE_SIZE - 1))
	if( semantic_macro_lookup_ids(cache_slot) = identity ) then
		dim as integer cached_index = semantic_macro_lookup_indices(cache_slot)
		if( cached_index >= 0 andalso cached_index < semantic_macro_invocation_count ) then
			if( semantic_macro_invocations[cached_index].identity = identity ) then return cached_index
		end if
	end if
	dim as integer first = 0
	dim as integer last = semantic_macro_invocation_count - 1
	while( first <= last )
		semantic_macro_location_work -= 1
		if( semantic_macro_location_work < 0 ) then
			fbSemanticModelFailAt("macro invocation lookup work limit exceeded")
			return -1
		end if
		dim as integer middle = first + (last - first) \ 2
		if( semantic_macro_invocations[middle].identity = identity ) then
			semantic_macro_lookup_ids(cache_slot) = identity
			semantic_macro_lookup_indices(cache_slot) = middle
			return middle
		end if
		if( semantic_macro_invocations[middle].identity < identity ) then
			first = middle + 1
		else
			last = middle - 1
		end if
	wend
	return -1
end function

'' -------------------------------------------------------------------------
'' Original numeric payload transport
'' -------------------------------------------------------------------------

private function hStoreLiteralCoordinates(byref source as LEX_LOCATION) as integer
	if( fbSemanticExtraFactsEnabled(FB_SEMEXTRA_LITERAL_GROUPS) = FALSE ) then return 0
	'' Include handles can close before an expansion uses their definitions.
	'' Materialize coordinates from the compiler's opened revision now; a later
	'' pathname reopen could describe a different file and is not a substitute.
	dim as string coordinates = fbSemanticModelCoordinateFact(source, source)
	if( len(coordinates) = 0 ) then return 0
	if( macro_number_coordinate_count >= SEMANTIC_MACRO_NUMBER_LIMIT ) then
		fbSemanticModelFailAt("literal coordinate observation limit exceeded"): return 0
	end if
	if( macro_number_coordinate_count > ubound(macro_number_coordinates) ) then
		dim as integer capacity = (ubound(macro_number_coordinates) + 1) * SEMANTIC_MACRO_GROWTH
		if( capacity < SEMANTIC_MACRO_INITIAL_COORDINATES ) then capacity = SEMANTIC_MACRO_INITIAL_COORDINATES
		if( capacity > SEMANTIC_MACRO_NUMBER_LIMIT ) then capacity = SEMANTIC_MACRO_NUMBER_LIMIT
		redim preserve macro_number_coordinates(0 to capacity - 1)
	end if
	macro_number_coordinates(macro_number_coordinate_count) = coordinates
	macro_number_coordinate_count += 1
	return macro_number_coordinate_count
end function

private function hNumberStore(byref item as SEMANTIC_MACRO_NUMBER) as integer
	if( macro_number_count >= SEMANTIC_MACRO_NUMBER_LIMIT ) then
		fbSemanticModelFailAt("macro numeric payload limit exceeded"): return 0
	end if
	if( macro_number_count = macro_number_capacity ) then
		dim as integer capacity = iif(macro_number_capacity = 0, SEMANTIC_MACRO_INITIAL_NUMBERS, macro_number_capacity * SEMANTIC_MACRO_GROWTH)
		dim as SEMANTIC_MACRO_NUMBER ptr storage = reallocate(macro_numbers, cuint(capacity) * sizeof(SEMANTIC_MACRO_NUMBER))
		if( storage = NULL ) then
			fbSemanticModelFailAt("macro numeric payload allocation failed"): return 0
		end if
		macro_numbers = storage: macro_number_capacity = capacity
	end if
	macro_numbers[macro_number_count] = item
	macro_number_count += 1
	return macro_number_count
end function

private function hNumberLinkCore(byref head as integer, byval payload as integer, _
	byval offset as integer, byval units as integer) as integer
	if( macro_number_link_count >= SEMANTIC_MACRO_NUMBER_LINK_LIMIT ) then
		fbSemanticModelFailAt("macro numeric link limit exceeded"): return FALSE
	end if
	if( macro_number_link_count = macro_number_link_capacity ) then
		dim as integer capacity = iif(macro_number_link_capacity = 0, SEMANTIC_MACRO_INITIAL_CAPACITY, macro_number_link_capacity * SEMANTIC_MACRO_GROWTH)
		dim as SEMANTIC_MACRO_NUMBER_LINK ptr storage = reallocate(macro_number_links, cuint(capacity) * sizeof(SEMANTIC_MACRO_NUMBER_LINK))
		if( storage = NULL ) then
			fbSemanticModelFailAt("macro numeric link allocation failed"): return FALSE
		end if
		macro_number_links = storage: macro_number_link_capacity = capacity
	end if
	with macro_number_links[macro_number_link_count]
		.payload = payload: .offset = offset: .units = units: .previous = head
	end with
	macro_number_link_count += 1
	head = macro_number_link_count
	return TRUE
end function

private function hNumberLink(byref head as integer, byval payload as integer, _
	byval offset as integer, byval units as integer) as integer
	if( (payload <= 0) orelse (payload > macro_number_count) orelse (offset < 0) orelse (units <= 0) ) then
		fbSemanticModelFailAt("invalid macro numeric link"): return FALSE
	end if
	if( head > 0 ) then
		if( head > macro_number_link_count ) then
			fbSemanticModelFailAt("invalid macro numeric preceding link"): return FALSE
		end if
		dim as SEMANTIC_MACRO_NUMBER_LINK preceding = macro_number_links[head - 1]
		if( (preceding.payload <= 0) or (preceding.payload > macro_number_count) or (preceding.previous >= head) ) then
			fbSemanticModelFailAt("invalid macro numeric preceding payload"): return FALSE
		end if
		dim as SEMANTIC_MACRO_NUMBER first = macro_numbers[preceding.payload - 1]
		dim as SEMANTIC_MACRO_NUMBER second = macro_numbers[payload - 1]
		'' Join PP's split leading-dot literal only when the original physical
		'' tokens were adjacent too. Replacement adjacency alone would bless a
		'' paste across parameters or an explicitly written ## operation.
		if( (first.text = ".") and (first.length = 1) and (second.length >= 0) and (second.dot = FALSE) and _
			(clngint(preceding.offset) + preceding.units = offset) and _
			(first.source_context > 0) and (first.source_context = second.source_context) and _
			(first.end_line = second.start_line) and (first.end_column = second.start_column) ) then
			dim as SEMANTIC_MACRO_NUMBER joined
			joined.token_class = FB_TKCLASS_NUMLITERAL
			joined.argument_source = first.argument_source and second.argument_source
			dim as string remainder = second.text
			dim as integer synthetic_zero = 0
			if( (second.leading_zeros > 0) and second.exponent and (left(remainder, 1) = "0") ) then
				synthetic_zero = 1: remainder = mid(remainder, 2)
			end if
			dim as longint total_units = 1 + clngint(second.length) + second.leading_zeros - synthetic_zero
			if( (total_units > FB_MAXNUMUNITS) or _
				(clngint(units) + preceding.units > SEMANTIC_MACRO_MAX_OFFSET) ) then
				fbSemanticModelFailAt("joined macro numeric payload limit exceeded"): return FALSE
			end if
			'' Reserve one character for the dot. The reported length includes
			'' the unstored suffix as it would for a single lexer token.
			const MAX_FRACTION = FB_MAXNUMSPELLING - 1
			dim as integer zeros = second.leading_zeros
			if( zeros > MAX_FRACTION ) then zeros = MAX_FRACTION
			joined.text = "." + string(zeros, "0") + left(remainder, MAX_FRACTION - zeros)
			joined.length = cint(total_units)
			joined.digits = second.digits: joined.dot = TRUE: joined.exponent = second.exponent
			joined.source_context = first.source_context
			joined.start_line = first.start_line: joined.start_column = first.start_column
			joined.end_line = second.end_line: joined.end_column = second.end_column
			dim as LEX_LOCATION physical_source
			physical_source.source_context = joined.source_context: physical_source.raw_valid = TRUE
			physical_source.raw_start_line = joined.start_line: physical_source.raw_start_column = joined.start_column
			physical_source.raw_end_line = joined.end_line: physical_source.raw_end_column = joined.end_column
			joined.coordinate_slot = hStoreLiteralCoordinates(physical_source)
			dim as integer joined_payload = hNumberStore(joined)
			if( joined_payload = 0 ) then return FALSE
			'' Keep both fragments as well as their joined view. The NOSUFFIX
			'' argument scanner will split the leading dot again in nested calls.
			if( hNumberLinkCore(head, payload, offset, units) = FALSE ) then return FALSE
			payload = joined_payload
			offset = preceding.offset: units += preceding.units
		end if
	end if
	return hNumberLinkCore(head, payload, offset, units)
end function

private sub hCaptureLiteralToken( byref head as integer, byval token as FBTOKEN ptr, byval offset as integer, byval argument_source as integer )
	if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( token = NULL ) then exit sub
	if( lex.ctx->semantic_probe ) then exit sub
	dim as integer dot_fragment = (token->id = CHAR_DOT) and (token->text = ".")
	dim as integer source_only = (token->class = FB_TKCLASS_STRLITERAL) or _
		((token->class = FB_TKCLASS_NUMLITERAL) and (left(token->text, 1) = "&"))
	if( (token->class <> FB_TKCLASS_NUMLITERAL) andalso (source_only = FALSE) andalso (dot_fragment = FALSE) ) then exit sub
	if( source_only and (fbSemanticExtraFactsEnabled(FB_SEMEXTRA_LITERAL_GROUPS) = FALSE) ) then exit sub
	'' Nondecimal tokens do not establish a decimal floating spelling. A newly
	'' generated token must not acquire source provenance merely by re-lexing.
	if( (source_only = FALSE) andalso (dot_fragment = FALSE) andalso (token->numeric_original_length < 0) ) then exit sub
	if( dot_fragment and (token->source.macro_identity <> 0) ) then
		token->numeric_payload = 0: token->numeric_macro_units = 1
		fbSemanticModelMacroNumericRestore(*token)
	end if
	if( (token->source.macro_identity <> 0) and (token->numeric_payload = 0) ) then exit sub
	dim as integer payload = 0
	if( (dot_fragment = FALSE) or (token->source.macro_identity <> 0) ) then payload = token->numeric_payload
	if( payload = 0 ) then
		dim as SEMANTIC_MACRO_NUMBER item
		item.token_class = token->class
		item.argument_source = argument_source
		if( source_only ) then
			item.length = -1
		elseif( dot_fragment ) then
			item.text = ".": item.length = 1: item.dot = TRUE
		else
			item.text = token->numeric_original: item.length = token->numeric_original_length
			item.digits = token->numeric_original_digits: item.dot = token->numeric_original_dot
			item.exponent = token->numeric_original_exponent: item.leading_zeros = token->numeric_original_leading_zeros
		end if
		if( token->source.raw_valid ) then
			item.source_context = token->source.source_context
			item.start_line = token->source.raw_start_line: item.start_column = token->source.raw_start_column
			item.end_line = token->source.raw_end_line: item.end_column = token->source.raw_end_column
			item.coordinate_slot = hStoreLiteralCoordinates(token->source)
		end if
		payload = hNumberStore(item)
		if( payload = 0 ) then exit sub
	end if
	'' The retained replacement spelling includes quotes and a possible !/$
	'' prefix. FBTOKEN.len counts the string reader's output, excluding that
	'' prefix, so it cannot describe the units copied by the preprocessor.
	dim as integer units = len(token->text)
	if( (token->class = FB_TKCLASS_STRLITERAL) and (token->dtype = FB_DATATYPE_WCHAR) ) then units = len(token->textw)
	hNumberLink(head, payload, offset, units)
end sub

sub fbSemanticModelMacroNumericCapture( byref head as integer, byval token as FBTOKEN ptr, byval offset as integer )
	hCaptureLiteralToken(head, token, offset, FALSE)
end sub

sub fbSemanticModelMacroArgumentCapture( byref head as integer, byval token as FBTOKEN ptr, byval offset as integer )
	'' Only a newly observed raw argument acquires this role. Tokens already
	'' supplied by a named definition retain that definition's original role.
	hCaptureLiteralToken(head, token, offset, TRUE)
end sub

sub fbSemanticModelMacroNumericTrim( byval head as integer, byval units as integer )
	while( head > 0 )
		macro_number_work -= 1
		if( (head > macro_number_link_count) orelse (macro_number_work < 0) ) then
			fbSemanticModelFailAt("invalid macro numeric trim chain"): exit sub
		end if
		with macro_number_links[head - 1]
			.offset -= units
			if( (.offset < 0) or (.previous >= head) ) then
				fbSemanticModelFailAt("invalid trimmed macro numeric offset"): exit sub
			end if
			head = .previous
		end with
	wend
end sub

sub fbSemanticModelMacroNumericSegment _
	( byval identity as longint, byval head as integer, byval offset as integer, byval units as integer )
	if( (head = 0) orelse (identity = 0) orelse (fbSemanticModelFullEnabled( ) = FALSE) ) then exit sub
	dim as integer index = hInvocationIndex(identity)
	if( index < 0 ) then exit sub
	while( head > 0 )
		macro_number_work -= 1
		if( (head > macro_number_link_count) orelse (macro_number_work < 0) ) then
			fbSemanticModelFailAt("invalid macro numeric segment chain"): exit sub
		end if
		'' Copy before growing the link array: reallocation invalidates pointers.
		dim as SEMANTIC_MACRO_NUMBER_LINK item = macro_number_links[head - 1]
		if( (item.previous >= head) orelse (item.offset < 0) orelse (item.offset > units - item.units) orelse _
			(offset < 0) orelse (clngint(offset) + item.offset > SEMANTIC_MACRO_MAX_OFFSET) ) then
			fbSemanticModelFailAt("invalid macro numeric segment bounds"): exit sub
		end if
		if( hNumberLink(semantic_macro_invocations[index].numeric_head, item.payload, offset + item.offset, item.units) = FALSE ) then exit sub
		head = item.previous
	wend
end sub

sub fbSemanticModelMacroNumericRestore( byref token as FBTOKEN )
	if( (fbSemanticModelFullEnabled( ) = FALSE) orelse lex.ctx->semantic_probe ) then exit sub
	if( (token.source.macro_identity = 0) or (token.source.macro_unit_valid = FALSE) ) then exit sub
	dim as integer index = hInvocationIndex(token.source.macro_identity)
	if( index < 0 ) then exit sub
	dim as integer head = semantic_macro_invocations[index].numeric_head
	while( head > 0 )
		macro_number_work -= 1
		if( (head > macro_number_link_count) orelse (macro_number_work < 0) ) then
			fbSemanticModelFailAt("invalid macro numeric restore chain"): exit sub
		end if
		with macro_number_links[head - 1]
			if( .previous >= head ) then
				fbSemanticModelFailAt("cyclic macro numeric restore chain"): exit sub
			end if
			'' Exact core boundaries exclude token pastes and reconstructed pieces.
			'' The suffix remains a compiler type decision and is never restored.
			if( (.offset = token.source.macro_start_unit) and (.units = token.numeric_macro_units) ) then
				if( (.payload <= 0) or (.payload > macro_number_count) ) then
					fbSemanticModelFailAt("invalid macro numeric payload handle"): exit sub
				end if
				with macro_numbers[.payload - 1]
				if( .token_class <> token.class ) then exit sub
				'' A quoted/radix token supplies source coordinates only. It must
				'' never be promoted into a decimal floating spelling after a paste.
				if( .length < 0 ) then
					if( (token.class = FB_TKCLASS_NUMLITERAL) andalso (typeGetClass(token.dtype) = FB_DATACLASS_FPOINT) ) then exit sub
					token.numeric_payload = macro_number_links[head - 1].payload
					exit sub
				end if
			end with
			token.numeric_payload = .payload
				with macro_numbers[.payload - 1]
					token.numeric_original = .text
					token.numeric_original_length = .length
					token.numeric_original_digits = .digits
					token.numeric_original_dot = .dot
					token.numeric_original_exponent = .exponent
					token.numeric_original_leading_zeros = .leading_zeros
				end with
				exit sub
			end if
			head = .previous
		end with
	wend
end sub

sub fbSemanticModelLiteralTokenSource(byval expression as longint, byval token as FBTOKEN ptr)
	if( fbSemanticModelFullEnabled() = FALSE ) then exit sub
	if( token = NULL ) then exit sub
	if( lex.ctx->semantic_probe ) then exit sub
	'' Physical literal origins belong to the requested literal-groups contract.
	'' Other full-model consumers should not pay for per-token source receipts.
	if( fbSemanticExtraFactsEnabled(FB_SEMEXTRA_LITERAL_GROUPS) = FALSE ) then exit sub
	dim as LEX_LOCATION source = token->source
	dim as string kind = "source"
	dim as string coordinates
	if( source.macro_identity <> 0 ) then
		kind = "unavailable"
		if( (token->numeric_payload > 0) and (token->numeric_payload <= macro_number_count) ) then
			'' The transport ledger owns original coordinates, not the caller-name
			'' extent used for a generated expression's ordinary range. Preserve
			'' that distinction instead of inventing an argument token location.
			with macro_numbers[token->numeric_payload - 1]
				if( (.coordinate_slot > 0) and (.coordinate_slot <= macro_number_coordinate_count) ) then
					coordinates = macro_number_coordinates(.coordinate_slot - 1)
					kind = iif(.argument_source, "argument", "definition")
				end if
			end with
		end if
	elseif( (source.raw_valid = FALSE) or (source.source_context = 0) ) then
		kind = "unavailable"
	else
		coordinates = fbSemanticModelCoordinateFact(source, source)
		if( len(coordinates) = 0 ) then kind = "unavailable"
	end if
	fbSemanticModelAppendDetail("K" + TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(expression) + _
		TABCHAR + "literal-token-source-kind" + TABCHAR + kind)
	if( kind <> "unavailable" ) then fbSemanticModelAppendProvenance("LOC" + TABCHAR + "expression" + TABCHAR + _
		fbSemanticModelNumber(expression) + TABCHAR + "literal-token-source" + TABCHAR + coordinates)
end sub


private function hInvocationLocation( byval identity as longint, byref invocation as LEX_LOCATION ) as integer
	for depth as integer = 0 to SEMANTIC_MACRO_ORIGIN_DEPTH - 1
		dim as integer index = hInvocationIndex(identity)
		if( index < 0 ) then return FALSE
		dim as LEX_LOCATION site
		fbSemanticRestoreLocation(site, semantic_macro_invocations[index].source)
		if( fbSemanticModelLocationIsPhysical(site) ) then
			invocation = site
			'' This describes the expansion's origin, not the bytes of its result.
			invocation.is_physical = FALSE
			return TRUE
		end if
		identity = semantic_macro_invocations[index].parent
		'' #LINE remaps a written root invocation's logical location. Keep that
		'' observed anchor for typed facts even though it is not a physical edit
		'' range. Replacement-token coordinates still require the parent walk.
		if( identity = 0 ) then
			with site
				if( (len(.source_file) > 0) and (.start_line > 0) and (.start_column >= 0) and _
					(.end_line >= .start_line) and (.end_column >= 0) and _
					((.end_line > .start_line) or (.end_column > .start_column)) ) then
					invocation = site
					invocation.is_physical = FALSE
					return TRUE
				end if
			end with
		end if
		if( identity = 0 ) then return FALSE
	next
	return FALSE
end function

function fbSemanticModelMacroExpressionLocation _
	( byref first as LEX_LOCATION, byref last as LEX_LOCATION, byval first_counter as longint, _
	  byval last_counter as longint, byref invocation as LEX_LOCATION ) as integer
	if( fbSemanticModelEnabled( ) = FALSE ) then return FALSE
	dim as LEX_LOCATION first_site = first
	dim as LEX_LOCATION last_site = last
	dim as integer generated = FALSE
	if( first.macro_identity <> 0 ) then
		if( hInvocationLocation(first.macro_identity, first_site) = FALSE ) then return FALSE
		generated = TRUE
	end if
	if( last.macro_identity <> 0 ) then
		if( hInvocationLocation(last.macro_identity, last_site) = FALSE ) then return FALSE
		generated = TRUE
	end if
	if( generated = FALSE ) then
		dim as integer token = lex.ctx->semantic_last_macro_token
		if( (token >= 0) andalso (token < semantic_macro_token_count) ) then
			generated = (semantic_macro_tokens[token].counter > first_counter) and _
				(semantic_macro_tokens[token].counter <= last_counter)
		end if
	end if
	if( generated = FALSE ) then return FALSE
	'' A generated endpoint uses its written invocation's boundary. The other
	'' endpoint can be an ordinary operand beyond that invocation. Preserve
	'' both boundaries; an interior expansion must not replace the whole span.
	if( first_site.source_file <> last_site.source_file ) then return FALSE
	if( (first_site.start_line > last_site.end_line) or _
	    ((first_site.start_line = last_site.end_line) and (first_site.start_column >= last_site.end_column)) ) then return FALSE
	invocation = first_site
	invocation.end_line = last_site.end_line
	invocation.end_column = last_site.end_column
	invocation.raw_end_line = last_site.raw_end_line
	invocation.raw_end_column = last_site.raw_end_column
	invocation.raw_valid and= last_site.raw_valid and (first_site.source_context = last_site.source_context)
	invocation.is_physical = FALSE
	return TRUE
end function

function fbSemanticModelMacroBegin( byval sym as FBSYMBOL ptr, byref source as LEX_LOCATION ) as longint
	if( fbSemanticModelEnabled( ) = FALSE ) then return 0
	'' Compact models still need the invocation chain to give generated typed
	'' expressions a truthful source anchor. Keep that small internal map even
	'' when the serialized expansion graph is disabled.
	if( lex.ctx->semantic_probe ) then return 0
	dim as longint definition = 0
	if( fbSemanticModelMacroProvenanceEnabled( ) ) then definition = hDefinition(sym)
	dim as longint contextid = fbSemanticModelCurrentContext( )
	dim as longint identity = fbSemanticModelNextDetailIdentity( )
	dim as longint parent = source.macro_identity
	dim as string relation = iif(parent = 0, "root", "replacement")
	if( semantic_macro_loader <> 0 ) then
		parent = semantic_macro_loader
		relation = semantic_macro_phase
	end if
	if( fbSemanticModelEnabled( ) ) then
		if( semantic_macro_invocation_count >= SEMANTIC_MACRO_MAX_DEFINITIONS ) then
			fbSemanticModelFailAt("macro invocation limit exceeded")
			return 0
		end if
		if( semantic_macro_invocation_count = semantic_macro_invocation_capacity ) then
			dim as integer capacity = iif(semantic_macro_invocation_capacity = 0, SEMANTIC_MACRO_INITIAL_CAPACITY, semantic_macro_invocation_capacity * SEMANTIC_MACRO_GROWTH)
			dim as SEMANTIC_MACRO_INVOCATION ptr storage = reallocate(semantic_macro_invocations, cuint(capacity) * sizeof(SEMANTIC_MACRO_INVOCATION))
			if( storage = NULL ) then
				fbSemanticModelFailAt("macro invocation table allocation")
				return 0
			end if
			'' Names live outside the movable array. Publish each slot only
			'' after the complete location has been saved.
			semantic_macro_invocations = storage
			semantic_macro_invocation_capacity = capacity
		end if
		with semantic_macro_invocations[semantic_macro_invocation_count]
			.identity = identity
			.parent = parent
			if( fbSemanticSaveLocation(invocation_names, .source, source) = FALSE ) then return 0
			.units = 0
			.resume_length = 0
			.has_output = FALSE
			.numeric_head = 0
		end with
		semantic_macro_invocation_count += 1
	end if
	if( fbSemanticModelMacroProvenanceEnabled( ) ) then
		dim as string phase = "normal"
		if( pp.skipping ) then phase = "inactive"
		if( lex.ctx->kind = LEX_TKCTX_CONTEXT_EVAL ) then phase = "evaluation"
		fbSemanticModelAppendProvenance("MI" + TABCHAR + fbSemanticModelNumber(identity) + TABCHAR + _
			fbSemanticModelNumber(parent) + TABCHAR + fbSemanticModelNumber(definition) + TABCHAR + _
			fbSemanticModelNumber(fbSemanticModelCurrentSource( )) + TABCHAR + fbSemanticModelNumber(contextid) + _
			TABCHAR + fbSemanticModelNumber(fbSemanticModelPPCurrentBranch( )) + TABCHAR + phase + TABCHAR + relation + TABCHAR + hLocation(source))
		fbSemanticModelExportCoordinates("macro-attempt", identity, "name", source, source)
	end if
	return identity
end function

sub fbSemanticModelMacroEnter( byval identity as longint, byref previous as longint )
	previous = semantic_macro_loader
	if( identity = 0 ) then exit sub
	semantic_macro_loader = identity
	semantic_macro_phase = "argument"
end sub

sub fbSemanticModelMacroLeave( byval previous as longint, byref phase as const string )
	semantic_macro_loader = previous
	semantic_macro_phase = phase
end sub

function fbSemanticModelMacroCurrentPhase( ) as string
	return semantic_macro_phase
end function

function fbSemanticModelMacroLoader( ) as longint
	return semantic_macro_loader
end function

sub fbSemanticModelMacroPhase( byref phase as const string )
	semantic_macro_phase = phase
end sub

function fbSemanticModelMacroTokenOrigin( ) as longint
	if( lex.ctx->semantic_macro_depth > 0 ) then return lex.ctx->semantic_macro_ids(lex.ctx->semantic_macro_depth - 1)
	return lex.ctx->semantic_eval_origin
end function

'' Scanner columns describe the physical file, not the replacement buffer.
'' deflen includes the resumed parent tail. Subtract that tail before finding
'' the token's actual offset; look-ahead tokens keep their own saved offset.
sub fbSemanticModelMacroTokenStart( byref source as LEX_LOCATION )
	source.macro_start_unit = 0
	source.macro_unit_valid = FALSE
	if( (fbSemanticModelFullEnabled( ) = FALSE) or (source.macro_identity = 0) ) then exit sub
	dim as integer index = hInvocationIndex(source.macro_identity)
	if( index < 0 ) then exit sub
	with semantic_macro_invocations[index]
		if( .has_output = FALSE ) then exit sub
		dim as longint remaining = lexGetMacroRemainingUnits( ) - .resume_length
		if( (remaining <= 0) or (remaining > .units) ) then exit sub
		source.macro_start_unit = .units - remaining
		source.macro_unit_valid = TRUE
	end with
end sub

'' Only the first token is exported here. Linking every consumed argument
'' token to a CALL would incorrectly label a call written in the macro body
'' as an argument-supplied call. Nested replacement starts retain their
'' saved parent offsets without replaying macro expansion.
sub fbSemanticModelMacroExpressionInput( byval expression as longint, byref source as LEX_LOCATION )
	if( (fbSemanticModelFullEnabled( ) = FALSE) or (fbSemanticModelMacroProvenanceEnabled( ) = FALSE) ) then exit sub
	dim as LEX_LOCATION origin = source
	for depth as integer = 0 to SEMANTIC_MACRO_ORIGIN_DEPTH - 1
		if( (origin.macro_identity = 0) or (origin.macro_unit_valid = FALSE) ) then exit sub
		fbSemanticModelAppendDetail("K" + TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(expression) + _
			TABCHAR + "macro-input-unit:" + fbSemanticModelNumber(origin.macro_identity) + TABCHAR + fbSemanticModelNumber(origin.macro_start_unit))
		dim as integer index = hInvocationIndex(origin.macro_identity)
		if( index < 0 ) then exit sub
		fbSemanticRestoreLocation(origin, semantic_macro_invocations[index].source)
	next
	fbSemanticModelFailAt("macro expression input depth exceeded")
end sub

sub fbSemanticModelMacroPushOrigin( byval identity as longint, byval resume_length as integer, byval units as integer )
	if( (identity = 0) orelse (units = 0) ) then exit sub
	if( fbSemanticModelFullEnabled( ) ) then
		dim as integer index = hInvocationIndex(identity)
		if( index >= 0 ) then
			with semantic_macro_invocations[index]
				.units = units
				.resume_length = resume_length
				.has_output = TRUE
			end with
		end if
	end if
	if( lex.ctx->semantic_macro_depth >= LEX_MAXMACROSTACK ) then
		fbSemanticModelFailAt("macro origin stack limit exceeded")
		exit sub
	end if
	lex.ctx->semantic_macro_ids(lex.ctx->semantic_macro_depth) = identity
	lex.ctx->semantic_macro_resume(lex.ctx->semantic_macro_depth) = resume_length
	lex.ctx->semantic_macro_depth += 1
end sub

sub fbSemanticModelMacroArgument _
	( byval identity as longint, byval ordinal as integer, byval argument as LEXPP_ARG ptr, byval wide as integer )
	if( (identity = 0) or (fbSemanticModelMacroProvenanceEnabled( ) = FALSE) ) then exit sub
	if( argument = NULL ) then
		fbSemanticModelFailAt("missing macro argument")
		exit sub
	end if
	dim as string value
	dim as string kind = "bytes"
	if( wide ) then
		kind = "wide-units"
		value = hWideText(argument->textw.data)
	elseif( argument->text.data <> NULL ) then
		value = *argument->text.data
	end if
	dim as LEX_LOCATION source = argument->semantic_first
	dim as integer has_source = abs(argument->semantic_has_source <> FALSE)
	dim as integer coordinates_valid = has_source
	if( has_source ) then
		source.end_line = argument->semantic_last.end_line
		source.end_column = argument->semantic_last.end_column
		if( (source.source_file <> argument->semantic_last.source_file) or _
			(source.start_line < 1) or (source.start_column < 0) or _
			(source.end_line < source.start_line) or (source.end_column < 0) or _
			((source.end_line = source.start_line) and _
			 (source.end_column <= source.start_column)) ) then
			coordinates_valid = FALSE
		end if
		if( coordinates_valid ) then
			source.is_physical and= argument->semantic_last.is_physical
		else
			'' Keep a known token start as a non-editable point; never publish
			'' a reversed or zero-width argument as a physical source extent.
			source.is_physical = FALSE
			if( (len(source.source_file) = 0) or (source.start_line < 1) or _
				(source.start_column < 0) ) then
				has_source = FALSE
			else
				source.end_line = source.start_line
				source.end_column = source.start_column
			end if
		end if
	end if
	if( has_source = FALSE ) then
		source.source_file = ""
		source.start_line = 0
		source.start_column = 0
		source.end_line = 0
		source.end_column = 0
		source.is_physical = FALSE
	end if
	fbSemanticModelAppendProvenance("MA" + TABCHAR + fbSemanticModelNumber(identity) + TABCHAR + _
		fbSemanticModelNumber(ordinal) + TABCHAR + kind + TABCHAR + fbSemanticModelEscape(value) + TABCHAR + _
		fbSemanticModelNumber(has_source) + TABCHAR + hLocation(source))
	if( coordinates_valid ) then
		fbSemanticModelExportCoordinates("macro-argument", identity, "formal-" + fbSemanticModelNumber(ordinal), _
			argument->semantic_first, argument->semantic_last)
	end if
	if( has_source ) then
		fbSemanticModelMacroOrigin("macro-argument", identity, argument->semantic_first.macro_identity, "start-" + fbSemanticModelNumber(ordinal))
		fbSemanticModelMacroOrigin("macro-argument", identity, argument->semantic_last.macro_identity, "end-" + fbSemanticModelNumber(ordinal))
	end if
end sub

sub fbSemanticModelMacroSegment _
	( byval identity as longint, byval ordinal as integer, byval token_ordinal as integer, _
	  byval parameter as integer, byref kind as const string, byval offset as integer, byval units as integer )
	if( (identity = 0) or (fbSemanticModelMacroProvenanceEnabled( ) = FALSE) ) then exit sub
	fbSemanticModelAppendProvenance("MS" + TABCHAR + fbSemanticModelNumber(identity) + TABCHAR + _
		fbSemanticModelNumber(ordinal) + TABCHAR + fbSemanticModelNumber(token_ordinal) + TABCHAR + _
		fbSemanticModelNumber(parameter) + TABCHAR + kind + TABCHAR + fbSemanticModelNumber(offset) + TABCHAR + fbSemanticModelNumber(units))
end sub

sub fbSemanticModelMacroCallback( byval identity as longint, byref value as const string, byval error_code as integer )
	if( (identity = 0) or (fbSemanticModelMacroProvenanceEnabled( ) = FALSE) ) then exit sub
	fbSemanticModelAppendProvenance("MC" + TABCHAR + fbSemanticModelNumber(identity) + TABCHAR + "bytes" + _
		TABCHAR + fbSemanticModelNumber(error_code) + TABCHAR + fbSemanticModelEscape(value))
end sub

sub fbSemanticModelMacroCallbackW( byval identity as longint, byval value as const wstring ptr, byval error_code as integer )
	if( (identity = 0) or (fbSemanticModelMacroProvenanceEnabled( ) = FALSE) ) then exit sub
	fbSemanticModelAppendProvenance("MC" + TABCHAR + fbSemanticModelNumber(identity) + TABCHAR + "wide-units" + _
		TABCHAR + fbSemanticModelNumber(error_code) + TABCHAR + hWideText(value))
end sub

sub fbSemanticModelMacroResult _
	( byval identity as longint, byref outcome as const string, byval value as const any ptr, _
	  byval units as integer, byval wide as integer, byval arguments as integer, byref ending as LEX_LOCATION )
	if( (identity = 0) or (fbSemanticModelMacroProvenanceEnabled( ) = FALSE) ) then exit sub
	dim as string text
	dim as string kind = "bytes"
	if( (units < 0) orelse ((units > 0) andalso (value = NULL)) ) then
		fbSemanticModelFailAt("invalid macro expansion buffer")
		exit sub
	end if
	dim as LEX_LOCATION result_location = ending
	'' Empty expansions can end at a physical token boundary, but that point
	'' is not an editable source extent and cannot be advertised as one.
	if( (result_location.start_line = result_location.end_line) and _
		(result_location.start_column = result_location.end_column) ) then
		result_location.is_physical = FALSE
	end if
	if( wide ) then
		kind = "wide-units"
		text = hWideText(value, units)
	elseif( units > 0 ) then
		text = string(units, 0)
		if( len(text) <> units ) then
			fbSemanticModelFailAt("macro expansion text allocation")
			exit sub
		end if
		'' Copy the reported byte count, including any embedded NULs.
		memcpy(strptr(text), value, cuint(units))
	end if
	fbSemanticModelAppendProvenance("ME" + TABCHAR + fbSemanticModelNumber(identity) + TABCHAR + outcome + TABCHAR + _
		kind + TABCHAR + fbSemanticModelNumber(units) + TABCHAR + fbSemanticModelEscape(text) + TABCHAR + _
		fbSemanticModelNumber(arguments) + TABCHAR + hLocation(result_location))
	'' The name anchor excludes argument and closing-parenthesis lines. Preserve
	'' the whole written invocation separately for source metrics. Generated
	'' replacement tokens remain nonphysical and never become an editable span.
	if( fbSemanticModelFullEnabled( ) ) then
		dim as integer index = hInvocationIndex(identity)
		if( index >= 0 ) then
			dim as LEX_LOCATION first
			fbSemanticRestoreLocation(first, semantic_macro_invocations[index].source)
			fbSemanticModelExportCoordinates("macro-attempt", identity, "invocation", first, result_location)
		end if
	end if
end sub

sub fbSemanticModelMacroLifecycle _
	( byval sym as FBSYMBOL ptr, byref action as const string, byref spelling as const string, byref source as LEX_LOCATION )
	if( (fbSemanticModelEnabled( ) = FALSE) or _
		(fbSemanticModelMacroProvenanceEnabled( ) = FALSE) ) then exit sub
	dim as longint definition = hDefinition(sym)
	dim as longint contextid = fbSemanticModelCurrentContext( )
	dim as longint identity = fbSemanticModelNextDetailIdentity( )
	fbSemanticModelAppendProvenance("ML" + TABCHAR + fbSemanticModelNumber(identity) + TABCHAR + _
		fbSemanticModelNumber(definition) + TABCHAR + action + TABCHAR + _
		fbSemanticModelNumber(fbSemanticModelCurrentSource( )) + TABCHAR + fbSemanticModelNumber(contextid) + _
		TABCHAR + fbSemanticModelEscape(spelling) + TABCHAR + hLocation(source))
	fbSemanticModelExportCoordinates("macro-lifetime", identity, "range", source, source)
end sub

sub fbSemanticModelMacroOrigin _
	( byref domain as const string, byval subject as longint, byval expansion as longint, byref role as const string )
	if( (expansion = 0) or (fbSemanticModelMacroProvenanceEnabled( ) = FALSE) ) then exit sub
    '' Generic binding exports can repeat for one symbol/expansion. Distinct
    '' declaration-type-input roles describe separate accepted declarators;
    '' deduplicating by their shared owner would erase later macro origins.
    if( (domain = "symbol") and (role = "declaration-" + fbSemanticModelNumber(expansion)) ) then
		dim as integer bucket = hHash(culngint(subject) xor (culngint(expansion) shl 1)) and (SEMANTIC_MACRO_ORIGIN_BUCKETS - 1)
		dim as integer origin = macro_origin_buckets(bucket)
		while( origin <> 0 )
			if( (macro_symbol_origins[origin - 1].subject = subject) and (macro_symbol_origins[origin - 1].expansion = expansion) ) then exit sub
			origin = macro_symbol_origins[origin - 1].next_origin
		wend
		if( macro_symbol_origin_count >= SEMANTIC_MACRO_MAX_DEFINITIONS ) then
			fbSemanticModelFailAt("macro symbol origin limit exceeded")
			exit sub
		end if
		if( macro_symbol_origin_count = macro_symbol_origin_capacity ) then
			dim as integer capacity = iif(macro_symbol_origin_capacity = 0, SEMANTIC_MACRO_INITIAL_CAPACITY, macro_symbol_origin_capacity * SEMANTIC_MACRO_GROWTH)
			dim as SEMANTIC_MACRO_SYMBOL_ORIGIN ptr storage = reallocate(macro_symbol_origins, cuint(capacity) * sizeof(SEMANTIC_MACRO_SYMBOL_ORIGIN))
			if( storage = NULL ) then
				fbSemanticModelFailAt("macro symbol origin allocation")
				exit sub
			end if
			macro_symbol_origins = storage
			macro_symbol_origin_capacity = capacity
		end if
		with macro_symbol_origins[macro_symbol_origin_count]
			.subject = subject
			.expansion = expansion
			.next_origin = macro_origin_buckets(bucket)
		end with
		macro_symbol_origin_count += 1
		macro_origin_buckets(bucket) = macro_symbol_origin_count
	end if
	fbSemanticModelAppendProvenance("MR" + TABCHAR + domain + TABCHAR + fbSemanticModelNumber(subject) + _
		TABCHAR + fbSemanticModelNumber(expansion) + TABCHAR + role)
end sub

sub fbSemanticModelMacroConsumed( byval expansion as longint, byval counter as longint )
	if( (expansion = 0) or lex.ctx->semantic_probe ) then exit sub
	if( semantic_macro_token_count = semantic_macro_token_capacity ) then
		if( semantic_macro_token_count >= SEMANTIC_MACRO_MAX_DEFINITIONS ) then
			fbSemanticModelFailAt("macro token limit exceeded")
			exit sub
		end if
		dim as integer capacity = iif(semantic_macro_token_capacity = 0, SEMANTIC_MACRO_INITIAL_CAPACITY, semantic_macro_token_capacity * SEMANTIC_MACRO_GROWTH)
		dim as SEMANTIC_MACRO_TOKEN ptr storage = reallocate(semantic_macro_tokens, cuint(capacity) * sizeof(SEMANTIC_MACRO_TOKEN))
		if( storage = NULL ) then
			fbSemanticModelFailAt("macro token allocation")
			exit sub
		end if
		semantic_macro_tokens = storage
		semantic_macro_token_capacity = capacity
	end if
	with semantic_macro_tokens[semantic_macro_token_count]
		.previous = lex.ctx->semantic_last_macro_token
		.counter = counter
		.expansion = expansion
	end with
	lex.ctx->semantic_last_macro_token = semantic_macro_token_count
	semantic_macro_token_count += 1
end sub

sub fbSemanticModelMacroExpressionOrigins( byval expression as longint, byval first_counter as longint, byval last_counter as longint )
	if( (fbSemanticModelEnabled( ) = FALSE) or _
		(fbSemanticModelMacroProvenanceEnabled( ) = FALSE) ) then exit sub
	'' These links come from actual token consumption, not overlapping source
	'' ranges. Each lexer context owns a chain, including temporary EVAL contexts.
	dim as integer index = lex.ctx->semantic_last_macro_token
	while( (index >= 0) andalso (index < semantic_macro_token_count) )
		if( semantic_macro_tokens[index].counter <= first_counter ) then exit while
		if( semantic_macro_tokens[index].counter <= last_counter ) then
			fbSemanticModelMacroOrigin("expression", expression, semantic_macro_tokens[index].expansion, _
				"token-" + fbSemanticModelNumber(semantic_macro_tokens[index].counter))
		end if
		index = semantic_macro_tokens[index].previous
	wend
end sub

#include once "tooling/semantic-math-constant-impl.bi"

'' end of tooling/semantic-macros.bas
