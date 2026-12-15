'' Project: FreeBASIC compiler - semantic source constructs
'' File: tooling/semantic-constructs.bas
'' Module state ownership: Module reset releases the statement and compound stacks.
'' Purpose: Preserve statements and compound extents before their ASTs are flushed.
'' Responsibilities: Own observation stacks, source extents, and fact associations.
'' This file intentionally does NOT contain: grammar dispatch or control-flow inference.

#include once "tooling/semantic-private.bi"
#include once "tooling/semantic-source.bi"
#include once "tooling/semantic-macros.bi"
#include once "tooling/semantic-coordinates.bi"

declare sub fbSemanticModelExportExpression _
	( byval expr as ASTNODE ptr, byref source_start as LEX_LOCATION, byref source_end as LEX_LOCATION, _
	  byval nonphysical_tokens_at_start as longint, byval nonphysical_tokens_at_end as longint, _
	  byval semantic_operator_override as integer = -1, byval force_nonphysical_range as integer = FALSE )
declare function fbSemanticModelExpressionsOnlyEnabled( ) as integer
#include once "tooling/semantic-constructs.bi"
#include once "tooling/semantic-expressions.bi"
#include once "parser/parser.bi"

'' -------------------------------------------------------------------------
'' Observation stacks
'' -------------------------------------------------------------------------

type SEMANTIC_SOURCE_STATEMENT
	identity as longint
	errors_at_begin as integer
	parent as longint
	compound as longint
	source as LEX_LOCATION
	token as integer
	'' Original ST opening and actual aggregate syntax are different facts:
	'' PUBLIC UNION must retain PUBLIC while constructing a UNION body.
	aggregate_token as integer
	counter_observed as integer
	counter_source as LEX_LOCATION
	step_observed as integer
	step_source as LEX_LOCATION
	if_slot as integer
	if_construct as longint
	if_arm as longint
	owner as longint
	assignment_count as longint
	array_dimension_count as longint
	string_literal_count as longint
	qb_data_literal_count as longint
	operand_capture_count as longint
	operand_export_count as longint
	iif_input_count as longint
	expression_inputs_missing as integer
end type

type SEMANTIC_SOURCE_COMPOUND
	identity as longint
	statement as longint
	source as LEX_LOCATION
	select_owner as longint
	select_clauses as longint
	select_alternatives as integer
	select_else as integer
	select_is_const as integer
	select_pending_lowering as integer
	select_next_bound as integer
	select_table_seen as integer
	if_owner as longint
	if_arm as longint
	if_items as longint
	if_open as integer
	if_single as integer
	if_else as integer
end type

const SEMANTIC_CONSTRUCT_MAX_DEPTH = 65536
const SEMANTIC_CONSTRUCT_INITIAL_DEPTH = 64
const SEMANTIC_PROC_INITIAL_CAPACITY = 256
'' The sidecar bounds all procedure symbol identities, including sparse IDs.
const SEMANTIC_PROC_MAX_ID = 2097152
'' The model already bounds identities. Keep arm counts within the same
'' practical range before arithmetic or publication can exceed that range.
const SEMANTIC_IF_MAX_ITEMS = 2097152
dim shared as SEMANTIC_SOURCE_STATEMENT ptr semantic_statements
dim shared as integer semantic_statement_depth, semantic_statement_capacity
dim shared as SEMANTIC_SOURCE_COMPOUND ptr semantic_compounds
dim shared as integer semantic_compound_depth, semantic_compound_capacity
'' Result inputs survive address conversion and constructor lowering. Counts
'' are indexed by the bounded symbol identity and released with the module.
type SEMANTIC_RESULT_COUNTS
	results as longint
	exits as longint
end type
dim shared as SEMANTIC_RESULT_COUNTS semantic_proc_counts( )
'' These counters describe observed parser boundaries, including unfinished
'' recovery stacks. They do not certify an entire source file as valid.
private dim shared as longint validity_statement_begins, validity_statement_ends
private dim shared as longint validity_compound_begins, validity_compound_ends

'' Module totals close whole-family omission, independently of statement counts.
dim shared as longint semantic_string_input_total, semantic_qb_data_input_total

declare sub hIfStatementEnd( byval slot as integer )

sub fbSemanticModelResetConstructs( )
	validity_statement_begins = 0
	validity_statement_ends = 0
	validity_compound_begins = 0
	validity_compound_ends = 0
	semantic_string_input_total = 0
	semantic_qb_data_input_total = 0
	erase semantic_proc_counts
	deallocate(semantic_statements)
	deallocate(semantic_compounds)
	semantic_statements = NULL
	semantic_compounds = NULL
	semantic_statement_depth = 0
	semantic_statement_capacity = 0
	semantic_compound_depth = 0
	semantic_compound_capacity = 0
end sub

private sub hValidityProperty( byref key as const string, byref value as const string )
	fbSemanticModelAppendProvenance("K" + TABCHAR + "module" + TABCHAR + _
		fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + TABCHAR + key + TABCHAR + fbSemanticModelEscape(value))
end sub

sub fbSemanticModelFinishSourceValidity( byval commit as integer )
	if( commit and fbSemanticModelEnabled( ) ) then
		hValidityProperty("native-source-validity-counts", "native-parser" + TABCHAR + _
			fbSemanticModelNumber(validity_statement_begins) + TABCHAR + fbSemanticModelNumber(validity_statement_ends) + TABCHAR + _
			fbSemanticModelNumber(semantic_statement_depth) + TABCHAR + fbSemanticModelNumber(validity_compound_begins) + TABCHAR + _
			fbSemanticModelNumber(validity_compound_ends) + TABCHAR + fbSemanticModelNumber(semantic_compound_depth) + TABCHAR + _
			fbSemanticModelNumber(errGetCount( )))
	end if
end sub

function fbSemanticModelResultInputCount( byval identity as longint ) as longint
	if( identity < 1 or identity > ubound(semantic_proc_counts) ) then return 0
	return semantic_proc_counts(identity).results
end function

function fbSemanticModelProcedureExitInputCount( byval identity as longint ) as longint
	if( identity < 1 or identity > ubound(semantic_proc_counts) ) then return 0
	return semantic_proc_counts(identity).exits
end function

private function hGrowResultCounts( byval owner as longint ) as integer
	'' Match the sidecar's bounded identity range. Doubling keeps ordinary
	'' modules small; the hard ceiling prevents unbounded observer allocation.
	if( owner < 1 orelse owner > SEMANTIC_PROC_MAX_ID ) then
		fbSemanticModelFailAt("routine result input has no bounded owner")
		return FALSE
	end if
	if( owner > ubound(semantic_proc_counts) ) then
		dim as longint capacity = ubound(semantic_proc_counts) * 2
		if( capacity < SEMANTIC_PROC_INITIAL_CAPACITY ) then capacity = SEMANTIC_PROC_INITIAL_CAPACITY
		if( capacity < owner ) then capacity = owner
		if( capacity > SEMANTIC_PROC_MAX_ID ) then capacity = SEMANTIC_PROC_MAX_ID
		redim preserve semantic_proc_counts(0 to capacity)
	end if
	return TRUE
end function

sub fbSemanticModelAcceptProcedureExit( byval target as FBSYMBOL ptr )
	if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	dim as longint statement = fbSemanticModelCurrentStatement( )
	dim as longint owner = fbSemanticModelSymbolId(parser.currproc)
	if( statement < 1 orelse target = NULL ) then
		fbSemanticModelFailAt("accepted routine exit has no statement or target")
		exit sub
	end if
	if( hGrowResultCounts(owner) = FALSE ) then exit sub
	semantic_proc_counts(owner).exits += 1
	fbSemanticModelAppendProvenance("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(owner) + _
		TABCHAR + "procedure-exit-input:" + fbSemanticModelNumber(statement) + TABCHAR + fbSemanticModelNumber(fbSemanticModelSymbolId(target)))
	fbSemanticModelStatementOperation("procedure-explicit-exit")
end sub

sub fbSemanticModelAcceptResultInput _
	( byval expression as longint, byval variable as FBSYMBOL ptr, _
	  byval is_return as integer, byref reference_form as const string )
	if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	dim as longint statement = fbSemanticModelCurrentStatement( )
	dim as longint owner = fbSemanticModelSymbolId(parser.currproc)
	if( statement < 1 orelse owner < 1 orelse owner > SEMANTIC_PROC_MAX_ID ) then
		fbSemanticModelFailAt("function result input has no bounded owner")
		exit sub
	end if
	if( hGrowResultCounts(owner) = FALSE ) then exit sub
	semantic_proc_counts(owner).results += 1
	dim as string style = iif(is_return, "return", "assignment")
	dim as string value = style + TABCHAR + reference_form + TABCHAR + _
		fbSemanticModelNumber(expression) + TABCHAR + fbSemanticModelNumber(fbSemanticModelSymbolId(variable))
	fbSemanticModelAppendProvenance("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(owner) + _
		TABCHAR + "function-result-input:" + fbSemanticModelNumber(statement) + TABCHAR + fbSemanticModelEscape(value))
	fbSemanticModelStatementOperation("function-result-" + style)
end sub

private function hGrow( byref storage as any ptr, byref capacity as integer, byval depth as integer, byval element_bytes as integer ) as integer
	if( (depth < 0) orelse (depth > capacity) orelse (depth >= SEMANTIC_CONSTRUCT_MAX_DEPTH) ) then
		fbSemanticModelFailAt("invalid or excessive semantic construct depth")
		return FALSE
	end if
	if( depth < capacity ) then return TRUE
	dim as integer next_capacity = iif(capacity = 0, SEMANTIC_CONSTRUCT_INITIAL_DEPTH, capacity * 2)
	'' Depth and both record widths must also fit a 32-bit bootstrap host.
	if( (element_bytes <= 0) orelse (element_bytes > &h7FFFFFFF \ next_capacity) ) then
		fbSemanticModelFailAt("semantic construct storage size overflow")
		return FALSE
	end if
	dim as any ptr next_storage = reallocate(storage, cuint(next_capacity * element_bytes))
	if( next_storage = NULL ) then
		fbSemanticModelFailAt("semantic construct stack allocation failed")
		return FALSE
	end if
	storage = next_storage
	capacity = next_capacity
	return TRUE
end function

function fbSemanticModelCurrentStatement( ) as longint
	if( semantic_statement_depth = 0 ) then return 0
	return semantic_statements[semantic_statement_depth - 1].identity
end function

'' Capture happens before folding; each source operation is then exported
'' once. Their counts prove whether original operand inputs are complete.
'' The current statement owns these observations, including nested headers.
sub fbSemanticModelStatementOperandCapture( byval complete as integer )
	if( (fbSemanticModelFullEnabled( ) = FALSE) orelse (semantic_statement_depth = 0) ) then exit sub
	with semantic_statements[semantic_statement_depth - 1]
		.operand_capture_count += 1
		if( complete = FALSE ) then .expression_inputs_missing = TRUE
	end with
end sub

sub fbSemanticModelStatementOperandExport( )
	if( (fbSemanticModelFullEnabled( ) = FALSE) orelse (semantic_statement_depth = 0) ) then exit sub
	semantic_statements[semantic_statement_depth - 1].operand_export_count += 1
end sub

'' Count parsed built-in IIf occurrences independently of their H/K payload.
'' Synthetic conditional nodes created by lowering never call this observer.
sub fbSemanticModelStatementIifInput( )
	if( (fbSemanticModelFullEnabled( ) = FALSE) orelse (semantic_statement_depth = 0) ) then exit sub
	semantic_statements[semantic_statement_depth - 1].iif_input_count += 1
end sub

sub fbSemanticModelStatementExpressionMissing( )
	if( (fbSemanticModelFullEnabled( ) = FALSE) orelse (semantic_statement_depth = 0) ) then exit sub
	semantic_statements[semantic_statement_depth - 1].expression_inputs_missing = TRUE
end sub

function fbSemanticModelStatementSite( ) as LEX_LOCATION
	dim as LEX_LOCATION source
	if( semantic_statement_depth > 0 ) then source = semantic_statements[semantic_statement_depth - 1].source
	return source
end function

private function hCurrentCompound( ) as longint
	if( semantic_compound_depth = 0 ) then return 0
	return semantic_compounds[semantic_compound_depth - 1].identity
end function

'' Source directives can be read while TYPE/ENUM owns the parser even when
'' symb.namespc still names the surrounding module. Return the observer's
'' native construct identity without changing or traversing the parser stack.
function fbSemanticModelCurrentCompound( ) as longint
	if( fbSemanticModelFullEnabled( ) = FALSE ) then return 0
	return hCurrentCompound( )
end function


private function hLocation( byref source as LEX_LOCATION ) as string
	dim as integer physical = fbSemanticModelLocationIsPhysical(source)
	'' Recovery can finish without consuming a token. Keep that observed point
	'' informational; a physical range must contain actual written source.
	if( (source.start_line = source.end_line) and (source.start_column = source.end_column) ) then
		physical = FALSE
	end if
	return fbSemanticModelNumber(physical) + TABCHAR + _
		fbSemanticModelEscape(source.source_file) + TABCHAR + fbSemanticModelNumber(source.start_line) + TABCHAR + _
		fbSemanticModelNumber(source.start_column) + TABCHAR + fbSemanticModelNumber(source.end_line) + TABCHAR + _
		fbSemanticModelNumber(source.end_column)
end function

private function hCompoundKind( byval token as integer ) as string
	select case token
	case FB_TK_IF: return "if"
	case FB_TK_FOR: return "for"
	case FB_TK_DO: return "do"
	case FB_TK_WHILE: return "while"
	case FB_TK_SELECT: return "select"
	case FB_TK_WITH: return "with"
	case FB_TK_SCOPE: return "scope"
	case FB_TK_NAMESPACE: return "namespace"
	case FB_TK_EXTERN: return "extern"
	case FB_TK_FUNCTION: return "procedure"
	case FB_TK_TYPE: return "type"
	case FB_TK_UNION: return "union"
	case FB_TK_ENUM: return "enum"
	case FB_TK_ASM: return "assembly"
	case else: return "unknown"
	end select
end function

'' -------------------------------------------------------------------------
'' Parser boundaries and fact ownership
'' -------------------------------------------------------------------------

function fbSemanticModelStatementBegin( byref source as LEX_LOCATION, byval token as integer, byval token_class as integer ) as longint
	if( fbSemanticModelEnabled( ) = FALSE ) then return 0
	if( (token = FB_TK_EOL) orelse (token = FB_TK_EOF) orelse (token = FB_TK_COMMENT) orelse (token = FB_TK_REM) orelse _
	    ((token = FB_TK_ELSE) andalso (semantic_statement_depth > 0)) ) then return 0
	if( hGrow(semantic_statements, semantic_statement_capacity, semantic_statement_depth, sizeof(SEMANTIC_SOURCE_STATEMENT)) = FALSE ) then return 0
	dim as longint parent = fbSemanticModelCurrentStatement( )
	dim as longint compound = hCurrentCompound( )
	dim as longint owner = fbSemanticModelSymbolId(parser.currproc)
	dim as longint context = fbSemanticModelCurrentContext( )
	dim as longint identity = fbSemanticModelNextDetailIdentity( )
	with semantic_statements[semantic_statement_depth]
		.identity = identity
		.errors_at_begin = errGetCount( )
		.parent = parent
		.compound = compound
		.source = source
		.token = token
		.aggregate_token = 0
		.owner = owner
		.assignment_count = 0
		.array_dimension_count = 0
		.string_literal_count = 0
		.qb_data_literal_count = 0
		.operand_capture_count = 0
		.operand_export_count = 0
		.iif_input_count = 0
		.expression_inputs_missing = FALSE
		.counter_observed = FALSE
		.step_observed = FALSE
		.if_slot = 0
		.if_construct = 0
		.if_arm = 0
		if( semantic_compound_depth > 0 ) then
			with semantic_compounds[semantic_compound_depth - 1]
				if( (.if_owner > 0) and .if_open ) then
					semantic_statements[semantic_statement_depth].if_slot = semantic_compound_depth
					semantic_statements[semantic_statement_depth].if_construct = .identity
					semantic_statements[semantic_statement_depth].if_arm = .if_arm
				end if
			end with
		end if
	end with
	semantic_statement_depth += 1
	validity_statement_begins += 1
	fbSemanticModelAppendProvenance("ST" + TABCHAR + fbSemanticModelNumber(identity) + TABCHAR + fbSemanticModelNumber(parent) + _
		TABCHAR + fbSemanticModelNumber(compound) + TABCHAR + fbSemanticModelNumber(owner) + _
		TABCHAR + fbSemanticModelNumber(fbSemanticModelCurrentSource( )) + TABCHAR + fbSemanticModelNumber(context) + _
		TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + TABCHAR + fbSemanticModelNumber(parser.stmt.cnt) + _
		TABCHAR + fbSemanticModelNumber(token) + TABCHAR + fbSemanticModelNumber(token_class) + TABCHAR + hLocation(source))
	hValidityProperty("native-statement-open:" + fbSemanticModelNumber(identity), _
		fbSemanticModelNumber(semantic_statements[semantic_statement_depth - 1].errors_at_begin))
	fbSemanticModelMacroOrigin("statement", identity, source.macro_identity, "start")
	return identity
end function

sub fbSemanticModelStatementEnd( byval identity as longint, byref route as const string, byref ending as LEX_LOCATION, byval errors_before as integer )
	if( identity = 0 ) then exit sub
	if( (semantic_statement_depth = 0) or (fbSemanticModelCurrentStatement( ) <> identity) ) then
		fbSemanticModelFailAt("semantic-constructs.bas:147")
		exit sub
	end if
	semantic_statement_depth -= 1
	dim as LEX_LOCATION start_site = semantic_statements[semantic_statement_depth].source
	dim as LEX_LOCATION end_site = ending
	dim as string outcome = iif(errGetCount( ) = errors_before, "parsed", "recovered")
	if( route = "unmatched" ) then outcome = "unmatched"
	validity_statement_ends += 1
	hValidityProperty("native-statement-close:" + fbSemanticModelNumber(identity), _
		fbSemanticModelNumber(errors_before) + TABCHAR + fbSemanticModelNumber(errGetCount( )) + TABCHAR + route + TABCHAR + outcome)
	'' An unmatched first statement has no last consumed token. Later unmatched
	'' statements can retain the preceding statement's endpoint instead. Use
	'' the observed opening point in these cases, without inventing an extent.
	dim as integer missing_end = (len(end_site.source_file) = 0) or (end_site.start_line < 1)
	if( (route = "unmatched") and (end_site.source_file = start_site.source_file) ) then
		missing_end or= (end_site.end_line < start_site.start_line) or _
			((end_site.end_line = start_site.start_line) and (end_site.end_column <= start_site.start_column))
	end if
	if( missing_end ) then
		end_site = start_site
		end_site.end_line = start_site.start_line
		end_site.end_column = start_site.start_column
		end_site.is_physical = FALSE
		end_site.raw_valid = FALSE
	end if
	fbSemanticModelAppendProvenance("STE" + TABCHAR + fbSemanticModelNumber(identity) + TABCHAR + route + TABCHAR + outcome + TABCHAR + hLocation(end_site))
	if( fbSemanticModelFullEnabled( ) ) then
		with semantic_statements[semantic_statement_depth]
			dim as string inputs = "unavailable"
			if( (outcome = "parsed") and (.expression_inputs_missing = FALSE) and _
				(.operand_capture_count = .operand_export_count) ) then inputs = "available"
			'' Count actual EX receipts even when input coverage is unavailable.
			'' Readers can then detect omissions without certifying completeness.
			fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(.owner) + _
				TABCHAR + "parsed-operand-count:" + fbSemanticModelNumber(identity) + TABCHAR + fbSemanticModelNumber(.operand_export_count))
			fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(.owner) + _
				TABCHAR + "parsed-expression-inputs:" + fbSemanticModelNumber(identity) + TABCHAR + inputs)
			fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(.owner) + _
				TABCHAR + "parsed-iif-count:" + fbSemanticModelNumber(identity) + TABCHAR + fbSemanticModelNumber(.iif_input_count))
			fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(.owner) + _
				TABCHAR + "assignment-count:" + fbSemanticModelNumber(identity) + TABCHAR + fbSemanticModelNumber(.assignment_count))
			fbSemanticModelAppendDetail("H" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(.owner) + _
				TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(.owner) + TABCHAR + "assignment-count" + _
				TABCHAR + fbSemanticModelNumber(identity))
			fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(.owner) + _
				TABCHAR + "array-dimension-count:" + fbSemanticModelNumber(identity) + TABCHAR + fbSemanticModelNumber(.array_dimension_count))
			fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(.owner) + _
				TABCHAR + "string-literal-count:" + fbSemanticModelNumber(identity) + TABCHAR + fbSemanticModelNumber(.string_literal_count))
			fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(.owner) + _
				TABCHAR + "qb-data-literal-count:" + fbSemanticModelNumber(identity) + TABCHAR + fbSemanticModelNumber(.qb_data_literal_count))
		end with
	end if
	hIfStatementEnd(semantic_statement_depth)
	fbSemanticModelMacroOrigin("statement", identity, end_site.macro_identity, "end")
	'' A macro in an operand can make the full ending nonphysical while the
	'' opening token remains written source. Preserve that token independently;
	'' consumers must not fabricate a whole-statement range from this receipt.
	'' Serialize after STE so existing streaming readers already know the end.
	if( fbSemanticModelFullEnabled( ) ) then
		fbSemanticModelExportCoordinates("statement", identity, "opening-token", start_site, start_site)
		if( semantic_statements[semantic_statement_depth].counter_observed ) then
			dim as LEX_LOCATION counter_site = semantic_statements[semantic_statement_depth].counter_source
			fbSemanticModelExportCoordinates("statement", identity, "for-counter", counter_site, counter_site)
		end if
		if( semantic_statements[semantic_statement_depth].step_observed ) then
			dim as LEX_LOCATION step_site = semantic_statements[semantic_statement_depth].step_source
			fbSemanticModelExportCoordinates("statement", identity, "for-step", step_site, step_site)
		end if
	end if
	fbSemanticModelExportCoordinates("statement", identity, "range", start_site, end_site)
end sub

'' Only successful parser assignments commit inputs. The count at STE closes
'' every statement, including zero-input statements, so readers can distinguish
'' an intervening accepted statement from a missing assignment observation.
sub fbSemanticModelRecordAssignmentInputs _
	( byref inputs as const string, byref assignment_kind as const string, byref code as const string, _
	  byref operation_kind as const string, byval target as longint, byref source as LEX_LOCATION, byval destination as LEX_LOCATION ptr )
	if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( len(inputs) = 0 ) then exit sub
	if( (semantic_statement_depth = 0) or (len(code) = 0) or _
	    ((assignment_kind <> "copy") and (assignment_kind <> "compound") and (assignment_kind <> "initializer") and (assignment_kind <> "let")) ) then
		fbSemanticModelFailAt("invalid source assignment input context")
		exit sub
	end if
	with semantic_statements[semantic_statement_depth - 1]
		if( (.owner <= 0) or (.assignment_count >= SEMANTIC_IF_MAX_ITEMS) ) then
			fbSemanticModelFailAt("source assignment input count exceeds its bound")
			exit sub
		end if
		.assignment_count += 1
		dim as string ordinal = fbSemanticModelNumber(.assignment_count)
		dim as integer ending = instr(inputs, chr(10))
		dim as integer separator = instr(inputs, TABCHAR)
		dim as integer second_separator = instr(separator + 1, inputs, TABCHAR)
		if( (ending = 0) orelse (separator = 0) orelse (second_separator = 0) orelse (second_separator >= ending) ) then
			fbSemanticModelFailAt("invalid assignment storage snapshot ticket")
			exit sub
		end if
		dim as string original_inputs = left(inputs, second_separator - 1)
		dim as string storage = mid(inputs, second_separator + 1, ending - second_separator - 1)
		fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(.owner) + _
			TABCHAR + "assignment-input:" + fbSemanticModelNumber(.identity) + ":" + ordinal + TABCHAR + _
			fbSemanticModelEscape(original_inputs + TABCHAR + assignment_kind + TABCHAR + code + TABCHAR + operation_kind + TABCHAR + fbSemanticModelNumber(target)))
		fbSemanticModelAppendDetail("H" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(.owner) + _
			TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(.owner) + TABCHAR + "assignment-input:" + ordinal + _
			TABCHAR + fbSemanticModelNumber(.identity))
		fbSemanticModelExportCoordinates("statement", .identity, "assignment-operator:" + ordinal, source, source)
		fbSemanticModelMacroOrigin("statement", .identity, source.macro_identity, "assignment-operator:" + ordinal)
		if( destination <> NULL ) then
			fbSemanticModelExportCoordinates("statement", .identity, "assignment-destination:" + ordinal, *destination, *destination)
			fbSemanticModelMacroOrigin("statement", .identity, destination->macro_identity, "assignment-destination:" + ordinal)
		end if
		fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(.owner) + _
			TABCHAR + "assignment-storage:" + fbSemanticModelNumber(.identity) + ":" + ordinal + TABCHAR + fbSemanticModelEscape(storage))
		fbSemanticModelAppendDetail("H" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(.owner) + _
			TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(.owner) + TABCHAR + "assignment-storage:" + ordinal + TABCHAR + fbSemanticModelNumber(.identity))
		dim as integer first = ending + 1
		while( first <= len(inputs) )
			ending = instr(first, inputs, chr(10))
			separator = instr(first, inputs, TABCHAR)
			if( (ending = 0) orelse (separator = 0) orelse (separator >= ending) ) then
				fbSemanticModelFailAt("invalid assignment storage snapshot node")
				exit sub
			end if
			dim as string node = mid(inputs, first, separator - first)
			fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(.owner) + _
				TABCHAR + "assignment-tree:" + fbSemanticModelNumber(.identity) + ":" + ordinal + ":" + node + TABCHAR + _
				fbSemanticModelEscape(mid(inputs, separator + 1, ending - separator - 1)))
			fbSemanticModelAppendDetail("H" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(.owner) + TABCHAR + _
				"symbol" + TABCHAR + fbSemanticModelNumber(.owner) + TABCHAR + "assignment-tree:" + ordinal + ":" + node + TABCHAR + fbSemanticModelNumber(.identity))
			first = ending + 1
		wend
	end with
end sub

'' LET assigns selected fields in declaration order. The assignment ordinal
'' counts writes, while the field slot also counts omitted destinations.
sub fbSemanticModelRecordLetInputs _
	( byref inputs as const string, byval selected as ASTNODE ptr, byval fld as FBSYMBOL ptr, _
	  byval slot as integer, byref source as LEX_LOCATION, byref destination as LEX_LOCATION )
	if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( (semantic_statement_depth = 0) orelse (slot < 1) orelse (slot > 65536) orelse (fld = NULL) ) then
		fbSemanticModelFailAt("invalid LET destination context")
		exit sub
	end if
	with semantic_statements[semantic_statement_depth - 1]
		dim as longint previous_count = .assignment_count
		fbSemanticModelAcceptAssignmentInputs(inputs, selected, AST_OP_ASSIGN, "let", source, 0, @destination)
		if( .assignment_count <> previous_count + 1 ) then
			fbSemanticModelFailAt("LET assignment selection is missing")
			exit sub
		end if
		dim as string ordinal = fbSemanticModelNumber(.assignment_count)
		dim as string value = fbSemanticModelNumber(slot) + TABCHAR + fbSemanticModelNumber(fbSemanticModelSymbolId(fld))
		fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(.owner) + _
			TABCHAR + "let-slot:" + fbSemanticModelNumber(.identity) + ":" + ordinal + TABCHAR + fbSemanticModelEscape(value))
		fbSemanticModelAppendDetail("H" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(.owner) + _
			TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(.owner) + TABCHAR + "let-slot:" + ordinal + _
			TABCHAR + fbSemanticModelNumber(.identity))
	end with
end sub

sub fbSemanticModelAggregateDeclarationToken(byval token as integer)
	if( fbSemanticModelEnabled( ) = FALSE ) then exit sub
	if( (semantic_statement_depth = 0) orelse ((token <> FB_TK_TYPE) andalso (token <> FB_TK_UNION)) ) then
		fbSemanticModelFailAt("unavailable aggregate declaration token")
		exit sub
	end if
	semantic_statements[semantic_statement_depth - 1].aggregate_token = token
end sub

function fbSemanticModelConstructBegin( byval token as integer ) as longint
	if( fbSemanticModelEnabled( ) = FALSE ) then return 0
	if( hGrow(semantic_compounds, semantic_compound_capacity, semantic_compound_depth, sizeof(SEMANTIC_SOURCE_COMPOUND)) = FALSE ) then return 0
	dim as longint parent = hCurrentCompound( )
	dim as longint statement = fbSemanticModelCurrentStatement( )
	dim as longint owner = fbSemanticModelSymbolId(parser.currproc)
	dim as longint context = fbSemanticModelCurrentContext( )
	dim as LEX_LOCATION source = lexGetLastLocation( )
	if( semantic_statement_depth > 0 ) then source = semantic_statements[semantic_statement_depth - 1].source
	dim as string kind = hCompoundKind(token)
	if( (token = FB_TK_TYPE) andalso (semantic_statement_depth > 0) ) then
		with semantic_statements[semantic_statement_depth - 1]
			if( .aggregate_token <> 0 ) then
				kind = hCompoundKind(.aggregate_token)
			elseif( .token = FB_TK_UNION ) then
				kind = "union"
			end if
		end with
	end if
	dim as longint identity = fbSemanticModelNextDetailIdentity( )
	with semantic_compounds[semantic_compound_depth]
		.identity = identity
		.statement = statement
		.source = source
		.select_owner = 0
		.select_clauses = 0
		.select_alternatives = 0
		.select_else = FALSE
		.select_is_const = FALSE
		.select_pending_lowering = 0
		.select_next_bound = 0
		.select_table_seen = FALSE
		.if_owner = 0
		.if_arm = 0
		.if_items = 0
		.if_open = FALSE
		.if_single = FALSE
		.if_else = FALSE
	end with
	semantic_compound_depth += 1
	validity_compound_begins += 1
	fbSemanticModelAppendProvenance("BLK" + TABCHAR + fbSemanticModelNumber(identity) + TABCHAR + fbSemanticModelNumber(parent) + _
		TABCHAR + fbSemanticModelNumber(statement) + TABCHAR + fbSemanticModelNumber(owner) + TABCHAR + kind + _
		TABCHAR + fbSemanticModelNumber(fbSemanticModelCurrentSource( )) + TABCHAR + fbSemanticModelNumber(context) + TABCHAR + hLocation(source))
	fbSemanticModelMacroOrigin("construct", identity, source.macro_identity, "start")
	return identity
end function

sub fbSemanticModelConstructEnd( byval identity as longint, byref ending as LEX_LOCATION )
	if( identity = 0 ) then exit sub
	if( (semantic_compound_depth = 0) or (hCurrentCompound( ) <> identity) ) then
		fbSemanticModelFailAt("semantic-constructs.bas:202")
		exit sub
	end if
	if( fbSemanticModelFullEnabled( ) ) then
		with semantic_compounds[semantic_compound_depth - 1]
			if( (.if_owner > 0) and .if_open ) then fbSemanticModelFailAt("unfinished IF arm")
			if( .select_owner > 0 ) then
				if( (.select_alternatives <> 0) or (.select_pending_lowering <> 0) or _
					(.select_is_const and (.select_table_seen = FALSE)) ) then
					fbSemanticModelFailAt("unfinished select alternatives")
				else
					fbSemanticModelAppendProvenance("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(.select_owner) + _
						TABCHAR + "select-case-end:" + fbSemanticModelNumber(identity) + TABCHAR + _
						fbSemanticModelEscape(fbSemanticModelNumber(.select_clauses) + TABCHAR + fbSemanticModelNumber(abs(.select_else))))
				end if
			end if
		end with
	end if
	semantic_compound_depth -= 1
	validity_compound_ends += 1
	fbSemanticModelAppendProvenance("BEND" + TABCHAR + fbSemanticModelNumber(identity) + TABCHAR + _
		fbSemanticModelNumber(fbSemanticModelCurrentStatement( )) + TABCHAR + hLocation(ending))
	fbSemanticModelMacroOrigin("construct", identity, ending.macro_identity, "end")
	fbSemanticModelExportCoordinates("construct", identity, "range", semantic_compounds[semantic_compound_depth].source, ending)
end sub

sub fbSemanticModelAssociateStatement( byref domain as const string, byval subject as longint, byval statement as longint )
	if( statement = 0 ) then statement = fbSemanticModelCurrentStatement( )
	if( (statement = 0) orelse (subject = 0) ) then exit sub
	fbSemanticModelAppendProvenance("OWN" + TABCHAR + domain + TABCHAR + fbSemanticModelNumber(subject) + TABCHAR + fbSemanticModelNumber(statement))
end sub

'' Each parser input has a statement-local ordinal. Counts are committed when
'' that statement closes, including zero, so readers can detect lost groups.
'' These observations survive later folding and do not alter the AST lifetime.
sub fbSemanticModelArrayDimensionInput _
	( byval upper as ASTNODE ptr, byref route as const string, byval dimension as integer, _
	  byref source as LEX_LOCATION, byval nonphysical_start as longint )
	if( lex.ctx->semantic_probe ) then exit sub
	if( fbSemanticModelExpressionsOnlyEnabled( ) ) then
		if( upper <> NULL ) then
			dim as LEX_LOCATION ending = lexGetLastLocation( )
			fbSemanticModelExportExpression(upper, source, ending, nonphysical_start, lexGetNonphysicalTokenCount( ))
		end if
		exit sub
	end if
	if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( semantic_statement_depth = 0 ) then exit sub
	dim as longint expression = 0
	if( upper <> NULL ) then
		dim as LEX_LOCATION ending = lexGetLastLocation( )
		fbSemanticModelExportExpression(upper, source, ending, nonphysical_start, lexGetNonphysicalTokenCount( ))
		expression = upper->semantic_expression
	end if
	with semantic_statements[semantic_statement_depth - 1]
		if( .array_dimension_count >= SEMANTIC_IF_MAX_ITEMS ) then fbSemanticModelFailAt("array dimension input limit"): exit sub
		.array_dimension_count += 1
		dim as string value = fbSemanticModelNumber(dimension) + TABCHAR + route + TABCHAR + _
			fbSemanticModelNumber(expression) + TABCHAR + fbSemanticModelNumber(env.opt.base)
		fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(.owner) + _
			TABCHAR + "array-dimension-input:" + fbSemanticModelNumber(.identity) + ":" + _
			fbSemanticModelNumber(.array_dimension_count) + TABCHAR + fbSemanticModelEscape(value))
	end with
end sub

declare sub fbSemanticModelLiteralTokenSource(byval expression as longint, byval token as FBTOKEN ptr)

sub fbSemanticModelStringLiteralInput( byval expr as ASTNODE ptr, byval token as FBTOKEN ptr )
	if( fbSemanticModelFullEnabled( ) = FALSE orelse lex.ctx->semantic_probe ) then exit sub
	if( semantic_statement_depth = 0 orelse expr = NULL orelse token = NULL ) then exit sub
	dim as longint counter = lexGetNonphysicalTokenCount( )
	fbSemanticModelExportExpression(expr, token->source, token->source, counter, counter)
	if( expr->semantic_expression = 0 ) then fbSemanticModelFailAt("string literal input identity"): exit sub
	fbSemanticModelLiteralTokenSource(expr->semantic_expression, token)
	with semantic_statements[semantic_statement_depth - 1]
		if( .string_literal_count >= SEMANTIC_IF_MAX_ITEMS ) then fbSemanticModelFailAt("string literal input limit"): exit sub
		.string_literal_count += 1
		semantic_string_input_total += 1
		dim as string form = "plain"
		if( token->id = FB_TK_STRLIT_ESC ) then form = "escaped"
		if( token->id = FB_TK_STRLIT_NOESC ) then form = "noescape"
		dim as string value = fbSemanticModelNumber(expr->semantic_expression) + TABCHAR + form + TABCHAR + _
			fbSemanticModelNumber(abs(token->hasesc <> FALSE)) + TABCHAR + fbSemanticModelNumber(abs(env.opt.escapestr <> FALSE))
		fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(.owner) + _
			TABCHAR + "string-literal-input:" + fbSemanticModelNumber(.identity) + ":" + _
			fbSemanticModelNumber(.string_literal_count) + TABCHAR + fbSemanticModelEscape(value))
		'' Keep the accepted lexer content before escape conversion. Physical
		'' coordinates alone cannot recover it from a macro invocation. The
		'' lexer has already collapsed doubled quotes; backslashes are intact.
		'' This is not raw source text and does not include delimiters/prefixes.
		if( (token->len < 0) or (token->len > FB_MAXLITLEN) ) then
			fbSemanticModelFailAt("string literal lexeme limit")
			exit sub
		end if
		dim as string kind = "bytes"
		dim as string text
		dim as integer unit_width = 2
		if( token->dtype = FB_DATATYPE_WCHAR ) then kind = "wide-units": unit_width = 8
		text = space(token->len * unit_width)
		if( len(text) <> token->len * unit_width ) then
			fbSemanticModelFailAt("string literal lexeme allocation")
			exit sub
		end if
		for index as integer = 0 to token->len - 1
			if( unit_width = 8 ) then
				mid(text, index * unit_width + 1, unit_width) = hex(culng(token->textw[index]), unit_width)
			else
				mid(text, index * unit_width + 1, unit_width) = hex(token->text[index], unit_width)
			end if
		next
		'' The scanner's hasesc covers the whole token, including discarded
		'' units. Keep truncation explicit so a valid prefix does not pretend
		'' to contain all spelling, or invalidate the independent model reader.
		value = kind + TABCHAR + fbSemanticModelNumber(token->len) + TABCHAR + text + TABCHAR + _
			iif(token->literal_truncated, "truncated", "complete")
		fbSemanticModelAppendDetail("K" + TABCHAR + "expression" + TABCHAR + _
			fbSemanticModelNumber(expr->semantic_expression) + TABCHAR + "string-literal-lexeme" + TABCHAR + _
			fbSemanticModelEscape(value))
	end with
end sub

sub fbSemanticModelStatementOperation( byref operation as const string )
	dim as longint statement = fbSemanticModelCurrentStatement( )
	if( (statement = 0) or (fbSemanticModelEnabled( ) = FALSE) ) then exit sub
	'' The caller is the grammar route that actually accepted this builtin,
	'' rather than a spelling lookup that could misclassify a user identifier.
	fbSemanticModelAppendProvenance("SOP" + TABCHAR + fbSemanticModelNumber(statement) + TABCHAR + operation)
end sub

'' -------------------------------------------------------------------------
'' Parser-selected namespace occurrences
'' -------------------------------------------------------------------------

sub fbSemanticModelNamespaceDeclaration _
	( byval construct as longint, byval sym as FBSYMBOL ptr, byval is_anonymous as integer )
	if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( lex.ctx->semantic_probe ) then exit sub
	if( (semantic_statement_depth = 0) orelse (semantic_compound_depth = 0) orelse _
		(construct <= 0) orelse (hCurrentCompound( ) <> construct) orelse (sym = NULL) ) then
		fbSemanticModelFailAt("namespace declaration has no construct owner")
		exit sub
	end if
	with semantic_statements[semantic_statement_depth - 1]
		if( (.token <> FB_TK_NAMESPACE) or (.owner <= 0) or _
			(semantic_compounds[semantic_compound_depth - 1].statement <> .identity) or _
			(sym->class <> FB_SYMBCLASS_NAMESPACE) ) then
			fbSemanticModelFailAt("namespace declaration has inconsistent parser ownership")
			exit sub
		end if
		'' Anonymous namespaces have compiler-generated symbol names. Named
		'' namespaces may also lack physical bindings when their name is expanded.
		'' The accepted grammar branch, not either spelling, owns this distinction.
		dim as string value = fbSemanticModelNumber(.identity) + TABCHAR + _
			fbSemanticModelNumber(fbSemanticModelSymbolId(sym)) + TABCHAR + _
			fbSemanticModelNumber(abs(is_anonymous <> FALSE))
		fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(.owner) + _
			TABCHAR + "namespace-declaration:" + fbSemanticModelNumber(construct) + TABCHAR + fbSemanticModelEscape(value))
	end with
end sub

'' -------------------------------------------------------------------------
'' Accepted IF arm ownership
'' -------------------------------------------------------------------------

'' Statements remember the arm active when their parser boundary opens.
'' A nested compound can remain on the stack when its opening statement
'' completes, so membership retains the parent stack slot and identity.
'' ELSE/ELSEIF/END IF headers are explicitly excluded by their grammar hooks.
'' Inline ELSE has no ST boundary; its own arm and opening-token receipts
'' still preserve its accepted role without inventing a source statement.
private function hIfObservation( byval construct as longint ) as SEMANTIC_SOURCE_COMPOUND ptr
	if( fbSemanticModelFullEnabled( ) = FALSE ) then return NULL
	if( lex.ctx->semantic_probe ) then return NULL
	if( (construct <= 0) orelse (semantic_compound_depth = 0) orelse (hCurrentCompound( ) <> construct) ) then
		fbSemanticModelFailAt("invalid IF arm observation owner")
		return NULL
	end if
	return @semantic_compounds[semantic_compound_depth - 1]
end function

private sub hIfFact( byref observed as SEMANTIC_SOURCE_COMPOUND, byref key as const string, byref value as const string, _
	byval subject as longint, byref role as const string )
	dim as string owner = TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(observed.if_owner)
	fbSemanticModelAppendProvenance("K" + owner + _
		TABCHAR + key + TABCHAR + fbSemanticModelEscape(value))
	fbSemanticModelAppendProvenance("H" + owner + owner + TABCHAR + role + TABCHAR + fbSemanticModelNumber(subject))
end sub

private sub hIfArmBegin( byref observed as SEMANTIC_SOURCE_COMPOUND, byref role as const string, _
	byval header as longint, byref source as LEX_LOCATION )
	if( observed.if_open or (observed.if_arm >= SEMANTIC_IF_MAX_ITEMS) ) then
		fbSemanticModelFailAt("invalid IF arm opening")
		exit sub
	end if
	observed.if_arm += 1
	observed.if_items = 0
	observed.if_open = TRUE
	if( role = "else" ) then observed.if_else = TRUE
	dim as string arm = fbSemanticModelNumber(observed.if_arm)
	dim as string key = "if-arm:" + fbSemanticModelNumber(observed.identity) + ":" + arm
	dim as string value = role + TABCHAR + fbSemanticModelNumber(header)
	dim as string arm_role = "if-arm:" + arm
	hIfFact(observed, key, value, observed.identity, arm_role)
	fbSemanticModelExportCoordinates("construct", observed.identity, arm_role, source, source)
	fbSemanticModelMacroOrigin("construct", observed.identity, source.macro_identity, arm_role)
end sub

private sub hIfArmEnd( byref observed as SEMANTIC_SOURCE_COMPOUND )
	if( observed.if_open = FALSE ) then
		fbSemanticModelFailAt("IF arm has no opening")
		exit sub
	end if
	dim as string arm = fbSemanticModelNumber(observed.if_arm)
	dim as string key = "if-arm-end:" + fbSemanticModelNumber(observed.identity) + ":" + arm
	dim as string value = fbSemanticModelNumber(observed.if_items)
	hIfFact(observed, key, value, observed.identity, "if-arm-end:" + arm)
	observed.if_open = FALSE
end sub

private sub hIfBoundary( byref observed as SEMANTIC_SOURCE_COMPOUND )
	if( semantic_statement_depth = 0 ) then exit sub
	with semantic_statements[semantic_statement_depth - 1]
		if( .if_construct = observed.identity ) then .if_slot = 0
	end with
end sub

private sub hIfStatementEnd( byval slot as integer )
	with semantic_statements[slot]
		if( .if_slot = 0 ) then exit sub
		if( (.if_slot > semantic_compound_depth) or (.if_slot < 1) ) then
			fbSemanticModelFailAt("IF statement arm stack is unavailable")
			exit sub
		end if
		dim byref as SEMANTIC_SOURCE_COMPOUND observed = semantic_compounds[.if_slot - 1]
		if( (observed.identity <> .if_construct) or (observed.if_arm <> .if_arm) or _
			(observed.if_open = FALSE) or (observed.if_items >= SEMANTIC_IF_MAX_ITEMS) ) then
			fbSemanticModelFailAt("IF statement arm changed before completion")
			exit sub
		end if
		observed.if_items += 1
		dim as string key = "if-arm-statement:" + fbSemanticModelNumber(.identity)
		dim as string value = fbSemanticModelNumber(.if_construct) + TABCHAR + fbSemanticModelNumber(.if_arm) + _
			TABCHAR + fbSemanticModelNumber(observed.if_items)
		hIfFact(observed, key, value, .identity, "if-arm-statement")
	end with
end sub

sub fbSemanticModelIfBegin( byval construct as longint, byval is_single as integer )
	dim as SEMANTIC_SOURCE_COMPOUND ptr observed = hIfObservation(construct)
	if( observed = NULL ) then exit sub
	if( observed->if_owner <> 0 ) then fbSemanticModelFailAt("repeated IF mode"): exit sub
	observed->if_owner = fbSemanticModelSymbolId(parser.currproc)
	if( observed->if_owner <= 0 ) then fbSemanticModelFailAt("unavailable IF arm procedure"): exit sub
	observed->if_single = (is_single <> 0)
	dim as string key = "if-construct:" + fbSemanticModelNumber(construct)
	dim as string value = fbSemanticModelNumber(observed->statement) + TABCHAR + iif(is_single, "inline", "block")
	hIfFact(*observed, key, value, construct, "if-construct")
	hIfArmBegin(*observed, "then", observed->statement, observed->source)
end sub

sub fbSemanticModelIfNext( byval construct as longint, byref role as const string )
	dim as SEMANTIC_SOURCE_COMPOUND ptr observed = hIfObservation(construct)
	if( observed = NULL ) then exit sub
	if( (observed->if_owner <= 0) or observed->if_else or ((role <> "else") and (role <> "elseif")) or _
		(observed->if_single and (role <> "else")) ) then
		fbSemanticModelFailAt("invalid next IF arm")
		exit sub
	end if
	hIfBoundary(*observed)
	hIfArmEnd(*observed)
	dim as longint header = iif(observed->if_single, 0, fbSemanticModelCurrentStatement( ))
	dim as LEX_LOCATION source = lexGetCurrentLocation( )
	hIfArmBegin(*observed, role, header, source)
end sub

sub fbSemanticModelIfEnd( byval construct as longint )
	dim as SEMANTIC_SOURCE_COMPOUND ptr observed = hIfObservation(construct)
	if( observed = NULL ) then exit sub
	if( observed->if_owner <= 0 ) then fbSemanticModelFailAt("IF arm mode is unavailable"): exit sub
	hIfBoundary(*observed)
	hIfArmEnd(*observed)
	dim as string key = "if-end:" + fbSemanticModelNumber(construct)
	dim as string value = fbSemanticModelNumber(observed->if_arm) + TABCHAR + fbSemanticModelNumber(abs(observed->if_else))
	hIfFact(*observed, key, value, construct, "if-end")
end sub

sub fbSemanticModelIfTransfer( byval construct as longint, byval label as FBSYMBOL ptr )
	dim as SEMANTIC_SOURCE_COMPOUND ptr observed = hIfObservation(construct)
	if( observed = NULL ) then exit sub
	dim as longint target = fbSemanticModelSymbolId(label)
	if( (target <= 0) or (observed->if_open = FALSE) or (observed->if_items >= SEMANTIC_IF_MAX_ITEMS) ) then
		fbSemanticModelFailAt("invalid IF numeric-label transfer")
		exit sub
	end if
	observed->if_items += 1
	dim as string arm = fbSemanticModelNumber(observed->if_arm)
	dim as string item = fbSemanticModelNumber(observed->if_items)
	dim as string key = "if-arm-transfer:" + fbSemanticModelNumber(construct) + ":" + arm + ":" + item
	dim as string value = fbSemanticModelNumber(target)
	hIfFact(*observed, key, value, construct, "if-arm-transfer:" + arm + ":" + item)
end sub

'' -------------------------------------------------------------------------
'' Accepted SELECT CASE grammar inputs
'' -------------------------------------------------------------------------

'' Keep parser alternatives before branch lowering consumes their ASTs. Clause
'' ordinals belong to the actual SELECT stack, including nested and expanded
'' statements. A separate end receipt makes missing clauses distinguishable
'' from a short complete selection. This state is owned by the parser thread.
private function hSelectObservation( byval construct as longint ) as SEMANTIC_SOURCE_COMPOUND ptr
	if( fbSemanticModelFullEnabled( ) = FALSE ) then return NULL
	if( lex.ctx->semantic_probe ) then return NULL
	if( (construct = 0) orelse (semantic_compound_depth = 0) orelse (hCurrentCompound( ) <> construct) ) then
		fbSemanticModelFailAt("invalid select observation owner")
		return NULL
	end if
	return @semantic_compounds[semantic_compound_depth - 1]
end function

sub fbSemanticModelSelectInput( byval construct as longint, byval expression as longint, byval storage as FBSYMBOL ptr, byval is_const as integer )
	dim as SEMANTIC_SOURCE_COMPOUND ptr observed = hSelectObservation(construct)
	if( observed = NULL ) then exit sub
	if( (observed->select_owner <> 0) orelse (expression <= 0) orelse (storage = NULL) ) then
		fbSemanticModelFailAt("invalid select input")
		exit sub
	end if
	dim as longint owner = fbSemanticModelSymbolId(parser.currproc)
	if( owner = 0 ) then owner = fbSemanticModelSymbolId(@symbGetGlobalNamespc( ))
	dim as longint variable = fbSemanticModelSymbolId(storage)
	if( (owner = 0) orelse (variable = 0) ) then
		fbSemanticModelFailAt("unavailable select input identity")
		exit sub
	end if
	observed->select_owner = owner
	observed->select_is_const = (is_const <> 0)
	dim as string value = fbSemanticModelNumber(observed->statement) + TABCHAR + fbSemanticModelNumber(expression) + _
		TABCHAR + fbSemanticModelNumber(variable) + TABCHAR + iif(is_const, "constant", "normal")
	fbSemanticModelAppendProvenance("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(owner) + _
		TABCHAR + "select-case-input:" + fbSemanticModelNumber(construct) + TABCHAR + fbSemanticModelEscape(value))
end sub

sub fbSemanticModelSelectClause( byval construct as longint, byval is_else as integer, byval alternatives as integer )
	dim as SEMANTIC_SOURCE_COMPOUND ptr observed = hSelectObservation(construct)
	if( observed = NULL ) then exit sub
	if( (observed->select_owner = 0) or observed->select_else or (alternatives < 0) or _
		(observed->select_pending_lowering <> 0) or _
		(alternatives <> observed->select_alternatives) or ((alternatives = 0) <> (is_else <> 0)) ) then
		fbSemanticModelFailAt("invalid select clause")
		exit sub
	end if
	observed->select_clauses += 1
	observed->select_else = (is_else <> 0)
	dim as string value = fbSemanticModelNumber(construct) + TABCHAR + fbSemanticModelNumber(observed->select_clauses) + _
		TABCHAR + fbSemanticModelNumber(abs(is_else <> 0)) + TABCHAR + fbSemanticModelNumber(alternatives)
	fbSemanticModelAppendProvenance("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(observed->select_owner) + _
		TABCHAR + "select-case-clause:" + fbSemanticModelNumber(fbSemanticModelCurrentStatement( )) + TABCHAR + fbSemanticModelEscape(value))
	observed->select_alternatives = 0
end sub

sub fbSemanticModelSelectAlternative( byval construct as longint, byval ordinal as integer, byref kind as const string, byval operation as integer, byval first_expression as longint, byval last_expression as longint, byval is_last as integer )
	dim as SEMANTIC_SOURCE_COMPOUND ptr observed = hSelectObservation(construct)
	if( observed = NULL ) then exit sub
	if( (observed->select_owner = 0) or observed->select_else or (ordinal <> observed->select_alternatives + 1) or _
		(observed->select_pending_lowering <> 0) or _
		(first_expression <= 0) or ((kind <> "value") and (kind <> "range") and (kind <> "is")) or _
		((kind = "range") <> (last_expression > 0)) ) then
		fbSemanticModelFailAt("invalid select alternative")
		exit sub
	end if
	observed->select_alternatives = ordinal
	observed->select_pending_lowering = 1
	if( (observed->select_is_const = FALSE) and (kind = "range") ) then observed->select_pending_lowering = 2
	observed->select_next_bound = 1
	dim as string value = fbSemanticModelNumber(construct) + TABCHAR + kind + TABCHAR + fbSemanticModelNumber(operation) + _
		TABCHAR + fbSemanticModelNumber(first_expression) + TABCHAR + fbSemanticModelNumber(last_expression) + _
		TABCHAR + fbSemanticModelNumber(abs(is_last <> 0))
	fbSemanticModelAppendProvenance("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(observed->select_owner) + _
		TABCHAR + "select-case-alternative:" + fbSemanticModelNumber(fbSemanticModelCurrentStatement( )) + ":" + _
		fbSemanticModelNumber(ordinal) + TABCHAR + fbSemanticModelEscape(value))
end sub

'' IF and ELSEIF predicates must be captured before astBuildBranch inserts a
'' comparison, invokes a conversion or folds a constant branch. The statement
'' owner identifies the grammar role independently of any expression spelling.
sub fbSemanticModelIfCondition( byval expr as ASTNODE ptr )
	if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( lex.ctx->semantic_probe ) then exit sub
	dim as longint statement = fbSemanticModelCurrentStatement( )
	if( (semantic_statement_depth = 0) orelse (statement = 0) ) then
		fbSemanticModelFailAt("semantic-constructs.bas:if-condition-statement")
		exit sub
	end if
	dim as integer token = semantic_statements[semantic_statement_depth - 1].token
	if( (token <> FB_TK_IF) andalso (token <> FB_TK_ELSEIF) ) then
		fbSemanticModelFailAt("semantic-constructs.bas:if-condition-token")
		exit sub
	end if
	if( expr = NULL ) then
		fbSemanticModelFailAt("semantic-constructs.bas:if-condition-input")
		exit sub
	end if
	dim as longint expression_id = expr->semantic_expression
	dim as longint owner = fbSemanticModelSymbolId(parser.currproc)
	if( (expression_id <= 0) orelse (owner <= 0) ) then
		dim as LEX_LOCATION condition_end = lexGetLastLocation( )
		fbSemanticModelFailAt("semantic-constructs.bas:if-condition-owner expression=" + _
			fbSemanticModelNumber(expression_id) + " owner=" + fbSemanticModelNumber(owner) + _
			" class=" + fbSemanticModelNumber(expr->class) + " line=" + _
			fbSemanticModelNumber(condition_end.end_line))
		exit sub
	end if
	dim as string statement_text = fbSemanticModelNumber(statement)
	fbSemanticModelAppendProvenance("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(owner) + _
		TABCHAR + "if-condition-expression:" + statement_text + TABCHAR + fbSemanticModelNumber(expression_id))
	fbSemanticModelAppendProvenance("H" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(owner) + _
		TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(expression_id) + TABCHAR + _
		"if-condition" + TABCHAR + statement_text)
end sub

'' Branch lowering can consume a constant condition or replace its original
'' type with a comparison. Record the accepted input while it still exists.
'' Bare DO/LOOP statements retain zero explicitly; missing observations cannot
'' then be mistaken for intentionally unconditional grammar.

sub fbSemanticModelLoopCondition( byval expr as ASTNODE ptr, byref kind as const string )
	if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( lex.ctx->semantic_probe ) then exit sub
	dim as longint statement = fbSemanticModelCurrentStatement( )
	if( (semantic_statement_depth = 0) orelse (statement = 0) ) then
		fbSemanticModelFailAt("semantic-constructs.bas:235")
		exit sub
	end if
	dim as integer expected_token
	select case kind
	case "while": expected_token = FB_TK_WHILE
	case "do", "do-while", "do-until": expected_token = FB_TK_DO
	case "loop", "loop-while", "loop-until": expected_token = FB_TK_LOOP
	case else
		fbSemanticModelFailAt("semantic-constructs.bas:244")
		exit sub
	end select
	if( semantic_statements[semantic_statement_depth - 1].token <> expected_token ) then
		fbSemanticModelFailAt("semantic-constructs.bas:248")
		exit sub
	end if
	dim as longint expression_id = 0
	if( expr <> NULL ) then expression_id = expr->semantic_expression
	if( ((kind = "do") or (kind = "loop")) <> (expression_id = 0) ) then
		fbSemanticModelFailAt("semantic-constructs.bas:254")
		exit sub
	end if
	dim as longint owner = fbSemanticModelSymbolId(parser.currproc)
	if( owner = 0 ) then
		fbSemanticModelFailAt("semantic-constructs.bas:259")
		exit sub
	end if
	dim as string prefix = "K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(owner) + TABCHAR
	dim as string statement_text = fbSemanticModelNumber(statement)
	fbSemanticModelAppendProvenance(prefix + "loop-condition-kind:" + statement_text + TABCHAR + kind)
	fbSemanticModelAppendProvenance(prefix + "loop-condition-expression:" + statement_text + TABCHAR + fbSemanticModelNumber(expression_id))
	if( expression_id > 0 ) then
		fbSemanticModelAppendProvenance("H" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(owner) + _
			TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(expression_id) + TABCHAR + _
			"loop-condition" + TABCHAR + statement_text)
	end if
end sub

sub fbSemanticModelForCounter _
	( byval counter as FBSYMBOL ptr, byref source as LEX_LOCATION, byval declared_here as integer )
	if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( counter = NULL ) then exit sub
	if( semantic_statement_depth = 0 ) then
		fbSemanticModelFailAt("semantic-constructs.bas:278")
		exit sub
	end if
	if( semantic_statements[semantic_statement_depth - 1].token <> FB_TK_FOR ) then
		fbSemanticModelFailAt("semantic-constructs.bas:282")
		exit sub
	end if
	dim as longint statement = fbSemanticModelCurrentStatement( )
	dim as longint variable = fbSemanticModelSymbolId(counter)
	'' A variable can control several loops. Keep each accepted statement in
	'' its own optional property instead of refreshing away earlier uses.
	'' Generic symbol K keys and statement LOC/MR roles remain old-client safe.
	fbSemanticModelAppendProvenance("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(variable) + _
		TABCHAR + "for-counter:" + fbSemanticModelNumber(statement) + TABCHAR + iif(declared_here, "local", "existing"))
	'' Statement locations follow STE, as required by existing streaming readers.
	semantic_statements[semantic_statement_depth - 1].counter_observed = TRUE
	semantic_statements[semantic_statement_depth - 1].counter_source = source
	fbSemanticModelMacroOrigin("statement", statement, source.macro_identity, "for-counter")
end sub

'' Keep the selected STEP token separate from its value expression. A macro
'' or a continuation can place the clause and its value at different sites.
sub fbSemanticModelForStepSource( byref source as LEX_LOCATION )
	if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	dim as longint statement = fbSemanticModelCurrentStatement( )
	if( (semantic_statement_depth = 0) orelse (statement = 0) ) then
		fbSemanticModelFailAt("semantic-constructs.bas:304")
		exit sub
	end if
	if( semantic_statements[semantic_statement_depth - 1].token <> FB_TK_FOR ) then
		fbSemanticModelFailAt("semantic-constructs.bas:308")
		exit sub
	end if
	semantic_statements[semantic_statement_depth - 1].step_observed = TRUE
	semantic_statements[semantic_statement_depth - 1].step_source = source
	fbSemanticModelMacroOrigin("statement", statement, source.macro_identity, "for-step")
end sub

'' Start and TO expressions are converted to the counter type and can then be
'' destroyed. Retain the original typed input instead of reconstructing it from
'' generated counter assignments or a temporary holding the converted limit.
sub fbSemanticModelScalarForBound _
	( byval counter as FBSYMBOL ptr, byval expr as ASTNODE ptr, byref role as const string )
	if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( (counter = NULL) orelse (expr = NULL) ) then exit sub
	select case symbGetType(counter)
	case FB_DATATYPE_BYTE, FB_DATATYPE_UBYTE, FB_DATATYPE_SHORT, FB_DATATYPE_USHORT, _
	     FB_DATATYPE_INTEGER, FB_DATATYPE_UINT, FB_DATATYPE_LONG, FB_DATATYPE_ULONG, _
	     FB_DATATYPE_LONGINT, FB_DATATYPE_ULONGINT, _
	     FB_DATATYPE_INTEGER128, FB_DATATYPE_UINTEGER128, _
	     FB_DATATYPE_SINGLE, FB_DATATYPE_DOUBLE, FB_DATATYPE_ENUM
	case else
		exit sub
	end select
	dim as longint statement = fbSemanticModelCurrentStatement( )
	if( (semantic_statement_depth = 0) orelse (statement = 0) ) then
		fbSemanticModelFailAt("semantic-constructs.bas:332")
		exit sub
	end if
	if( (semantic_statements[semantic_statement_depth - 1].token <> FB_TK_FOR) or _
	    ((role <> "start") and (role <> "limit")) or (expr->semantic_expression <= 0) ) then
		fbSemanticModelFailAt("semantic-constructs.bas:337")
		exit sub
	end if
	fbSemanticModelAppendProvenance("K" + TABCHAR + "symbol" + TABCHAR + _
		fbSemanticModelNumber(fbSemanticModelSymbolId(counter)) + TABCHAR + _
		"for-" + role + "-expression:" + fbSemanticModelNumber(statement) + TABCHAR + _
		fbSemanticModelNumber(expr->semantic_expression))
end sub

'' Numerical FOR steps are adapted to the counter's width before lowering.
'' An unsigned counter still accepts a signed negative step. Consumers need
'' its original expression, rather than guessing a direction from counter type.
'' UDT iteration operators and pointer counters have separate grammar contracts.
'' Every accepted FOR owns one explicitness observation, including UDT counters
'' with constructor argument lists. Numeric STEP 1 need not be equivalent to
'' omitted STEP for an overloaded iterator, so this fact makes no such claim.
sub fbSemanticModelForStepStyle(byval counter as FBSYMBOL ptr, byval explicit_step as integer)
    if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
    if( (counter = NULL) orelse (semantic_statement_depth = 0) ) then
        fbSemanticModelFailAt("FOR step-style header has no counter or statement")
        exit sub
    end if
    dim as longint statement = fbSemanticModelCurrentStatement( )
    if( (statement <= 0) or _
        (semantic_statements[semantic_statement_depth - 1].token <> FB_TK_FOR) ) then
        fbSemanticModelFailAt("FOR step-style header ownership")
        exit sub
    end if
    fbSemanticModelAppendProvenance("K" + TABCHAR + "symbol" + TABCHAR + _
        fbSemanticModelNumber(fbSemanticModelSymbolId(counter)) + TABCHAR + _
        "for-header-step-explicit:" + fbSemanticModelNumber(statement) + TABCHAR + _
        iif(explicit_step, "1", "0"))
end sub

sub fbSemanticModelScalarForStep _
	( byval counter as FBSYMBOL ptr, byval expr as ASTNODE ptr, byval explicit_step as integer )
	if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( (counter = NULL) orelse (expr = NULL) ) then exit sub
	select case symbGetType(counter)
	case FB_DATATYPE_BYTE, FB_DATATYPE_UBYTE, FB_DATATYPE_SHORT, FB_DATATYPE_USHORT, _
	     FB_DATATYPE_INTEGER, FB_DATATYPE_UINT, FB_DATATYPE_LONG, FB_DATATYPE_ULONG, _
	     FB_DATATYPE_LONGINT, FB_DATATYPE_ULONGINT, _
	     FB_DATATYPE_INTEGER128, FB_DATATYPE_UINTEGER128, _
	     FB_DATATYPE_SINGLE, FB_DATATYPE_DOUBLE, FB_DATATYPE_ENUM
	case else
		exit sub
	end select
	dim as longint statement = fbSemanticModelCurrentStatement( )
	if( (semantic_statement_depth = 0) orelse (statement = 0) ) then
		fbSemanticModelFailAt("semantic-constructs.bas:363")
		exit sub
	end if
	if( semantic_statements[semantic_statement_depth - 1].token <> FB_TK_FOR ) then
		fbSemanticModelFailAt("semantic-constructs.bas:367")
		exit sub
	end if
	dim as longint expression_id = 0
	if( explicit_step ) then
		expression_id = expr->semantic_expression
		if( expression_id <= 0 ) then
			fbSemanticModelFailAt("semantic-constructs.bas:374")
			exit sub
		end if
	end if
	dim as string subject = "K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(fbSemanticModelSymbolId(counter)) + TABCHAR
	dim as string statement_text = fbSemanticModelNumber(statement)
	fbSemanticModelAppendProvenance(subject + "for-step-explicit:" + statement_text + TABCHAR + iif(explicit_step, "1", "0"))
	fbSemanticModelAppendProvenance(subject + "for-step-expression:" + statement_text + TABCHAR + fbSemanticModelNumber(expression_id))
end sub

'' The selected constant, when present, is what advances the counter. Floating
'' fractions can round to zero and wide integer steps can change direction when
'' converted. A logical E/C snapshot records that result without inventing a
'' source extent. Dynamic steps retain their selected type and a zero sentinel.
sub fbSemanticModelScalarForStepSelection _
	( byval counter as FBSYMBOL ptr, byval expr as ASTNODE ptr, byval dtype as integer )
	if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( counter = NULL ) then exit sub
    if( typeIsPtr(symbGetType(counter)) ) then
        dim as longint statement = fbSemanticModelCurrentStatement( )
        if( (statement <= 0) orelse (semantic_statement_depth = 0) ) then
            fbSemanticModelFailAt("pointer FOR step-style selection ownership")
            exit sub
        end if
        if( semantic_statements[semantic_statement_depth - 1].token <> FB_TK_FOR ) then
            fbSemanticModelFailAt("pointer FOR step-style selection outside FOR")
            exit sub
        end if
        '' Observe the actual converted constant before pointer iteration scales
        '' it by pointee size. Unknown dynamic values are not assumed to be one.
        dim as string unit_step = "unknown"
        if( expr <> NULL ) then
            if( (expr->class <> AST_NODECLASS_CONST) or (astGetFullType(expr) <> dtype) ) then
                fbSemanticModelFailAt("pointer FOR step-style selected constant")
                exit sub
            end if
            unit_step = iif(astConstGetVal(expr)->i = 1, "1", "0")
        end if
        fbSemanticModelAppendProvenance("K" + TABCHAR + "symbol" + TABCHAR + _
            fbSemanticModelNumber(fbSemanticModelSymbolId(counter)) + TABCHAR + _
            "for-pointer-step-unit:" + fbSemanticModelNumber(statement) + TABCHAR + unit_step)
        exit sub
    end if
	select case symbGetType(counter)
	case FB_DATATYPE_BYTE, FB_DATATYPE_UBYTE, FB_DATATYPE_SHORT, FB_DATATYPE_USHORT, _
	     FB_DATATYPE_INTEGER, FB_DATATYPE_UINT, FB_DATATYPE_LONG, FB_DATATYPE_ULONG, _
	     FB_DATATYPE_LONGINT, FB_DATATYPE_ULONGINT, _
	     FB_DATATYPE_INTEGER128, FB_DATATYPE_UINTEGER128, _
	     FB_DATATYPE_SINGLE, FB_DATATYPE_DOUBLE, FB_DATATYPE_ENUM
	case else
		exit sub
	end select
	dim as longint statement = fbSemanticModelCurrentStatement( )
	if( (statement = 0) orelse (semantic_statement_depth = 0) ) then
		fbSemanticModelFailAt("semantic-constructs.bas:401")
		exit sub
	end if
	if( semantic_statements[semantic_statement_depth - 1].token <> FB_TK_FOR ) then
		fbSemanticModelFailAt("semantic-constructs.bas:405")
		exit sub
	end if
	dim as longint expression_id = 0
	if( expr <> NULL ) then
		if( (expr->class <> AST_NODECLASS_CONST) or (astGetFullType(expr) <> dtype) ) then
			fbSemanticModelFailAt("semantic-constructs.bas:411")
			exit sub
		end if
		dim as LEX_LOCATION anchor = lexGetLastLocation( )
		anchor.is_physical = FALSE
		fbSemanticModelExportExpression(expr, anchor, anchor, 0, 0)
		expression_id = expr->semantic_expression
		if( expression_id <= 0 ) then
			fbSemanticModelFailAt("semantic-constructs.bas:419")
			exit sub
		end if
	end if
	dim as string prefix = "K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(fbSemanticModelSymbolId(counter)) + TABCHAR
	dim as string statement_text = fbSemanticModelNumber(statement)
	fbSemanticModelAppendProvenance(prefix + "for-step-selected-dtype:" + statement_text + TABCHAR + fbSemanticModelTypeNumber(culng(dtype)))
	fbSemanticModelAppendProvenance(prefix + "for-step-selected-expression:" + statement_text + TABCHAR + fbSemanticModelNumber(expression_id))
end sub

'' The parser folds the initial comparison after converting both bounds and
'' choosing STEP's sign. Observe that exact decision: source constant ordering
'' cannot account for narrow wrapping, enum storage or floating rounding.
'' Unknown means the parser emitted a runtime test. It is never a skip proof.
sub fbSemanticModelScalarForEntry( byval counter as FBSYMBOL ptr, byval entry_result as integer )
	if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( counter = NULL ) then exit sub
	select case symbGetType(counter)
	case FB_DATATYPE_BYTE, FB_DATATYPE_UBYTE, FB_DATATYPE_SHORT, FB_DATATYPE_USHORT, _
	     FB_DATATYPE_INTEGER, FB_DATATYPE_UINT, FB_DATATYPE_LONG, FB_DATATYPE_ULONG, _
	     FB_DATATYPE_LONGINT, FB_DATATYPE_ULONGINT, _
	     FB_DATATYPE_INTEGER128, FB_DATATYPE_UINTEGER128, _
	     FB_DATATYPE_SINGLE, FB_DATATYPE_DOUBLE, FB_DATATYPE_ENUM
	case else
		exit sub
	end select
	dim as longint statement = fbSemanticModelCurrentStatement( )
	if( (statement = 0) orelse (semantic_statement_depth = 0) ) then
		fbSemanticModelFailAt("scalar FOR entry has no statement")
		exit sub
	end if
	if( (semantic_statements[semantic_statement_depth - 1].token <> FB_TK_FOR) orelse _
	    (entry_result < -1) orelse (entry_result > 1) ) then
		fbSemanticModelFailAt("invalid scalar FOR entry decision")
		exit sub
	end if
	dim as string result_text = "unknown"
	if( entry_result = 0 ) then result_text = "skip"
	if( entry_result = 1 ) then result_text = "enter"
	fbSemanticModelAppendProvenance("K" + TABCHAR + "symbol" + TABCHAR + _
		fbSemanticModelNumber(fbSemanticModelSymbolId(counter)) + TABCHAR + _
		"for-entry-result:" + fbSemanticModelNumber(statement) + TABCHAR + result_text)
end sub

'' -------------------------------------------------------------------------
'' Selected CASE comparisons and constant-table conversions
'' -------------------------------------------------------------------------

'' Matching direction is supplied by the branch-lowering route. Negating a
'' relation in a consumer would lose the last-alternative behavior for NaN.
sub fbSemanticModelSelectComparison _
	( byval construct as longint, byval ordinal as integer, byval bound as integer, _
	  byval operation as integer, byval matches_on_jump as integer, byval generation as longint )
	dim as SEMANTIC_SOURCE_COMPOUND ptr observed = hSelectObservation(construct)
	if( observed = NULL ) then exit sub
	if( observed->select_is_const or (ordinal <> observed->select_alternatives) or _
		(observed->select_pending_lowering <= 0) or (bound <> observed->select_next_bound) or _
		(operation < AST_OP_EQ) or (operation > AST_OP_LE) ) then
		fbSemanticModelFailAt("invalid selected case comparison")
		exit sub
	end if
	dim as string operands = fbSemanticModelSelectOperandSnapshot(generation)
	if( len(operands) = 0 ) then exit sub
	dim as string value = fbSemanticModelNumber(construct) + TABCHAR + fbSemanticModelNumber(operation) + _
		TABCHAR + iif(matches_on_jump, "jump", "fallthrough") + TABCHAR + operands
	fbSemanticModelAppendProvenance("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(observed->select_owner) + _
		TABCHAR + "select-case-comparison:" + fbSemanticModelNumber(fbSemanticModelCurrentStatement( )) + ":" + _
		fbSemanticModelNumber(ordinal) + ":" + fbSemanticModelNumber(bound) + TABCHAR + fbSemanticModelEscape(value))
	observed->select_pending_lowering -= 1
	observed->select_next_bound += 1
end sub

'' cConstIntExprRanged supplies the actual conversion result as a 64-bit
'' unsigned bit pattern. Negative values must retain that representation:
'' passing them through the signed identity formatter would change the wire.
'' The parser's initial bias permits signed ranges crossing zero to wrap in
'' this unsigned space without asking the consumer to redo type promotion.
sub fbSemanticModelSelectConstant _
	( byval construct as longint, byval ordinal as integer, byval dtype as integer, _
	  byval first_value as ulongint, byval last_value as ulongint, byval bias as ulongint )
	dim as SEMANTIC_SOURCE_COMPOUND ptr observed = hSelectObservation(construct)
	if( observed = NULL ) then exit sub
	if( (observed->select_is_const = FALSE) or (ordinal <> observed->select_alternatives) or _
		(observed->select_pending_lowering <> 1) ) then
		fbSemanticModelFailAt("invalid selected case constant")
		exit sub
	end if
	dim as string value = fbSemanticModelNumber(construct) + TABCHAR + fbSemanticModelTypeNumber(culng(dtype)) + _
		TABCHAR + ltrim(str(first_value)) + TABCHAR + ltrim(str(last_value)) + TABCHAR + ltrim(str(bias))
	fbSemanticModelAppendProvenance("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(observed->select_owner) + _
		TABCHAR + "select-case-constant:" + fbSemanticModelNumber(fbSemanticModelCurrentStatement( )) + ":" + _
		fbSemanticModelNumber(ordinal) + TABCHAR + fbSemanticModelEscape(value))
	observed->select_pending_lowering = 0
end sub

sub fbSemanticModelSelectTable _
	( byval construct as longint, byval dtype as integer, byval storage as FBSYMBOL ptr, _
	  byval bias as ulongint, byval span as ulongint, byval count as integer )
	dim as SEMANTIC_SOURCE_COMPOUND ptr observed = hSelectObservation(construct)
	if( observed = NULL ) then exit sub
	if( storage = NULL ) then
		fbSemanticModelFailAt("selected case table is missing its storage symbol")
		exit sub
	end if
	if( (observed->select_is_const = FALSE) or observed->select_table_seen or _
		(observed->select_pending_lowering <> 0) or (count < 0) or _
		(count > FB_MAXJUMPTBSLOTS) or (span >= FB_MAXJUMPTBSLOTS) ) then
		fbSemanticModelFailAt("invalid selected case table")
		exit sub
	end if
	dim as string value = fbSemanticModelTypeNumber(culng(dtype)) + TABCHAR + fbSemanticModelTypeNumber(culng(symbGetFullType(storage))) + _
		TABCHAR + ltrim(str(bias)) + TABCHAR + ltrim(str(span)) + TABCHAR + fbSemanticModelNumber(count)
	fbSemanticModelAppendProvenance("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(observed->select_owner) + _
		TABCHAR + "select-case-table:" + fbSemanticModelNumber(construct) + TABCHAR + fbSemanticModelEscape(value))
	observed->select_table_seen = TRUE
end sub


'' -------------------------------------------------------------------------
'' QB raw DATA inputs and module closure
'' -------------------------------------------------------------------------

sub fbSemanticModelQbDataLiteral _
	( byref first as LEX_LOCATION, byref last as LEX_LOCATION, byval is_empty as integer )
	if( fbSemanticModelFullEnabled() = FALSE orelse lex.ctx->semantic_probe ) then exit sub
	if( semantic_statement_depth = 0 ) then fbSemanticModelFailAt("QB DATA input owner"): exit sub
	with semantic_statements[semantic_statement_depth - 1]
		if( .qb_data_literal_count >= SEMANTIC_IF_MAX_ITEMS ) then fbSemanticModelFailAt("QB DATA input limit"): exit sub
		.qb_data_literal_count += 1
		semantic_qb_data_input_total += 1
		dim as string ordinal = fbSemanticModelNumber(.qb_data_literal_count)
		dim as string kind = "unavailable"
		if( is_empty ) then
			kind = "empty"
		elseif( first.is_physical and last.is_physical and first.raw_valid and last.raw_valid ) then
			kind = "source"
			fbSemanticModelExportCoordinates("statement", .identity, "qb-data-literal:" + ordinal, first, last)
		end if
		'' QB accepts an entire comma-delimited item as string data, even
		'' without quotes. Do not invent expression identities or evaluate it.
		fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(.owner) + _
			TABCHAR + "qb-data-literal-input:" + fbSemanticModelNumber(.identity) + ":" + ordinal + TABCHAR + kind)
	end with
end sub

sub fbSemanticModelStringInputCounts()
	if( fbSemanticModelFullEnabled() = FALSE ) then exit sub
	dim as string prefix = "K" + TABCHAR + "symbol" + TABCHAR + _
		fbSemanticModelNumber(fbSemanticModelSymbolId(@symbGetGlobalNamespc())) + TABCHAR
	dim as string module_id = fbSemanticModelNumber(fbSemanticModelModuleIdentity())
	fbSemanticModelAppendDetail(prefix + "parsed-string-total:" + module_id + TABCHAR + fbSemanticModelNumber(semantic_string_input_total))
	fbSemanticModelAppendDetail(prefix + "qb-data-literal-total:" + module_id + TABCHAR + fbSemanticModelNumber(semantic_qb_data_input_total))
end sub

'' end of tooling/semantic-constructs.bas
