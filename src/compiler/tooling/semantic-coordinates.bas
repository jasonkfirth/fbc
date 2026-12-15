'' Project: FreeBASIC compiler - semantic source coordinates
'' File: tooling/semantic-coordinates.bas
'' The module owns the cached line bytes and offsets. Discard both when the
'' source revision changes.
'' Purpose: Link physical lexer positions to bytes from the opened revision.
'' Responsibilities: Decode coordinate boundaries and serialize proven spans.
'' This file intentionally does NOT contain: language parsing or macro expansion.

#include once "tooling/semantic-private.bi"
#include once "tooling/semantic-source.bi"
#include once "support/utf8.bi"
#include once "tooling/semantic-coordinates.bi"
#include once "tooling/semantic-location-store.bi"
#include once "file.bi"
#include once "lexer/lex.bi"

'' -------------------------------------------------------------------------
'' Storage for repeated operator and macro locations
'' -------------------------------------------------------------------------

sub fbSemanticResetLocationStore( byref store as SEMANTIC_LOCATION_STORE )
	store.last_file = NULL
	if( store.names.hash.list <> NULL ) then strsetEnd(@store.names)
end sub

function fbSemanticKeepText _
	( byref store as SEMANTIC_LOCATION_STORE, byref text as const string ) as const zstring ptr
	if( len(text) = 0 ) then return @""
	if( store.names.hash.list = NULL ) then
		'' Most modules need room for the operator vocabulary and a few includes.
		const INITIAL_NAMES = 128
		strsetInit(@store.names, INITIAL_NAMES)
	end if
	dim as TSTRSETITEM ptr item = hashLookup(@store.names.hash, strptr(text))
	if( item = NULL ) then
		strsetAdd(@store.names, text, 0)
		item = hashLookup(@store.names.hash, strptr(text))
		if( item = NULL ) then
			fbSemanticModelFailAt("semantic location text allocation")
			return NULL
		end if
	end if
	return strptr(item->s)
end function

'' Copy the same fields in both directions. Only the filename storage differs.
#macro hCopyCoordinates(dst, src)
	dst.start_line = src.start_line
	dst.start_column = src.start_column
	dst.end_line = src.end_line
	dst.end_column = src.end_column
	dst.is_physical = src.is_physical
	dst.macro_identity = src.macro_identity
	dst.macro_start_unit = src.macro_start_unit
	dst.macro_unit_valid = src.macro_unit_valid
	dst.source_context = src.source_context
	dst.raw_start_line = src.raw_start_line
	dst.raw_start_column = src.raw_start_column
	dst.raw_end_line = src.raw_end_line
	dst.raw_end_column = src.raw_end_column
	dst.raw_valid = src.raw_valid
#endmacro

function fbSemanticSaveLocation _
	( byref store as SEMANTIC_LOCATION_STORE, byref site as SEMANTIC_STORED_LOCATION, _
	  byref source as const LEX_LOCATION ) as integer
	if( (store.last_file = NULL) orelse (*store.last_file <> source.source_file) ) then
		store.last_file = fbSemanticKeepText(store, source.source_file)
		if( store.last_file = NULL ) then return FALSE
	end if
	site.filename = store.last_file
	hCopyCoordinates(site, source)
	return TRUE
end function

sub fbSemanticRestoreLocation _
	( byref dst as LEX_LOCATION, byref site as const SEMANTIC_STORED_LOCATION )
	dst.source_file = *site.filename
	hCopyCoordinates(dst, site)
end sub

'' -------------------------------------------------------------------------
'' Per-source line cache
'' -------------------------------------------------------------------------

'' Source modules compile serially. This cache reads the compiler's binary
'' handle and restores its position; it never substitutes a pathname reopen.
'' A source occurrence ID distinguishes repeated includes and #line aliases.
const SOURCE_COORDINATE_CHUNK_BYTES = 8192
const SOURCE_COORDINATE_INITIAL_LINES = 256
'' Adjacent lines normally share one read. The source occurrence, not its
'' path, distinguishes repeated includes and revisions during this module.
dim shared as string coordinate_chunk
dim shared as longint chunk_source, chunk_start
const SOURCE_COORDINATE_MAX_LINE_BYTES = 16777216
'' Retain at most 8 MiB of line starts. Larger files still use the forward
'' reader, so reaching this cache limit does not discard coordinate facts.
const SOURCE_COORDINATE_INDEX_LINES = 1048576
dim shared as longint coordinate_index_source
dim shared as longint coordinate_line_offsets( )
dim shared as integer coordinate_index_lines
dim shared as longint coordinate_source
dim shared as integer coordinate_line, coordinate_next_line
dim shared as longint coordinate_offset, coordinate_next_offset
dim shared as string coordinate_text
dim shared as integer coordinate_format
'' Cache validation for the current line so later locations can stop at their
'' requested boundary without rescanning the whole line each time: 0 means
'' unchecked, 1 valid and -1 invalid.
dim shared as integer coordinate_line_validity
'' Nonzero only after validating a complete line with one code unit per
'' decoder and UTF-16 column. Multibyte characters still use hScalarColumns.
dim shared as integer coordinate_stride

sub fbSemanticModelResetCoordinates( )
	coordinate_chunk = ""
	chunk_source = 0
	coordinate_stride = 0
	coordinate_index_source = 0
	coordinate_index_lines = 0
	erase coordinate_line_offsets
	coordinate_source = 0
	coordinate_line = 0
	coordinate_next_line = 1
	coordinate_offset = 0
	coordinate_next_offset = 0
	coordinate_text = ""
	coordinate_line_validity = 0
end sub

function fbSemanticSourceUnitBytes( byval source_format as integer ) as integer
	select case source_format
	case FBFILE_FORMAT_UTF16LE, FBFILE_FORMAT_UTF16BE: return sizeof(ushort)
	case FBFILE_FORMAT_UTF32LE, FBFILE_FORMAT_UTF32BE: return sizeof(ulong)
	case else: return 1
	end select
end function

function fbSemanticSourceBOMBytes( byval source_format as integer ) as integer
	select case source_format
	case FBFILE_FORMAT_UTF8: return 3  '' EF BB BF
	case FBFILE_FORMAT_UTF16LE, FBFILE_FORMAT_UTF16BE, FBFILE_FORMAT_UTF32LE, FBFILE_FORMAT_UTF32BE
		return fbSemanticSourceUnitBytes(source_format)
	case else: return 0
	end select
end function

'' Assemble bytes explicitly so source alignment and host byte order do not
'' affect the value. The caller supplies a byte offset into a line or chunk.
function fbSemanticSourceCodeUnit _
	( byref value as const string, byval offset as integer, byval source_format as integer ) as ulong
	dim as integer byte_count = fbSemanticSourceUnitBytes(source_format)
	'' Reject a partial final unit with a value outside the Unicode range.
	if( (offset < 0) orelse (offset > len(value) - byte_count) ) then return &hFFFFFFFFul
	if( byte_count = 1 ) then return value[offset]

	const BITS_PER_BYTE = 8
	dim as ulong result = 0
	if( (source_format = FBFILE_FORMAT_UTF16BE) orelse (source_format = FBFILE_FORMAT_UTF32BE) ) then
		for index as integer = 0 to byte_count - 1
			result = (result shl BITS_PER_BYTE) or value[offset + index]
		next
	else
		for index as integer = byte_count - 1 to 0 step -1
			result = (result shl BITS_PER_BYTE) or value[offset + index]
		next
	end if
	return result
end function

private sub hRememberLineStart( byval line_number as integer, byval offset as longint )
	if( (line_number <> coordinate_index_lines + 1) orelse _
	    (coordinate_index_lines >= SOURCE_COORDINATE_INDEX_LINES) ) then
		exit sub
	end if
	if( coordinate_index_lines > ubound(coordinate_line_offsets) ) then
		dim as integer capacity = (ubound(coordinate_line_offsets) + 1) * 2
		if( capacity > SOURCE_COORDINATE_INDEX_LINES ) then
			capacity = SOURCE_COORDINATE_INDEX_LINES
		end if
		redim preserve coordinate_line_offsets(0 to capacity - 1)
	end if
	coordinate_line_offsets(coordinate_index_lines) = offset
	coordinate_index_lines += 1
end sub

private function hReadLine( byval source as longint, byval line_number as integer ) as integer
	if( (source = 0) orelse (line_number < 1) ) then
		return FALSE
	end if
	dim as long source_handle = fbSemanticModelSourceHandle(source, coordinate_format)
	if( source_handle = 0 ) then
		return FALSE
	end if
	if( (source = coordinate_source) andalso (line_number = coordinate_line) ) then
		return TRUE
	end if
	dim as longint previous_position = seek(source_handle)
	dim as longint bytes = lof(source_handle)
	dim as integer unit_width = fbSemanticSourceUnitBytes(coordinate_format)
	dim as integer current_line = 1
	dim as longint position = fbSemanticSourceBOMBytes(coordinate_format)
	'' Expression and block ranges revisit earlier lines after their children.
	'' Remember starts already crossed in this opened source occurrence instead
	'' of rescanning the whole preprocessed translation unit on every revisit.
	if( source <> coordinate_index_source ) then
		coordinate_index_source = source
		coordinate_index_lines = 1
		redim coordinate_line_offsets(0 to SOURCE_COORDINATE_INITIAL_LINES - 1)
		coordinate_line_offsets(0) = position
	end if
	if( line_number <= coordinate_index_lines ) then
		current_line = line_number
	else
		current_line = coordinate_index_lines
	end if
	position = coordinate_line_offsets(current_line - 1)
	if( (source = coordinate_source) andalso (line_number >= coordinate_next_line) ) then
		if( coordinate_next_line > current_line ) then
			current_line = coordinate_next_line
			position = coordinate_next_offset
		end if
	end if
	dim as integer ok = TRUE, found = FALSE
	dim as string text
	dim as longint line_start = position
	while( ok and (current_line <= line_number) )
		line_start = position
		text = ""
		dim as integer terminated = FALSE
		while( (position < bytes) andalso (terminated = FALSE) andalso ok )
			'' Consume the unread suffix before refilling. Input positions and
			'' chunk lengths are always aligned to complete source code units.
			if( (source <> chunk_source) orelse (position < chunk_start) orelse _
			    (position - chunk_start >= len(coordinate_chunk)) ) then
				dim as integer count = SOURCE_COORDINATE_CHUNK_BYTES
				if( bytes - position < count ) then count = cint(bytes - position)
				count -= count mod unit_width
				if( count = 0 ) then
					ok = FALSE
					exit while
				end if
				chunk_source = 0
				coordinate_chunk = space(count)
				if( (len(coordinate_chunk) <> count) orelse _
				    (get(#source_handle, position + 1, coordinate_chunk) <> 0) ) then
					ok = FALSE
					exit while
				end if
				chunk_start = position
				chunk_source = source
			end if
			dim as integer first = cint(position - chunk_start)
			dim as integer taken = len(coordinate_chunk) - first
			for index as integer = first to len(coordinate_chunk) - unit_width step unit_width
				dim as ulong unit = fbSemanticSourceCodeUnit(coordinate_chunk, index, coordinate_format)
				if( (unit <> CHAR_CR) andalso (unit <> CHAR_LF) ) then continue for
				taken = index - first
				position += taken + unit_width
				if( (unit = CHAR_CR) andalso (position + unit_width <= bytes) ) then
					'' CRLF can straddle a read boundary in every supported encoding.
					dim as ulong following
					if( index + unit_width < len(coordinate_chunk) ) then
						following = fbSemanticSourceCodeUnit(coordinate_chunk, index + unit_width, coordinate_format)
					else
						dim as string next_unit = space(unit_width)
						if( get(#source_handle, position + 1, next_unit) <> 0 ) then
							ok = FALSE
							exit for
						end if
						following = fbSemanticSourceCodeUnit(next_unit, 0, coordinate_format)
					end if
					if( following = CHAR_LF ) then position += unit_width
				end if
				terminated = TRUE
				exit for
			next
			if( current_line = line_number ) then
				if( len(text) > SOURCE_COORDINATE_MAX_LINE_BYTES - taken ) then
					ok = FALSE
				else
					text += mid(coordinate_chunk, first + 1, taken)
				end if
			end if
			if( terminated = FALSE ) then
				position += taken
			end if
		wend
		if( ok and terminated ) then
			hRememberLineStart(current_line + 1, position)
		end if
		if( current_line = line_number ) then
			found = ok
			exit while
		end if
		if( terminated = FALSE ) then
			exit while
		end if
		current_line += 1
	wend
	seek #source_handle, previous_position
	if( found = FALSE ) then
		return FALSE
	end if
	coordinate_source = source
	coordinate_line = line_number
	coordinate_offset = line_start
	coordinate_text = text
	coordinate_stride = 0
	coordinate_line_validity = 0
	coordinate_next_line = line_number + 1
	coordinate_next_offset = position
	return TRUE
end function

'' -------------------------------------------------------------------------
'' UTF-16 coordinate and byte-boundary projection
'' -------------------------------------------------------------------------

'' A supplementary scalar occupies two UTF-16 columns. Validate the
'' complete sequence before reporting its byte length to either reader.
private function hScalarColumns _
	( byref value as const string, byval index as integer, byval source_format as integer, _
	  byval unit_width as integer, byref units as integer ) as integer
	const UTF16_HIGH_MIN = &hD800ul
	const UTF16_HIGH_MAX = &hDBFFul
	const UTF16_LOW_MIN = &hDC00ul
	const UTF16_LOW_MAX = &hDFFFul
	const UTF16_PAIR_UNITS = 2
	const BMP_MAX = &hFFFFul
	const UNICODE_MAX = &h10FFFFul

	dim as ulong codepoint = fbSemanticSourceCodeUnit(value, index, source_format)
	units = unit_width
	dim as integer columns = 1
	if( unit_width = 1 ) then
		if( codepoint > FB_UTF8_ASCII_MAX ) then
			dim as integer trailing = fbUtf8TrailingBytes(codepoint)
			if( (trailing < 0) orelse (trailing >= len(value) - index) ) then return -1
			for extra as integer = 1 to trailing
				if( fbUtf8ValidContinuation(codepoint, value[index + extra], extra = 1) = FALSE ) then return -1
			next
			units = trailing + 1
			if( trailing = FB_UTF8_SUPPLEMENTARY_TRAILS ) then columns = UTF16_PAIR_UNITS
		end if
	elseif( unit_width = sizeof(ushort) ) then
		if( (codepoint >= UTF16_HIGH_MIN) andalso (codepoint <= UTF16_HIGH_MAX) ) then
			if( len(value) - index < UTF16_PAIR_UNITS * unit_width ) then return -1
			dim as ulong low = fbSemanticSourceCodeUnit(value, index + unit_width, source_format)
			if( (low < UTF16_LOW_MIN) orelse (low > UTF16_LOW_MAX) ) then return -1
			units = UTF16_PAIR_UNITS * unit_width
			columns = UTF16_PAIR_UNITS
		elseif( (codepoint >= UTF16_LOW_MIN) andalso (codepoint <= UTF16_LOW_MAX) ) then
			return -1
		end if
	else
		if( (codepoint > UNICODE_MAX) orelse ((codepoint >= UTF16_HIGH_MIN) andalso (codepoint <= UTF16_LOW_MAX)) ) then return -1
		columns = iif(codepoint > BMP_MAX, UTF16_PAIR_UNITS, 1)
	end if
	return columns
end function

function fbSemanticUnicodeColumns( byref value as const string, byval source_format as integer ) as integer
	dim as integer unit_width = fbSemanticSourceUnitBytes(source_format)
	if( (len(value) mod unit_width) <> 0 ) then return -1

	dim as integer index = 0, total = 0
	while( index < len(value) )
		dim as integer units = any
		dim as integer columns = hScalarColumns(value, index, source_format, unit_width, units)
		if( columns < 0 ) then return -1
		total += columns
		index += units
	wend
	return total
end function

private function hInvalidCoordinateLine( ) as integer
	coordinate_line_validity = -1
	return FALSE
end function

private function hResolveColumn _
	( byval source as longint, byval line_number as integer, byval decoder_column as integer, _
	  byref column as integer, byref offset as longint ) as integer
	if( (decoder_column < 0) orelse (hReadLine(source, line_number) = FALSE) ) then
		return FALSE
	end if
	'' The parser may accept legacy bytes, but editable UTF-16 coordinates
	'' require an unambiguous whole line. An undecodable line stays
	'' unverified without invalidating later physical lines.
	if( coordinate_line_validity < 0 ) then return FALSE
	if( coordinate_stride > 0 ) then
		if( decoder_column > len(coordinate_text) \ coordinate_stride ) then return FALSE
		column = decoder_column
		offset = coordinate_offset + decoder_column * coordinate_stride
		return TRUE
	end if
	dim as integer index = 0
	dim as integer decoded = 0, canonical = 0, selected = -1, selected_column = -1
	dim as integer unit_width = fbSemanticSourceUnitBytes(coordinate_format)
	dim as integer stride = unit_width
	if( (len(coordinate_text) mod unit_width) <> 0 ) then return hInvalidCoordinateLine( )
	while( index < len(coordinate_text) )
		if( decoded = decoder_column ) then
			if( coordinate_line_validity > 0 ) then
				column = canonical
				offset = coordinate_offset + index
				return TRUE
			end if
			'' Editable locations require a valid whole line. Keep the selected
			'' boundary while checking the remaining encoded characters.
			selected = index
			selected_column = canonical
		end if
		dim as integer units = any
		dim as integer columns = hScalarColumns(coordinate_text, index, coordinate_format, unit_width, units)
		if( columns < 0 ) then return hInvalidCoordinateLine( )
		if( (units <> unit_width) orelse (columns <> 1) ) then stride = 0
		dim as integer decoder_columns = columns
		'' A byte-sized host wide buffer substitutes a single character for a
		'' decoded scalar it cannot represent. Keep that decoder coordinate
		'' separate from the UTF-16 position in the original encoded revision.
		#if sizeof(wstring) = 1
			if( coordinate_format <> FBFILE_FORMAT_ASCII ) then decoder_columns = 1
		#endif
		decoded += decoder_columns
		canonical += columns
		index += units
	wend
	coordinate_line_validity = 1
	coordinate_stride = stride
	if( decoded = decoder_column ) then
		selected = index
		selected_column = canonical
	end if
	if( selected < 0 ) then return FALSE
	column = selected_column
	offset = coordinate_offset + selected
	return TRUE
end function

function fbSemanticModelCoordinateFact _
	( byref first as LEX_LOCATION, byref last as LEX_LOCATION ) as string
	if( fbSemanticModelEnabled( ) = FALSE ) then return ""
	if( (first.raw_valid = FALSE) or (last.raw_valid = FALSE) or (first.source_context = 0) or _
	    (first.source_context <> last.source_context) ) then return ""
	'' Empty colon statements can begin after the parser's last consumed token.
	'' Do not publish an editable location when its endpoint precedes its start.
	if( first.raw_start_line > last.raw_end_line ) then return ""
	if( (first.raw_start_line = last.raw_end_line) and _
	    (first.raw_start_column > last.raw_end_column) ) then return ""
	dim as integer start_column = 0, end_column = 0
	dim as longint start_byte = -1, end_byte = -1
	dim as integer mapped = hResolveColumn(first.source_context, first.raw_start_line, first.raw_start_column, start_column, start_byte)
	mapped and= hResolveColumn(last.source_context, last.raw_end_line, last.raw_end_column, end_column, end_byte)
	if( mapped = FALSE ) then
		start_column = first.raw_start_column
		end_column = last.raw_end_column
		start_byte = -1
		end_byte = -1
	end if
	return fbSemanticModelNumber(first.source_context) + TABCHAR + fbSemanticModelNumber(first.raw_start_line) + _
		TABCHAR + fbSemanticModelNumber(start_column) + TABCHAR + fbSemanticModelNumber(last.raw_end_line) + _
		TABCHAR + fbSemanticModelNumber(end_column) + TABCHAR + fbSemanticModelNumber(start_byte) + _
		TABCHAR + fbSemanticModelNumber(end_byte) + TABCHAR + iif(mapped, "mapped", "unverified")
end function

sub fbSemanticModelExportCoordinates _
	( byref domain as const string, byval subject as longint, byref role as const string, _
	  byref first as LEX_LOCATION, byref last as LEX_LOCATION )
	dim as string coordinates = fbSemanticModelCoordinateFact(first, last)
	if( len(coordinates) = 0 ) then exit sub
	fbSemanticModelAppendProvenance("LOC" + TABCHAR + domain + TABCHAR + fbSemanticModelNumber(subject) + _
		TABCHAR + role + TABCHAR + coordinates)
end sub

'' end of tooling/semantic-coordinates.bas
