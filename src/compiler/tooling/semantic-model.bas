'' Project: FreeBASIC compiler - compiler semantic observations
'' -----------------------------------------
''
'' File: tooling/semantic-model.bas
''
'' Purpose:
''
''     Export semantic facts selected by the compiler with stable source ranges.
''
'' Responsibilities:
''
''     - export compiler-owned symbol, expression, and binding facts
''     - preserve source locations and validate export completion
''
'' This file intentionally does NOT contain:
''
''     - a second parser or semantic decisions independent of the compiler
''

'' Project: FreeBASIC Compiler
'' -------------------------
''
'' File: semantic-model.bas
''
'' Purpose:
''
''     Export versioned semantic facts from the compiler's resolved symbols
''     and typed abstract syntax trees for static-analysis consumers.
''
'' Responsibilities:
''
''     - write a transactional binary semantic sidecar with a descriptive header
''     - retain bounded expression facts under an explicit recovery footer
''     - preserve symbol identity, type, scope, and parent relationships
''     - serialize procedure AST nodes with source locations
''     - export implicit construction/destruction selections as anchored relationships
''     - reject incomplete output unless expression-only recovery is explicit
''     - export the bounded set of source files read by each compiler request
''     - release the output file and dynamic buffers at compiler shutdown
''
'' This file intentionally does NOT contain:
''
''     - source parsing or name resolution
''     - linter rules or diagnostics
''     - compiler command-line parsing
''
'' Resource ownership:
''
''     The sidecar file remains open from fbSemanticModelBegin() through
''     fbSemanticModelEnd(). Module buffers and symbol tables are released at the
''     end of the compiler invocation and reused only between modules. A failed
''     parse can commit only expression-only records through an explicit R tag.
#define FBC_SEMANTIC_BINARY_WRITER_ONLY
#include once "core/fbint.bi"
#include once "tooling/semantic-type-shapes.bi"
#include once "ast/ast.bi"
#include once "lexer/lex.bi"
#include once "parser/parser.bi"
#include once "symbols/symb.bi"
#include once "crt/mem.bi"
#include once "tooling/semantic-private.bi"
#include once "tooling/semantic-extra-facts.bi"
#include once "tooling/semantic-numeric-conversions.bi"
#include once "tooling/semantic-preprocessor.bi"
#include once "tooling/semantic-macros.bi"
declare sub fbSemanticModelNumberLiteralCounts()
declare sub fbSemanticModelConstantAtomCounts()
declare sub fbSemanticModelGroupInputCounts()
declare sub fbSemanticModelPointerAddressCounts()
declare sub fbSemanticModelStringInputCounts()
#include once "tooling/semantic-math-constant.bi"
declare sub fbSemanticModelMacroReplacementCounts()
#include once "tooling/semantic-coordinates.bi"
#include once "tooling/semantic-constructs.bi"
#include once "tooling/semantic-expressions.bi"
#include once "tooling/semantic-access.bi"
#include once "tooling/semantic-array-mutations.bi"
declare sub fbSemanticModelCaptureMacroAccess(byval reference as longint, byval symbolid as longint)
#include once "tooling/semantic-output.bi"
#include once "tooling/semantic-source.bi"
#include once "tooling/semantic-driver.bi"
#include once "tooling/semantic-data.bi"
#include once "tooling/semantic-emission-names.bi"
#include once "tooling/semantic-namespace-visibility.bi"
#include once "tooling/semantic-flags.bi"
#include once "tooling/semantic-layout.bi"
#include once "tooling/semantic-abi.bi"
#include once "tooling/semantic-backend-abi.bi"
#include once "tooling/semantic-call-abi.bi"
#include once "tooling/semantic-object-model.bi"
#include once "tooling/semantic-startup.bi"
#include once "tooling/semantic-declarations.bi"
#include once "tooling/semantic-object-operations.bi"
#include once "tooling/semantic-ir-flow.bi"
#include once "tooling/semantic-effects.bi"
#include once "tooling/semantic-blocks.bi"
#include once "tooling/semantic-lifetimes.bi"
#include once "tooling/semantic-temporaries.bi"
#include once "tooling/semantic-loads.bi"
#include once "tooling/semantic-source-file.bi"
#include once "tooling/semantic-diagnostics.bi"
#include once "tooling/semantic-recovery.bi"
#include once "tooling/semantic-intrinsics.bi"
#include once "tooling/semantic-resolution.bi"
#include once "tooling/semantic-lookup.bi"
#include once "tooling/semantic-filters.bi"
#include once "tooling/semantic-prototypes.bi"
#include once "tooling/semantic-procedure-state.bi"
#include once "tooling/semantic-tokens.bi"
#include once "tooling/semantic-extern.bi"
#include once "tooling/semantic-default-types.bi"
#include once "tooling/semantic-pragmas.bi"
#include once "tooling/semantic-evaluations.bi"
#include once "tooling/semantic-link.bi"
#include once "tooling/semantic-comments.bi"
#include once "tooling/semantic-variable-names.bi"
#include once "tooling/semantic-primitive-types.bi"
#include once "tooling/semantic-member-names.bi"
#include once "tooling/semantic-string-search.bi"
#include once "fbc-semantic-binary.bi"
#undef FBC_SEMANTIC_BINARY_WRITER_ONLY
'' -------------------------------------------------------------------------
'' Export limits and process-local module state
'' -------------------------------------------------------------------------

private const SEMANTIC_MODEL_SCHEMA = "27"
private const SEMANTIC_MODEL_MAX_SYMBOLS = 1000000
private const SEMANTIC_MODEL_MAX_DEPENDENCIES = 5000
private const SEMANTIC_MODEL_INITIAL_SYMBOL_INDEX_CAPACITY = 256
private const SEMANTIC_MODEL_MAX_SYMBOL_INDEX_CAPACITY = 2097152
private const SEMANTIC_MODEL_INITIAL_MODULE_BUFFER_CAPACITY = 8192
'' Large source roots can exceed 1 GiB of compact semantic records per module.
'' Keep staging finite and below signed 32-bit offsets.
private const SEMANTIC_MODEL_MAX_MODULE_BUFFER_BYTES = 1792 * 1024 * 1024
'' The FBLint root exceeded 3 Mi AST nodes. Keep a finite 4.5 Mi-node cap
'' aligned with the reader's identity-indexed analysis bound.
private const SEMANTIC_MODEL_MAX_NODES_PER_MODEL = 4718592
'' Symbol IDs span committed modules, so bound their model-wide identity space.
private const SEMANTIC_MODEL_MAX_SYMBOL_IDENTITIES = 4718592
private const SEMANTIC_MODEL_MAX_EXPRESSIONS_PER_MODEL = 1000000
private const SEMANTIC_MODEL_MAX_BINDINGS_PER_MODEL = 1000000
private const SEMANTIC_MODEL_MAX_IMPLICIT_CALLS_PER_MODEL = 1000000
'' Detail rows share the bounded transaction buffer. This 80 Mi-row cap matches
'' the reader's row ceiling while the finite byte cap remains the final bound.
private const SEMANTIC_MODEL_MAX_DETAILS_PER_MODEL = 83886080
private const SEMANTIC_MODEL_MAX_OPERATION_WRAPPER_DEPTH = 64
'' Keep one malformed or pathological procedure from expanding a sidecar without bound.
private const SEMANTIC_MODEL_MAX_CALL_SIGNATURE_BYTES = 1048576
private const SEMANTIC_MODEL_MAX_SOURCE_CONTEXTS = FB_MAXINCRECLEVEL + 1
private const SEMANTIC_MODEL_MAX_MEMORY_CONTEXT_DEPTH = 64

'' Compact bytes enter the existing module transaction immediately. Dictionary
'' checkpoints follow the same rollback boundaries as parser restarts and the
'' replacement of an adjacent expression observation.
private dim shared as FbcSemDictionary semantic_binary_dictionary
private dim shared as integer semantic_binary_text
private dim shared as long semantic_binary_module_checkpoint
private dim shared as long semantic_binary_expression_checkpoint
private dim shared as integer semantic_binary_volatile_input

sub fbSemanticModelTextFormat( )
	semantic_binary_text = TRUE
end sub

sub fbSemanticModelVolatileInput( )
	'' This flag is reset before every module; disabled exports need no work.
	semantic_binary_volatile_input = TRUE
end sub

private type SEMANTIC_MODEL_SYMBOL
	sym         as FBSYMBOL ptr
	identity    as ulongint
	state       as integer
	visit       as ulongint
	declared    as integer
	paramvarid  as longint
	alias_site_kind as integer
	alias_site_identity as longint
	alias_formal_identity as longint
	alias_needs_formal_point as integer
	initializerid as longint
	wide_prefix_exported as integer
	procedure_exported as integer
	declaration_name as zstring ptr
end type

private type SEMANTIC_MODEL_SYMBOL_SLOT
	identity    as ulongint
	id          as integer
end type

private type SEMANTIC_MODEL_NODEFRAME
	node        as ASTNODE ptr
	parentid    as longint
	nodeid      as longint
	edge        as integer
	ordinal     as longint
	temporary   as FBSYMBOL ptr
end type

private type SEMANTIC_MODEL_MEMORY_CONTEXT
	owner       as FBSYMBOL ptr
	kind        as integer
end type

dim shared as any ptr semantic_model_output
dim shared as integer semantic_model_file_open
dim shared as integer semantic_model_expressions_only
dim shared as integer semantic_model_bindings_only
dim shared as integer semantic_model_macro_provenance_enabled
dim shared as integer semantic_model_module_open
dim shared as integer semantic_model_module_failed
dim shared as integer semantic_model_any_failed
'' Observation identities are independent of serialized record counts. A
'' reduced model can retain an internal origin without emitting its records.
dim shared as longint semantic_model_observation_identity
'' Parser callbacks are a different observation phase from original-input and
'' selected-operand snapshots. Their ordered receipts compare native parsing
'' across modes without conflating extra full-model snapshots with results.
dim shared as longint semantic_model_last_exported_expression
dim shared as longint semantic_parser_observation_count
dim shared as string semantic_pending_parser_observations
const SEMANTIC_MODEL_MAX_PARSER_OBSERVATIONS = 4000000
private dim shared as string semantic_model_failure_reason
private dim shared as string semantic_model_failure_summary
'' One serial module owns this bounded count of parsed anonymous callback
'' types. Header snapshots retain occurrence counts even when types are interned.
private dim shared as longint semantic_callback_count
dim shared as integer semantic_model_recovery_module_count
dim shared as integer semantic_model_dependency_count
dim shared as integer semantic_model_dependencies_complete
dim shared as string semantic_model_dependencies(0 to SEMANTIC_MODEL_MAX_DEPENDENCIES - 1)
dim shared as string semantic_model_physical_sources(0 to SEMANTIC_MODEL_MAX_SOURCE_CONTEXTS - 1)
dim shared as integer semantic_model_source_remapped(0 to SEMANTIC_MODEL_MAX_SOURCE_CONTEXTS - 1)
dim shared as integer semantic_model_source_bound_valid
dim shared as integer semantic_model_source_bound_line
dim shared as integer semantic_model_source_bound_physical_line
dim shared as integer semantic_model_source_bound_columns
dim shared as string semantic_model_source_bound_file
dim shared as integer semantic_model_source_scan_valid
dim shared as integer semantic_model_source_scan_line
dim shared as integer semantic_model_source_scan_format
dim shared as longint semantic_model_source_scan_filepos
dim shared as string semantic_model_source_scan_file
dim shared as LEX_LOCATION semantic_model_active_expression_start
dim shared as LEX_LOCATION semantic_model_pending_scope_exit_source
dim shared as integer semantic_model_pending_scope_exit_valid
dim shared as longint semantic_model_pending_scope_exit_nonphysical
dim shared as longint semantic_model_active_expression_nonphysical
dim shared as string semantic_model_last_expression_fact
dim shared as string semantic_model_pending_expression_value
dim shared as string semantic_model_pending_expression_type
dim shared as integer semantic_model_pending_operator_override
dim shared as LEX_LOCATION semantic_model_pending_operator_start
dim shared as LEX_LOCATION semantic_model_pending_operator_end
dim shared as integer semantic_model_module_count
dim shared as string semantic_model_last_expression_shape
dim shared as integer semantic_model_last_expression_had_operator_override
dim shared as uinteger semantic_model_last_expression_buffer_start
dim shared as integer semantic_model_module_proc_count
dim shared as integer semantic_model_module_type_fact_count
dim shared as longint semantic_model_module_expression_count
dim shared as longint semantic_model_module_binding_count
dim shared as longint semantic_model_module_implicit_call_count
'' Constructor observations retain owners even when expanded token coordinates
'' cannot produce a legacy I row. This counter belongs to one serial module.
private dim shared as longint semantic_model_module_construction_count
private dim shared as longint semantic_model_module_temporary_construction_count
private dim shared as longint semantic_model_module_memory_application_count
private dim shared as integer semantic_model_memory_context_depth
private dim shared as SEMANTIC_MODEL_MEMORY_CONTEXT _
	semantic_model_memory_contexts(0 to SEMANTIC_MODEL_MAX_MEMORY_CONTEXT_DEPTH - 1)
dim shared as longint semantic_model_module_node_count
dim shared as longint semantic_model_argument_input_count, semantic_model_call_target_input_count
dim shared as integer semantic_model_proc_count
dim shared as integer semantic_model_total_symbol_count
dim shared as integer semantic_model_total_type_fact_count
dim shared as longint semantic_model_expression_count
dim shared as longint semantic_model_binding_count
dim shared as longint semantic_model_implicit_call_count
dim shared as longint semantic_model_node_count
dim shared as string semantic_model_filename
dim shared as string semantic_model_module_source
dim shared as ubyte ptr semantic_model_module_buffer
dim shared as uinteger semantic_model_module_buffer_len
dim shared as uinteger semantic_model_module_buffer_capacity
dim shared as integer semantic_model_symbol_count
dim shared as SEMANTIC_MODEL_SYMBOL ptr semantic_model_symbols
dim shared as integer semantic_model_symbol_capacity
dim shared as SEMANTIC_MODEL_SYMBOL_SLOT ptr semantic_model_symbol_index
dim shared as integer semantic_model_symbol_index_capacity
dim shared as ulongint semantic_model_next_symbol_identity
dim shared as ulongint semantic_model_visit
dim shared as longint semantic_model_detail_count
dim shared as longint semantic_model_module_detail_count
'' Reference MR tags share this exclusive bound with macro-access observers.
'' Their identity is independent of unrelated K/detail record ordinals.
const SEMANTIC_MODEL_MACRO_REFERENCE_LIMIT as longint = 1000000
dim shared as longint semantic_model_macro_reference_count
'' Count selected FIELD references independently of their surviving AST shape.
'' Reset for each serial module; no AST or lexer pointer is retained here.
dim shared as longint semantic_model_module_member_selection_count
'' Non-field members have their own closure; keep capability 115 field-only.
dim shared as longint semantic_model_module_nonfield_member_selection_count
'' WITH receiver and local counts close the explicit lifetime-transfer inputs.
private dim shared as longint semantic_model_module_with_receiver_count
private dim shared as longint semantic_model_module_with_receiver_local_count
'' Count successfully written PPB, PPD, PPE, PPT and ML records. These fixed
'' scalar slots belong to the serial module export, own no source pointers,
'' and remain inactive unless the client requests complete guard inputs.
dim shared as longint semantic_model_pp_event_counts(0 to 4)

'' The accepted builtin stream belongs to one serial module and is requested
'' separately from ordinary call bindings. Count quiet uses as well so loss of
'' an unselected observation cannot silently satisfy the closure contract.
dim shared as longint semantic_model_builtin_function_count
'' Assertion scopes are parser observations, independent of conditional branches.
dim shared as longint semantic_model_pp_assert_count
'' Module-local observation count, never used by compiler decisions.
dim shared as longint semantic_model_module_keyword_count

declare function hSemanticModelRangeFitsCurrentSourceLine _
	( _
		byref source_end as LEX_LOCATION _
	) as integer

'' -------------------------------------------------------------------------
'' Sidecar lifecycle state
'' -------------------------------------------------------------------------
'' Module state for the one active sidecar. The compiler serializes source
'' compilation, so this state is not shared between concurrent compiler jobs.

'' -------------------------------------------------------------------------
'' Record formatting and bounded module staging
'' -------------------------------------------------------------------------

private function hSemanticModelNumber(byval value as longint) as string
	'' Semantic rows contain tens of millions of integer fields in a large
	'' translation unit. STR adds a leading sign column and LTRIM then allocates
	'' a second string. Format the bounded decimal value once instead.
	'' Datatype fields convert through CULNG before reaching this formatter:
	'' their 32-bit invalid-type bit must not sign-extend on a 32-bit host.
	dim as zstring * 22 text
	dim as integer position = 21
	dim as integer negative = value < 0
	dim as ulongint magnitude
	text[position] = 0
	if( negative ) then
		'' Adding one before negation keeps LONGINT_MIN representable.
		magnitude = culngint(-(value + 1)) + 1
	else
		magnitude = culngint(value)
	end if
	do
		position -= 1
		text[position] = asc("0") + (magnitude mod 10)
		magnitude \= 10
	loop while( magnitude <> 0 )
	if( negative ) then
		position -= 1
		text[position] = asc("-")
	end if
	return *cast(zstring ptr, @text[position])
end function

sub fbSemanticModelFailAt(byref reason as const string)
	if( len(semantic_model_failure_reason) = 0 ) then
		semantic_model_failure_reason = reason
	end if
	fbSemanticModelFail( )
end sub

private function hSemanticModelHasSymbol(byval sym as FBSYMBOL ptr) as integer
	return (sym <> NULL) and (sym <> cast(FBSYMBOL ptr, INVALID))
end function

private function hSemanticModelEscape(byref value as const string) as string
	const HEXDIGITS = "0123456789ABCDEF"
	dim as integer i, bytevalue, output_position, output_length
	dim as string result
	dim as ubyte ptr result_bytes

	output_length = len(value)
	if( output_length > SEMANTIC_MODEL_MAX_MODULE_BUFFER_BYTES ) then
		fbSemanticModelFailAt("escaped field size limit")
		return ""
	end if

	for i = 1 to len(value)
		bytevalue = asc(mid(value, i, 1))
		if( (bytevalue < 32) or (bytevalue >= 127) or (bytevalue = 37) ) then
			if( output_length > SEMANTIC_MODEL_MAX_MODULE_BUFFER_BYTES - 2 ) then
				fbSemanticModelFailAt("escaped field size limit")
				return ""
			end if
			output_length += 2
		end if
	next

	result = space(output_length)
	if( len(result) <> output_length ) then
		fbSemanticModelFailAt("semantic-model.bas:245")
		return ""
	end if
	result_bytes = strptr(result)
	output_position = 1
	for i = 1 to len(value)
		bytevalue = asc(mid(value, i, 1))
		select case bytevalue
		case 0 to 31, 37, 127 to 255
			result_bytes[output_position - 1] = asc("%")
			result_bytes[output_position] = asc(mid(HEXDIGITS, _
				(bytevalue \ 16) + 1, 1))
			result_bytes[output_position + 1] = asc(mid(HEXDIGITS, _
				(bytevalue mod 16) + 1, 1))
			output_position += 3
		case else
			result_bytes[output_position - 1] = bytevalue
			output_position += 1
		end select
	next

	return left(result, output_position - 1)
end function


private sub hSemanticModelAppendBytes(byval source as const any ptr, _
	byval byte_count as uinteger)
	dim as uinteger required, required_storage
	dim as uinteger new_capacity
	dim as ubyte ptr resized_buffer

	if( (semantic_model_module_failed) or (byte_count = 0) ) then exit sub

	required = semantic_model_module_buffer_len + byte_count
	if( (required < semantic_model_module_buffer_len) or _
		(required > SEMANTIC_MODEL_MAX_MODULE_BUFFER_BYTES) ) then
		fbSemanticModelFailAt("module buffer size limit")
		exit sub
	end if
	required_storage = required + 1

	if( required_storage > semantic_model_module_buffer_capacity ) then
		new_capacity = semantic_model_module_buffer_capacity
		if( new_capacity = 0 ) then
			new_capacity = SEMANTIC_MODEL_INITIAL_MODULE_BUFFER_CAPACITY
		end if

		do while( new_capacity < required_storage )
			if( new_capacity > SEMANTIC_MODEL_MAX_MODULE_BUFFER_BYTES \ 2 ) then
				new_capacity = SEMANTIC_MODEL_MAX_MODULE_BUFFER_BYTES + 1
			else
				new_capacity *= 2
			end if
		loop

		resized_buffer = reallocate(semantic_model_module_buffer, new_capacity)
		if( resized_buffer = NULL ) then
			fbSemanticModelFailAt("module buffer allocation failed")
			exit sub
		end if

		semantic_model_module_buffer = resized_buffer
		semantic_model_module_buffer_capacity = new_capacity
	end if

	memcpy(semantic_model_module_buffer + semantic_model_module_buffer_len, source, _
		byte_count)
	semantic_model_module_buffer_len = required
	semantic_model_module_buffer[semantic_model_module_buffer_len] = 0
end sub

private sub hFlushParserObservations( )
	if( len(semantic_pending_parser_observations) = 0 ) then exit sub
	dim as string pending = semantic_pending_parser_observations
	semantic_pending_parser_observations = ""
	dim as integer position = 1
	do while( position <= len(pending) )
		dim as integer ending = instr(position, pending, chr(10))
		if( ending = 0 ) then
			fbSemanticModelFailAt("unterminated parser observation queue")
			exit sub
		end if
		fbSemanticModelAppendProvenance(mid(pending, position, ending - position))
		position = ending + 1
	loop
end sub

private sub hSemanticModelAppendLine(byref value as string)
	'' A non-expression record separates parser results and breaks adjacency.
	if( (len(value) < 2) or (left(value, 2) <> "E" + TABCHAR) ) then
		hFlushParserObservations( )
		if( len(semantic_model_pending_expression_type) > 0 ) then
			dim as string pending_type = semantic_model_pending_expression_type
			semantic_model_pending_expression_type = ""
			fbSemanticModelAppendDetail(pending_type)
		end if
		if( len(semantic_model_pending_expression_value) > 0 ) then
			'' A value belongs to the final adjacent E fact. Delay its C record
			'' until the parser's deduplication/replacement of that E is finished.
			dim as string pending_value = semantic_model_pending_expression_value
			semantic_model_pending_expression_value = ""
			fbSemanticModelAppendDetail(pending_value)
		end if
		semantic_model_last_expression_fact = ""
		semantic_model_last_expression_shape = ""
		semantic_model_last_expression_had_operator_override = FALSE
	end if
	dim as string line_text = value + NEWLINE
	if( (len(value) >= 2) and (left(value, 2) = "E" + TABCHAR) ) then
		semantic_model_last_expression_buffer_start = semantic_model_module_buffer_len
		semantic_binary_expression_checkpoint = semantic_binary_dictionary.count
	end if
	if( semantic_binary_text = FALSE ) then
		line_text = FbcSemEncodeRecord(semantic_binary_dictionary, value)
		if( len(line_text) = 0 ) then
			fbSemanticModelFailAt("binary semantic record encoding failed")
			exit sub
		end if
	end if

	hSemanticModelAppendBytes(strptr(line_text), len(line_text))
end sub

'' Metadata modules use the same transaction and limits as the core records.
'' No exporter may bypass staging or write directly to the sidecar.
function fbSemanticModelFullEnabled( ) as integer
	return abs(semantic_model_file_open and semantic_model_module_open and _
		(not semantic_model_expressions_only) and (not semantic_model_bindings_only) and _
		(not semantic_model_module_failed))
end function

function fbSemanticModelTypedExpressionsEnabled( ) as integer
	return abs(semantic_model_file_open and semantic_model_module_open and _
		(not semantic_model_bindings_only) and (not semantic_model_module_failed))
end function

function fbSemanticModelExpressionCheckpoint( ) as longint
	return semantic_model_expression_count + semantic_model_module_expression_count
end function

'' A TYPEOF/SIZEOF parser scope can contain folded casts and call arguments
'' whose original nodes have already disappeared. Expression IDs are issued
'' in parser order, so retain the whole accepted interval before its AST is
'' discarded. Nested scopes may repeat the same immutable marker. The range
'' receipt lets readers reject a partially retained observation group.
sub fbSemanticModelUnevaluatedQuery(byval checkpoint as longint, byref query_kind as const string)
	if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	dim as longint last_expression = fbSemanticModelExpressionCheckpoint( )
	if( (checkpoint < semantic_model_expression_count) or (checkpoint > last_expression) or _
		((query_kind <> "typeof") and (query_kind <> "sizeof")) ) then
		fbSemanticModelFailAt("invalid unevaluated query checkpoint")
		exit sub
	end if
	if( checkpoint = last_expression ) then exit sub
	dim as longint owner = fbSemanticModelSymbolId(@symbGetGlobalNamespc( ))
	dim as longint identity = fbSemanticModelNextDetailIdentity( )
	if( (owner = 0) or (identity = 0) ) then
		fbSemanticModelFailAt("unevaluated query identity is unavailable")
		exit sub
	end if
	for expression_id as longint = checkpoint + 1 to last_expression
		if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
		fbSemanticModelAppendDetail("K" + TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(expression_id) + _
			TABCHAR + "unevaluated-query-input" + TABCHAR + "1")
	next
	dim as string value = fbSemanticModelNumber(checkpoint + 1) + TABCHAR + _
		fbSemanticModelNumber(last_expression) + TABCHAR + query_kind
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(owner) + TABCHAR + _
		"unevaluated-query-range-" + fbSemanticModelNumber(identity) + TABCHAR + fbSemanticModelEscape(value))
end sub

'' A #assert consumes its expression during preprocessing. It can run while
'' a language statement is open, so neither a missing ST nor inherited OWN
'' identifies this scope. Retain paired native boundaries and a closed count.
'' Checkpoints count preceding E records; they are not expression identities.
function fbSemanticModelPPAssertBegin( ) as longint
	if( fbSemanticModelFullEnabled( ) = FALSE ) then return 0
	if( semantic_model_pp_assert_count >= SEMANTIC_MODEL_MAX_BINDINGS_PER_MODEL ) then
		fbSemanticModelFailAt("preprocessor assertion observation limit")
		return 0
	end if
	semantic_model_pp_assert_count += 1
	dim as string key = "pp-assert-input:" + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + _
		":" + fbSemanticModelNumber(semantic_model_pp_assert_count)
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + _
		fbSemanticModelNumber(fbSemanticModelSymbolId(@symbGetGlobalNamespc( ))) + TABCHAR + _
		key + TABCHAR + fbSemanticModelNumber(fbSemanticModelExpressionCheckpoint( )))
	return semantic_model_pp_assert_count
end function

sub fbSemanticModelPPAssertEnd( byval identity as longint )
	if( (identity = 0) or (fbSemanticModelFullEnabled( ) = FALSE) ) then exit sub
	if( (identity < 1) or (identity > semantic_model_pp_assert_count) ) then
		fbSemanticModelFailAt("invalid preprocessor assertion identity")
		exit sub
	end if
	dim as string key = "pp-assert-end:" + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + _
		":" + fbSemanticModelNumber(identity)
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + _
		fbSemanticModelNumber(fbSemanticModelSymbolId(@symbGetGlobalNamespc( ))) + TABCHAR + _
		key + TABCHAR + fbSemanticModelNumber(fbSemanticModelExpressionCheckpoint( )))
end sub

function fbSemanticModelMacroProvenanceEnabled( ) as integer
	return abs(semantic_model_file_open and semantic_model_macro_provenance_enabled)
end function

sub fbSemanticModelFail( )
	if( len(semantic_model_failure_summary) = 0 ) then
		dim as string reason = semantic_model_failure_reason
		if( len(reason) = 0 ) then reason = "export invariant or output failure"
		semantic_model_failure_summary = reason + _
			" buffer=" + hSemanticModelNumber(semantic_model_module_buffer_len) + "/" + _
			hSemanticModelNumber(SEMANTIC_MODEL_MAX_MODULE_BUFFER_BYTES) + _
			" symbols=" + hSemanticModelNumber(semantic_model_symbol_count) + "/" + _
			hSemanticModelNumber(SEMANTIC_MODEL_MAX_SYMBOLS) + _
			" nodes=" + hSemanticModelNumber(semantic_model_node_count + _
				semantic_model_module_node_count) + "/" + _
			hSemanticModelNumber(SEMANTIC_MODEL_MAX_NODES_PER_MODEL) + _
			" expressions=" + hSemanticModelNumber(semantic_model_expression_count + _
				semantic_model_module_expression_count) + "/" + _
			hSemanticModelNumber(SEMANTIC_MODEL_MAX_EXPRESSIONS_PER_MODEL) + _
			" bindings=" + hSemanticModelNumber(semantic_model_binding_count + _
				semantic_model_module_binding_count) + "/" + _
			hSemanticModelNumber(SEMANTIC_MODEL_MAX_BINDINGS_PER_MODEL) + _
			" implicit-calls=" + hSemanticModelNumber(semantic_model_implicit_call_count + _
				semantic_model_module_implicit_call_count) + "/" + _
			hSemanticModelNumber(SEMANTIC_MODEL_MAX_IMPLICIT_CALLS_PER_MODEL) + _
			" details=" + hSemanticModelNumber(semantic_model_detail_count + _
				semantic_model_module_detail_count) + "/" + _
			hSemanticModelNumber(SEMANTIC_MODEL_MAX_DETAILS_PER_MODEL)
	end if
	semantic_model_module_failed = TRUE
	semantic_model_any_failed = TRUE
end sub

function fbSemanticModelNumber(byval value as longint) as string
	return hSemanticModelNumber(value)
end function

function fbSemanticModelNextDetailIdentity( ) as longint
	if( semantic_model_observation_identity = &h7fffffffffffffffll ) then
		fbSemanticModelFailAt("observation identity overflow")
		return 0
	end if
	semantic_model_observation_identity += 1
	return semantic_model_observation_identity
end function

function fbSemanticModelModuleIdentity( ) as longint
	return semantic_model_module_count + 1
end function

function fbSemanticModelEscape(byref value as const string) as string
	return hSemanticModelEscape(value)
end function

'' The lexer supplies actual consumed tokens. Raw input coordinates avoid
'' #LINE remapping, and replacement text has no invented physical spacing.
'' One million receipts is a finite per-module bound in addition to the
'' exporter's existing transactional byte/detail limits.
sub fbSemanticModelConsumedKeyword(byval token as FBTOKEN ptr)
	if( fbSemanticExtraFactsEnabled(FB_SEMEXTRA_KEYWORDS) = FALSE ) then exit sub
	if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( (semantic_model_module_open = FALSE) or semantic_model_module_failed ) then exit sub
	select case token->class
	case FB_TKCLASS_KEYWORD, FB_TKCLASS_QUIRKWD, FB_TKCLASS_OPERATOR
	case else: exit sub
	end select
	if( (token->source.raw_valid = FALSE) or (token->source.source_context < 1) or _
		(token->source.macro_identity <> 0) ) then exit sub
	dim as integer firstchar = asc(token->text)
	if( ((firstchar < 65) or (firstchar > 90)) and _
		((firstchar < 97) or (firstchar > 122)) and (firstchar <> 95) ) then exit sub
	if( semantic_model_module_keyword_count >= 1000000 ) then
		fbSemanticModelFailAt("consumed keyword observation limit exceeded")
		exit sub
	end if
	semantic_model_module_keyword_count += 1
	dim as string payload = fbSemanticModelNumber(token->source.source_context) + ":" + _
		fbSemanticModelNumber(token->source.raw_start_line) + ":" + _
		fbSemanticModelNumber(token->source.raw_start_column) + ":" + _
		fbSemanticModelNumber(token->source.raw_end_line) + ":" + _
		fbSemanticModelNumber(token->source.raw_end_column) + ":" + _
		fbSemanticModelNumber(token->class) + ":" + fbSemanticModelNumber(token->id) + ":" + token->text
	dim as string row = "K" + TABCHAR + "symbol" + TABCHAR + _
		fbSemanticModelNumber(fbSemanticModelSymbolId(@symbGetGlobalNamespc( ))) + _
		TABCHAR + "consumed-keyword:" + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + ":" + _
		fbSemanticModelNumber(semantic_model_module_keyword_count) + TABCHAR + fbSemanticModelEscape(payload)
	fbSemanticModelAppendDetail(row)
	fbSemanticModelExportCoordinates("source-context", token->source.source_context, _
		"consumed-keyword:" + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + ":" + _
		fbSemanticModelNumber(semantic_model_module_keyword_count), token->source, token->source)
end sub

''
sub fbSemanticModelAppendDetail(byref value as string)
	if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	fbSemanticModelAppendProvenance(value)
end sub

sub fbSemanticModelQueueParserProvenance(byref value as const string)
	if( (semantic_model_file_open = FALSE) or (semantic_model_module_open = FALSE) or _
		semantic_model_module_failed ) then exit sub
	'' Parser callbacks can report metadata while the same completed AST is
	'' still unwinding through precedence layers. Delay these receipts with
	'' parser observations, so they cannot erase its refined source operator.
	'' The next non-expression record flushes the queue through normal checked
	'' staging. Reserve one byte for the private queue's line delimiter.
	if( len(value) >= SEMANTIC_MODEL_MAX_MODULE_BUFFER_BYTES - len(semantic_pending_parser_observations) ) then
		fbSemanticModelFailAt("parser observation queue limit exceeded")
		exit sub
	end if
	semantic_pending_parser_observations += value + chr(10)
end sub

sub fbSemanticModelAppendProvenance(byref value as const string)
	if( (semantic_model_file_open = FALSE) or (semantic_model_module_open = FALSE) or _
		semantic_model_module_failed ) then exit sub
	if( semantic_model_detail_count + semantic_model_module_detail_count >= _
		SEMANTIC_MODEL_MAX_DETAILS_PER_MODEL ) then
		fbSemanticModelFailAt("semantic-model.bas:410")
		exit sub
	end if
	dim as string record_text = value
	hSemanticModelAppendLine(record_text)
	if( semantic_model_module_failed = FALSE ) then
		semantic_model_module_detail_count += 1
		if( fbSemanticExtraFactsEnabled(FB_SEMEXTRA_PREPROCESSOR) and fbSemanticModelFullEnabled( ) and _
			fbSemanticModelMacroProvenanceEnabled( ) ) then
			dim as integer event_slot = -1
			select case left(value, instr(value, TABCHAR))
			case "PPB" + TABCHAR: event_slot = 0
			case "PPD" + TABCHAR: event_slot = 1
			case "PPE" + TABCHAR: event_slot = 2
			case "PPT" + TABCHAR: event_slot = 3
			case "ML" + TABCHAR: event_slot = 4
			end select
			'' Existing record limits bound every counter before its increment.
			if( event_slot >= 0 ) then semantic_model_pp_event_counts(event_slot) += 1
		end if
	end if
end sub

private function hSemanticModelReplaceLastExpressionFact(byref expression_fact as string) as integer
	if( (semantic_model_module_buffer = NULL) or _
		(semantic_model_last_expression_buffer_start >= semantic_model_module_buffer_len) or _
		(semantic_model_expression_count + semantic_model_module_expression_count <= 0) ) then
		return FALSE
	end if

	'' Keep the existing expression identity and replace only the staged E record.
	semantic_model_module_buffer_len = semantic_model_last_expression_buffer_start
	semantic_model_module_buffer[semantic_model_module_buffer_len] = 0
	FbcSemRollback(semantic_binary_dictionary, semantic_binary_expression_checkpoint)
	hSemanticModelAppendLine("E" + TABCHAR + _
		hSemanticModelNumber(semantic_model_expression_count + _
			semantic_model_module_expression_count) + TABCHAR + expression_fact)
	if( semantic_model_module_failed ) then return FALSE
	semantic_model_last_expression_fact = expression_fact
	return TRUE
end function

private sub hSemanticModelWriteDependencies( )
	for index as integer = 0 to semantic_model_dependency_count - 1
		dim as string line_text = "D" + TABCHAR + _
			hSemanticModelEscape(semantic_model_dependencies(index))
		if( semantic_binary_text ) then
			line_text += NEWLINE
		else
			line_text = FbcSemEncodeRecord(semantic_binary_dictionary, line_text)
		end if
		if( fbSemanticOutputWrite(semantic_model_output, strptr(line_text), len(line_text)) = 0 ) then
			fbSemanticModelFailAt("semantic-model.bas:441")
			exit sub
		end if
	next
end sub

sub fbSemanticModelProtectFile(byref filename as const string)
	if( (semantic_model_file_open = FALSE) or (len(filename) = 0) ) then exit sub
	if( fbSemanticOutputProtect(semantic_model_output, strptr(filename)) = 0 ) then fbSemanticModelFailAt("semantic-model.bas:449")
end sub

sub fbSemanticModelAddDependency(byref filename as string)
	fbSemanticDiagnosticsSource(filename)
	if( (semantic_model_file_open = FALSE) or (len(filename) = 0) ) then exit sub
	'' File protection remains active even after the public dependency limit.
	fbSemanticModelProtectFile(filename)
	for index as integer = 0 to semantic_model_dependency_count - 1
		if( semantic_model_dependencies(index) = filename ) then exit sub
	next
	if( semantic_model_dependency_count >= SEMANTIC_MODEL_MAX_DEPENDENCIES ) then
		semantic_model_dependencies_complete = FALSE
		exit sub
	end if
	semantic_model_dependencies(semantic_model_dependency_count) = filename
	semantic_model_dependency_count += 1
end sub

sub fbSemanticModelBeginSource(byref filename as string, byval depth as integer)
	if( semantic_model_file_open = FALSE ) then exit sub
	if( (depth < 0) or (depth >= SEMANTIC_MODEL_MAX_SOURCE_CONTEXTS) ) then exit sub
	semantic_model_physical_sources(depth) = filename
	semantic_model_source_remapped(depth) = FALSE
end sub

sub fbSemanticModelEndSource(byval depth as integer)
	if( semantic_model_file_open = FALSE ) then exit sub
	if( (depth < 0) or (depth >= SEMANTIC_MODEL_MAX_SOURCE_CONTEXTS) ) then exit sub
	semantic_model_physical_sources(depth) = ""
	semantic_model_source_remapped(depth) = FALSE
end sub

sub fbSemanticModelMarkSourceRemapped(byval depth as integer)
	fbSemanticLinkSourceRemapped(depth)
	if( semantic_model_file_open = FALSE ) then exit sub
	if( (depth < 0) or (depth >= SEMANTIC_MODEL_MAX_SOURCE_CONTEXTS) ) then exit sub
	semantic_model_source_remapped(depth) = TRUE
end sub

private function hSemanticModelLocationIsPhysical(byref source as LEX_LOCATION) as integer
	'' Generated resource and archive BASIC has observable byte positions,
	'' but cannot authorize user-source edits. Preincluded user headers keep
	'' their ordinary include contexts and physical source eligibility.
	if( (env.includerec = 0) and fbSemanticModelDriverGenerated( ) ) then return FALSE
	if( (source.is_physical = FALSE) or _
		(env.includerec < 0) or _
		(env.includerec >= SEMANTIC_MODEL_MAX_SOURCE_CONTEXTS) or _
		(semantic_model_source_remapped(env.includerec)) ) then
		return FALSE
	end if
	return abs(source.source_file = semantic_model_physical_sources(env.includerec))
end function

function fbSemanticModelLocationIsPhysical(byref source as LEX_LOCATION) as integer
	return hSemanticModelLocationIsPhysical(source)
end function

'' -------------------------------------------------------------------------
'' Compiler symbol and typed AST serialization
'' -------------------------------------------------------------------------

sub fbSemanticModelInitializeSymbol(byval sym as FBSYMBOL ptr)
	if( sym = NULL ) then exit sub
	if( sym->semantic_model_identity <> 0 ) then exit sub
	if( semantic_model_file_open = FALSE ) then exit sub
	if( semantic_model_next_symbol_identity = &hFFFFFFFFFFFFFFFFull ) then
		fbSemanticModelFailAt("symbol identity exhausted")
		exit sub
	end if
	semantic_model_next_symbol_identity += 1
	sym->semantic_model_identity = semantic_model_next_symbol_identity
end sub

sub fbSemanticModelAllocateSymbol(byval sym as FBSYMBOL ptr)
	if( sym = NULL ) then exit sub
	'' Both ordinary symbols and preliminary procedure headers use the same
	'' pool. Reset allocation identity and cleanup provenance on both paths.
	'' Completing a preliminary header must retain this fresh identity.
	sym->semantic_model_identity = 0
	sym->semantic_dtor_dependency = -1
	sym->semantic_dtor_start_line = 0
	sym->semantic_dtor_start_column = 0
	sym->semantic_dtor_end_line = 0
	sym->semantic_dtor_end_column = 0
	fbSemanticModelInitializeSymbol(sym)
end sub

private function hSemanticModelSymbolHash(byval identity as ulongint) as uinteger
	identity xor= identity shr 4
	identity xor= identity shr 13
	identity xor= identity shr 23
	identity xor= identity shr 37
	return cuint(identity)
end function

private function hSemanticModelGrowSymbolIndex(byval new_capacity as integer) as integer
	dim as SEMANTIC_MODEL_SYMBOL_SLOT ptr new_index
	dim as uinteger slot_index

	new_index = callocate(new_capacity, sizeof(SEMANTIC_MODEL_SYMBOL_SLOT))
	if( new_index = NULL ) then return FALSE

	for i as integer = 0 to semantic_model_symbol_count - 1
		slot_index = hSemanticModelSymbolHash(semantic_model_symbols[i].identity) and _
			(new_capacity - 1)
		while( new_index[slot_index].identity <> 0 )
			slot_index = (slot_index + 1) and (new_capacity - 1)
		wend
		new_index[slot_index].identity = semantic_model_symbols[i].identity
		new_index[slot_index].id = i + 1
	next

	if( semantic_model_symbol_index <> NULL ) then deallocate(semantic_model_symbol_index)
	semantic_model_symbol_index = new_index
	semantic_model_symbol_index_capacity = new_capacity
	return TRUE
end function

private function hSemanticModelEnsureSymbolIndex() as integer
	if( semantic_model_symbol_index_capacity = 0 ) then
		return hSemanticModelGrowSymbolIndex(SEMANTIC_MODEL_INITIAL_SYMBOL_INDEX_CAPACITY)
	end if

	if( (semantic_model_symbol_count + 1) * 2 >= _
		semantic_model_symbol_index_capacity ) then
		if( semantic_model_symbol_index_capacity >= _
			SEMANTIC_MODEL_MAX_SYMBOL_INDEX_CAPACITY ) then
			return FALSE
		end if
		return hSemanticModelGrowSymbolIndex(semantic_model_symbol_index_capacity * 2)
	end if

	return TRUE
end function

private function hSemanticModelFindSymbol(byval sym as FBSYMBOL ptr) as integer
	dim as uinteger slot_index
	dim as ulongint identity = sym->semantic_model_identity

	if( (identity = 0) or (semantic_model_symbol_index_capacity = 0) ) then return -1
	slot_index = hSemanticModelSymbolHash(identity) and _
		(semantic_model_symbol_index_capacity - 1)
	do while( semantic_model_symbol_index[slot_index].identity <> 0 )
		if( semantic_model_symbol_index[slot_index].identity = identity ) then
			return semantic_model_symbol_index[slot_index].id - 1
		end if
		slot_index = (slot_index + 1) and _
			(semantic_model_symbol_index_capacity - 1)
	loop

	return -1
end function

private function hSemanticModelSymbolId(byval sym as FBSYMBOL ptr) as longint
	dim as integer index
	dim as longint symbolid
	dim as longint subtypeid, parentid
	dim as uinteger slot_index
	dim as SEMANTIC_MODEL_SYMBOL ptr resized_symbols
	dim as string symbolname

	if( hSemanticModelHasSymbol(sym) = FALSE ) then
		return 0
	end if
	if( sym->semantic_model_identity = 0 ) then
		fbSemanticModelInitializeSymbol(sym)
		if( sym->semantic_model_identity = 0 ) then return 0
	end if

	index = hSemanticModelFindSymbol(sym)
	if( index >= 0 ) then
		if( semantic_model_symbols[index].state <> 0 ) then
			return semantic_model_total_symbol_count + index + 1
		end if
	else
		if( semantic_model_total_symbol_count + semantic_model_symbol_count >= _
			SEMANTIC_MODEL_MAX_SYMBOL_IDENTITIES ) then
			fbSemanticModelFailAt("symbol identity limit")
			return 0
		end if
		if( semantic_model_symbol_count >= SEMANTIC_MODEL_MAX_SYMBOLS ) then
			fbSemanticModelFailAt("symbol count limit")
			return 0
		end if
		if( hSemanticModelEnsureSymbolIndex() = FALSE ) then
			fbSemanticModelFailAt("symbol index capacity or allocation failure")
			return 0
		end if

		if( semantic_model_symbol_count >= semantic_model_symbol_capacity ) then
			if( semantic_model_symbol_capacity = 0 ) then
				resized_symbols = callocate(128, _
					sizeof(SEMANTIC_MODEL_SYMBOL))
				if( resized_symbols = NULL ) then
					fbSemanticModelFailAt("symbol table allocation failed")
					return 0
				end if
			else
				resized_symbols = reallocate(semantic_model_symbols, _
					(semantic_model_symbol_capacity * 2 + 16) * sizeof(SEMANTIC_MODEL_SYMBOL))
				if( resized_symbols = NULL ) then
					fbSemanticModelFailAt("symbol table allocation failed")
					return 0
				end if
			end if

			semantic_model_symbols = resized_symbols
			if( semantic_model_symbol_capacity = 0 ) then
				semantic_model_symbol_capacity = 128
			else
				semantic_model_symbol_capacity = (semantic_model_symbol_capacity * 2) + 16
			end if
		end if

		index = semantic_model_symbol_count
		semantic_model_symbols[index].sym = sym
		semantic_model_symbols[index].identity = sym->semantic_model_identity
		semantic_model_symbols[index].state = 0
		semantic_model_symbols[index].visit = 0
		semantic_model_symbols[index].declared = FALSE
		semantic_model_symbols[index].paramvarid = 0
		semantic_model_symbols[index].alias_site_kind = 0
		semantic_model_symbols[index].alias_site_identity = 0
		semantic_model_symbols[index].alias_formal_identity = 0
		semantic_model_symbols[index].alias_needs_formal_point = 0
		semantic_model_symbols[index].initializerid = 0
		semantic_model_symbols[index].wide_prefix_exported = FALSE
		semantic_model_symbols[index].procedure_exported = FALSE
		semantic_model_symbols[index].declaration_name = NULL
		semantic_model_symbol_count += 1

		slot_index = hSemanticModelSymbolHash(sym->semantic_model_identity) and _
			(semantic_model_symbol_index_capacity - 1)
		while( semantic_model_symbol_index[slot_index].identity <> 0 )
			slot_index = (slot_index + 1) and _
				(semantic_model_symbol_index_capacity - 1)
		wend
		semantic_model_symbol_index[slot_index].identity = sym->semantic_model_identity
		semantic_model_symbol_index[slot_index].id = index + 1
	end if

	symbolid = semantic_model_total_symbol_count + index + 1

	'' Mark before resolving the parent/type links because UDTs and nested
	'' namespaces can refer back to a symbol already being serialized.
	semantic_model_symbols[index].state = 1
	subtypeid = hSemanticModelSymbolId(sym->subtype)
	'' FBSYMBOL.parent describes anonymous UDT layout. Lexical ownership is
	'' the owner of the symbol table, including procedure and scope tables.
	parentid = 0
	if( sym->symtb <> NULL ) then
		if( sym->symtb->owner <> sym ) then parentid = hSemanticModelSymbolId(sym->symtb->owner)
	end if

	if( sym->id.name <> NULL ) then
		symbolname = *sym->id.name
	end if

	hSemanticModelAppendLine("S" + TABCHAR + hSemanticModelNumber(symbolid) + TABCHAR + _
		hSemanticModelEscape(symbolname) + TABCHAR + hSemanticModelNumber(sym->class) + TABCHAR + _
		fbSemanticModelTypeNumber(culng(sym->typ)) + TABCHAR + hSemanticModelNumber(subtypeid) + TABCHAR + _
		hSemanticModelNumber(sym->scope) + TABCHAR + hSemanticModelNumber(sym->attrib) + TABCHAR + _
		hSemanticModelNumber(sym->pattrib) + TABCHAR + hSemanticModelNumber(sym->lgt) + TABCHAR + _
		hSemanticModelNumber(sym->ofs) + TABCHAR + hSemanticModelNumber(parentid))
	semantic_model_symbols[index].state = 2

	return symbolid
end function

function fbSemanticModelSymbolId(byval sym as FBSYMBOL ptr) as longint
	'' Driver diagnostics can arrive after fbEnd() has freed parser symbols.
	'' Bindings-only mode must honor the same module lifetime as full mode.
	if( semantic_model_module_open = FALSE ) then return 0
	if( (fbSemanticModelFullEnabled( ) = FALSE) and _
		(semantic_model_bindings_only = FALSE) ) then return 0
	return hSemanticModelSymbolId(sym)
end function

function fbSemanticModelClaimWideLiteralPrefix( byval sym as FBSYMBOL ptr ) as integer
	if( fbSemanticModelFullEnabled( ) = FALSE ) then return FALSE
	dim as integer index = hSemanticModelFindSymbol(sym)
	if( index < 0 ) then
		fbSemanticModelFailAt("wide literal prefix lacks its symbol identity")
		return FALSE
	end if
	'' Live payload loading and final symbol traversal can snapshot one literal
	'' repeatedly. Its target prefix is immutable within this module/backend;
	'' publish it once while allowing the ordinary symbol flags to change.
	if( semantic_model_symbols[index].wide_prefix_exported ) then return FALSE
	semantic_model_symbols[index].wide_prefix_exported = TRUE
	return TRUE
end function

function fbSemanticModelNextVisit( ) as ulongint
	if( semantic_model_visit = &hFFFFFFFFFFFFFFFFull ) then
		fbSemanticModelFailAt("semantic-model.bas:711")
		return 0
	end if
	semantic_model_visit += 1
	return semantic_model_visit
end function

function fbSemanticModelVisitSymbol(byval sym as FBSYMBOL ptr, byval visit as ulongint) as integer
	if( (visit = 0) or (fbSemanticModelSymbolId(sym) = 0) ) then return FALSE
	dim as integer index = hSemanticModelFindSymbol(sym)
	if( index < 0 ) then return FALSE
	if( semantic_model_symbols[index].visit = visit ) then return FALSE
	semantic_model_symbols[index].visit = visit
	return TRUE
end function

function fbSemanticModelSymbolOrigin(byval sym as FBSYMBOL ptr) as string
	if( symbGetIsRTL(sym) ) then return "runtime"
	dim as integer index = hSemanticModelFindSymbol(sym)
	if( index >= 0 ) then
		if( semantic_model_symbols[index].declared ) then return "source"
	end if
	return "compiler"
end function

sub fbSemanticModelMarkDeclared(byval sym as FBSYMBOL ptr)
	if( fbSemanticModelSymbolId(sym) = 0 ) then exit sub
	dim as integer index = hSemanticModelFindSymbol(sym)
	if( index >= 0 ) then semantic_model_symbols[index].declared = TRUE
end sub

sub fbSemanticModelExportOverrideMarker(byval proc as FBSYMBOL ptr, byval written_override as integer)
	if( (fbSemanticModelFullEnabled( ) = FALSE) or (proc = NULL) ) then exit sub
	dim as longint symbolid = fbSemanticModelSymbolId(proc)
	if( symbolid = 0 ) then exit sub
	'' K properties are extensible. Missing observations in older producers
	'' mean unknown, not false. This receipt belongs to the TYPE declaration;
	'' bodies and compiler-generated members add no spelling evidence.
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(symbolid) + _
		TABCHAR + "written-override" + TABCHAR + iif(written_override, "1", "0"))
end sub

sub fbSemanticModelSetDeclarationName(byval sym as FBSYMBOL ptr, byval declared_name as const zstring ptr)
	if( (fbSemanticModelFullEnabled( ) = FALSE) or (sym = NULL) or (declared_name = NULL) ) then exit sub
	if( fbSemanticModelSymbolId(sym) = 0 ) then exit sub
	dim as integer index = hSemanticModelFindSymbol(sym)
	if( index < 0 ) then exit sub
	dim as integer bytes = len(*declared_name)
	if( bytes > FB_MAXNAMELEN ) then
		fbSemanticModelFailAt("semantic-model.bas:760")
		exit sub
	end if
	if( semantic_model_symbols[index].declaration_name = NULL ) then
		semantic_model_symbols[index].declaration_name = allocate(bytes + 1)
		if( semantic_model_symbols[index].declaration_name = NULL ) then
			fbSemanticModelFailAt("semantic-model.bas:766")
			exit sub
		end if
		*semantic_model_symbols[index].declaration_name = *declared_name
	end if
	dim as string declaration_text = *declared_name
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(fbSemanticModelSymbolId(sym)) + _
		TABCHAR + "declaration-name" + TABCHAR + fbSemanticModelEscape(declaration_text))
end sub

function fbSemanticModelDeclarationName(byval sym as FBSYMBOL ptr) as string
	if( sym = NULL ) then return ""
	if( sym->id.name <> NULL ) then return *sym->id.name
	dim as integer index = hSemanticModelFindSymbol(sym)
	if( index < 0 ) then return ""
	if( semantic_model_symbols[index].declaration_name <> NULL ) then return *semantic_model_symbols[index].declaration_name
	return ""
end function

private function hSemanticModelExportDeclaration(byval sym as FBSYMBOL ptr, byref source as LEX_LOCATION, _
	byref role as const string, byref declared_name as const string) as longint
	if( (fbSemanticModelFullEnabled( ) = FALSE) or (sym = NULL) ) then return 0
	if( (source.start_line < 1) or (source.end_line < source.start_line) or _
		((source.end_line = source.start_line) and (source.end_column <= source.start_column)) ) then return 0
	fbSemanticModelMarkDeclared(sym)
	dim as longint symbolid = fbSemanticModelSymbolId(sym)
	if( symbolid = 0 ) then return 0
	dim as longint occurrence = semantic_model_detail_count + semantic_model_module_detail_count + 1
	fbSemanticModelAppendDetail("DCL" + TABCHAR + fbSemanticModelNumber(occurrence) + _
		TABCHAR + fbSemanticModelNumber(symbolid) + TABCHAR + role + TABCHAR + fbSemanticModelEscape(declared_name) + _
		TABCHAR + fbSemanticModelNumber(hSemanticModelLocationIsPhysical(source)) + _
		TABCHAR + fbSemanticModelEscape(source.source_file) + TABCHAR + fbSemanticModelNumber(source.start_line) + _
		TABCHAR + fbSemanticModelNumber(source.start_column) + TABCHAR + fbSemanticModelNumber(source.end_line) + _
		TABCHAR + fbSemanticModelNumber(source.end_column) + TABCHAR + fbSemanticModelNumber(semantic_model_module_count + 1) + _
		TABCHAR + fbSemanticModelNumber(parser.stmt.cnt))
	fbSemanticModelBindContext("declaration", occurrence)
	fbSemanticModelAssociateStatement("declaration", occurrence)
	fbSemanticModelMacroOrigin("declaration", occurrence, source.macro_identity, "name")
	fbSemanticModelExportCoordinates("declaration", occurrence, "range", source, source)
	dim as longint sourceid = fbSemanticModelCurrentSource( )
	if( sourceid > 0 ) then
		fbSemanticModelAppendProvenance("ORIG" + TABCHAR + "declaration" + TABCHAR + _
			fbSemanticModelNumber(occurrence) + TABCHAR + fbSemanticModelNumber(sourceid))
	end if
	fbSemanticModelAcceptedDeclaration(sym, "declaration", occurrence)
	return occurrence
end function

sub fbSemanticModelExportDeclaration(byval sym as FBSYMBOL ptr, byref source as LEX_LOCATION, _
	byref role as const string, byref declared_name as const string)
	hSemanticModelExportDeclaration(sym, source, role, declared_name)
	if( (fbSemanticModelFullEnabled( ) = FALSE) or (sym = NULL) ) then exit sub
	if( role <> "procedure-prototype" ) then exit sub
	'' A wholly expanded prototype can have no usable DCL range. Its selected
	'' symbol still belongs to an observed source statement, whose MR/MI records
	'' identify the real macro invocation. Preserve that relation independently
	'' of editable coordinates. Repeated declarations retain separate keys.
	dim as longint symbolid = fbSemanticModelSymbolId(sym)
	dim as longint statement = fbSemanticModelCurrentStatement( )
	if( (symbolid = 0) or (statement = 0) ) then
		fbSemanticModelFailAt("semantic-model.bas:825")
		exit sub
	end if
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(symbolid) + _
		TABCHAR + "procedure-prototype-statement-" + fbSemanticModelNumber(statement) + TABCHAR + fbSemanticModelNumber(statement))
end sub

function fbSemanticModelExportParameterDeclaration(byval sym as FBSYMBOL ptr, _
	byref name_site as LEX_LOCATION, byref formal_first as LEX_LOCATION, _
	byref role as const string, byref declared_name as const string) as longint
	'' Named parameters retain their original DCL/name range and publication
	'' order. Unnamed prototypes and varargs have a written first token, not a
	'' fabricated identifier. Return the occurrence instead of hidden last-ID state.
	dim as longint identity
	if( fbSemanticModelFullEnabled( ) ) then
		dim as integer previous_index = hSemanticModelFindSymbol(sym)
		if( previous_index >= 0 ) then
			semantic_model_symbols[previous_index].alias_formal_identity = 0
			semantic_model_symbols[previous_index].alias_needs_formal_point = FALSE
		end if
	end if
	if( name_site.start_line > 0 ) then
		identity = hSemanticModelExportDeclaration(sym, name_site, role, declared_name)
	else
		identity = hSemanticModelExportDeclaration(sym, formal_first, role, declared_name)
	end if
	'' The caller retains its returned occurrence for formal span publication.
	'' This owner-keyed cache separately anchors a following typedef observation;
	'' it is not a global last-ID guess shared by unrelated declarations.
	if( identity > 0 ) then
		dim as integer index = hSemanticModelFindSymbol(sym)
		if( index >= 0 ) then semantic_model_symbols[index].alias_formal_identity = identity
	end if
	function = identity
end function

'' -------------------------------------------------------------------------
'' Original declaration grammar choices
'' -------------------------------------------------------------------------

'' Native source declaration lists are independent from the older scalar
'' declaration-type groups. Field lists and REDIM targets have distinct
'' grammar and cannot be reconstructed from symbol order or source commas.
private dim shared as longint semantic_native_list_count
private dim shared as longint semantic_source_signature_count

function fbSemanticModelNativeListBegin(byval owner as FBSYMBOL ptr, _
	byref kind as const string, byref source as LEX_LOCATION) as longint
	if( fbSemanticExtraFactsEnabled(FB_SEMEXTRA_DECLARATORS) = FALSE ) then return 0
	if( fbSemanticModelFullEnabled( ) = FALSE ) then return 0
	if( owner = NULL ) then owner = @symbGetGlobalNamespc( )
	dim as longint statement = fbSemanticModelCurrentStatement( )
	if( (statement <= 0) or ((kind <> "field") and (kind <> "redim") and (kind <> "storage")) ) then
		fbSemanticModelFailAt("native declarator list ownership")
		return 0
	end if
	dim as longint identity = fbSemanticModelNextDetailIdentity( )
	dim as longint ownerid = fbSemanticModelSymbolId(owner)
	dim as string role = "native-list:" + fbSemanticModelNumber(identity)
	dim as string payload = fbSemanticModelNumber(statement) + TABCHAR + kind + _
		TABCHAR + fbSemanticModelNumber(fbSemanticModelCurrentSource( ))
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(ownerid) + _
		TABCHAR + role + TABCHAR + fbSemanticModelEscape(payload))
	fbSemanticModelExportCoordinates("source-context", fbSemanticModelCurrentSource( ), role, source, source)
	fbSemanticModelMacroOrigin("symbol", ownerid, source.macro_identity, role)
	semantic_native_list_count += 1
	return identity
end function

sub fbSemanticModelNativeListInput(byval identity as longint, byval owner as FBSYMBOL ptr, _
	byval ordinal as integer, byval sym as FBSYMBOL ptr, byref written_type as const string, _
	byval is_declaration as integer, byref source as LEX_LOCATION)
	if( identity = 0 ) then exit sub
	if( owner = NULL ) then owner = @symbGetGlobalNamespc( )
	if( (ordinal < 1) or (sym = NULL) ) then
		fbSemanticModelFailAt("native declarator list input")
		exit sub
	end if
	dim as longint ownerid = fbSemanticModelSymbolId(owner)
	dim as string role = "native-list-input:" + fbSemanticModelNumber(identity) + ":" + fbSemanticModelNumber(ordinal)
	dim as string payload = fbSemanticModelNumber(fbSemanticModelSymbolId(sym)) + TABCHAR + written_type + _
		TABCHAR + iif(is_declaration, "1", "0") + TABCHAR + fbSemanticModelNumber(fbSemanticModelCurrentSource( ))
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(ownerid) + _
		TABCHAR + role + TABCHAR + fbSemanticModelEscape(payload))
	'' A resize expression can have no identifier token (for example p->a).
	'' Only an actual declaration promises a written-name origin here.
	if( is_declaration ) then
		fbSemanticModelExportCoordinates("source-context", fbSemanticModelCurrentSource( ), role, source, source)
		fbSemanticModelMacroOrigin("symbol", ownerid, source.macro_identity, role)
	end if
end sub

sub fbSemanticModelNativeListEnd(byval identity as longint, byval owner as FBSYMBOL ptr, byval count as integer)
	if( identity = 0 ) then exit sub
	if( owner = NULL ) then owner = @symbGetGlobalNamespc( )
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(fbSemanticModelSymbolId(owner)) + _
		TABCHAR + "native-list-end:" + fbSemanticModelNumber(identity) + TABCHAR + fbSemanticModelNumber(count))
end sub

function fbSemanticModelSourceSignatureBegin(byval proc as FBSYMBOL ptr) as longint
	if( fbSemanticExtraFactsEnabled(FB_SEMEXTRA_DECLARATORS) = FALSE ) then return 0
	if( fbSemanticModelFullEnabled( ) = FALSE ) then return 0
	if( (proc = NULL) or (fbSemanticModelCurrentStatement( ) <= 0) ) then
		fbSemanticModelFailAt("source signature ownership")
		return 0
	end if
	dim as longint identity = fbSemanticModelNextDetailIdentity( )
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(fbSemanticModelSymbolId(proc)) + _
		TABCHAR + "source-signature:" + fbSemanticModelNumber(identity) + TABCHAR + _
		fbSemanticModelNumber(fbSemanticModelCurrentStatement( )))
	semantic_source_signature_count += 1
	return identity
end function

sub fbSemanticModelSourceSignatureInput(byval identity as longint, byval proc as FBSYMBOL ptr, _
	byval ordinal as integer, byval param as FBSYMBOL ptr)
	if( identity = 0 ) then exit sub
	if( (proc = NULL) or (param = NULL) or (ordinal < 1) ) then
		fbSemanticModelFailAt("source signature formal input")
		exit sub
	end if
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(fbSemanticModelSymbolId(proc)) + _
		TABCHAR + "source-signature-input:" + fbSemanticModelNumber(identity) + ":" + fbSemanticModelNumber(ordinal) + _
		TABCHAR + fbSemanticModelNumber(fbSemanticModelSymbolId(param)))
end sub

sub fbSemanticModelSourceSignatureEnd(byval identity as longint, byval proc as FBSYMBOL ptr, byval count as integer)
	if( identity = 0 ) then exit sub
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(fbSemanticModelSymbolId(proc)) + _
		TABCHAR + "source-signature-end:" + fbSemanticModelNumber(identity) + TABCHAR + fbSemanticModelNumber(count))
end sub

private sub hSemanticModelFinishNativeLists( )
	if( fbSemanticExtraFactsEnabled(FB_SEMEXTRA_DECLARATORS) = FALSE ) then exit sub
	if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	dim as string prefix = "K" + TABCHAR + "symbol" + TABCHAR + _
		fbSemanticModelNumber(fbSemanticModelSymbolId(@symbGetGlobalNamespc( ))) + TABCHAR
	fbSemanticModelAppendDetail(prefix + "native-list-count:" + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + _
		TABCHAR + fbSemanticModelNumber(semantic_native_list_count))
	fbSemanticModelAppendDetail(prefix + "source-signature-count:" + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + _
		TABCHAR + fbSemanticModelNumber(semantic_source_signature_count))
end sub

'' end of native declarator observations

function fbSemanticModelDeclarationGroup(byval token as integer, byref owner as longint) as longint
	owner = 0
	if( fbSemanticModelFullEnabled( ) = FALSE ) then return 0
	dim as string kind
	select case token
	case FB_TK_DIM: kind = "dim"
	case FB_TK_STATIC: kind = "static"
	case FB_TK_COMMON: kind = "common"
	case FB_TK_EXTERN: kind = "extern"
	case FB_TK_CONST: kind = "const"
	case FB_TK_VAR: kind = "var"
	case else: return 0
	end select
	owner = fbSemanticModelSymbolId(parser.currproc)
	if( owner = 0 ) then owner = fbSemanticModelSymbolId(@symbGetGlobalNamespc( ))
	dim as longint statement = fbSemanticModelCurrentStatement( )
	if( (owner = 0) or (statement = 0) ) then
		fbSemanticModelFailAt("unavailable declaration group owner")
		return 0
	end if
	'' Publishing the opening receipt reserves its detail identity before a
	'' callback type or initializer recursively enters another parser routine.
	dim as longint groupid = fbSemanticModelNextDetailIdentity( )
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(owner) + _
		TABCHAR + "declaration-type-group:" + fbSemanticModelNumber(groupid) + TABCHAR + _
		fbSemanticModelEscape(fbSemanticModelNumber(statement) + TABCHAR + kind))
	return groupid
end function

'' Project: FreeBASIC compiler - declaration initializer provenance
'' File: declaration-initializer.fragment.bas
'' Purpose: Preserve parser-owned initializer expression intervals and roots.
'' Responsibilities: Exact copy/reference mode, subject, source and ownership.
'' This file intentionally does NOT classify shadows or add executable reads.

function fbSemanticModelInitializerDetailCheckpoint() as longint
    '' Macro reference roles use their own dense occurrence identities.
    '' The initializer interval must use that counter, not detail row IDs.
    return semantic_model_macro_reference_count
end function

sub fbSemanticModelDeclarationInitializer(byval subject as FBSYMBOL ptr, byref kind as const string, _
    byval first_checkpoint as longint, byval last_checkpoint as longint, byval root_expression as longint, _
    byval first_binding as longint, byval last_binding as longint, byval first_detail as longint, byval last_detail as longint)
    if( fbSemanticModelFullEnabled() = FALSE ) then exit sub
    if( fbSemanticModelMacroProvenanceEnabled() = FALSE ) then exit sub
    if( lex.ctx->semantic_probe or (subject = NULL) ) then exit sub
    if( subject->class <> FB_SYMBCLASS_VAR ) then exit sub
    if( fbSemanticModelSymbolOrigin(subject) <> "source" ) then exit sub
    if( (kind <> "copy") and (kind <> "reference") ) then
        fbSemanticModelFailAt("unknown declaration initializer kind"): exit sub
    end if
    '' Expression identities are issued in parser order. The checkpoints
    '' enclose one initializer, not its DIM bounds or another declarator.
    if( (first_checkpoint < semantic_model_expression_count) or _
        (last_checkpoint < first_checkpoint) or _
        (last_checkpoint > fbSemanticModelExpressionCheckpoint()) ) then
        fbSemanticModelFailAt("declaration initializer expression interval is invalid"): exit sub
    end if
    if( (first_binding < semantic_model_binding_count) or (last_binding < first_binding) or _
        (last_binding > fbSemanticModelBindingCount()) or (first_detail < 0) or _
        (last_detail < first_detail) or (last_detail > fbSemanticModelInitializerDetailCheckpoint()) ) then
        fbSemanticModelFailAt("declaration initializer reference interval is invalid"): exit sub
    end if
    dim as longint binding_begin, binding_end, detail_begin, detail_end
    if( last_binding > first_binding ) then binding_begin = first_binding + 1: binding_end = last_binding
    if( last_detail > first_detail ) then detail_begin = first_detail + 1: detail_end = last_detail
    dim as longint first_expression, last_expression
    if( last_checkpoint > first_checkpoint ) then
        first_expression = first_checkpoint + 1: last_expression = last_checkpoint
    end if
    if( (root_expression <> 0) and _
        ((root_expression < first_expression) or (root_expression > last_expression)) ) then
        fbSemanticModelFailAt("declaration initializer root is outside its interval"): exit sub
    end if
    dim as longint identity = fbSemanticModelSymbolId(subject)
    dim as longint owner = fbSemanticModelSymbolId(@symbGetGlobalNamespc())
    dim as longint statement = fbSemanticModelCurrentStatement(), source = fbSemanticModelCurrentSource()
    if( (identity <= 0) or (owner <= 0) or (statement <= 0) or (source <= 0) ) then
        fbSemanticModelFailAt("declaration initializer subject or owner is unavailable"): exit sub
    end if
    dim as string payload = kind + TABCHAR + fbSemanticModelNumber(statement) + TABCHAR + fbSemanticModelNumber(source) + _
        TABCHAR + fbSemanticModelNumber(first_expression) + TABCHAR + fbSemanticModelNumber(last_expression) + _
        TABCHAR + fbSemanticModelNumber(root_expression) + TABCHAR + fbSemanticModelNumber(binding_begin) + _
        TABCHAR + fbSemanticModelNumber(binding_end) + TABCHAR + fbSemanticModelNumber(detail_begin) + TABCHAR + fbSemanticModelNumber(detail_end)
    fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(identity) + _
        TABCHAR + "declaration-initializer" + TABCHAR + fbSemanticModelEscape(payload))
    fbSemanticModelAppendDetail("H" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(owner) + _
        TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(identity) + TABCHAR + "declaration-initializer" + TABCHAR + "0")
end sub
'' end of declaration-initializer.fragment.bas


'' Project: FreeBASIC compiler - written type structure
'' File: type-shape-observer.fragment.bas
'' Purpose: Stage native type grammar observations inside semantic-model.bas.
'' Responsibilities: Serial frames, accepted parentage and counted closure.
'' This file intentionally does NOT contain: complexity weights or lint policy.
'' -------------------------------------------------------------------------
'' Native written type structure
'' -------------------------------------------------------------------------
'' The parser is serial. Frames describe cSymbolType calls, including ignored
'' expression/alias contexts, so their callback parameters cannot leak into the
'' declaration set. Only actual declaration entries attach to callback parents.
'' Named aliases remain leaves even when their resolved dtype is a callback.
'' No weight or threshold belongs in these compiler observations.
const SEMANTIC_TYPE_SHAPE_DEPTH_LIMIT as integer = 64
const SEMANTIC_TYPE_SHAPE_LIMIT as longint = 1000000
type SEMANTIC_TYPE_SHAPE_FRAME
	as longint identity, root, parent, statement, sourceid, children
	as LEX_LOCATION first
	as string kind
	as integer collected, pointers, array_type, explicit_convention, foreign_language, generated
end type
dim shared as SEMANTIC_TYPE_SHAPE_FRAME semantic_type_shapes(1 to SEMANTIC_TYPE_SHAPE_DEPTH_LIMIT)
dim shared as integer semantic_type_shape_depth, semantic_type_shape_pending, semantic_type_shape_array
dim shared as longint semantic_type_shape_count, semantic_type_shape_array_count
dim shared as longint semantic_type_shape_last_root, semantic_type_shape_last_statement

sub fbSemanticModelResetTypeShapes()
	dim as SEMANTIC_TYPE_SHAPE_FRAME empty_frame
	for slot as integer = 1 to SEMANTIC_TYPE_SHAPE_DEPTH_LIMIT
		semantic_type_shapes(slot) = empty_frame
	next
	semantic_type_shape_depth = 0
	semantic_type_shape_pending = FALSE
	semantic_type_shape_array = FALSE
	semantic_type_shape_count = 0
	semantic_type_shape_array_count = 0
	semantic_type_shape_last_root = 0
	semantic_type_shape_last_statement = 0
end sub

sub fbSemanticModelTypeShapeDeclaration(byval is_array as integer)
	if( fbSemanticExtraFactsEnabled(FB_SEMEXTRA_TYPE_SHAPES) = FALSE ) then exit sub
	if( fbSemanticModelFullEnabled() = FALSE ) then exit sub
	if( lex.ctx->semantic_probe ) then exit sub
	if( semantic_type_shape_pending ) then
		fbSemanticModelFailAt("written type declaration entry was not consumed")
		exit sub
	end if
	semantic_type_shape_pending = TRUE
	semantic_type_shape_array = (is_array <> FALSE)
end sub

function fbSemanticModelTypeShapeBegin(byref source as LEX_LOCATION) as integer
	if( fbSemanticExtraFactsEnabled(FB_SEMEXTRA_TYPE_SHAPES) = FALSE ) then return 0
	dim as integer is_declaration = semantic_type_shape_pending
	dim as integer is_array = semantic_type_shape_array
	semantic_type_shape_pending = FALSE
	semantic_type_shape_array = FALSE
	if( fbSemanticModelFullEnabled() = FALSE ) then return 0
	if( fbSemanticModelMacroProvenanceEnabled() = FALSE ) then return 0
	if( lex.ctx->semantic_probe ) then return 0
	if( fbSemanticModelCurrentStatement() = 0 ) then return 0
	if( semantic_type_shape_depth >= SEMANTIC_TYPE_SHAPE_DEPTH_LIMIT ) then
		fbSemanticModelFailAt("written type nesting exceeds its bound")
		return 0
	end if
	dim as integer parent_slot = semantic_type_shape_depth
	semantic_type_shape_depth += 1
	dim as SEMANTIC_TYPE_SHAPE_FRAME empty_frame
	semantic_type_shapes(semantic_type_shape_depth) = empty_frame
	with semantic_type_shapes(semantic_type_shape_depth)
		.first = source
		.kind = "named"
		.statement = fbSemanticModelCurrentStatement()
		.sourceid = fbSemanticModelCurrentSource()
		.array_type = abs(is_array)
		.generated = abs(source.macro_identity <> 0)
		if( parent_slot = 0 ) then
			.collected = is_declaration
		elseif( is_declaration and (semantic_type_shapes(parent_slot).kind = "callback") ) then
			.collected = semantic_type_shapes(parent_slot).collected
			if( .collected ) then
				.parent = semantic_type_shapes(parent_slot).identity
				.root = semantic_type_shapes(parent_slot).root
				semantic_type_shapes(parent_slot).children += 1
			end if
		end if
		if( .collected ) then
			.identity = fbSemanticModelNextDetailIdentity()
			if( .parent = 0 ) then .root = .identity
			'' The detail identity is a stream position, not an incrementing
			'' allocator. Reserve this opening row before recursive parsing.
			dim as string opening = fbSemanticModelNumber(.root) + TABCHAR + fbSemanticModelNumber(.parent) + _
				TABCHAR + fbSemanticModelNumber(.statement) + TABCHAR + fbSemanticModelNumber(.sourceid)
			fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + _
				fbSemanticModelNumber(fbSemanticModelSymbolId(@symbGetGlobalNamespc())) + TABCHAR + _
				"type-shape-open:" + fbSemanticModelNumber(.identity) + TABCHAR + fbSemanticModelEscape(opening))
		end if
	end with
	return semantic_type_shape_depth
end function

sub fbSemanticModelTypeShapeKind(byval handle as integer, byref kind as const string)
	if( handle = 0 ) then exit sub
	if( handle <> semantic_type_shape_depth ) then
		fbSemanticModelFailAt("written type frame is stale")
		exit sub
	end if
	semantic_type_shapes(handle).kind = kind
end sub

sub fbSemanticModelTypeShapeConvention(byval handle as integer, byval is_explicit as integer, byval foreign_language as integer)
	if( handle = 0 ) then exit sub
	if( handle <> semantic_type_shape_depth ) then
		fbSemanticModelFailAt("written callback frame is stale")
		exit sub
	end if
	semantic_type_shapes(handle).explicit_convention = abs(is_explicit <> FALSE)
	semantic_type_shapes(handle).foreign_language = abs(foreign_language <> FALSE)
end sub

sub fbSemanticModelTypeShapePointers(byval handle as integer, byval written_count as integer)
	if( handle = 0 ) then exit sub
	if( (handle <> semantic_type_shape_depth) or (written_count < 0) or (written_count > FB_DT_PTRLEVELS) ) then
		fbSemanticModelFailAt("written pointer count is invalid")
		exit sub
	end if
	semantic_type_shapes(handle).pointers = written_count
end sub

sub fbSemanticModelTypeShapeEnd(byval handle as integer, byval accepted as integer, byref source as LEX_LOCATION)
	if( handle = 0 ) then exit sub
	if( handle <> semantic_type_shape_depth ) then
		fbSemanticModelFailAt("written type frames close out of order")
		exit sub
	end if
	with semantic_type_shapes(handle)
		.generated or= abs(source.macro_identity <> 0)
		if( .collected ) then
			if( (accepted = FALSE) or (semantic_type_shape_count >= SEMANTIC_TYPE_SHAPE_LIMIT) or _
				(.statement < 1) or (.sourceid < 1) ) then
				fbSemanticModelFailAt("written declaration type is incomplete or exceeds its bound")
			else
				semantic_type_shape_count += 1
				dim as string role = "type-shape-input:" + fbSemanticModelNumber(.identity)
				dim as string payload = fbSemanticModelNumber(.root) + TABCHAR + fbSemanticModelNumber(.parent) + TABCHAR + _
					fbSemanticModelNumber(.statement) + TABCHAR + fbSemanticModelNumber(.sourceid) + TABCHAR + .kind + TABCHAR + _
					fbSemanticModelNumber(.pointers) + TABCHAR + fbSemanticModelNumber(.array_type) + TABCHAR + _
					fbSemanticModelNumber(.explicit_convention) + TABCHAR + fbSemanticModelNumber(.foreign_language) + TABCHAR + _
					fbSemanticModelNumber(.children) + TABCHAR + fbSemanticModelNumber(.generated) + TABCHAR + _
					fbSemanticModelNumber(semantic_type_shape_count)
				dim as longint owner = fbSemanticModelSymbolId(@symbGetGlobalNamespc())
				fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(owner) + TABCHAR + role + TABCHAR + fbSemanticModelEscape(payload))
				'' A physical type can end inside a generated child. That mixed
			'' range has no contiguous source extent, but its first token is
			'' still an authoritative diagnostic anchor. It is not an edit range.
			if( (.first.macro_identity = 0) and (source.macro_identity <> 0) ) then
				fbSemanticModelExportCoordinates("source-context", .sourceid, role, .first, .first)
			else
				fbSemanticModelExportCoordinates("source-context", .sourceid, role, .first, source)
			end if
				fbSemanticModelMacroOrigin("symbol", owner, .first.macro_identity, role)
				if( .parent = 0 ) then
					semantic_type_shape_last_root = .identity
					semantic_type_shape_last_statement = .statement
				end if
			end if
		end if
		if( (.parent > 0) and (handle > 1) ) then semantic_type_shapes(handle - 1).generated or= .generated
	end with
	semantic_type_shape_depth -= 1
end sub

sub fbSemanticModelTypeShapeArray(byval dimensions as integer)
	if( fbSemanticExtraFactsEnabled(FB_SEMEXTRA_TYPE_SHAPES) = FALSE ) then exit sub
	if( fbSemanticModelFullEnabled() = FALSE ) then exit sub
	if( fbSemanticModelMacroProvenanceEnabled() = FALSE ) then exit sub
	if( lex.ctx->semantic_probe ) then exit sub
	if( (dimensions = 0) or (semantic_type_shape_last_root = 0) or _
		(semantic_type_shape_last_statement <> fbSemanticModelCurrentStatement()) ) then exit sub
	if( (dimensions < -1) or (dimensions > FB_MAXARRAYDIMS) or _
		(semantic_type_shape_array_count >= SEMANTIC_TYPE_SHAPE_LIMIT) ) then
		fbSemanticModelFailAt("written array type use exceeds its bound")
		exit sub
	end if
	semantic_type_shape_array_count += 1
	dim as string role = "type-shape-array:" + fbSemanticModelNumber(fbSemanticModelNextDetailIdentity())
	dim as string payload = fbSemanticModelNumber(semantic_type_shape_last_root) + TABCHAR + _
		fbSemanticModelNumber(semantic_type_shape_last_statement) + TABCHAR + fbSemanticModelNumber(fbSemanticModelCurrentSource()) + _
		TABCHAR + fbSemanticModelNumber(dimensions) + TABCHAR + fbSemanticModelNumber(semantic_type_shape_array_count)
	dim as longint owner = fbSemanticModelSymbolId(@symbGetGlobalNamespc())
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(owner) + TABCHAR + role + TABCHAR + fbSemanticModelEscape(payload))
end sub

sub fbSemanticModelFinishTypeShapes()
	if( fbSemanticExtraFactsEnabled(FB_SEMEXTRA_TYPE_SHAPES) = FALSE ) then exit sub
	if( fbSemanticModelFullEnabled() = FALSE ) then exit sub
	if( fbSemanticModelMacroProvenanceEnabled() = FALSE ) then exit sub
	if( (semantic_type_shape_depth <> 0) or semantic_type_shape_pending ) then
		fbSemanticModelFailAt("written type frame remains open at module finish")
		exit sub
	end if
	dim as string owner = fbSemanticModelNumber(fbSemanticModelSymbolId(@symbGetGlobalNamespc()))
	dim as string moduleid = fbSemanticModelNumber(fbSemanticModelModuleIdentity())
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + owner + TABCHAR + _
		"accepted-type-shape-count:" + moduleid + TABCHAR + fbSemanticModelNumber(semantic_type_shape_count))
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + owner + TABCHAR + _
		"accepted-type-shape-array-count:" + moduleid + TABCHAR + fbSemanticModelNumber(semantic_type_shape_array_count))
end sub


sub fbSemanticModelDeclarationType(byval groupid as longint, byval owner as longint, _
	byval ordinal as integer, byval sym as FBSYMBOL ptr, byref written_type as const string, _
	byval initializer_kind as integer, byref source as LEX_LOCATION)
	if( groupid = 0 ) then exit sub
	if( (sym = NULL) or (ordinal < 1) or (owner = 0) ) then
		fbSemanticModelFailAt("unavailable declaration input")
		exit sub
	end if
	dim as string role = "declaration-type-input:" + fbSemanticModelNumber(groupid) + ":" + fbSemanticModelNumber(ordinal)
	dim as longint symbolid = fbSemanticModelSymbolId(sym)
	dim as string payload = fbSemanticModelNumber(symbolid) + TABCHAR + written_type + TABCHAR + _
		fbSemanticModelNumber(initializer_kind) + TABCHAR + fbSemanticModelNumber(fbSemanticModelCurrentSource( ))
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(owner) + TABCHAR + role + TABCHAR + _
		fbSemanticModelEscape(payload))
	fbSemanticModelDeclarationOrder(symbolid, owner, groupid, ordinal, fbSemanticModelCurrentStatement( ), fbSemanticModelCurrentSource( ))
	'' This is the actual identifier token, including its suffix when present.
	'' Expanded tokens retain a macro origin instead of an invented name range.
	fbSemanticModelExportCoordinates("source-context", fbSemanticModelCurrentSource( ), role, source, source)
	fbSemanticModelMacroOrigin("symbol", owner, source.macro_identity, role)
end sub

'' Symbol names are canonicalized for BASIC lookup. Keep the parser's accepted
'' spelling separately while its identifier buffer is still live, including
'' expanded identifiers which have no physical source range. These receipts
'' describe named aggregate, alias and enum declarations, not type references.
sub fbSemanticModelTypeDeclarationSpelling(byval sym as FBSYMBOL ptr, byval spelling as const zstring ptr, _
	byref kind as const string, byref source as LEX_LOCATION)
	if( (fbSemanticModelFullEnabled( ) = FALSE) or (sym = NULL) or (spelling = NULL) ) then exit sub
	if( lex.ctx->semantic_probe ) then exit sub
	if( (len(*spelling) < 1) or (len(*spelling) > FB_MAXNAMELEN) or _
	    (ucase(*spelling) <> ucase(*symbGetName(sym))) ) then
		fbSemanticModelFailAt("invalid type declaration spelling")
		exit sub
	end if
	dim as longint symbolid = fbSemanticModelSymbolId(sym)
	dim as longint statement = fbSemanticModelCurrentStatement( )
	dim as longint sourceid = fbSemanticModelCurrentSource( )
	if( (symbolid = 0) or (statement = 0) or (sourceid = 0) ) then
		fbSemanticModelFailAt("unavailable type declaration spelling")
		exit sub
	end if
	dim as string role = "type-declaration-spelling:" + fbSemanticModelNumber(fbSemanticModelNextDetailIdentity( ))
	dim as string payload = fbSemanticModelNumber(statement) + TABCHAR + fbSemanticModelNumber(sourceid) + _
		TABCHAR + kind + TABCHAR + *spelling
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(symbolid) + _
		TABCHAR + role + TABCHAR + fbSemanticModelEscape(payload))
	fbSemanticModelExportCoordinates("source-context", sourceid, role, source, source)
	fbSemanticModelMacroOrigin("symbol", symbolid, source.macro_identity, role)
end sub

sub fbSemanticModelDeclarationGroupEnd(byval groupid as longint, byval owner as longint, byval count as integer)
	if( groupid = 0 ) then exit sub
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(owner) + TABCHAR + _
		"declaration-type-end:" + fbSemanticModelNumber(groupid) + TABCHAR + fbSemanticModelNumber(count))
end sub

'' Enum membership is a parser decision, not a namespace relationship.
'' Non-Explicit enums inside Extern place their constants in the surrounding
'' namespace. Ordinary CONST aliases can also have the same enum subtype.
'' Capture each accepted member while both symbols are live, with its original
'' initializer E identity before astConstFlushToInt() releases that AST.
sub fbSemanticModelEnumElement _
	( byval owner as FBSYMBOL ptr, byval member as FBSYMBOL ptr, _
	  byval explicit_initializer as integer, byval initializer as longint )
	if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( lex.ctx->semantic_probe ) then exit sub
	if( (owner = NULL) or (member = NULL) ) then exit sub
	if( (owner->class <> FB_SYMBCLASS_ENUM) or (member->class <> FB_SYMBCLASS_CONST) ) then
		fbSemanticModelFailAt("invalid enum member symbols")
		exit sub
	end if
	dim as longint ownerid = fbSemanticModelSymbolId(owner)
	dim as longint memberid = fbSemanticModelSymbolId(member)
	dim as longint statement = fbSemanticModelCurrentStatement( )
	dim as integer ordinal = symbGetEnumElements(owner)
	if( (ownerid = 0) or (memberid = 0) or (statement = 0) or (ordinal < 1) or _
	    (member->subtype <> owner) or ((explicit_initializer <> FALSE) <> (initializer > 0)) ) then
		fbSemanticModelFailAt("unavailable enum member input")
		exit sub
	end if
	dim as string payload = fbSemanticModelNumber(ownerid) + TABCHAR + fbSemanticModelNumber(ordinal) + _
		TABCHAR + fbSemanticModelNumber(statement) + TABCHAR + iif(explicit_initializer, "1", "0") + _
		TABCHAR + fbSemanticModelNumber(initializer)
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(memberid) + _
		TABCHAR + "enum-element-input" + TABCHAR + fbSemanticModelEscape(payload))
end sub

'' The native count closes the whole group, including anonymous declarations
'' and members sharing a comma-separated statement. No AST pointers or extra
'' symbol state survive this hook; export buffers own the immutable receipts.
sub fbSemanticModelEnumDeclaration(byval owner as FBSYMBOL ptr, byval statement as longint)
	if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( lex.ctx->semantic_probe ) then exit sub
	if( owner = NULL ) then exit sub
	dim as longint ownerid = fbSemanticModelSymbolId(owner)
	if( (owner->class <> FB_SYMBCLASS_ENUM) or (ownerid = 0) or (statement = 0) ) then
		fbSemanticModelFailAt("unavailable enum declaration input")
		exit sub
	end if
	dim as string payload = fbSemanticModelNumber(statement) + TABCHAR + fbSemanticModelNumber(symbGetEnumElements(owner))
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(ownerid) + _
		TABCHAR + "enum-declaration-input" + TABCHAR + fbSemanticModelEscape(payload))
end sub

'' Canonical symbols describe the final contract, not whether an earlier
'' declaration refined an unknown array shape. Preserve the parser's exact
'' repetition decision before that earlier state is changed or discarded.
sub fbSemanticModelDeclarationRepeat(byval sym as FBSYMBOL ptr, byref kind as const string, _
	byval repeated as integer, byref source as LEX_LOCATION)
	if( (fbSemanticModelFullEnabled( ) = FALSE) or (sym = NULL) ) then exit sub
	if( lex.ctx->semantic_probe ) then exit sub
	dim as longint symbolid = fbSemanticModelSymbolId(sym)
	dim as longint statement = fbSemanticModelCurrentStatement( )
	dim as longint sourceid = fbSemanticModelCurrentSource( )
	if( (symbolid = 0) or (statement = 0) or (sourceid = 0) ) then
		fbSemanticModelFailAt("unavailable declaration repetition input")
		exit sub
	end if
	dim as longint identity = fbSemanticModelNextDetailIdentity( )
	'' The macro recorder deduplicates declaration-* symbol origins. Each
	'' accepted occurrence here needs its own origin, including repeated aliases.
	dim as string role = "redeclaration-input:" + fbSemanticModelNumber(identity)
	dim as string payload = fbSemanticModelNumber(statement) + TABCHAR + kind + TABCHAR + _
		iif(repeated, "1", "0") + TABCHAR + fbSemanticModelNumber(sourceid)
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(symbolid) + _
		TABCHAR + role + TABCHAR + fbSemanticModelEscape(payload))
	fbSemanticModelExportCoordinates("source-context", sourceid, role, source, source)
	fbSemanticModelMacroOrigin("symbol", symbolid, source.macro_identity, role)
end sub

'' Scalar descriptor defaults belong to DIM/STATIC storage and declared
'' instance fields. VAR inference, references, arrays and const descriptors
'' have different contracts. Record both explicit and default initialization
'' so consumers can check coverage without parsing declaration punctuation.
sub fbSemanticModelScalarStringDeclaration(byval sym as FBSYMBOL ptr, byval tree as ASTNODE ptr, _
	byval token as integer, byref source as LEX_LOCATION)
	if( fbSemanticModelFullEnabled( ) = FALSE ) then
		exit sub
	end if
	if( sym = NULL ) then
		exit sub
	end if
	if( lex.ctx->semantic_probe ) then
		exit sub
	end if
	if( symbGetFullType(sym) <> FB_DATATYPE_STRING ) then
		exit sub
	end if
	if( (symbGetSubtype(sym) <> NULL) or symbIsRef(sym) ) then
		exit sub
	end if
	if( symbGetArrayDimensions(sym) <> 0 ) then
		exit sub
	end if
	dim as string kind
	if( symbIsField(sym) and (token = 0) ) then
		kind = "field"
	elseif( symbIsVar(sym) and (token = FB_TK_DIM) ) then
		kind = "dim"
	elseif( symbIsVar(sym) and (token = FB_TK_STATIC) ) then
		kind = "static"
	else
		exit sub
	end if
	dim as longint expression = 0
	dim as longint statement = fbSemanticModelCurrentStatement( )
	if( tree <> NULL ) then
		if( astIsTYPEINI(tree) = FALSE ) then
			fbSemanticModelFailAt("invalid scalar String initializer")
			exit sub
		end if
		dim as ASTNODE ptr assignment = tree->l
		if( assignment = NULL ) then
			fbSemanticModelFailAt("missing scalar String initializer")
			exit sub
		end if
		if( (assignment->class <> AST_NODECLASS_TYPEINI_ASSIGN) or (assignment->r <> NULL) ) then
			fbSemanticModelFailAt("non-scalar String initializer")
			exit sub
		end if
		expression = assignment->semantic_expression
		if( expression <= 0 ) then
			fbSemanticModelFailAt("unavailable scalar String initializer expression")
			exit sub
		end if
	end if
	if( statement = 0 ) then
		fbSemanticModelFailAt("unavailable scalar String declaration statement")
		exit sub
	end if
	dim as longint symbolid = fbSemanticModelSymbolId(sym)
	dim as longint sourceid = fbSemanticModelCurrentSource( )
	dim as string role = "scalar-string-declaration"
	dim as string payload = fbSemanticModelNumber(statement) + TABCHAR + fbSemanticModelNumber(expression) + _
		TABCHAR + kind + TABCHAR + fbSemanticModelNumber(sourceid)
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(symbolid) + _
		TABCHAR + role + TABCHAR + fbSemanticModelEscape(payload))
	fbSemanticModelExportCoordinates("source-context", sourceid, role + ":" + fbSemanticModelNumber(symbolid), source, source)
	fbSemanticModelMacroOrigin("symbol", symbolid, source.macro_identity, role)
end sub

function fbSemanticModelCallbackCount( ) as longint
	return semantic_callback_count
end function

sub fbSemanticModelCallbackConvention(byval proc as FBSYMBOL ptr, byval is_explicit as integer, byref source as LEX_LOCATION)
	if( (fbSemanticModelFullEnabled( ) = FALSE) or (proc = NULL) ) then exit sub
	if( lex.ctx->semantic_probe ) then exit sub
	dim as longint statement = fbSemanticModelCurrentStatement( ), sourceid = fbSemanticModelCurrentSource( )
	if( (statement = 0) or (sourceid = 0) or (semantic_callback_count >= SEMANTIC_MODEL_MAX_DETAILS_PER_MODEL) ) then
		fbSemanticModelFailAt("unavailable callback convention input")
		exit sub
	end if
	semantic_callback_count += 1
	dim as longint symbolid = fbSemanticModelSymbolId(proc), identity = fbSemanticModelNextDetailIdentity( )
	dim as string role = "callback-convention-input:" + fbSemanticModelNumber(identity)
	dim as string payload = fbSemanticModelNumber(statement) + TABCHAR + iif(is_explicit, "1", "0") + _
		TABCHAR + fbSemanticModelNumber(sourceid)
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(symbolid) + _
		TABCHAR + role + TABCHAR + fbSemanticModelEscape(payload))
	fbSemanticModelExportCoordinates("source-context", sourceid, role, source, source)
	fbSemanticModelMacroOrigin("symbol", symbolid, source.macro_identity, role)
end sub

'' Native headers own explicit import markers and callback counts separately
'' from their final, possibly reused procedure signature. No token text survives.
sub fbSemanticModelProcedureAbiInput(byval proc as FBSYMBOL ptr, byref role as const string, _
	byval has_library as integer, byval has_alias as integer, byval callback_start as longint, byref source as LEX_LOCATION, _
	byval written_convention as integer, byval dynamic_string as integer, byval tk as integer, _
	byref declared_name as const string)
	if( (fbSemanticModelFullEnabled( ) = FALSE) or (proc = NULL) ) then exit sub
	if( lex.ctx->semantic_probe ) then exit sub
	if( (callback_start < 0) or (callback_start > semantic_callback_count) ) then
		fbSemanticModelFailAt("invalid procedure callback count")
		exit sub
	end if
	dim as longint statement = fbSemanticModelCurrentStatement( ), sourceid = fbSemanticModelCurrentSource( )
	if( (statement = 0) or (sourceid = 0) ) then
		fbSemanticModelFailAt("unavailable procedure ABI input")
		exit sub
	end if
	dim as longint symbolid = fbSemanticModelSymbolId(proc), identity = fbSemanticModelNextDetailIdentity( )
	dim as string property_key = "procedure-abi-input:" + fbSemanticModelNumber(identity)
	dim as string payload = fbSemanticModelNumber(statement) + TABCHAR + role + TABCHAR + iif(has_library, "1", "0") + _
		TABCHAR + iif(has_alias, "1", "0") + TABCHAR + fbSemanticModelNumber(sourceid) + _
		TABCHAR + fbSemanticModelNumber(semantic_callback_count - callback_start)
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(symbolid) + _
		TABCHAR + property_key + TABCHAR + fbSemanticModelEscape(payload))
	fbSemanticModelExportCoordinates("source-context", sourceid, property_key, source, source)
	fbSemanticModelMacroOrigin("symbol", symbolid, source.macro_identity, property_key)
	'' The canonical S name is not an original spelling: repeated prototypes
	'' and bodies can merge, and wholly generated headers have no DCL range.
	'' Pair every ABI occurrence with its own accepted name while the parser
	'' still owns it. Special members have grammar-controlled names, not a
	'' user identifier. Reuse the ABI LOC/MR instead of inventing coordinates.
	if( fbSemanticModelMacroProvenanceEnabled( ) ) then
		dim as string written_name
		if( (tk = FB_TK_SUB) or (tk = FB_TK_FUNCTION) or (tk = FB_TK_PROPERTY) ) then
			written_name = declared_name
			if( (len(written_name) = 0) or (len(written_name) > FB_MAXNAMELEN) ) then
				fbSemanticModelFailAt("invalid original procedure name")
				exit sub
			end if
		end if
		fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(symbolid) + _
			TABCHAR + "procedure-declaration-spelling:" + fbSemanticModelNumber(identity) + TABCHAR + _
			fbSemanticModelEscape(written_name))
	end if
	'' These are original header facts, not guesses from the merged signature
	'' or from the target's default calling convention.
	property_key = "abi-policy-input:" + fbSemanticModelNumber(identity)
	payload = iif(written_convention, "1", "0") + TABCHAR + iif(dynamic_string, "1", "0")
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(symbolid) + _
		TABCHAR + property_key + TABCHAR + fbSemanticModelEscape(payload))
	fbSemanticModelAppendDetail("H" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(symbolid) + _
		TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(symbolid) + TABCHAR + property_key + TABCHAR + fbSemanticModelNumber(statement))
end sub

sub fbSemanticModelParameterType(byval param as FBSYMBOL ptr, byref written_type as const string)
	if( (fbSemanticModelFullEnabled( ) = FALSE) or (param = NULL) ) then exit sub
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(fbSemanticModelSymbolId(param)) + _
		TABCHAR + "formal-written-type" + TABCHAR + written_type)
end sub

'' Named headers retain one receipt per accepted occurrence. A prototype
'' and its body can resolve to the same symbol while making different grammar
'' choices, so these properties must not be flattened onto that symbol's T.
sub fbSemanticModelProcedureTyping(byval proc as FBSYMBOL ptr, byval tk as integer, _
	byref role as const string, byref result_form as const string)
	if( (fbSemanticModelFullEnabled( ) = FALSE) or (proc = NULL) ) then exit sub
	dim as string kind
	select case tk
	case FB_TK_SUB: kind = "sub"
	case FB_TK_FUNCTION: kind = "function"
	case FB_TK_PROPERTY: kind = "property"
	case FB_TK_OPERATOR: kind = "operator"
	case FB_TK_CONSTRUCTOR: kind = "constructor"
	case FB_TK_DESTRUCTOR: kind = "destructor"
	case else
		fbSemanticModelFailAt("invalid procedure typing kind")
		exit sub
	end select
	dim as longint statement = fbSemanticModelCurrentStatement( )
	if( statement = 0 ) then
		fbSemanticModelFailAt("unavailable procedure typing statement")
		exit sub
	end if
	dim as longint identity = fbSemanticModelNextDetailIdentity( )
	dim as string payload = fbSemanticModelNumber(statement) + TABCHAR + role + TABCHAR + kind + _
		TABCHAR + result_form + TABCHAR + fbSemanticModelNumber(abs((symbGetAttrib(proc) and FB_SYMBATTRIB_EXPORT) <> 0))
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(fbSemanticModelSymbolId(proc)) + _
		TABCHAR + "procedure-typing-input:" + fbSemanticModelNumber(identity) + TABCHAR + fbSemanticModelEscape(payload))
	'' A definition can rename a prototype's parameter symbols. Snapshot each
	'' header now, rather than projecting the final shared G/T inventory back
	'' onto an earlier declaration. Implicit THIS is not a written parameter.
	dim as integer ordinal, skip_instance = symbIsMethod(proc)
	dim as FBSYMBOL ptr parameter = symbGetProcHeadParam(proc)
	while( parameter <> NULL )
		if( skip_instance ) then
			skip_instance = FALSE
		else
			dim as string parameter_name, parameter_mode
			'' Prototypes may clear the live symbol name after parsing. The
			'' compiler's retained declaration spelling is the native fallback.
			parameter_name = fbSemanticModelDeclarationName(parameter)
			select case symbGetParamMode(parameter)
			case FB_PARAMMODE_BYVAL: parameter_mode = "byval"
			case FB_PARAMMODE_BYREF: parameter_mode = "byref"
			case FB_PARAMMODE_BYDESC: parameter_mode = "bydesc"
			case FB_PARAMMODE_VARARG: parameter_mode = "vararg"
			case else
				fbSemanticModelFailAt("invalid procedure header parameter mode"): exit sub
			end select
			fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(fbSemanticModelSymbolId(proc)) + _
				TABCHAR + "procedure-header-parameter:" + fbSemanticModelNumber(statement) + ":" + fbSemanticModelNumber(ordinal) + _
				TABCHAR + fbSemanticModelEscape(parameter_mode + TABCHAR + parameter_name))
			ordinal += 1
		end if
		parameter = symbGetParamNext(parameter)
	wend
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(fbSemanticModelSymbolId(proc)) + _
		TABCHAR + "procedure-header-parameter-count:" + fbSemanticModelNumber(statement) + TABCHAR + fbSemanticModelNumber(ordinal))
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(fbSemanticModelSymbolId(proc)) + _
		TABCHAR + "procedure-header-instance:" + fbSemanticModelNumber(statement) + TABCHAR + fbSemanticModelNumber(abs(symbIsMethod(proc) <> FALSE)))

end sub

sub fbSemanticModelAggregateBodyBegin(byval parent as FBSYMBOL ptr)
	if( (fbSemanticModelFullEnabled( ) = FALSE) or (parent = NULL) ) then exit sub
	dim as longint statement = fbSemanticModelCurrentStatement( )
	if( statement = 0 ) then
		fbSemanticModelFailAt("unavailable aggregate body statement")
		exit sub
	end if
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(fbSemanticModelSymbolId(parent)) + _
		TABCHAR + "aggregate-body-statement" + TABCHAR + fbSemanticModelNumber(statement))
end sub

sub fbSemanticModelAggregateBodyEnd(byval parent as FBSYMBOL ptr, byval count as integer)
	if( (fbSemanticModelFullEnabled( ) = FALSE) or (parent = NULL) ) then exit sub
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(fbSemanticModelSymbolId(parent)) + _
		TABCHAR + "aggregate-access-count" + TABCHAR + fbSemanticModelNumber(count))
end sub

'' Each body's explicit sections form a complete ordinal sequence. This
'' preserves order across macros and nested types without a source-text stack.
sub fbSemanticModelAggregateAccess(byval parent as FBSYMBOL ptr, byval ordinal as integer, byval attrib as FB_SYMBATTRIB)
	if( (fbSemanticModelFullEnabled( ) = FALSE) or (parent = NULL) ) then exit sub
	dim as string access_text = "public"
	if( attrib and FB_SYMBATTRIB_VIS_PRIVATE ) then
		access_text = "private"
	elseif( attrib and FB_SYMBATTRIB_VIS_PROTECTED ) then
		access_text = "protected"
	end if
	dim as string payload = fbSemanticModelNumber(fbSemanticModelCurrentStatement( )) + TABCHAR + access_text
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(fbSemanticModelSymbolId(parent)) + _
		TABCHAR + "aggregate-access-section:" + fbSemanticModelNumber(ordinal) + TABCHAR + fbSemanticModelEscape(payload))
end sub

sub fbSemanticModelProcedureVisibility(byval proc as FBSYMBOL ptr, byref written as const string)
	if( (fbSemanticModelFullEnabled( ) = FALSE) or (proc = NULL) ) then exit sub
	dim as longint statement = fbSemanticModelCurrentStatement( )
	if( statement = 0 ) then
		fbSemanticModelFailAt("unavailable procedure visibility statement")
		exit sub
	end if
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(fbSemanticModelSymbolId(proc)) + _
		TABCHAR + "procedure-written-visibility:" + fbSemanticModelNumber(statement) + TABCHAR + written)
end sub

'' -------------------------------------------------------------------------
'' Formal passing modes and source spans
'' -------------------------------------------------------------------------

sub fbSemanticModelParameterModes(byval param as FBSYMBOL ptr, byval occurrence as longint, _
	byval accepted_mode as integer, byval written_mode as integer, byval isproto as integer, byval expansion as longint)
	if( (fbSemanticModelFullEnabled( ) = FALSE) or (param = NULL) ) then exit sub
	dim as longint symbolid = fbSemanticModelSymbolId(param)
	if( symbolid = 0 ) then exit sub
	'' symbAddProcParam creates this original identity before declaration merging
	'' or callback interning. A later canonical G/H link must not erase its written
	'' mode. DCL can be zero for generated names; MR then owns the actual origin,
	'' without inventing a physical name or editable formal extent.
	dim as string prefix = "K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(symbolid) + TABCHAR
	fbSemanticModelAppendDetail(prefix + "formal-accepted-mode" + TABCHAR + fbSemanticModelNumber(accepted_mode))
	fbSemanticModelAppendDetail(prefix + "formal-written-mode" + TABCHAR + fbSemanticModelNumber(written_mode))
	fbSemanticModelAppendDetail(prefix + "formal-declaration" + TABCHAR + fbSemanticModelNumber(occurrence))
	fbSemanticModelAppendDetail(prefix + "formal-role" + TABCHAR + iif(isproto, "prototype", "definition"))
	fbSemanticModelMacroOrigin("symbol", symbolid, expansion, "formal-name")
end sub

sub fbSemanticModelExportParameterRange(byval param as FBSYMBOL ptr, byval occurrence as longint, _
	byref first as LEX_LOCATION, byref last as LEX_LOCATION, byval physical_range as integer)
	if( (fbSemanticModelFullEnabled( ) = FALSE) or (param = NULL) ) then exit sub
	dim as longint symbolid = fbSemanticModelSymbolId(param)
	if( symbolid = 0 ) then exit sub
	'' Even a generated name can lack a usable DCL extent. Retain the actual
	'' parser decision on the parameter identity without fabricating a name site.
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(symbolid) + _
		TABCHAR + "formal-span-kind" + TABCHAR + iif(physical_range, "physical", "generated"))
	'' A generated mode word can precede a perfectly physical name. Its first
	'' token has no LOC, so retain the actual expansion rather than inventing one.
	fbSemanticModelMacroOrigin("symbol", symbolid, first.macro_identity, "formal-start")
	dim as integer alias_index = hSemanticModelFindSymbol(param)
	if( alias_index >= 0 ) then
		if( semantic_model_symbols[alias_index].alias_needs_formal_point ) then
			'' This is the actual parser first token, including raw physical
			'' coordinates under #LINE. It is not a fabricated missing name.
			dim as longint sourceid = fbSemanticModelCurrentSource( )
			if( sourceid > 0 ) then fbSemanticModelExportCoordinates("source-context", sourceid, _
				"type-alias-formal-source:" + fbSemanticModelNumber(symbolid), first, first)
		end if
	end if
	if( occurrence = 0 ) then exit sub
	'' Generic LOC roles are extensible within schema 27. Only wholly physical
	'' grammar gets an editable complete span. A partly expanded formal gets a
	'' first-token generated receipt, never a guessed physical end coordinate.
	if( physical_range ) then
		fbSemanticModelExportCoordinates("declaration", occurrence, "formal", first, last)
	else
		fbSemanticModelExportCoordinates("declaration", occurrence, "formal-generated", first, first)
	end if
end sub

private sub hSemanticModelReleaseDeclarationNames( )
	for index as integer = 0 to semantic_model_symbol_count - 1
		if( semantic_model_symbols[index].declaration_name <> NULL ) then
			deallocate(semantic_model_symbols[index].declaration_name)
			semantic_model_symbols[index].declaration_name = NULL
		end if
	next
end sub

sub fbSemanticModelExportInitializer(byval sym as FBSYMBOL ptr, _
	byval root as ASTNODE ptr, byref kind as const string)
	if( (fbSemanticModelFullEnabled( ) = FALSE) or (root = NULL) ) then exit sub
	dim as longint symbolid = hSemanticModelSymbolId(sym)
	if( symbolid = 0 ) then exit sub
	dim as integer index = hSemanticModelFindSymbol(sym)
	if( index < 0 ) then exit sub
	if( semantic_model_symbols[index].initializerid <> 0 ) then exit sub
	dim as longint next_node_id = semantic_model_node_count + semantic_model_module_node_count
	dim as longint rootid = fbSemanticModelExportTree(root, symbolid, next_node_id, 0, NULL)
	semantic_model_symbols[index].initializerid = rootid
	if( rootid = 0 ) then exit sub
	fbSemanticModelAppendDetail("H" + TABCHAR + "symbol" + TABCHAR + _
		hSemanticModelNumber(symbolid) + TABCHAR + "node" + TABCHAR + _
		hSemanticModelNumber(rootid) + TABCHAR + kind + TABCHAR + "0")
end sub

'' An array field is identified by its canonical field and the record address
'' supplied by the parser. Snapshot that borrowed tree before descriptor/data
'' lowering consumes it. These nodes have no execution phase and own no ASTs;
'' the independent root relation keeps them separate from emitted reads.
function fbSemanticModelArrayReceiver _
	( byval array_symbol as FBSYMBOL ptr, byval receiver as ASTNODE ptr ) as longint
	if( fbSemanticModelFullEnabled( ) = FALSE ) then return 0
	if( lex.ctx->semantic_probe ) then return 0
	if( (array_symbol = NULL) or (receiver = NULL) ) then
		fbSemanticModelFailAt("array receiver lacks its selected storage")
		return 0
	end if
	dim as longint symbol_id = fbSemanticModelSymbolId(array_symbol)
	dim as longint statement_id = fbSemanticModelCurrentStatement( )
	if( (array_symbol->class <> FB_SYMBCLASS_FIELD) or (symbol_id <= 0) or (statement_id <= 0) ) then
		fbSemanticModelFailAt("array receiver lacks its field or statement")
		return 0
	end if
	fbSemanticModelExportSymbolDetails(array_symbol)
	dim as longint next_node_id = semantic_model_node_count + semantic_model_module_node_count
	dim as longint root_id = fbSemanticModelExportTree(receiver, symbol_id, next_node_id, 0, NULL, statement_id)
	if( root_id <= 0 ) then return 0
	fbSemanticModelAppendDetail("H" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(symbol_id) + _
		TABCHAR + "node" + TABCHAR + fbSemanticModelNumber(root_id) + TABCHAR + "array-storage-root" + TABCHAR + "0")
	return root_id
end function

function fbSemanticModelParameterVariable(byval param as FBSYMBOL ptr, _
	byval variables_live as integer) as longint
	if( fbSemanticModelSymbolId(param) = 0 ) then return 0
	dim as integer index = hSemanticModelFindSymbol(param)
	if( index < 0 ) then return 0
	if( variables_live andalso hSemanticModelHasSymbol(param->param.var) ) then
		'' Flushing deletes locals while retaining the formal signature. Save
		'' the ID now; never dereference the stale param.var pointer later.
		dim as longint variableid = hSemanticModelSymbolId(param->param.var)
		semantic_model_symbols[index].paramvarid = variableid
		if( semantic_model_symbols[index].declared ) then
			dim as integer variable_index = hSemanticModelFindSymbol(param->param.var)
			if( variable_index >= 0 ) then semantic_model_symbols[variable_index].declared = TRUE
		end if
	end if
	return semantic_model_symbols[index].paramvarid
end function

'' A member can be declared in an enum nested in its aggregate. Stop at any
'' other owner: procedure locals are not members of the enclosing type.
private function hSemanticModelIsNonfieldMember(byval sym as FBSYMBOL ptr) as integer
	if( symbIsField(sym) ) then return FALSE
	dim as FBSYMBOL ptr owner = symbGetParent(sym)
	'' Bound a malformed owner chain; ordinary declarations need one step.
	for depth as integer = 0 to 63
		if( owner = NULL ) then return FALSE
		if( symbIsStruct(owner) ) then return TRUE
		if( symbIsEnum(owner) = FALSE ) then return FALSE
		owner = symbGetParent(owner)
	next
	fbSemanticModelFailAt("nonfield member owner depth")
	return FALSE
end function

'' The parser knows whether a selected member belongs to an object expression
'' or to a type-member query. Keep that decision on the binding/reference
'' occurrence: two uses of the same field in one macro are not interchangeable.
private sub hSemanticModelMemberSelection _
	( byval sym as FBSYMBOL ptr, byval receiver as FBSYMBOL ptr, _
	  byref role as const string, byval binding as longint, _
	  byval reference as longint, byval expansion as longint )
	if( (fbSemanticModelFullEnabled( ) = FALSE) or _
		(fbSemanticModelMacroProvenanceEnabled( ) = FALSE) ) then exit sub
	dim as integer is_field = symbIsField(sym)
	dim as string family = "selected-member-"
	dim as longint count = semantic_model_module_member_selection_count
	if( is_field = FALSE ) then
		if( hSemanticModelIsNonfieldMember(sym) = FALSE ) then exit sub
		family = "selected-nonfield-"
		count = semantic_model_module_nonfield_member_selection_count
	end if
	if( count >= SEMANTIC_MODEL_MAX_BINDINGS_PER_MODEL ) then
		fbSemanticModelFailAt("selected member count limit")
		exit sub
	end if
	if( ((role <> "expression") and (role <> "type") and (role <> "symbol")) or _
		((role = "symbol") <> (receiver = NULL)) ) then
		fbSemanticModelFailAt("invalid selected member role or receiver")
		exit sub
	end if
	if( receiver <> NULL ) then
		if( symbIsStruct(receiver) = FALSE ) then
			fbSemanticModelFailAt("selected member receiver is not an aggregate")
			exit sub
		end if
	end if
	dim as longint receiver_id = 0
	if( receiver <> NULL ) then
		receiver_id = fbSemanticModelSymbolId(receiver)
		fbSemanticModelExportSymbolDetails(receiver)
	end if
	dim as string prefix = "K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(fbSemanticModelSymbolId(sym)) + TABCHAR
	if( binding > 0 ) then
		fbSemanticModelAppendDetail(prefix + family + "binding-" + fbSemanticModelNumber(binding) + _
			TABCHAR + fbSemanticModelEscape(role + TABCHAR + fbSemanticModelNumber(receiver_id)))
	else
		fbSemanticModelAppendDetail(prefix + family + "reference-" + fbSemanticModelNumber(reference) + _
			TABCHAR + fbSemanticModelEscape(role + TABCHAR + fbSemanticModelNumber(receiver_id) + TABCHAR + fbSemanticModelNumber(expansion)))
	end if
	if( is_field ) then
		semantic_model_module_member_selection_count += 1
	else
		semantic_model_module_nonfield_member_selection_count += 1
	end if
end sub

'' -------------------------------------------------------------------------
'' Original identifier suffixes are lexical facts, not canonical symbol types
'' -------------------------------------------------------------------------
type SEMANTIC_HINT_TOKEN
    key as string
    spelling as string
    suffix as integer
    next_token as integer
    token_identity as longint
end type
'' Large translation units can exceed 262144 identifier observations. Keep
'' the bucket load bounded as the independently checked observation limit grows.
const SEMANTIC_HINT_BUCKET_COUNT = 16384
const SEMANTIC_HINT_LIMIT = 1048576
dim shared as SEMANTIC_HINT_TOKEN semantic_hint_tokens( )
dim shared as integer semantic_hint_buckets(0 to SEMANTIC_HINT_BUCKET_COUNT - 1)
dim shared as integer semantic_hint_token_count
dim shared as longint semantic_hint_input_count

private function hHintKey(byref source as LEX_LOCATION) as string
    dim as longint contextid = source.source_context
    if( contextid = 0 ) then contextid = fbSemanticModelCurrentSource( )
    dim as string key = fbSemanticModelNumber(contextid) + ":" + fbSemanticModelNumber(source.macro_identity)
    if( source.macro_identity and source.macro_unit_valid ) then
        return key + ":m:" + fbSemanticModelNumber(source.macro_start_unit)
    end if
    if( source.raw_valid ) then
        return key + ":r:" + fbSemanticModelNumber(source.raw_start_line) + ":" + fbSemanticModelNumber(source.raw_start_column)
    end if
    return key + ":l:" + source.source_file + ":" + fbSemanticModelNumber(source.start_line) + ":" + fbSemanticModelNumber(source.start_column)
end function

private function hHintBucket(byref key as const string) as integer
    dim as uinteger value = 0
    for index as integer = 0 to len(key) - 1
        value = (value * 33 + key[index]) and (SEMANTIC_HINT_BUCKET_COUNT - 1)
    next
    return value
end function

private sub hResetHintTokens( )
    erase semantic_hint_tokens
    semantic_hint_token_count = 0
    semantic_hint_input_count = 0
    for bucket as integer = 0 to SEMANTIC_HINT_BUCKET_COUNT - 1
        semantic_hint_buckets(bucket) = 0
    next
end sub

sub fbSemanticModelCaptureIdentifierHint(byval token as FBTOKEN ptr)
	if( fbSemanticExtraFactsEnabled(FB_SEMEXTRA_HINTS) = FALSE ) then exit sub
    if( (fbSemanticModelFullEnabled( ) = FALSE) or (semantic_model_module_open = FALSE) or (token = NULL) ) then exit sub
    select case token->class
    case FB_TKCLASS_IDENTIFIER, FB_TKCLASS_QUIRKWD, FB_TKCLASS_KEYWORD
    case else: exit sub
    end select
    dim as string key = hHintKey(token->source)
    dim as integer bucket = hHintBucket(key), slot = semantic_hint_buckets(bucket)
    while( slot <> 0 )
        if( semantic_hint_tokens(slot).key = key ) then exit sub
        slot = semantic_hint_tokens(slot).next_token
    wend
    if( semantic_hint_token_count >= SEMANTIC_HINT_LIMIT ) then
        fbSemanticModelFailAt("identifier suffix observation limit")
        exit sub
    end if
    if( semantic_hint_token_count = 0 ) then redim semantic_hint_tokens(0 to 127)
    semantic_hint_token_count += 1
    if( semantic_hint_token_count > ubound(semantic_hint_tokens) ) then
        redim preserve semantic_hint_tokens(0 to (ubound(semantic_hint_tokens) + 1) * 2 - 1)
    end if
    with semantic_hint_tokens(semantic_hint_token_count)
        .key = key: .spelling = token->text: .suffix = token->suffixchar
        .next_token = semantic_hint_buckets(bucket)
    end with
    semantic_hint_buckets(bucket) = semantic_hint_token_count
end sub

private function hIdentifierHintInput(byval sym as FBSYMBOL ptr, byref source as LEX_LOCATION, _
    byval is_declaration as integer) as longint
	if( fbSemanticExtraFactsEnabled(FB_SEMEXTRA_HINTS) = FALSE ) then return 0
    if( fbSemanticModelFullEnabled( ) = FALSE ) then return 0
    dim as string key = hHintKey(source)
    dim as integer slot = semantic_hint_buckets(hHintBucket(key))
    while( slot <> 0 )
        if( semantic_hint_tokens(slot).key = key ) then exit while
        slot = semantic_hint_tokens(slot).next_token
    wend
    dim as integer suffix = -1
    dim as string spelling
    if( slot <> 0 ) then
        suffix = semantic_hint_tokens(slot).suffix
        spelling = semantic_hint_tokens(slot).spelling
    end if
    dim as longint identity = fbSemanticModelNextDetailIdentity( )
    dim as longint token_identity = identity
    if( slot <> 0 ) then
        if( semantic_hint_tokens(slot).token_identity = 0 ) then semantic_hint_tokens(slot).token_identity = identity
        token_identity = semantic_hint_tokens(slot).token_identity
    end if
    dim as string role = "identifier-type-hint:" + fbSemanticModelNumber(identity)
    dim as string payload = iif(is_declaration, "declaration", "reference") + TABCHAR + _
        fbSemanticModelNumber(suffix) + TABCHAR + spelling + TABCHAR + _
        fbSemanticModelNumber(fbSemanticModelCurrentSource( )) + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + _
        TABCHAR + fbSemanticModelNumber(token_identity)
    fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(fbSemanticModelSymbolId(sym)) + _
        TABCHAR + role + TABCHAR + fbSemanticModelEscape(payload))
    fbSemanticModelExportCoordinates("source-context", fbSemanticModelCurrentSource( ), role, source, source)
    fbSemanticModelMacroOrigin("symbol", fbSemanticModelSymbolId(sym), source.macro_identity, role)
    semantic_hint_input_count += 1
    return identity
end function

private sub hIdentifierHintLink(byval sym as FBSYMBOL ptr, byval identity as longint, _
    byref kind as const string, byval subject as longint)
	if( fbSemanticExtraFactsEnabled(FB_SEMEXTRA_HINTS) = FALSE ) then exit sub
    if( identity = 0 ) then exit sub
    fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(fbSemanticModelSymbolId(sym)) + _
        TABCHAR + "identifier-hint-" + kind + ":" + fbSemanticModelNumber(subject) + TABCHAR + fbSemanticModelNumber(identity))
end sub

sub fbSemanticModelObserveIdentifierResult(byval sym as FBSYMBOL ptr, byref source as LEX_LOCATION)
	if( fbSemanticExtraFactsEnabled(FB_SEMEXTRA_HINTS) = FALSE ) then exit sub
    if( (fbSemanticModelFullEnabled( ) = FALSE) or (sym = NULL) ) then exit sub
    '' A result-name assignment is not a call or ordinary procedure reference.
    '' Retain its token without changing B/reference-count contracts used by
    '' existing unused-function and discarded-return consumers.
    dim as longint identity = hIdentifierHintInput(sym, source, FALSE)
    fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(fbSemanticModelSymbolId(sym)) + _
        TABCHAR + "identifier-hint-result:" + fbSemanticModelNumber(identity) + TABCHAR + fbSemanticModelNumber(fbSemanticModelCurrentStatement( )))
end sub

private sub hFinishIdentifierHints( )
	if( fbSemanticExtraFactsEnabled(FB_SEMEXTRA_HINTS) = FALSE ) then exit sub
    if( fbSemanticModelFullEnabled( ) ) then
        fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + _
            fbSemanticModelNumber(fbSemanticModelSymbolId(@symbGetGlobalNamespc( ))) + TABCHAR + _
            "identifier-hint-count:" + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + TABCHAR + fbSemanticModelNumber(semantic_hint_input_count))
    end if
end sub

'' end of identifier-hint-observer.bas.txt

'' Export one compiler-resolved identifier occurrence with its exact lexer span.
'' Physical-origin status lets editor consumers refuse macro-expanded ranges.
'' Latest source bindings are cached per native symbol. A generated name can
'' instead have a declaration/reference MR tag. Only immutable IDs are kept;
'' no lexer span, source buffer or AST is retained in the symbol registry.
'' Kinds: 0 unavailable, 1 B ordinal, 2 declaration MR, 3 reference MR.
private sub hSemanticModelAliasBinding(byval sym as FBSYMBOL ptr, byval kind as integer, byval identity as longint)
	if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( lex.ctx->semantic_probe ) then exit sub
	dim as integer index = hSemanticModelFindSymbol(sym)
	if( index < 0 ) then exit sub
	semantic_model_symbols[index].alias_site_kind = kind
	semantic_model_symbols[index].alias_site_identity = identity
end sub

private function hSemanticModelExportBinding _
	( _
		byval sym as FBSYMBOL ptr, _
		byref source as LEX_LOCATION, _
		byval is_declaration as integer, _
		byval member_receiver as FBSYMBOL ptr, _
		byref member_role as const string _
	) as longint

	function = 0

	if( (semantic_model_file_open = FALSE) or _
		(semantic_model_module_open = FALSE) or _
		(semantic_model_expressions_only) or _
		(semantic_model_module_failed) or _
		(hSemanticModelHasSymbol(sym) = FALSE) ) then
		exit function
	end if

	dim as longint hint_identity
	hSemanticModelAliasBinding(sym, 0, 0)

	if( (source.start_line < 1) or (source.start_column < 0) or _
		(source.end_line < source.start_line) or (source.end_column < 0) or _
		((source.end_line = source.start_line) and _
		 (source.end_column <= source.start_column)) or _
		(len(source.source_file) = 0) ) then
		'' Synthetic unnamed parameters have neither a source token nor a B
		'' binding. Only a real macro origin can own a hint without a range.
		'' Publishing any other input here would leave an orphan in the counted
		'' hint closure, even though no source diagnostic could use it.
		if( source.macro_identity > 0 ) then
			hint_identity = hIdentifierHintInput(sym, source, is_declaration)
		end if
		'' Generated declaration names can have a logical point rather than a
		'' source extent. Preserve their selected symbol and expansion without
		'' fabricating a binding range which the editor could project.
		if( is_declaration and (source.macro_identity > 0) ) then
			fbSemanticModelMarkDeclared(sym)
			fbSemanticModelMacroOrigin("symbol", fbSemanticModelSymbolId(sym), source.macro_identity, _
				"declaration-" + fbSemanticModelNumber(source.macro_identity))
			hSemanticModelAliasBinding(sym, 2, source.macro_identity)
			fbSemanticModelAcceptedDeclaration(sym, "macro-point", source.macro_identity)
		elseif( (is_declaration = FALSE) and (source.macro_identity > 0) and _
			fbSemanticModelFullEnabled( ) ) then
			'' A replacement token can have only a logical point. Its selected
			'' symbol is still useful to semantic clients, but the invocation
			'' name is an anchor, not an editable spelling of this reference.
			'' A distinct role retains separate uses within one expansion.
			'' A large module can have over a million detail records while
			'' containing few generated references. Keep their identities
			'' dense so the existing bounded access table measures occurrences.
			if( semantic_model_macro_reference_count >= SEMANTIC_MODEL_MACRO_REFERENCE_LIMIT - 1 ) then
				fbSemanticModelFailAt("macro reference identity limit")
				exit function
			end if
			semantic_model_macro_reference_count += 1
			dim as longint reference = semantic_model_macro_reference_count
			fbSemanticModelMacroOrigin("symbol", fbSemanticModelSymbolId(sym), source.macro_identity, _
				"reference-" + fbSemanticModelNumber(reference))
			hIdentifierHintLink(sym, hint_identity, "reference", reference)
			hSemanticModelAliasBinding(sym, 3, reference)
			hSemanticModelMemberSelection(sym, member_receiver, member_role, 0, reference, source.macro_identity)
			if( (sym->class = FB_SYMBCLASS_VAR) or (sym->class = FB_SYMBCLASS_FIELD) ) then
				fbSemanticModelCaptureMacroAccess(reference, fbSemanticModelSymbolId(sym))
			end if
			if( fbSemanticModelMacroProvenanceEnabled( ) ) then return -reference
		end if
		exit function
	end if

	hint_identity = hIdentifierHintInput(sym, source, is_declaration)

	if( semantic_model_binding_count + _
		semantic_model_module_binding_count >= _
		SEMANTIC_MODEL_MAX_BINDINGS_PER_MODEL ) then
		fbSemanticModelFailAt("binding count limit")
		exit function
	end if

	dim as integer physical_range = hSemanticModelLocationIsPhysical(source)
	dim as longint symbolid = hSemanticModelSymbolId(sym)
	if( (symbolid = 0) or (semantic_model_module_failed) ) then exit function
	if( is_declaration ) then
		dim as integer index = hSemanticModelFindSymbol(sym)
		if( index >= 0 ) then semantic_model_symbols[index].declared = TRUE
	end if

	hSemanticModelAppendLine("B" + TABCHAR + hSemanticModelNumber(symbolid) + _
		TABCHAR + iif(is_declaration, "declaration", "reference") + _
		TABCHAR + hSemanticModelNumber(physical_range) + _
		TABCHAR + hSemanticModelEscape(source.source_file) + _
		TABCHAR + hSemanticModelNumber(source.start_line) + _
		TABCHAR + hSemanticModelNumber(source.start_column) + _
		TABCHAR + hSemanticModelNumber(source.end_line) + _
		TABCHAR + hSemanticModelNumber(source.end_column))
	if( semantic_model_module_failed = FALSE ) then
		semantic_model_module_binding_count += 1
		hIdentifierHintLink(sym, hint_identity, "binding", semantic_model_binding_count + semantic_model_module_binding_count)
		if( is_declaration = FALSE ) then
			hSemanticModelMemberSelection(sym, member_receiver, member_role, _
				semantic_model_binding_count + semantic_model_module_binding_count, 0, source.macro_identity)
		end if
		if( (is_declaration = FALSE) and ((sym->class = FB_SYMBCLASS_VAR) or (sym->class = FB_SYMBCLASS_FIELD)) ) then
			fbSemanticModelCaptureAccess(semantic_model_binding_count + semantic_model_module_binding_count)
		end if
		fbSemanticModelAssociateStatement("binding", semantic_model_binding_count + semantic_model_module_binding_count)
		fbSemanticModelBindingScopeContext(semantic_model_binding_count + semantic_model_module_binding_count)
		fbSemanticModelExportCoordinates("binding", semantic_model_binding_count + semantic_model_module_binding_count, "range", source, source)
		fbSemanticModelMacroOrigin("binding", semantic_model_binding_count + semantic_model_module_binding_count, source.macro_identity, "name")
		function = semantic_model_binding_count + semantic_model_module_binding_count
		if( is_declaration ) then fbSemanticModelAcceptedDeclaration(sym, "binding", semantic_model_binding_count + semantic_model_module_binding_count)
		hSemanticModelAliasBinding(sym, 1, semantic_model_binding_count + semantic_model_module_binding_count)
		dim as longint sourceid = fbSemanticModelCurrentSource( )
		if( sourceid > 0 ) then
			fbSemanticModelAppendProvenance("ORIG" + TABCHAR + "binding" + TABCHAR + _
				fbSemanticModelNumber(semantic_model_binding_count + semantic_model_module_binding_count) + _
				TABCHAR + fbSemanticModelNumber(sourceid))
		end if
	end if
end function

'' Keep grammar intrinsics and source-selected runtime routines in one closed
'' stream. Lowered runtime helpers never pass the source call-binding hook.
private sub hBuiltinFunctionUse(byval sym as FBSYMBOL ptr, byval reference as longint, byref kind as const string)
	if( fbSemanticExtraFactsEnabled(FB_SEMEXTRA_BUILTINS) = FALSE ) then exit sub
	if( (fbSemanticModelFullEnabled( ) = FALSE) or _
		(fbSemanticModelMacroProvenanceEnabled( ) = FALSE) ) then exit sub
	if( lex.ctx->semantic_probe ) then exit sub
	if( (sym = NULL) or _
		(semantic_model_builtin_function_count >= SEMANTIC_MODEL_MAX_BINDINGS_PER_MODEL) ) then
		fbSemanticModelFailAt("invalid accepted builtin function identity")
		exit sub
	end if
	if( reference = 0 ) then
		fbSemanticModelFailAt("accepted builtin function has no source binding")
		exit sub
	end if
	dim as string value = kind + TABCHAR + fbSemanticModelNumber(fbSemanticModelSymbolId(sym)) + TABCHAR + fbSemanticModelNumber(reference)
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + _
		fbSemanticModelNumber(fbSemanticModelSymbolId(@symbGetGlobalNamespc( ))) + TABCHAR + _
		"builtin-function-use:" + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + ":" + _
		fbSemanticModelNumber(semantic_model_builtin_function_count + 1) + TABCHAR + fbSemanticModelEscape(value))
	if( semantic_model_module_failed = FALSE ) then semantic_model_builtin_function_count += 1
end sub

'' The parser calls this only after accepting intrinsic function syntax. It
'' does not call it for a PP keyword used as a literal or a speculative parse.
sub fbSemanticModelBuiltinFunctionUse(byval sym as FBSYMBOL ptr, byref source as LEX_LOCATION)
	if( fbSemanticExtraFactsEnabled(FB_SEMEXTRA_BUILTINS) = FALSE ) then exit sub
	if( (fbSemanticModelFullEnabled( ) = FALSE) or _
		(fbSemanticModelMacroProvenanceEnabled( ) = FALSE) ) then exit sub
	if( lex.ctx->semantic_probe ) then exit sub
	if( (sym = NULL) or (sym->class <> FB_SYMBCLASS_KEYWORD) ) then
		fbSemanticModelFailAt("invalid intrinsic function keyword")
		exit sub
	end if
	dim as longint reference = hSemanticModelExportBinding(sym, source, FALSE, NULL, "symbol")
	hBuiltinFunctionUse(sym, reference, "intrinsic")
end sub

sub fbSemanticModelExportBinding _
	( byval sym as FBSYMBOL ptr, byref source as LEX_LOCATION, byval is_declaration as integer )
	'' A symbol-only reference, for example an assembler field offset, does
	'' not imply an object member expression. Expression/type parsers below
	'' supply their selected receiver explicitly through the dedicated hook.
	hSemanticModelExportBinding(sym, source, is_declaration, NULL, "symbol")
end sub

sub fbSemanticModelExportMemberBinding _
	( byval sym as FBSYMBOL ptr, byval receiver as FBSYMBOL ptr, _
	  byref source as LEX_LOCATION, byval is_type as integer )
	hSemanticModelExportBinding(sym, source, FALSE, receiver, iif(is_type, "type", "expression"))
end sub

'' Positive identities are B ordinals; a negative CALL-only tag identifies MR.
'' Neither tag changes code generation or claims an editable macro spelling.
function fbSemanticModelExportCallBinding _
	( byval sym as FBSYMBOL ptr, byval receiver as FBSYMBOL ptr, _
	  byref source as LEX_LOCATION, byval is_type as integer ) as longint
	dim as longint reference
	if( receiver = NULL ) then
		reference = hSemanticModelExportBinding(sym, source, FALSE, NULL, "symbol")
	else
		reference = hSemanticModelExportBinding(sym, source, FALSE, receiver, iif(is_type, "type", "expression"))
	end if
	if( sym <> NULL ) then
		'' Procedure occurrences need the same staged access slot as variables
		'' before the call AST can mark this actual B occurrence as a callee.
		'' Negative macro tags keep their independent source-call identity.
		if( (reference > 0) and (sym->class = FB_SYMBCLASS_PROC) ) then fbSemanticModelCaptureAccess(reference)
		if( (sym->class = FB_SYMBCLASS_PROC) and symbGetIsRTL(sym) ) then
			hBuiltinFunctionUse(sym, reference, "runtime")
		end if
	end if
	'' Only zero-argument pointer getters can feed this observation. Avoid
	'' retaining receiver entries for the much larger ordinary call stream.
	if( (is_type = FALSE) and (sym <> NULL) and (receiver <> NULL) ) then
		if( (sym->class = FB_SYMBCLASS_PROC) andalso symbIsMethod(sym) ) then
			if( typeIsPtr(symbGetFullType(sym)) ) then
				dim as FBSYMBOL ptr instance = symbGetProcHeadParam(sym)
				if( instance <> NULL ) then
					if( symbGetParamNext(instance) = NULL ) then fbSemanticModelRetainCallReceiver(reference, receiver)
				end if
			end if
		end if
	end if
	return reference
end function

sub fbSemanticModelExportMacroCallCount(byval count as longint)
	if( (fbSemanticModelFullEnabled( ) = FALSE) or _
		(fbSemanticModelMacroProvenanceEnabled( ) = FALSE) ) then exit sub
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + _
		fbSemanticModelNumber(fbSemanticModelSymbolId(@symbGetGlobalNamespc( ))) + _
		TABCHAR + "source-call-macro-count:" + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + _
		TABCHAR + fbSemanticModelNumber(count))
end sub

'' Count only B records; macro reference tags have their own identity domain.
function fbSemanticModelBindingCount( ) as longint
	return semantic_model_binding_count + semantic_model_module_binding_count
end function

'' Export a compiler-selected call that has no written callee token.
'' The owner range is a physical source anchor, not an editable call spelling.
private function hSemanticModelCallSignature _
	( _
		byval target as FBSYMBOL ptr, _
		byval owner_type as FBSYMBOL ptr _
	) as string

	dim as FBSYMBOL ptr param
	dim as FBSYMBOL ptr param_subtype
	dim as string signature = "sig2"
	dim as string mode_name, signature_part
	dim as integer param_optional, param_dimensions
	dim as longint param_subtype_id
	dim as integer skip_instance_param

	if( (hSemanticModelHasSymbol(target) = FALSE) or _
		(symbIsProc(target) = FALSE) or _
		(hSemanticModelHasSymbol(owner_type) = FALSE) ) then
		exit function
	end if

	param = symbGetProcHeadParam(target)
	skip_instance_param = symbIsMethod(target)
	while( hSemanticModelHasSymbol(param) )
		if( skip_instance_param ) then
			'' Methods store their compiler-generated instance parameter first.
			skip_instance_param = FALSE
		else
			select case symbGetParamMode(param)
			case FB_PARAMMODE_BYVAL
				mode_name = "byval"
			case FB_PARAMMODE_BYREF
				mode_name = "byref"
			case FB_PARAMMODE_BYDESC
				mode_name = "bydesc"
			case FB_PARAMMODE_VARARG
				mode_name = "vararg"
			case else
				exit function
			end select

			'' The formatted type spelling changes during a legal UDT rename. Keep
			'' the selected signature tied to the exact type symbol in this model;
			'' the preceding S record makes this identity available to consumers.
			param_subtype = symbGetSubtype(param)
			param_subtype_id = 0
			if( param_subtype <> NULL ) then
				if( hSemanticModelHasSymbol(param_subtype) = FALSE ) then exit function
				param_subtype_id = hSemanticModelSymbolId(param_subtype)
				if( param_subtype_id = 0 ) then exit function
			end if
			if( semantic_model_module_failed ) then exit function

			'' FreeBASIC TRUE is -1; the serialized signature uses stable 0/1 flags.
			param_optional = abs(symbParamIsOptional(param) <> FALSE)
			'' BYDESC dimensions -1 means the parameter accepts arrays of any rank.
			param_dimensions = param->param.bydescdimensions
			signature_part = "|" + mode_name + "|" + _
				hSemanticModelNumber(param_optional) + "|" + _
				hSemanticModelNumber(param_dimensions) + "|" + _
				fbSemanticModelTypeNumber(culng(symbGetFullType(param))) + "|" + _
				hSemanticModelNumber(param_subtype_id)
			if( len(signature) > _
				SEMANTIC_MODEL_MAX_CALL_SIGNATURE_BYTES - len(signature_part) ) then
				fbSemanticModelFailAt("semantic-model.bas:1078")
				exit function
			end if
			signature += signature_part
		end if
		param = symbGetParamNext(param)
	wend

	return signature
end function

private function hSemanticModelImplicitCallKindSupported(byref call_kind as const string) as integer
	select case call_kind
	case "default-constructor", "initializer-constructor", "new-constructor", _
		"destructor-call", "argument-constructor", "temporary-destructor", _
		"scope-exit-destructor", "delete-destructor", "return-constructor", "redim-constructor"
		return TRUE
	case else
		return FALSE
	end select
end function

'' The legacy I transport requires a nonempty source span. Macro declarations
'' can have zero-width generated tokens, but their selected constructor and
'' owning storage are still known. Record those identities before coordinates
'' are considered, and publish a closure count when the module commits.
''
'' Payload: target, owning type, call kind, statement, source context, macro.
private sub hSemanticModelConstructionObservation _
	( byval owner as FBSYMBOL ptr, byval target as FBSYMBOL ptr, _
	  byref call_kind as const string, byref source as LEX_LOCATION )
	if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( instr(call_kind, "constructor") = 0 ) then exit sub
	dim as FBSYMBOL ptr owner_type = symbGetSubtype(owner)
	if( symbIsStruct(owner) ) then owner_type = owner
	if( hSemanticModelHasSymbol(owner_type) = FALSE ) then exit sub
	if( semantic_model_module_construction_count >= SEMANTIC_MODEL_MAX_IMPLICIT_CALLS_PER_MODEL ) then
		fbSemanticModelFailAt("construction observation count limit")
		exit sub
	end if
	dim as longint ownerid = hSemanticModelSymbolId(owner)
	dim as longint targetid = hSemanticModelSymbolId(target)
	dim as longint typeid = hSemanticModelSymbolId(owner_type)
	if( (ownerid <= 0) or (targetid <= 0) or (typeid <= 0) or semantic_model_module_failed ) then exit sub
	semantic_model_module_construction_count += 1
	dim as string payload = hSemanticModelNumber(targetid) + TABCHAR + hSemanticModelNumber(typeid) + _
		TABCHAR + call_kind + TABCHAR + hSemanticModelNumber(fbSemanticModelCurrentStatement( )) + _
		TABCHAR + hSemanticModelNumber(fbSemanticModelCurrentSource( )) + _
		TABCHAR + hSemanticModelNumber(source.macro_identity)
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + hSemanticModelNumber(ownerid) + _
		TABCHAR + "construction-observation:" + hSemanticModelNumber(semantic_model_module_construction_count) + _
		TABCHAR + hSemanticModelEscape(payload))
end sub

'' Preserve explicit TYPE()/UDT()/alias() constructor selection before a
'' declaration, argument or return can redirect the temporary's storage.
'' The payload is target, statement, source context and opening macro.
'' Each module-local ordinal also owns an independent LOC receipt; consumers
'' can reject a missing selection even if its advertised count was reduced.
sub fbSemanticModelExplicitConstruction _
	( byval owner_type as FBSYMBOL ptr, byval selected as ASTNODE ptr, byref source as LEX_LOCATION )
	if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( (selected = NULL) or (owner_type = NULL) ) then exit sub
	if( (selected->class <> AST_NODECLASS_CALL) or (selected->sym = NULL) ) then
		fbSemanticModelFailAt("unavailable explicit construction selection")
		exit sub
	end if
	if( semantic_model_module_temporary_construction_count >= SEMANTIC_MODEL_MAX_IMPLICIT_CALLS_PER_MODEL ) then
		fbSemanticModelFailAt("temporary construction count limit")
		exit sub
	end if
	dim as longint typeid = hSemanticModelSymbolId(owner_type)
	dim as longint targetid = hSemanticModelSymbolId(selected->sym)
	dim as longint sourceid = fbSemanticModelCurrentSource( )
	if( (typeid <= 0) or (targetid <= 0) or (sourceid <= 0) or semantic_model_module_failed ) then exit sub
	semantic_model_module_temporary_construction_count += 1
	dim as string role = "temporary-construction:" + hSemanticModelNumber(semantic_model_module_temporary_construction_count)
	dim as string payload = hSemanticModelNumber(targetid) + TABCHAR + _
		hSemanticModelNumber(fbSemanticModelCurrentStatement( )) + TABCHAR + _
		hSemanticModelNumber(sourceid) + TABCHAR + hSemanticModelNumber(source.macro_identity)
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + hSemanticModelNumber(typeid) + _
		TABCHAR + role + TABCHAR + hSemanticModelEscape(payload))
	fbSemanticModelExportCoordinates("source-context", sourceid, role, source, source)
	fbSemanticModelMacroOrigin("symbol", typeid, source.macro_identity, role)
end sub

private sub hSemanticModelEmitImplicitCall _
	( _
		byval owner as FBSYMBOL ptr, _
		byval target as FBSYMBOL ptr, _
		byref call_kind as const string, _
		byref source as LEX_LOCATION, _
		byval source_is_physical as integer _
	)

	if( hSemanticModelImplicitCallKindSupported(call_kind) = FALSE ) then exit sub
	if( (semantic_model_file_open = FALSE) or _
		(semantic_model_module_open = FALSE) or _
		(semantic_model_expressions_only) or _
		(semantic_model_module_failed) or _
		(hSemanticModelHasSymbol(owner) = FALSE) or _
		(hSemanticModelHasSymbol(target) = FALSE) ) then
		exit sub
	end if
	hSemanticModelConstructionObservation(owner, target, call_kind, source)

	dim as LEX_LOCATION call_source = source
	dim as integer call_source_is_physical = source_is_physical
	dim as integer macro_construction_origin = FALSE
	if( (source.start_line < 1) or (source.start_column < 0) or _
		(source.end_line < source.start_line) or (source.end_column < 0) or _
		((source.end_line = source.start_line) and _
		 (source.end_column <= source.start_column)) or _
		(len(source.source_file) = 0) ) then
		'' Construction selected through generated source has no physical
		'' result range. Anchor its semantic call to the macro invocation with a
		'' nonphysical location so refactoring can validate the selected target.
		'' Cleanup calls are not source construction observations.
		if( (source.macro_identity > 0) and fbSemanticModelFullEnabled( ) and _
			(instr(call_kind, "constructor") > 0) ) then
			dim as LEX_LOCATION invocation
			if( fbSemanticModelMacroExpressionLocation(source, source, 0, 0, invocation) ) then
				call_source = invocation
				call_source_is_physical = FALSE
				macro_construction_origin = TRUE
			else
				fbSemanticModelMacroOrigin("symbol", fbSemanticModelSymbolId(target), source.macro_identity, _
					"construction-" + fbSemanticModelNumber(fbSemanticModelNextDetailIdentity( )))
				exit sub
			end if
		else
			exit sub
		end if
	end if
	if( (call_source.start_line < 1) or (call_source.start_column < 0) or _
		(call_source.end_line < call_source.start_line) or (call_source.end_column < 0) or _
		((call_source.end_line = call_source.start_line) and _
		 (call_source.end_column <= call_source.start_column)) or _
		(len(call_source.source_file) = 0) ) then
		exit sub
	end if

	if( semantic_model_implicit_call_count + _
		semantic_model_module_implicit_call_count >= _
		SEMANTIC_MODEL_MAX_IMPLICIT_CALLS_PER_MODEL ) then
		fbSemanticModelFailAt("implicit call count limit")
		exit sub
	end if

	dim as FBSYMBOL ptr owner_type = symbGetSubtype(owner)
	if( symbIsStruct(owner) ) then owner_type = owner
	if( hSemanticModelHasSymbol(owner_type) = FALSE ) then exit sub
	dim as string target_signature = hSemanticModelCallSignature(target, owner_type)
	if( len(target_signature) = 0 ) then exit sub
	dim as longint ownerid = hSemanticModelSymbolId(owner)
	dim as longint targetid = hSemanticModelSymbolId(target)
	dim as longint typeid = hSemanticModelSymbolId(owner_type)
	if( (ownerid = 0) or (targetid = 0) or (typeid = 0) or _
		(semantic_model_module_failed) ) then exit sub

	hSemanticModelAppendLine("I" + TABCHAR + hSemanticModelNumber(ownerid) + _
		TABCHAR + hSemanticModelNumber(targetid) + _
		TABCHAR + hSemanticModelNumber(typeid) + TABCHAR + call_kind + _
		TABCHAR + hSemanticModelNumber(abs(call_source_is_physical <> FALSE)) + _
		TABCHAR + hSemanticModelEscape(call_source.source_file) + _
		TABCHAR + hSemanticModelNumber(call_source.start_line) + _
		TABCHAR + hSemanticModelNumber(call_source.start_column) + _
		TABCHAR + hSemanticModelNumber(call_source.end_line) + _
		TABCHAR + hSemanticModelNumber(call_source.end_column) + _
		TABCHAR + hSemanticModelEscape(target_signature))
	if( semantic_model_module_failed = FALSE ) then
		if( macro_construction_origin ) then
			fbSemanticModelMacroOrigin("symbol", targetid, source.macro_identity, _
				"construction-" + fbSemanticModelNumber(fbSemanticModelNextDetailIdentity( )))
		end if
		semantic_model_module_implicit_call_count += 1
		'' These optional K observations extend I without changing its legacy
		'' decoder-column fields or introducing a new schema domain. The value
		'' is SRC id, UTF-16 range, byte range and mapping status, in that order.
		'' The occurrence ordinal is model-wide, just like the existing I index.
		dim as string occurrence = hSemanticModelNumber(semantic_model_implicit_call_count + semantic_model_module_implicit_call_count)
		dim as string coordinates = fbSemanticModelCoordinateFact(call_source, call_source)
		fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + hSemanticModelNumber(targetid) + _
			TABCHAR + "implicit-call-coordinate-" + occurrence + TABCHAR + hSemanticModelEscape(coordinates))
		fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + hSemanticModelNumber(targetid) + _
			TABCHAR + "implicit-call-origin-" + occurrence + TABCHAR + hSemanticModelNumber(source.macro_identity))
	end if
end sub

sub fbSemanticModelExportImplicitCall _
	( _
		byval owner as FBSYMBOL ptr, _
		byval target as FBSYMBOL ptr, _
		byval call_kind as string, _
		byref source as LEX_LOCATION _
	)
	if( hSemanticModelImplicitCallKindSupported(call_kind) = FALSE ) then exit sub
	hSemanticModelEmitImplicitCall(owner, target, call_kind, source, _
		hSemanticModelLocationIsPhysical(source))
end sub

sub fbSemanticModelSetPendingScopeExitSource _
	( _
		byref source as LEX_LOCATION, _
		byval nonphysical_tokens as longint _
	)
	semantic_model_pending_scope_exit_valid = FALSE
	if( (semantic_model_file_open = FALSE) or _
		(semantic_model_module_open = FALSE) or _
		(semantic_model_expressions_only) or _
		(semantic_model_module_failed) ) then
		exit sub
	end if
	semantic_model_pending_scope_exit_source = source
	semantic_model_pending_scope_exit_nonphysical = nonphysical_tokens
	semantic_model_pending_scope_exit_valid = TRUE
end sub

sub fbSemanticModelAttachPendingScopeExitSource(byval branch as ASTNODE ptr)
	if( branch = NULL ) then
		semantic_model_pending_scope_exit_valid = FALSE
		exit sub
	end if

	branch->break.semantic_dependency = -1
	branch->break.semantic_start_line = 0
	branch->break.semantic_start_column = 0
	branch->break.semantic_end_line = 0
	branch->break.semantic_end_column = 0
	if( semantic_model_pending_scope_exit_valid = FALSE ) then exit sub

	dim as LEX_LOCATION source = semantic_model_pending_scope_exit_source
	semantic_model_pending_scope_exit_valid = FALSE
	if( (source.start_line < 1) or (source.start_column < 0) or _
		(source.end_line < source.start_line) or (source.end_column < 0) or _
		((source.end_line = source.start_line) and _
		 (source.end_column <= source.start_column)) or _
		(len(source.source_file) = 0) or _
		(hSemanticModelLocationIsPhysical(source) = FALSE) or _
		(lexGetNonphysicalTokenCount() <> semantic_model_pending_scope_exit_nonphysical) or _
		(hSemanticModelRangeFitsCurrentSourceLine(source) = FALSE) ) then
		exit sub
	end if

	fbSemanticModelAddDependency(source.source_file)
	dim as integer source_dependency = -1
	for index as integer = 0 to semantic_model_dependency_count - 1
		if( semantic_model_dependencies(index) = source.source_file ) then
			source_dependency = index
			exit for
		end if
	next
	if( source_dependency < 0 ) then exit sub

	branch->break.semantic_dependency = source_dependency
	branch->break.semantic_start_line = source.start_line
	branch->break.semantic_start_column = source.start_column
	branch->break.semantic_end_line = source.end_line
	branch->break.semantic_end_column = source.end_column
end sub

sub fbSemanticModelExportScopeExitDestructor _
	( _
		byval owner as FBSYMBOL ptr, _
		byval target as FBSYMBOL ptr, _
		byval source_dependency as integer, _
		byval start_line as integer, _
		byval start_column as integer, _
		byval end_line as integer, _
		byval end_column as integer _
	)

	if( (source_dependency < 0) or _
		(source_dependency >= semantic_model_dependency_count) ) then
		exit sub
	end if
	dim as LEX_LOCATION source
	source.source_file = semantic_model_dependencies(source_dependency)
	source.start_line = start_line
	source.start_column = start_column
	source.end_line = end_line
	source.end_column = end_column
	source.is_physical = TRUE
	hSemanticModelEmitImplicitCall(owner, target, "scope-exit-destructor", source, TRUE)
end sub

sub fbSemanticModelExportTemporaryDestructor _
	( _
		byval owner as FBSYMBOL ptr, _
		byval target as FBSYMBOL ptr, _
		byval source_dependency as integer, _
		byval start_line as integer, _
		byval start_column as integer, _
		byval end_line as integer, _
		byval end_column as integer _
	)
	dim as LEX_LOCATION source
	if( (source_dependency < 0) or _
		(source_dependency >= semantic_model_dependency_count) ) then
		exit sub
	end if
	source.source_file = semantic_model_dependencies(source_dependency)
	source.start_line = start_line
	source.start_column = start_column
	source.end_line = end_line
	source.end_column = end_column
	source.is_physical = TRUE
	fbSemanticModelExportImplicitCall(owner, target, "temporary-destructor", source)
end sub

private function hSemanticModelTypeKind(byval sym as FBSYMBOL ptr) as string
	dim as integer dtype

	if( sym = NULL ) then return "other"

	dtype = sym->typ
	if( (typeGetPtrCnt(dtype) > 0) or _
		(typeGet(dtype) = FB_DATATYPE_POINTER) ) then
		return "pointer"
	end if
	'' CHAR/WCHAR are the language's ZSTRING/WSTRING storage types even
	'' though their individual code units belong to the integer data class.
	if( (typeGet(dtype) = FB_DATATYPE_CHAR) or (typeGet(dtype) = FB_DATATYPE_WCHAR) ) then
		return "fixed-string"
	end if

	select case typeGetClass(dtype)
	case FB_DATACLASS_INTEGER, FB_DATACLASS_FPOINT
		return "numeric"
	case FB_DATACLASS_STRING
		if( typeIsDynamicString( typeGet(dtype) ) ) then
			return "dynamic-string"
		end if
		return "fixed-string"
	case FB_DATACLASS_UDT
		return "aggregate"
	case FB_DATACLASS_PROC
		return "procedure"
	case else
		return "other"
	end select
end function

function fbSemanticModelTypeKind(byval sym as FBSYMBOL ptr) as string
	return hSemanticModelTypeKind(sym)
end function

private sub hSemanticModelExportVariableType(byval sym as FBSYMBOL ptr, _
	byref procname as string)
	dim as longint symbolid
	dim as string variablename

	if( hSemanticModelHasSymbol(sym) = FALSE ) then exit sub
	if( symbIsVar(sym) = FALSE ) then exit sub
	if( semantic_model_module_failed ) then exit sub
	if( sym->id.name = NULL ) then exit sub

	symbolid = hSemanticModelSymbolId(sym)
	if( (symbolid = 0) or (semantic_model_module_failed) ) then exit sub

	variablename = *sym->id.name
	hSemanticModelAppendLine("V" + TABCHAR + hSemanticModelNumber(symbolid) + TABCHAR + _
		hSemanticModelEscape(procname) + TABCHAR + hSemanticModelEscape(variablename) + _
		TABCHAR + hSemanticModelTypeKind(sym))
	if( semantic_model_module_failed = FALSE ) then
		semantic_model_module_type_fact_count += 1
	end if
end sub

sub fbSemanticModelExportVariable(byval sym as FBSYMBOL ptr)
	dim as string procname
	dim as FBSYMBOL ptr owner = sym
	'' Nested scopes belong to their nearest procedure. Namespace globals
	'' keep an empty procedure name, as in earlier sidecar schemas.
	dim as integer depth = 0
	do while depth <= FB_MAXSCOPEDEPTH
		if( (owner = NULL) or (owner->symtb = NULL) ) then exit do
		owner = owner->symtb->owner
		if( owner = NULL ) then exit do
		if( symbIsProc(owner) ) then
			if( owner->id.name <> NULL ) then procname = *owner->id.name
			exit do
		end if
		depth += 1
	loop
	hSemanticModelExportVariableType(sym, procname)
end sub

private function hSemanticModelNodeOperator(byval node as ASTNODE ptr) as integer
	select case node->class
	case AST_NODECLASS_ASSIGN, AST_NODECLASS_BOP, AST_NODECLASS_UOP, _
		AST_NODECLASS_ADDROF, AST_NODECLASS_BRANCH
		return node->op.op
	case AST_NODECLASS_MEM
		return node->mem.op
	case AST_NODECLASS_CONV
		'' CONV uses AST_NODE_CAST, not AST_NODE_OP. Its union member contains
		'' conversion flags, so there is no raw operator code to report.
		return -1
	case AST_NODECLASS_DBG
		return node->dbg.op
	case else
		'' Most node classes do not carry an AST operator payload.
		return -1
	end select
end function

private function hSemanticModelConceptOperatorCode(byval op as integer) as string
	'' These codes are the editor-facing vocabulary; AST operator IDs remain
	'' compiler diagnostics and are not a stable external interface.
	select case op
	case AST_OP_ASSIGN: return "assign"
	case AST_OP_ADD_SELF: return "add-assign"
	case AST_OP_SUB_SELF: return "subtract-assign"
	case AST_OP_MUL_SELF: return "multiply-assign"
	case AST_OP_DIV_SELF: return "divide-assign"
	case AST_OP_INTDIV_SELF: return "integer-divide-assign"
	case AST_OP_MOD_SELF: return "modulo-assign"
	case AST_OP_AND_SELF: return "and-assign"
	case AST_OP_OR_SELF: return "or-assign"
	case AST_OP_ANDALSO_SELF: return "logical-and-assign"
	case AST_OP_ORELSE_SELF: return "logical-or-assign"
	case AST_OP_XOR_SELF: return "xor-assign"
	case AST_OP_EQV_SELF: return "equivalence-assign"
	case AST_OP_IMP_SELF: return "implication-assign"
	case AST_OP_SHL_SELF: return "shift-left-assign"
	case AST_OP_SHR_SELF: return "shift-right-assign"
	case AST_OP_POW_SELF: return "power-assign"
	case AST_OP_CONCAT_SELF: return "concatenate-assign"
	case AST_OP_ADD: return "add"
	case AST_OP_SUB: return "subtract"
	case AST_OP_MUL: return "multiply"
	case AST_OP_DIV: return "divide"
	case AST_OP_INTDIV: return "integer-divide"
	case AST_OP_MOD: return "modulo"
	case AST_OP_AND: return "and"
	case AST_OP_OR: return "or"
	case AST_OP_ANDALSO: return "logical-and"
	case AST_OP_ORELSE: return "logical-or"
	case AST_OP_XOR: return "xor"
	case AST_OP_EQV: return "equivalence"
	case AST_OP_IMP: return "implication"
	case AST_OP_SHL: return "shift-left"
	case AST_OP_SHR: return "shift-right"
	case AST_OP_POW: return "power"
	case AST_OP_CONCAT: return "concatenate"
	case AST_OP_EQ: return "equal"
	case AST_OP_GT: return "greater-than"
	case AST_OP_LT: return "less-than"
	case AST_OP_NE: return "not-equal"
	case AST_OP_GE: return "greater-or-equal"
	case AST_OP_LE: return "less-or-equal"
	case AST_OP_IS: return "identity-test"
	case AST_OP_NOT: return "not"
	case AST_OP_BOOLNOT: return "logical-not"
	case AST_OP_PLUS: return "unary-plus"
	case AST_OP_NEG: return "negate"
	case AST_OP_ADDROF: return "address-of"
	case AST_OP_DEREF: return "dereference"
	case AST_OP_PTRINDEX: return "index"
	case AST_OP_CAST: return "cast"
	case AST_OP_FLDDEREF: return "member-access"
	case AST_OP_LEN: return "length"
	case AST_OP_FOR: return "iterator-initialize"
	case AST_OP_STEP: return "iterator-step"
	case AST_OP_NEXT: return "iterator-next"
	case AST_OP_TOINT: return "convert-to-integer"
	case AST_OP_TOFLT: return "convert-to-float"
	case AST_OP_TOBOOL: return "convert-to-boolean"
	case AST_OP_TOSIGNED: return "convert-to-signed"
	case AST_OP_TOUNSIGNED: return "convert-to-unsigned"
	case AST_OP_ABS: return "absolute-value"
	case AST_OP_SGN: return "sign"
	case AST_OP_SIN: return "sine"
	case AST_OP_ASIN: return "arcsine"
	case AST_OP_COS: return "cosine"
	case AST_OP_ACOS: return "arccosine"
	case AST_OP_TAN: return "tangent"
	case AST_OP_ATAN: return "arctangent"
	case AST_OP_ATAN2: return "arctangent2"
	case AST_OP_SQRT: return "square-root"
	case AST_OP_RSQRT: return "reciprocal-square-root"
	case AST_OP_RCP: return "reciprocal"
	case AST_OP_LOG: return "logarithm"
	case AST_OP_EXP: return "exponential"
	case AST_OP_FLOOR: return "floor"
	case AST_OP_FIX: return "truncate"
	case AST_OP_FRAC: return "fractional-part"
	case AST_OP_NEW: return "allocate"
	case AST_OP_NEW_VEC: return "allocate-array"
	case AST_OP_DEL: return "deallocate"
	case AST_OP_DEL_VEC: return "deallocate-array"
	case AST_OP_NEW_SELF: return "allocate"
	case AST_OP_NEW_VEC_SELF: return "allocate-array"
	case AST_OP_DEL_SELF: return "deallocate"
	case AST_OP_DEL_VEC_SELF: return "deallocate-array"
	case AST_OP_VA_START: return "va-start"
	case AST_OP_VA_END: return "va-end"
	case AST_OP_VA_COPY: return "va-copy"
	case AST_OP_VA_ARG: return "va-arg"
	case else
		return ""
	end select
end function

function fbSemanticModelOperatorCode(byval op as integer) as string
	return hSemanticModelConceptOperatorCode(op)
end function

function fbSemanticModelSelectedOperationTarget _
	( byval expression as ASTNODE ptr, byref kind as string, byval assignment_sequence as integer ) as longint
	kind = "builtin"
	dim as longint targetid = 0
	'' Value-producing wrappers may surround a selected overloaded operation.
	'' Follow only their result edge, so nested operand calls cannot become the
	'' callee of the outer source operator.
	dim as ASTNODE ptr node = expression
	dim as integer depth = 0
	do while depth <= SEMANTIC_MODEL_MAX_OPERATION_WRAPPER_DEPTH
		if( node = NULL ) then exit do
		select case node->class
		case AST_NODECLASS_CALL
			'' A virtual call's symbol names the generated dispatch variable.
			'' Keep the selected source operator, as the lowered call exporter
			'' does for its static-target relation, without changing dispatch.
			dim as FBSYMBOL ptr selected = node->call.semantic_target
			if( selected = NULL ) then selected = node->sym
			if( hSemanticModelHasSymbol(selected) andalso symbIsProc(selected) andalso symbIsOperator(selected) ) then
				kind = "overloaded"
				targetid = hSemanticModelSymbolId(selected)
			end if
			exit do
		case AST_NODECLASS_CALLCTOR
			node = node->l
		case AST_NODECLASS_CONV
			node = node->l
		case AST_NODECLASS_LINK
			select case node->link.ret
			case AST_LINK_RETURN_LEFT: node = node->l
			case AST_LINK_RETURN_RIGHT: node = node->r
			case AST_LINK_RETURN_NONE
				'' An accepted assignment's final store is the right-hand
				'' statement of its sequencing links. Value operators retain
				'' the existing result-edge rule and never inspect operands.
				if( assignment_sequence ) then
					node = node->r
				else
					exit do
				end if
			case else: exit do
			end select
		case else
			exit do
		end select
		depth += 1
	loop
	return targetid
end function

sub fbSemanticModelAcceptAssignmentInputs _
	( byref inputs as const string, byval selected as ASTNODE ptr, byval op as integer, _
	  byref assignment_kind as const string, byref source as LEX_LOCATION, byval compound_operands as longint, _
	  byval destination as LEX_LOCATION ptr )
	if( (fbSemanticModelFullEnabled( ) = FALSE) or (selected = NULL) or (len(inputs) = 0) ) then exit sub
	dim as string code = hSemanticModelConceptOperatorCode(op), kind
	dim as longint targetid
	if( assignment_kind = "compound" ) then
		targetid = fbSemanticModelCompoundTarget(compound_operands, kind)
	else
		targetid = fbSemanticModelSelectedOperationTarget(selected, kind, TRUE)
	end if
	if( len(kind) = 0 ) then exit sub
	fbSemanticModelRecordAssignmentInputs(inputs, assignment_kind, code, kind, targetid, source, destination)
end sub

sub fbSemanticModelExportOperation(byval expression as ASTNODE ptr, _
	byval op as integer, byref source as LEX_LOCATION)
	if( (fbSemanticModelFullEnabled( ) = FALSE) or (expression = NULL) ) then exit sub
	dim as string code = hSemanticModelConceptOperatorCode(op)
	if( len(code) = 0 ) then exit sub
	if( (source.start_line < 1) or (source.start_column < 0) or _
		(source.end_line < source.start_line) or (source.end_column < 0) or _
		((source.end_line = source.start_line) and (source.end_column <= source.start_column)) ) then exit sub
	dim as string kind
	dim as longint targetid = fbSemanticModelSelectedOperationTarget(expression, kind)
	dim as integer physical = abs(hSemanticModelLocationIsPhysical(source) and _
		hSemanticModelRangeFitsCurrentSourceLine(source))
	fbSemanticModelAppendDetail("O" + TABCHAR + code + TABCHAR + kind + TABCHAR + _
		hSemanticModelNumber(targetid) + TABCHAR + hSemanticModelNumber(physical) + TABCHAR + _
		hSemanticModelEscape(source.source_file) + TABCHAR + hSemanticModelNumber(source.start_line) + _
		TABCHAR + hSemanticModelNumber(source.start_column) + TABCHAR + _
		hSemanticModelNumber(source.end_line) + TABCHAR + hSemanticModelNumber(source.end_column))
end sub

'' Source memory applications survive even when constant folding or an
'' unevaluated query removes the lowered CALL. A bounded parser context records
'' declaration-time expressions which must later be replayed by consumers.
function fbSemanticModelBeginSourceMemoryContext _
	( byval owner as FBSYMBOL ptr, byref context_kind as const string ) as integer
	if( (fbSemanticModelFullEnabled( ) = FALSE) or _
		(fbSemanticModelMacroProvenanceEnabled( ) = FALSE) ) then return 0
	dim as integer kind
	select case context_kind
	case "formal-default"
		if( (owner = NULL) or (owner->class <> FB_SYMBCLASS_PARAM) ) then
			fbSemanticModelFailAt("source memory default context lacks its formal")
			return 0
		end if
		kind = 1
	case "field-initializer"
		if( (owner = NULL) or (owner->class <> FB_SYMBCLASS_FIELD) ) then
			fbSemanticModelFailAt("source memory field context lacks its field")
			return 0
		end if
		kind = 2
	case else
		fbSemanticModelFailAt("source memory context kind is invalid")
		return 0
	end select
	if( semantic_model_memory_context_depth >= SEMANTIC_MODEL_MAX_MEMORY_CONTEXT_DEPTH ) then
		fbSemanticModelFailAt("source memory context nesting limit")
		return 0
	end if
	semantic_model_memory_contexts(semantic_model_memory_context_depth).owner = owner
	semantic_model_memory_contexts(semantic_model_memory_context_depth).kind = kind
	semantic_model_memory_context_depth += 1
	return semantic_model_memory_context_depth
end function

sub fbSemanticModelEndSourceMemoryContext(byval token as integer)
	if( token = 0 ) then exit sub
	if( (token <> semantic_model_memory_context_depth) or _
		(semantic_model_memory_context_depth < 1) ) then
		fbSemanticModelFailAt("source memory context nesting is unbalanced")
		semantic_model_memory_context_depth = 0
		exit sub
	end if
	semantic_model_memory_context_depth -= 1
	semantic_model_memory_contexts(semantic_model_memory_context_depth).owner = NULL
	semantic_model_memory_contexts(semantic_model_memory_context_depth).kind = 0
end sub

sub fbSemanticModelSourceMemoryApplication(byval expression as ASTNODE ptr, _
	byval op as integer, byref source as LEX_LOCATION)
	if( (fbSemanticModelFullEnabled( ) = FALSE) or (expression = NULL) ) then exit sub
	if( fbSemanticModelMacroProvenanceEnabled( ) = FALSE ) then
		'' Preserve the older operation observation in macro-compact mode,
		'' without claiming the complete source-application contract.
		fbSemanticModelExportOperation(expression, op, source)
		exit sub
	end if
	dim as string role = hSemanticModelConceptOperatorCode(op), operation_kind
	select case role
	case "allocate", "allocate-array", "deallocate", "deallocate-array"
	case else
		fbSemanticModelFailAt("source memory application role is invalid")
		exit sub
	end select
	dim as longint targetid = fbSemanticModelSelectedOperationTarget(expression, operation_kind)
	dim as longint ownerid = fbSemanticModelSymbolId(@symbGetGlobalNamespc( ))
	dim as longint statementid = fbSemanticModelCurrentStatement( )
	dim as longint sourceid = fbSemanticModelCurrentSource( )
	if( (operation_kind <> "overloaded") or (targetid <= 0) or (ownerid <= 0) or _
		(statementid <= 0) or (sourceid <= 0) ) then
		fbSemanticModelFailAt("source memory application lacks selected ownership")
		exit sub
	end if
	'' A replacement NEW/DELETE token can be only a logical point. The
	'' existing macro observer retains its real invocation and raw coordinates.
	'' That is a reporting anchor, never an editable spelling of the operator.
	dim as LEX_LOCATION observed_source = source
	if( (source.macro_identity > 0) and (source.raw_valid = FALSE) ) then
		if( fbSemanticModelMacroExpressionLocation(source, source, 0, 0, observed_source) = FALSE ) then
			fbSemanticModelFailAt("source memory macro invocation is unavailable")
			exit sub
		end if
	end if
	if( (observed_source.raw_valid = FALSE) or (observed_source.source_context <> sourceid) ) then
		fbSemanticModelFailAt("source memory application lacks its original source context")
		exit sub
	end if
	if( semantic_model_module_memory_application_count >= _
		SEMANTIC_MODEL_MAX_IMPLICIT_CALLS_PER_MODEL ) then
		fbSemanticModelFailAt("source memory application count limit")
		exit sub
	end if
	dim as string context_kind = "direct", relation_kind
	dim as FBSYMBOL ptr context_owner = NULL
	if( semantic_model_memory_context_depth > 0 ) then
		with semantic_model_memory_contexts(semantic_model_memory_context_depth - 1)
			context_owner = .owner
			select case .kind
			case 1: context_kind = "formal-default": relation_kind = "source-memory-default-formal"
			case 2: context_kind = "field-initializer": relation_kind = "source-memory-field"
			case else
				fbSemanticModelFailAt("source memory context state is invalid")
				exit sub
			end select
		end with
	end if
	semantic_model_module_memory_application_count += 1
	dim as longint ordinal = semantic_model_module_memory_application_count
	dim as string key = "source-memory-application:" + hSemanticModelNumber(ordinal)
	dim as string payload = role + TABCHAR + hSemanticModelNumber(statementid) + TABCHAR + _
		hSemanticModelNumber(sourceid) + TABCHAR + hSemanticModelNumber(source.macro_identity) + _
		TABCHAR + context_kind
	dim as LEX_LOCATION operation_source = observed_source
	if( observed_source.is_physical = FALSE ) then
		'' #LINE names are logical aliases, including env.inf.incfile. The
		'' opened source revision retains the actual path. Pair the operation with
		'' that observed raw anchor, rather than mixing logical and raw paths.
		dim as string opened_path = fbSemanticModelSourcePath(sourceid)
		if( len(opened_path) = 0 ) then
			fbSemanticModelFailAt("source memory application lacks its opened file")
			exit sub
		end if
		operation_source.source_file = opened_path
		operation_source.start_line = observed_source.raw_start_line
		operation_source.start_column = observed_source.raw_start_column
		operation_source.end_line = observed_source.raw_end_line
		operation_source.end_column = observed_source.raw_end_column
	end if
	'' Exactly one operation precedes each application, including macro-only
	'' selections which had no surviving legacy operator range.
	fbSemanticModelExportOperation(expression, op, operation_source)
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + _
		hSemanticModelNumber(ownerid) + TABCHAR + key + TABCHAR + hSemanticModelEscape(payload))
	fbSemanticModelAppendDetail("H" + TABCHAR + "symbol" + TABCHAR + _
		hSemanticModelNumber(ownerid) + TABCHAR + "symbol" + TABCHAR + _
		hSemanticModelNumber(targetid) + TABCHAR + "source-memory-target" + TABCHAR + _
		hSemanticModelNumber(ordinal))
	if( context_owner <> NULL ) then
		fbSemanticModelExportRelation("symbol", ownerid, context_owner, relation_kind, ordinal)
	end if
	fbSemanticModelExportCoordinates("source-context", sourceid, key, observed_source, observed_source)
	fbSemanticModelMacroOrigin("symbol", ownerid, source.macro_identity, key)
end sub

private function hSemanticModelConceptOperator(byval node as ASTNODE ptr, _
	byref operator_kind as string) as string
	dim as integer op
	dim as string operator_code

	operator_kind = "none"
	if( node = NULL ) then return ""

	if( (node->class = AST_NODECLASS_CALL) or _
		(node->class = AST_NODECLASS_CALLCTOR) ) then
		if( hSemanticModelHasSymbol(node->sym) = FALSE ) then return ""
		if( (symbIsProc(node->sym) = FALSE) or _
			(symbIsOperator(node->sym) = FALSE) ) then return ""
		op = symbGetProcOpOvl(node->sym)
		operator_kind = "overloaded"
	else
		select case node->class
		case AST_NODECLASS_ASSIGN
			op = AST_OP_ASSIGN
		case AST_NODECLASS_IDX
			operator_kind = "builtin"
			return "index"
		case AST_NODECLASS_FIELD
			operator_kind = "builtin"
			return "member-access"
		case AST_NODECLASS_DEREF
			op = AST_OP_DEREF
		case AST_NODECLASS_CONV
			'' CONV has no raw AST operator union member. Its conceptual
			'' operation is still a built-in cast, including generic CAST
			'' and conversions to the newer wide integer types.
			op = AST_OP_CAST
		case AST_NODECLASS_BOP, AST_NODECLASS_UOP, _
			AST_NODECLASS_ADDROF, AST_NODECLASS_MEM
			op = hSemanticModelNodeOperator(node)
		case else
			return ""
		end select
		operator_kind = "builtin"
	end if

	operator_code = hSemanticModelConceptOperatorCode(op)
	if( len(operator_code) = 0 ) then operator_kind = "none"
	return operator_code
end function

private function hSemanticModelSourceCodeUnitWidth() as integer
	'' Source encodings use power-of-two code units: 1, 2 or 4 bytes.
	select case env.inf.format
	case FBFILE_FORMAT_UTF16LE, FBFILE_FORMAT_UTF16BE
		return 2
	case FBFILE_FORMAT_UTF32LE, FBFILE_FORMAT_UTF32BE
		return 4
	case else
		return 1
	end select
end function

private function hSemanticModelSourceBOMLength() as integer
	select case env.inf.format
	case FBFILE_FORMAT_UTF8
		return 3
	case FBFILE_FORMAT_UTF16LE, FBFILE_FORMAT_UTF16BE
		return 2
	case FBFILE_FORMAT_UTF32LE, FBFILE_FORMAT_UTF32BE
		return 4
	case else
		return 0
	end select
end function

private function hSemanticModelSourceLineLimitBytes() as longint
	dim as integer bytes_per_column = 1
	select case env.inf.format
	case FBFILE_FORMAT_UTF8, FBFILE_FORMAT_UTF32LE, FBFILE_FORMAT_UTF32BE
		bytes_per_column = 4
	case FBFILE_FORMAT_UTF16LE, FBFILE_FORMAT_UTF16BE
		bytes_per_column = 2
	end select
	return culngint(LEX_MAXBUFFCHARS) * bytes_per_column
end function

private function hSemanticModelReadSourceCodeUnit _
	( _
		byref source_text as string, _
		byval offset as integer _
	) as ulongint

	dim as ubyte ptr source_bytes = cast(ubyte ptr, strptr(source_text))
	select case env.inf.format
	case FBFILE_FORMAT_UTF16LE
		return culngint(source_bytes[offset]) or _
			(culngint(source_bytes[offset + 1]) shl 8)
	case FBFILE_FORMAT_UTF16BE
		return (culngint(source_bytes[offset]) shl 8) or _
			culngint(source_bytes[offset + 1])
	case FBFILE_FORMAT_UTF32LE
		return culngint(source_bytes[offset]) or _
			(culngint(source_bytes[offset + 1]) shl 8) or _
			(culngint(source_bytes[offset + 2]) shl 16) or _
			(culngint(source_bytes[offset + 3]) shl 24)
	case FBFILE_FORMAT_UTF32BE
		return (culngint(source_bytes[offset]) shl 24) or _
			(culngint(source_bytes[offset + 1]) shl 16) or _
			(culngint(source_bytes[offset + 2]) shl 8) or _
			culngint(source_bytes[offset + 3])
	case else
		return source_bytes[offset]
	end select
end function

private function hSemanticModelUTF8SourceColumnCount(byref source_line as string) as integer
	dim as ubyte ptr source_bytes = cast(ubyte ptr, strptr(source_line))
	dim as integer column = 0, index = 0

	do while( index < len(source_line) )
		dim as integer first_byte = source_bytes[index]
		if( first_byte <= &h7F ) then
			column += 1
			index += 1
		elseif( (first_byte >= &hC2) and (first_byte <= &hDF) ) then
			if( index + 1 >= len(source_line) ) then return -1
			if( (source_bytes[index + 1] < &h80) or _
				(source_bytes[index + 1] > &hBF) ) then return -1
			column += 1
			index += 2
		elseif( (first_byte >= &hE0) and (first_byte <= &hEF) ) then
			if( index + 2 >= len(source_line) ) then return -1
			dim as integer second_byte3 = source_bytes[index + 1]
			dim as integer third_byte3 = source_bytes[index + 2]
			if( (second_byte3 < &h80) or (second_byte3 > &hBF) or _
				(third_byte3 < &h80) or (third_byte3 > &hBF) ) then return -1
			if( ((first_byte = &hE0) and (second_byte3 < &hA0)) or _
				((first_byte = &hED) and (second_byte3 > &h9F)) ) then return -1
			column += 1
			index += 3
		elseif( (first_byte >= &hF0) and (first_byte <= &hF4) ) then
			if( index + 3 >= len(source_line) ) then return -1
			dim as integer second_byte4 = source_bytes[index + 1]
			dim as integer third_byte4 = source_bytes[index + 2]
			dim as integer fourth_byte4 = source_bytes[index + 3]
			if( (second_byte4 < &h80) or (second_byte4 > &hBF) or _
				(third_byte4 < &h80) or (third_byte4 > &hBF) or _
				(fourth_byte4 < &h80) or (fourth_byte4 > &hBF) ) then return -1
			if( ((first_byte = &hF0) and (second_byte4 < &h90)) or _
				((first_byte = &hF4) and (second_byte4 > &h8F)) ) then return -1
			column += 2
			index += 4
		else
			return -1
		end if
	loop

	return column
end function

private function hSemanticModelSourceColumnCount(byref source_line as string) as integer
	if( len(source_line) = 0 ) then return 0
	if( env.inf.format = FBFILE_FORMAT_UTF8 ) then
		return hSemanticModelUTF8SourceColumnCount(source_line)
	end if
	dim as integer unit_width = hSemanticModelSourceCodeUnitWidth()
	if( (len(source_line) And (unit_width - 1)) <> 0 ) then return -1

	dim as integer column = 0
	if( (env.inf.format = FBFILE_FORMAT_UTF16LE) or _
		(env.inf.format = FBFILE_FORMAT_UTF16BE) ) then
		dim as integer index = 0
		do while( index < len(source_line) )
			dim as ulongint code_unit = hSemanticModelReadSourceCodeUnit(source_line, index)
			if( (code_unit >= &hD800) and (code_unit <= &hDBFF) ) then
				if( index + 2 >= len(source_line) ) then return -1
				dim as ulongint low_surrogate = hSemanticModelReadSourceCodeUnit(source_line, index + 2)
				if( (low_surrogate < &hDC00) or (low_surrogate > &hDFFF) ) then return -1
				column += 2
				index += 4
			elseif( (code_unit >= &hDC00) and (code_unit <= &hDFFF) ) then
				return -1
			else
				column += 1
				index += 2
			end if
		loop
		return column
	end if

	if( (env.inf.format = FBFILE_FORMAT_UTF32LE) or _
		(env.inf.format = FBFILE_FORMAT_UTF32BE) ) then
		for index as integer = 0 to len(source_line) - 1 step 4
			dim as ulongint codepoint = hSemanticModelReadSourceCodeUnit(source_line, index)
			if( (codepoint > &h10FFFF) or _
				((codepoint >= &hD800) and (codepoint <= &hDFFF)) ) then
				return -1
			end if
			column += iif(codepoint > &hFFFF, 2, 1)
		next
		return column
	end if

	dim as ubyte ptr source_bytes = cast(ubyte ptr, strptr(source_line))
	dim as integer utf8_continuations_left = 0, utf8_sequence_first = 0
	for index as integer = 0 to len(source_line) - 1
		lexAdvanceByteColumn(source_bytes[index], column, utf8_continuations_left, utf8_sequence_first)
	next
	'' A terminator settles a truncated UTF-8 prefix. It is not part of the
	'' physical line, so exclude the terminator's own column afterwards.
	lexAdvanceByteColumn(0, column, utf8_continuations_left, utf8_sequence_first)
	column -= 1

	return column

end function

private function hSemanticModelReadCurrentSourceLine _
	( _
		byval current_physical_line as integer, _
		byref source_line as string _
	) as integer

	const READ_CHUNK_BYTES = 1024
	dim as longint old_file_position = seek(env.inf.num)
	dim as longint file_length = lof(env.inf.num)
	dim as longint scan_position, line_start
	dim as integer unit_width = hSemanticModelSourceCodeUnitWidth()
	dim as integer bom_length = hSemanticModelSourceBOMLength()
	dim as longint max_line_bytes = hSemanticModelSourceLineLimitBytes()
	dim as integer chunk_length, index, scan_line
	dim as integer valid = TRUE, found_line_end = FALSE
	dim as string chunk, line_feed_unit
	dim as ulongint source_char

	function = FALSE
	source_line = ""
	if( (current_physical_line < 1) or (file_length < bom_length) or _
		(((file_length - bom_length) And (unit_width - 1)) <> 0) ) then
		seek #env.inf.num, old_file_position
		exit function
	end if

	'' Keep a forward-only physical line cursor so checking many consecutive
	'' expressions does not rescan the entire encoded file for each line.
	if( semantic_model_source_scan_valid and _
		(semantic_model_source_scan_file = env.inf.name) and _
		(semantic_model_source_scan_format = env.inf.format) and _
		(current_physical_line >= semantic_model_source_scan_line) ) then
		scan_line = semantic_model_source_scan_line
		scan_position = semantic_model_source_scan_filepos
	else
		scan_line = 1
		scan_position = bom_length
	end if

	do while( (valid) and (scan_line <= current_physical_line) )
		line_start = scan_position
		found_line_end = FALSE
		source_line = ""
			do while( (valid) and (found_line_end = FALSE) and _
				(scan_position < file_length) )
			chunk_length = iif(file_length - scan_position > READ_CHUNK_BYTES, _
				READ_CHUNK_BYTES, file_length - scan_position)
			chunk_length -= (chunk_length And (unit_width - 1))
			if( chunk_length <= 0 ) then
				valid = FALSE
				exit do
			end if
			chunk = space(chunk_length)
			if( get(#env.inf.num, scan_position + 1, chunk) <> 0 ) then
				valid = FALSE
				exit do
			end if
			for index = 0 to chunk_length - unit_width step unit_width
				source_char = hSemanticModelReadSourceCodeUnit(chunk, index)
				if( (source_char = 10) or (source_char = 13) ) then
					if( scan_line = current_physical_line ) then
						if( scan_position - line_start + index > max_line_bytes ) then
							valid = FALSE
						elseif( index > 0 ) then
							source_line += left(chunk, index)
						end if
					end if
					scan_position += index + unit_width
					if( (source_char = 13) and _
						(scan_position + unit_width <= file_length) ) then
						line_feed_unit = space(unit_width)
						if( get(#env.inf.num, scan_position + 1, line_feed_unit) <> 0 ) then
							valid = FALSE
						elseif( hSemanticModelReadSourceCodeUnit(line_feed_unit, 0) = 10 ) then
							scan_position += unit_width
						end if
					end if
					found_line_end = TRUE
					exit for
				end if
			next
			if( (valid) and (found_line_end = FALSE) ) then
				scan_position += chunk_length
				if( scan_line = current_physical_line ) then
					if( scan_position - line_start > max_line_bytes ) then
						valid = FALSE
					else
						source_line += chunk
					end if
				end if
			end if
		loop

		if( (valid = FALSE) or (scan_line = current_physical_line) ) then
			exit do
		end if
		if( found_line_end = FALSE ) then
			valid = FALSE
			exit do
		end if
		scan_line += 1
	loop

	seek #env.inf.num, old_file_position
	if( valid and (scan_line = current_physical_line) ) then
		semantic_model_source_scan_valid = TRUE
		semantic_model_source_scan_file = env.inf.name
		semantic_model_source_scan_format = env.inf.format
		semantic_model_source_scan_line = current_physical_line + 1
		semantic_model_source_scan_filepos = scan_position
		return TRUE
	end if
	source_line = ""
	return FALSE

end function

private function hSemanticModelRangeFitsCurrentSourceLine _
	( _
		byref source_end as LEX_LOCATION _
	) as integer

	if( source_end.source_file <> env.inf.name ) then return TRUE
	if( source_end.end_line <> lex.ctx->linenum ) then return TRUE
	if( lex.ctx->physical_linenum < 1 ) then return FALSE
	'' #line can reuse a logical filename and line number for a different
	'' physical line, so include the physical line number in the cache key.
	if( semantic_model_source_bound_valid and _
		(semantic_model_source_bound_file = source_end.source_file) and _
		(semantic_model_source_bound_line = source_end.end_line) and _
		(semantic_model_source_bound_physical_line = lex.ctx->physical_linenum) ) then
		return source_end.end_column <= semantic_model_source_bound_columns
	end if

	'' The lexer can already be past a written token when a parser boundary
	'' exports a folded/generated AST value. Check its claimed end against the
	'' complete physical line before calling it an editable range. The reader
	'' follows physical lines across #line remapping and fails closed on unsafe input.
	dim as string source_line
	if( hSemanticModelReadCurrentSourceLine(lex.ctx->physical_linenum, source_line) = FALSE ) then
		return FALSE
	end if
	dim as integer source_columns = hSemanticModelSourceColumnCount(source_line)
	semantic_model_source_bound_file = source_end.source_file
	semantic_model_source_bound_line = source_end.end_line
	semantic_model_source_bound_physical_line = lex.ctx->physical_linenum
	semantic_model_source_bound_columns = source_columns
	semantic_model_source_bound_valid = TRUE
	return (source_columns >= 0) and _
		source_end.end_column <= semantic_model_source_bound_columns

end function

private sub hSemanticModelAssociateTypeIniSourceRange _
	( _
		byval node as ASTNODE ptr, _
		byval source_dependency as integer, _
		byref source_start as LEX_LOCATION, _
		byref source_end as LEX_LOCATION _
	)

	if( node = NULL ) then exit sub

	dim as SEMANTIC_MODEL_NODEFRAME ptr stack = NULL
	dim as SEMANTIC_MODEL_NODEFRAME ptr resized_stack
	dim as SEMANTIC_MODEL_NODEFRAME current
	dim as integer stack_count = 0
	dim as integer stack_capacity = 64
	dim as integer stack_failed = FALSE

	stack = callocate(stack_capacity, sizeof(SEMANTIC_MODEL_NODEFRAME))
	if( stack = NULL ) then
		fbSemanticModelFailAt("AST traversal stack allocation failed")
		exit sub
	end if
	stack[0].node = node
	stack_count = 1

	do while( stack_count > 0 )
		stack_count -= 1
		current = stack[stack_count]
		node = current.node
		if( node = NULL ) then continue do

		if( (node->class = AST_NODECLASS_TYPEINI) and _
			(node->typeini.semantic_dependency < 0) ) then
			node->typeini.semantic_dependency = source_dependency
			node->typeini.semantic_start_line = source_start.start_line
			node->typeini.semantic_start_column = source_start.start_column
			node->typeini.semantic_end_line = source_end.end_line
			node->typeini.semantic_end_column = source_end.end_column
		end if

		dim as integer child_count = iif(node->l <> NULL, 1, 0) + _
			iif(node->r <> NULL, 1, 0)
		if( child_count > 0 ) then
			while( stack_count + child_count > stack_capacity )
				if( stack_capacity >= SEMANTIC_MODEL_MAX_NODES_PER_MODEL ) then
					fbSemanticModelFailAt("AST traversal stack limit")
					stack_failed = TRUE
					exit while
				end if
				resized_stack = reallocate(stack, _
					(stack_capacity * 2 + 16) * sizeof(SEMANTIC_MODEL_NODEFRAME))
				if( resized_stack = NULL ) then
					fbSemanticModelFailAt("AST traversal stack allocation failed")
					stack_failed = TRUE
					exit while
				end if
				stack = resized_stack
				stack_capacity = stack_capacity * 2 + 16
			wend
			if( stack_failed ) then exit do

			if( node->r <> NULL ) then
				stack[stack_count].node = node->r
				stack_count += 1
			end if
			if( node->l <> NULL ) then
				stack[stack_count].node = node->l
				stack_count += 1
			end if
		end if
	loop

	deallocate(stack)
end sub

'' Temporary destructors are emitted after expression parsing. Attach a
'' verified physical parser range to live dtor-list entries and TYPEINIs
'' before later AST lowering, without storing a path in every AST list item.
sub fbSemanticModelAssociateTemporaryDestructors _
	( _
		byval generation as ulongint, _
		byref source_start as LEX_LOCATION, _
		byref source_end as LEX_LOCATION, _
		byval nonphysical_tokens_at_start as longint, _
		byval nonphysical_tokens_at_end as longint, _
		byval expression as ASTNODE ptr _
	)

	if( (semantic_model_file_open = FALSE) or _
		(semantic_model_expressions_only) or _
		(semantic_model_module_open = FALSE) or _
		(semantic_model_module_failed) or _
		(source_start.start_line < 1) or (source_start.start_column < 0) or _
		(source_end.end_line < source_start.start_line) or _
		(source_end.end_column < 0) or _
		((source_end.end_line = source_start.start_line) and _
		 (source_end.end_column <= source_start.start_column)) or _
		(source_start.is_physical = FALSE) or (source_end.is_physical = FALSE) or _
		(nonphysical_tokens_at_start <> nonphysical_tokens_at_end) or _
		(source_start.source_file <> source_end.source_file) or _
		(hSemanticModelLocationIsPhysical(source_start) = FALSE) or _
		(hSemanticModelLocationIsPhysical(source_end) = FALSE) or _
		(hSemanticModelRangeFitsCurrentSourceLine(source_end) = FALSE) ) then
		exit sub
	end if

	fbSemanticModelAddDependency(source_start.source_file)
	dim as integer source_dependency = -1
	for index as integer = 0 to semantic_model_dependency_count - 1
		if( semantic_model_dependencies(index) = source_start.source_file ) then
			source_dependency = index
			exit for
		end if
	next
	if( source_dependency < 0 ) then exit sub

	'' Preserve the validated range on TYPEINIs that astUpdate() lowers later.
	if( (expression <> NULL) and (ast.typeinicount > 0) ) then
		hSemanticModelAssociateTypeIniSourceRange( _
			expression, source_dependency, source_start, source_end )
	end if

	dim as AST_DTORLIST_ITEM ptr item = listGetTail(@ast.dtorlist)
	while( item )
		'' Entries are appended in generation order, so older parser temporaries
		'' delimit the scan instead of making each expression walk the full list.
		if( item->semantic_generation <= generation ) then exit while
		if( item->semantic_dependency < 0 ) then
			dim as FBSYMBOL ptr subtype = symbGetSubtype(item->sym)
			if( subtype <> NULL ) then
				if( symbIsStruct(subtype) ) then
					item->semantic_dependency = source_dependency
					item->semantic_start_line = source_start.start_line
					item->semantic_start_column = source_start.start_column
					item->semantic_end_line = source_end.end_line
					item->semantic_end_column = source_end.end_column
					item->sym->semantic_dtor_dependency = source_dependency
					item->sym->semantic_dtor_start_line = source_start.start_line
					item->sym->semantic_dtor_start_column = source_start.start_column
					item->sym->semantic_dtor_end_line = source_end.end_line
					item->sym->semantic_dtor_end_column = source_end.end_column
				end if
			end if
		end if
		item = listGetPrev(item)
	wend
end sub

'' Convert the parser-owned range passed to astNewIIF() to the lexer's checked
'' location form, keeping AST construction independent from lexer structures.
sub fbSemanticModelAssociateTemporaryDestructorsForRange _
	( _
		byval generation as ulongint, _
		byval source_range as AST_SEMANTIC_SOURCE_RANGE ptr _
	)

	if( (source_range = NULL) or (len(source_range->source_file) = 0) ) then exit sub

	dim as LEX_LOCATION source_start = any, source_end = any
	source_start.source_file = source_range->source_file
	source_start.start_line = source_range->start_line
	source_start.start_column = source_range->start_column
	source_start.end_line = source_range->start_line
	source_start.end_column = source_range->start_column
	source_start.is_physical = source_range->start_is_physical
	source_end.source_file = source_range->source_file
	source_end.start_line = source_range->end_line
	source_end.start_column = source_range->end_column
	source_end.end_line = source_range->end_line
	source_end.end_column = source_range->end_column
	source_end.is_physical = source_range->end_is_physical

	fbSemanticModelAssociateTemporaryDestructors( _
		generation, source_start, source_end, _
		source_range->nonphysical_at_start, source_range->nonphysical_at_end, NULL )
end sub

'' WITH extends temporary lifetimes into a lexical scope and removes their
'' dtor-list entries. Export those compiler-selected destructors at the
'' original expression range before the parser promotes the temporary vars.
sub fbSemanticModelExportTemporaryDestructorForRange _
	( _
		byval owner as FBSYMBOL ptr, _
		byval target as FBSYMBOL ptr, _
		byval source_range as AST_SEMANTIC_SOURCE_RANGE ptr _
	)

	if( (semantic_model_file_open = FALSE) or _
		(semantic_model_expressions_only) or _
		(semantic_model_module_open = FALSE) or _
		(semantic_model_module_failed) or _
		(owner = NULL) or (target = NULL) or (source_range = NULL) or _
		(source_range->start_line < 1) or (source_range->start_column < 0) or _
		(source_range->end_line < source_range->start_line) or _
		(source_range->end_column < 0) or _
		((source_range->end_line = source_range->start_line) and _
		 (source_range->end_column <= source_range->start_column)) or _
		(len(source_range->source_file) = 0) or _
		(source_range->start_is_physical = FALSE) or _
		(source_range->end_is_physical = FALSE) or _
		(source_range->nonphysical_at_start <> source_range->nonphysical_at_end) ) then
		exit sub
	end if

	dim as LEX_LOCATION source
	source.source_file = source_range->source_file
	source.start_line = source_range->start_line
	source.start_column = source_range->start_column
	source.end_line = source_range->end_line
	source.end_column = source_range->end_column
	source.is_physical = TRUE
	if( (hSemanticModelLocationIsPhysical(source) = FALSE) or _
		(hSemanticModelRangeFitsCurrentSourceLine(source) = FALSE) ) then
		exit sub
	end if

	fbSemanticModelExportImplicitCall(owner, target, "temporary-destructor", source)
end sub

'' WITH clears TEMP while transferring receiver-expression locals to its scope.
'' Preserve the parser-selected receiver and ordered locals before later branch
'' comparison has to distinguish those values from unrelated compiler temps.
sub fbSemanticModelWithReceiverInput _
	( byval construct as longint, byval expression as longint, byval receiver_base as FBSYMBOL ptr, _
	  byval is_pointer as integer, byval lexical_scope as FBSYMBOL ptr )
	if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( fbSemanticModelMacroProvenanceEnabled( ) = FALSE ) then exit sub
	if( lex.ctx->semantic_probe ) then exit sub
	if( (construct <= 0) or (expression <= 0) or (receiver_base = NULL) or (lexical_scope = NULL) or _
		((is_pointer <> FALSE) and (is_pointer <> TRUE)) or _
		(fbSemanticModelCurrentCompound( ) <> construct) or (symbIsScope(lexical_scope) = FALSE) ) then
		fbSemanticModelFailAt("invalid WITH receiver input")
		exit sub
	end if
	if( (symbIsVar(receiver_base) = FALSE) and (symbIsField(receiver_base) = FALSE) ) then
		fbSemanticModelFailAt("WITH receiver base is not a variable")
		exit sub
	end if
	dim as FBSYMBOL ptr owner_symbol = parser.currproc
	if( owner_symbol = NULL ) then owner_symbol = @symbGetGlobalNamespc( )
	dim as longint owner = fbSemanticModelSymbolId(owner_symbol)
	dim as longint base_id = fbSemanticModelSymbolId(receiver_base)
	dim as longint scope_id = fbSemanticModelSymbolId(lexical_scope)
	dim as longint statement = fbSemanticModelCurrentStatement( )
	if( (owner <= 0) or (base_id <= 0) or (scope_id <= 0) or (statement <= 0) ) then
		fbSemanticModelFailAt("WITH receiver owner or symbol identity is unavailable")
		exit sub
	end if
	if( semantic_model_module_with_receiver_count >= SEMANTIC_MODEL_MAX_BINDINGS_PER_MODEL ) then
		fbSemanticModelFailAt("WITH receiver input count limit")
		exit sub
	end if
	dim as longint local_count = 0
	dim as FBSYMBOL ptr local_symbol = symbGetScopeSymbTbHead(lexical_scope)
	do while( local_symbol )
		if( symbIsVar(local_symbol) ) then
			local_count += 1
			if( (local_count > SEMANTIC_MODEL_MAX_BINDINGS_PER_MODEL) or _
				(fbSemanticModelSymbolId(local_symbol) <= 0) ) then
				fbSemanticModelFailAt("WITH receiver local count or identity is invalid")
				exit sub
			end if
		end if
		local_symbol = local_symbol->next
	loop
	if( local_count > SEMANTIC_MODEL_MAX_BINDINGS_PER_MODEL - semantic_model_module_with_receiver_local_count ) then
		fbSemanticModelFailAt("WITH receiver local count limit")
		exit sub
	end if
	dim as string key = "with-receiver-input:" + fbSemanticModelNumber(construct)
	dim as string payload = fbSemanticModelNumber(expression) + TABCHAR + fbSemanticModelNumber(base_id) + _
		TABCHAR + fbSemanticModelNumber(abs(is_pointer <> FALSE)) + TABCHAR + fbSemanticModelNumber(scope_id) + _
		TABCHAR + fbSemanticModelNumber(local_count)
	fbSemanticModelAppendProvenance("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(owner) + _
		TABCHAR + key + TABCHAR + fbSemanticModelEscape(payload))
	fbSemanticModelAppendProvenance("H" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(owner) + _
		TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(scope_id) + TABCHAR + "with-receiver-scope" + _
		TABCHAR + fbSemanticModelNumber(construct))
	fbSemanticModelAppendProvenance("H" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(owner) + _
		TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(base_id) + TABCHAR + "with-receiver-base" + _
		TABCHAR + fbSemanticModelNumber(construct))
	fbSemanticModelAppendProvenance("H" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(owner) + _
		TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(expression) + TABCHAR + "with-receiver-expression" + _
		TABCHAR + fbSemanticModelNumber(construct))
	local_symbol = symbGetScopeSymbTbHead(lexical_scope)
	dim as longint ordinal = 0
	do while( local_symbol )
		if( symbIsVar(local_symbol) ) then
			ordinal += 1
			dim as longint local_id = fbSemanticModelSymbolId(local_symbol)
			if( local_id <= 0 ) then
				fbSemanticModelFailAt("WITH receiver local identity changed")
				exit sub
			end if
			dim as string local_key = "with-receiver-local:" + fbSemanticModelNumber(construct) + ":" + _
				fbSemanticModelNumber(ordinal)
			dim as string local_payload = fbSemanticModelNumber(scope_id) + TABCHAR + fbSemanticModelNumber(local_id)
			fbSemanticModelAppendProvenance("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(owner) + _
				TABCHAR + local_key + TABCHAR + fbSemanticModelEscape(local_payload))
			fbSemanticModelAppendProvenance("H" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(owner) + _
				TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(local_id) + TABCHAR + "with-receiver-local:" + _
				fbSemanticModelNumber(construct) + TABCHAR + fbSemanticModelNumber(ordinal))
		end if
		local_symbol = local_symbol->next
	loop
	if( ordinal <> local_count ) then
		fbSemanticModelFailAt("WITH receiver local list changed while exporting")
		exit sub
	end if
	semantic_model_module_with_receiver_count += 1
	semantic_model_module_with_receiver_local_count += local_count
end sub

sub fbSemanticModelCaptureArgumentSource(byval arg as FB_CALL_ARG ptr, _
	byref source_range as AST_SEMANTIC_SOURCE_RANGE)
	if( ((fbSemanticModelFullEnabled( ) = FALSE) and _
		(semantic_model_bindings_only = FALSE)) or (arg = NULL) or _
		(source_range.start_line < 1) ) then exit sub
	fbSemanticModelReleaseArgumentSource(arg)
	dim as AST_SEMANTIC_SOURCE_RANGE ptr retained = allocate(sizeof(AST_SEMANTIC_SOURCE_RANGE))
	if( retained = NULL ) then
		fbSemanticModelFailAt("semantic-model.bas:2129")
		exit sub
	end if
	*retained = source_range
	'' Verify the physical line while parsing is still at this argument.
	'' Overload resolution may run after subsequent arguments have been read.
	dim as LEX_LOCATION source_end
	source_end.source_file = source_range.source_file
	source_end.end_line = source_range.end_line
	source_end.end_column = source_range.end_column
	if( hSemanticModelRangeFitsCurrentSourceLine(source_end) = FALSE ) then
		retained->end_is_physical = FALSE
	end if
	arg->semantic_source = retained
end sub

sub fbSemanticModelReleaseArgumentSource(byval arg as FB_CALL_ARG ptr)
	if( arg = NULL ) then exit sub
	if( arg->semantic_source <> NULL ) then deallocate(arg->semantic_source)
	arg->semantic_source = NULL
end sub

sub fbSemanticModelExportArgumentConstructor(byval owner as FBSYMBOL ptr, _
	byval target as FBSYMBOL ptr, byval source_range as AST_SEMANTIC_SOURCE_RANGE ptr)
	if( ((fbSemanticModelFullEnabled( ) = FALSE) and _
		(semantic_model_bindings_only = FALSE)) or (source_range = NULL) ) then exit sub
	dim as LEX_LOCATION source
	source.source_file = source_range->source_file
	source.start_line = source_range->start_line
	source.start_column = source_range->start_column
	source.end_line = source_range->end_line
	source.end_column = source_range->end_column
	source.is_physical = source_range->start_is_physical and source_range->end_is_physical and _
		(source_range->nonphysical_at_start = source_range->nonphysical_at_end)
	hSemanticModelEmitImplicitCall(owner, target, "argument-constructor", source, _
		hSemanticModelLocationIsPhysical(source))
end sub

private function hSemanticModelEdgeName(byval edge as integer) as string
	select case edge
	case 1
		return "left"
	case 2
		return "right"
	case 3
		return "copyback"
	case 4
		return "profile-begin"
	case 5
		return "profile-end"
	case else
		return "root"
	end select
end function

private function hSemanticModelCanFormatExpressionType( byval expr as ASTNODE ptr ) as integer
	if( expr->dtype = FB_DATATYPE_INVALID ) then return TRUE
	dim as integer dtype = typeGetDtOnly(expr->dtype)
	dim as integer safe = dtype < FB_DATATYPES
	select case dtype
	case FB_DATATYPE_STRUCT, FB_DATATYPE_ENUM, FB_DATATYPE_FWDREF, FB_DATATYPE_FUNCTION
		if( expr->subtype = NULL ) then safe = FALSE
	end select
	if( safe ) then return TRUE
	'' Error recovery can leave an unresolved type on a surviving AST root.
	'' The normal diagnostic formatter assumes a completed type and may issue
	'' an internal error or dereference a missing nominal subtype. Preserve the
	'' raw observation without asking that formatter to resolve it again.
	fbSemanticModelRecoveryNode(expr, "unformattable-type", __FUNCTION__, _
		"tooling/semantic-model.bas", __LINE__)
	fbSemanticModelStatementExpressionMissing( )
	semantic_model_last_exported_expression = 0
	semantic_model_pending_operator_override = -1
	return FALSE
end function

sub fbSemanticModelExportExpression _
	( _
		byval expr as ASTNODE ptr, _
		byref source_start as LEX_LOCATION, _
		byref source_end as LEX_LOCATION, _
		byval nonphysical_tokens_at_start as longint, _
		byval nonphysical_tokens_at_end as longint, _
		byval semantic_operator_override as integer = -1, _
		byval force_nonphysical_range as integer = FALSE _
	)
	semantic_model_last_exported_expression = 0

	if( (semantic_model_file_open = FALSE) or _
		(semantic_model_module_open = FALSE) or _
		(semantic_model_bindings_only) or _
		(semantic_model_module_failed) or (expr = NULL) ) then
		exit sub
	end if
	if( hSemanticModelCanFormatExpressionType(expr) = FALSE ) then exit sub

	dim as LEX_LOCATION observed_start = source_start
	dim as LEX_LOCATION observed_end = source_end
	dim as integer physical_range = abs((force_nonphysical_range = FALSE) and _
		hSemanticModelLocationIsPhysical(source_start) and _
		hSemanticModelLocationIsPhysical(source_end) and _
		source_start.is_physical and source_end.is_physical and _
		(nonphysical_tokens_at_start = nonphysical_tokens_at_end) and _
		(source_start.source_file = source_end.source_file) and _
		hSemanticModelRangeFitsCurrentSourceLine(source_end))
	if( force_nonphysical_range ) then
		observed_start.is_physical = FALSE
		observed_end.is_physical = FALSE
	end if
	if( (physical_range = FALSE) and (force_nonphysical_range = FALSE) ) then
		dim as LEX_LOCATION invocation
		if( fbSemanticModelMacroExpressionLocation(source_start, source_end, _
			nonphysical_tokens_at_start, nonphysical_tokens_at_end, invocation) ) then
			observed_start = invocation
			observed_end = invocation
		end if
	end if
	if( (observed_start.start_line < 1) or (observed_start.start_column < 0) or _
		(observed_end.end_line < observed_start.start_line) or _
		(observed_end.end_column < 0) or _
		((observed_end.end_line = observed_start.start_line) and _
		 (observed_end.end_column <= observed_start.start_column))) then
		if( force_nonphysical_range = FALSE ) then fbSemanticModelStatementExpressionMissing( )
		exit sub
	end if

	dim as string sourcefile = observed_start.source_file
	dim as string type_name = symbTypeToStr(expr->dtype, expr->subtype)
	dim as longint symbolid = 0, subtypeid = 0
	dim as integer effective_operator_override = semantic_operator_override
	if( (effective_operator_override < 0) and _
		(semantic_model_pending_operator_override >= 0) ) then
		if( (semantic_model_pending_operator_start.source_file = source_start.source_file) and _
			(semantic_model_pending_operator_start.start_line = source_start.start_line) and _
			(semantic_model_pending_operator_start.start_column = source_start.start_column) and _
			(semantic_model_pending_operator_end.end_line = source_end.end_line) and _
			(semantic_model_pending_operator_end.end_column = source_end.end_column) ) then
			effective_operator_override = semantic_model_pending_operator_override
		end if
		semantic_model_pending_operator_override = -1
	end if
	'' A BYREF index call has an implicit DEREF around its selected CALL.
	'' The E receipt describes the written index expression, so keep that
	'' operator/target while leaving the raw AST class and value type intact.
	'' Explicit dereferences and ordinary BYREF function calls remain unchanged.
	dim as ASTNODE ptr operator_expr = expr
	if( astIsByrefResultDeref(expr) ) then
		if( hSemanticModelHasSymbol(expr->l->sym) ) then
			if( symbIsProc(expr->l->sym) andalso symbIsOperator(expr->l->sym) ) then
				if( symbGetProcOpOvl(expr->l->sym) = AST_OP_PTRINDEX ) then operator_expr = expr->l
			end if
		end if
	end if
	dim as string operator_kind = "none"
	dim as string operator_code = hSemanticModelConceptOperator(operator_expr, operator_kind)
	if( effective_operator_override >= 0 ) then
		'' A parser operation can be lowered to a helper call before its
		'' enclosing expression is exported. Keep the compiler-known source
		'' operation concept without rewriting the raw AST fields.
		operator_code = hSemanticModelConceptOperatorCode(effective_operator_override)
		if( len(operator_code) = 0 ) then
			operator_kind = "none"
		elseif( operator_kind <> "overloaded" ) then
			operator_kind = "builtin"
		end if
	end if
	if( semantic_model_expressions_only = FALSE ) then
		symbolid = hSemanticModelSymbolId(operator_expr->sym)
		if( (operator_expr->class = AST_NODECLASS_CALL) andalso (operator_expr->call.semantic_target <> NULL) ) then
			symbolid = hSemanticModelSymbolId(operator_expr->call.semantic_target)
		end if
		subtypeid = hSemanticModelSymbolId(expr->subtype)
	end if
	dim as string expression_fact = _
		hSemanticModelNumber(physical_range) + TABCHAR + _
		hSemanticModelEscape(sourcefile) + TABCHAR + _
		hSemanticModelNumber(observed_start.start_line) + TABCHAR + _
		hSemanticModelNumber(observed_start.start_column) + TABCHAR + _
		hSemanticModelNumber(observed_end.end_line) + TABCHAR + _
		hSemanticModelNumber(observed_end.end_column) + TABCHAR + _
		hSemanticModelNumber(expr->class) + TABCHAR + _
		hSemanticModelNumber(hSemanticModelNodeOperator(expr)) + TABCHAR + _
		hSemanticModelEscape(operator_code) + _
		TABCHAR + hSemanticModelEscape(operator_kind) + TABCHAR + _
		fbSemanticModelTypeNumber(culng(astGetFullType(expr))) + TABCHAR + _
		hSemanticModelNumber(symbolid) + TABCHAR + _
		hSemanticModelNumber(subtypeid) + TABCHAR + _
		hSemanticModelEscape(type_name)
	dim as string expression_fact_shape = _
		hSemanticModelNumber(physical_range) + TABCHAR + _
		hSemanticModelEscape(sourcefile) + TABCHAR + _
		hSemanticModelNumber(observed_start.start_line) + TABCHAR + _
		hSemanticModelNumber(observed_start.start_column) + TABCHAR + _
		hSemanticModelNumber(observed_end.end_line) + TABCHAR + _
		hSemanticModelNumber(observed_end.end_column) + TABCHAR + _
		hSemanticModelNumber(expr->class) + TABCHAR + _
		hSemanticModelNumber(hSemanticModelNodeOperator(expr)) + TABCHAR + _
		fbSemanticModelTypeNumber(culng(astGetFullType(expr))) + TABCHAR + _
		hSemanticModelNumber(symbolid) + TABCHAR + _
		hSemanticModelNumber(subtypeid) + TABCHAR + _
		hSemanticModelEscape(type_name)
	'' Distinct replacement operations can share the invocation range.
	'' Keep their parser observation IDs in the adjacent-record deduplication key.
	if( physical_range = FALSE ) then
		expression_fact_shape += TABCHAR + hSemanticModelNumber(source_start.macro_identity) + _
			TABCHAR + hSemanticModelNumber(expr->semantic_operands)
	end if
	dim as string value_kind, value_text
	if( semantic_model_expressions_only = FALSE ) then
		if( expr->class = AST_NODECLASS_CONST ) then
			fbSemanticModelFormatValue(expr->dtype, @expr->val.value, value_kind, value_text)
		elseif( (expr->class = AST_NODECLASS_VAR) andalso _
			((astGetDataType(expr) = FB_DATATYPE_CHAR) or (astGetDataType(expr) = FB_DATATYPE_WCHAR)) ) then
			dim as FBVALUE literal_value
			literal_value.s = expr->sym
			fbSemanticModelFormatValue(expr->dtype, @literal_value, value_kind, value_text)
		end if
	end if
	expression_fact_shape += TABCHAR + value_kind + TABCHAR + value_text
	expression_fact_shape += TABCHAR + hSemanticModelNumber(abs(fbGetIsPP( ) <> FALSE))
	dim as integer has_operator_override = (effective_operator_override >= 0)

	'' Parser precedence layers often return the same completed result while
	'' unwinding. Keep one copy when the adjacent fact payload is identical;
	'' distinct ranges, types, identities, or intervening records remain intact.
	if( (len(semantic_model_last_expression_shape) > 0) and _
		(expression_fact_shape = semantic_model_last_expression_shape) ) then
		fbSemanticModelAttachExpression(expr, semantic_model_expression_count + semantic_model_module_expression_count)
		semantic_model_last_exported_expression = semantic_model_expression_count + semantic_model_module_expression_count
		if( has_operator_override ) then
			if( semantic_model_last_expression_had_operator_override = FALSE ) then
				'' Parser-lowered operations can first reach the exporter without
				'' their source operator. Keep the later parser-resolved concept.
				if( expression_fact <> semantic_model_last_expression_fact ) then
					if( hSemanticModelReplaceLastExpressionFact(expression_fact) = FALSE ) then exit sub
				end if
				semantic_model_last_expression_had_operator_override = TRUE
				exit sub
			elseif( expression_fact <> semantic_model_last_expression_fact ) then
				if( hSemanticModelReplaceLastExpressionFact(expression_fact) = FALSE ) then exit sub
				semantic_model_last_expression_had_operator_override = TRUE
				exit sub
			end if
		elseif( semantic_model_last_expression_had_operator_override ) then
			'' Do not let a later export of the same lowered AST erase source intent.
			exit sub
		end if
	end if
	if( (expression_fact = semantic_model_last_expression_fact) and _
		(expression_fact_shape = semantic_model_last_expression_shape) ) then
		fbSemanticModelAttachExpression(expr, semantic_model_expression_count + semantic_model_module_expression_count)
		semantic_model_last_exported_expression = semantic_model_expression_count + semantic_model_module_expression_count
		exit sub
	end if
	if( len(semantic_model_pending_expression_value) > 0 ) then
		dim as string pending_value = semantic_model_pending_expression_value
		semantic_model_pending_expression_value = ""
		fbSemanticModelAppendDetail(pending_value)
	end if
	if( len(semantic_model_pending_expression_type) > 0 ) then
		dim as string pending_type = semantic_model_pending_expression_type
		semantic_model_pending_expression_type = ""
		fbSemanticModelAppendDetail(pending_type)
	end if

	if( semantic_model_expression_count + _
		semantic_model_module_expression_count >= _
		SEMANTIC_MODEL_MAX_EXPRESSIONS_PER_MODEL ) then
		fbSemanticModelFailAt("expression count limit")
		exit sub
	end if

	dim as longint expressionid = semantic_model_expression_count + _
		semantic_model_module_expression_count + 1
	if( fbGetIsPP( ) ) then
		fbSemanticModelAppendDetail("K" + TABCHAR + "expression" + TABCHAR + hSemanticModelNumber(expressionid) + _
			TABCHAR + "preprocessor-expression" + TABCHAR + "1")
	end if
	fbSemanticModelExportExpressionSource(expr, expressionid)
	fbSemanticModelExportSizeQuerySources(expr, expressionid)
	fbSemanticModelExportOperands(expr, expressionid)
	fbSemanticModelExportBoundExpression(expr, expressionid)
	if( expr->semantic_source > 0 ) then
		'' Keep origin before E. Operator refinement can replace the final
		'' E record in-place without removing its origin or upsetting counts.
		fbSemanticModelAppendProvenance("ORIG" + TABCHAR + "expression" + TABCHAR + _
			fbSemanticModelNumber(expressionid) + TABCHAR + fbSemanticModelNumber(expr->semantic_source))
	end if

	fbSemanticModelMacroOrigin("expression", expressionid, source_start.macro_identity, "start")
	fbSemanticModelMacroExpressionInput(expressionid, source_start)
	fbSemanticModelExportCoordinates("expression", expressionid, "range", observed_start, observed_end)
	fbSemanticModelMacroOrigin("expression", expressionid, source_end.macro_identity, "end")
	fbSemanticModelMacroExpressionOrigins(expressionid, nonphysical_tokens_at_start, nonphysical_tokens_at_end)
	fbSemanticModelAssociateStatement("expression", expressionid)
	hSemanticModelAppendLine("E" + TABCHAR + _
		hSemanticModelNumber(expressionid) + TABCHAR + expression_fact)
	if( semantic_model_module_failed = FALSE ) then
		semantic_model_module_expression_count += 1
		semantic_model_pending_expression_type = fbSemanticModelTypeFact("expression", expressionid, astGetFullType(expr), expr->subtype, fbSemanticModelKnownStorageBytes(expr))
		fbSemanticModelAttachExpression(expr, expressionid)
		semantic_model_last_exported_expression = expressionid
		semantic_model_last_expression_fact = expression_fact
		semantic_model_last_expression_shape = expression_fact_shape
		semantic_model_last_expression_had_operator_override = has_operator_override
		if( len(value_kind) > 0 ) then
			semantic_model_pending_expression_value = "C" + TABCHAR + "expression" + _
				TABCHAR + hSemanticModelNumber(expressionid) + TABCHAR + value_kind + TABCHAR + value_text
		end if
	end if
end sub

sub fbSemanticModelExportParserExpression _
	( byval expr as ASTNODE ptr, byref source_start as LEX_LOCATION, byref source_end as LEX_LOCATION, _
	  byval nonphysical_tokens_at_start as longint, byval nonphysical_tokens_at_end as longint, _
	  byval semantic_operator_override as integer = -1, byval force_nonphysical_range as integer = FALSE )
	if( fbSemanticModelTypedExpressionsEnabled( ) = FALSE ) then exit sub
	if( expr = NULL ) then exit sub
	if( hSemanticModelCanFormatExpressionType(expr) = FALSE ) then exit sub
	'' Capture the actual callback inputs before export refines source concepts
	'' or maps generated endpoints to invocation anchors. Metadata-only callers
	'' use ExportExpression directly and do not become parser observations.
	dim as string type_name = symbTypeToStr(expr->dtype, expr->subtype)
	dim as string value_kind, value_text
	if( expr->class = AST_NODECLASS_CONST ) then
		fbSemanticModelFormatValue(expr->dtype, @expr->val.value, value_kind, value_text)
	elseif( (expr->class = AST_NODECLASS_VAR) andalso _
		((astGetDataType(expr) = FB_DATATYPE_CHAR) or (astGetDataType(expr) = FB_DATATYPE_WCHAR)) ) then
		dim as FBVALUE literal_value
		literal_value.s = expr->sym
		fbSemanticModelFormatValue(expr->dtype, @literal_value, value_kind, value_text)
	end if
	'' Reduced models retain a fingerprint for comparison, never the literal
	'' bytes or decoded numeric value supplied by full C records.
	dim as string value_digest = fbSemanticValueDigest(value_kind, value_text)
	if( len(value_kind) > 0 ) then
		if( len(value_digest) <> 64 ) then
			fbSemanticModelFailAt("parser value digest failed")
			exit sub
		end if
		value_kind = "sha256"
	end if
	dim as string payload = hSemanticModelEscape(source_start.source_file) + TABCHAR + _
		hSemanticModelNumber(source_start.start_line) + TABCHAR + hSemanticModelNumber(source_start.start_column) + TABCHAR + _
		hSemanticModelNumber(source_end.end_line) + TABCHAR + hSemanticModelNumber(source_end.end_column) + TABCHAR + _
		hSemanticModelNumber(expr->class) + TABCHAR + hSemanticModelNumber(hSemanticModelNodeOperator(expr)) + TABCHAR + _
		fbSemanticModelTypeNumber(culng(astGetFullType(expr))) + TABCHAR + hSemanticModelEscape(type_name) + TABCHAR + _
		hSemanticModelNumber(semantic_operator_override) + TABCHAR + value_kind + TABCHAR + value_digest
	fbSemanticModelExportExpression(expr, source_start, source_end, nonphysical_tokens_at_start, _
		nonphysical_tokens_at_end, semantic_operator_override, force_nonphysical_range)
	if( (semantic_model_last_exported_expression = 0) or (semantic_model_module_failed) ) then exit sub
	if( semantic_parser_observation_count >= SEMANTIC_MODEL_MAX_PARSER_OBSERVATIONS ) then
		fbSemanticModelFailAt("parser observation limit exceeded")
		exit sub
	end if
	semantic_parser_observation_count += 1
	dim as string receipt = "K" + TABCHAR + "expression" + TABCHAR + _
		hSemanticModelNumber(semantic_model_last_exported_expression) + TABCHAR + _
		"parser-observation:" + hSemanticModelNumber(semantic_parser_observation_count) + TABCHAR + _
		hSemanticModelEscape(payload)
	'' Delay receipts until a non-E record so parser unwind deduplication and
	'' operator refinement can still replace the last staged E record safely.
	fbSemanticModelQueueParserProvenance(receipt)
end sub

sub fbSemanticModelExportSelectedExpression(byval expr as ASTNODE ptr, byref anchor as LEX_LOCATION)
	if( (fbSemanticModelFullEnabled( ) = FALSE) or (expr = NULL) ) then exit sub
	'' Parser unwind deduplication compares the visible E shape. Two generated
	'' casts can have identical shapes while wrapping different bindings or
	'' calls. Selected operand snapshots must keep those distinct origins.
	semantic_model_last_expression_fact = ""
	semantic_model_last_expression_shape = ""
	fbSemanticModelExportExpression(expr, anchor, anchor, 0, 0)
end sub

sub fbSemanticModelExportExpressionDistinct _
	( byval expr as ASTNODE ptr, byref source_start as LEX_LOCATION, byref source_end as LEX_LOCATION, _
	  byval nonphysical_tokens_at_start as longint, byval nonphysical_tokens_at_end as longint )
	if( (fbSemanticModelEnabled( ) = FALSE) or (expr = NULL) ) then exit sub
	'' Receipts that identify an input and its result must not share an ID,
	'' even when both have the same visible expression shape after folding.
	semantic_model_last_expression_fact = ""
	semantic_model_last_expression_shape = ""
	fbSemanticModelExportExpression(expr, source_start, source_end, _
		nonphysical_tokens_at_start, nonphysical_tokens_at_end)
end sub

private function hSemanticModelPushNode _
	( _
		byval node as ASTNODE ptr, byval parentid as longint, _
		byval edge as integer, byval ordinal as longint, _
		byval temporary as FBSYMBOL ptr, _
		byref stack as SEMANTIC_MODEL_NODEFRAME ptr, _
		byref count as integer, byref capacity as integer, _
		byref next_node_id as longint _
	) as integer
	if( node = NULL ) then return TRUE
	if( (next_node_id >= SEMANTIC_MODEL_MAX_NODES_PER_MODEL) or _
		(count >= SEMANTIC_MODEL_MAX_NODES_PER_MODEL) ) then
		fbSemanticModelFailAt("semantic-model.bas:2401")
		return FALSE
	end if
	if( count = capacity ) then
		dim as integer new_capacity = capacity * 2
		if( new_capacity > SEMANTIC_MODEL_MAX_NODES_PER_MODEL ) then new_capacity = SEMANTIC_MODEL_MAX_NODES_PER_MODEL
		dim as SEMANTIC_MODEL_NODEFRAME ptr resized = reallocate(stack, new_capacity * sizeof(SEMANTIC_MODEL_NODEFRAME))
		if( resized = NULL ) then
			'' The previous allocation remains owned by the caller. No frame
			'' may be pushed after failure, even though that pointer is non-NULL.
			fbSemanticModelFailAt("semantic-model.bas:2411")
			return FALSE
		end if
		stack = resized
		capacity = new_capacity
	end if
	next_node_id += 1
	stack[count].node = node
	stack[count].parentid = parentid
	stack[count].nodeid = next_node_id
	stack[count].edge = edge
	stack[count].ordinal = ordinal
	stack[count].temporary = temporary
	count += 1
	return TRUE
end function

function fbSemanticModelExportTree _
	( _
		byval root as ASTNODE ptr, _
		byval parentid as longint, _
		byref next_node_id as longint, _
		byval source_line as integer, _
		byval filename as zstring ptr, _
		byval statement_id as longint _
	) as longint

	if( root = NULL ) then
		return 0
	end if

	dim as SEMANTIC_MODEL_NODEFRAME ptr stack = NULL
	dim as integer stack_count = 0, stack_capacity = 0
	dim as SEMANTIC_MODEL_NODEFRAME current
	dim as longint symbolid, subtypeid
	dim as string sourcefile, operator_kind, operator_code

	stack_capacity = 64
	stack = callocate(stack_capacity, sizeof(SEMANTIC_MODEL_NODEFRAME))
	if( stack = NULL ) then
		fbSemanticModelFailAt("AST traversal stack allocation failed")
		return 0
	end if

	if( hSemanticModelPushNode(root, parentid, 0, 0, NULL, stack, stack_count, stack_capacity, next_node_id) = FALSE ) then
		deallocate(stack)
		return 0
	end if
	dim as longint rootid = next_node_id

	if( filename <> NULL ) then
		sourcefile = *filename
	end if

	do while( (stack_count > 0) and (semantic_model_module_failed = FALSE) )
		stack_count -= 1
		current = stack[stack_count]
		if( current.node = NULL ) then
			continue do
		end if

		if( semantic_model_node_count + semantic_model_module_node_count >= _
			SEMANTIC_MODEL_MAX_NODES_PER_MODEL ) then
			fbSemanticModelFailAt("node count limit")
			exit do
		end if

		symbolid = hSemanticModelSymbolId(current.node->sym)
		subtypeid = hSemanticModelSymbolId(current.node->subtype)
		operator_kind = "none"
		operator_code = hSemanticModelConceptOperator(current.node, operator_kind)
		hSemanticModelAppendLine("N" + TABCHAR + hSemanticModelNumber(current.nodeid) + TABCHAR + _
			hSemanticModelNumber(current.parentid) + TABCHAR + hSemanticModelEdgeName(current.edge) + _
			TABCHAR + hSemanticModelNumber(current.node->class) + TABCHAR + _
			hSemanticModelNumber(hSemanticModelNodeOperator(current.node)) + TABCHAR + _
			hSemanticModelEscape(operator_code) + TABCHAR + _
			hSemanticModelEscape(operator_kind) + TABCHAR + _
			fbSemanticModelTypeNumber(culng(current.node->dtype)) + TABCHAR + hSemanticModelNumber(symbolid) + _
			TABCHAR + hSemanticModelNumber(subtypeid) + TABCHAR + _
			hSemanticModelNumber(source_line) + _
			TABCHAR + hSemanticModelEscape(sourcefile))
		semantic_model_module_node_count += 1
		fbSemanticModelFlowNode(current.node, current.nodeid, current.parentid, current.edge)
		if( statement_id > 0 ) then
			fbSemanticModelAssociateStatement("node", current.nodeid, statement_id)
		elseif( current.node->semantic_statement > 0 ) then
			fbSemanticModelAssociateStatement("node", current.nodeid, current.node->semantic_statement)
		end if
		fbSemanticModelExportNodeDetails(current.node, current.nodeid)
		fbSemanticModelExportType("node", current.nodeid, current.node->dtype, current.node->subtype, fbSemanticModelKnownStorageBytes(current.node))
		fbSemanticModelExportExpressionLinks(current.node, current.nodeid)
		fbSemanticModelExportBindingLink(current.node, current.nodeid)
		if( current.node->semantic_source > 0 ) then
		fbSemanticModelAppendProvenance("ORIG" + TABCHAR + "node" + TABCHAR + _
				fbSemanticModelNumber(current.nodeid) + TABCHAR + fbSemanticModelNumber(current.node->semantic_source))
		end if
		if( current.node->semantic_context > 0 ) then
		fbSemanticModelAppendDetail("USE" + TABCHAR + "node" + TABCHAR + _
				fbSemanticModelNumber(current.nodeid) + TABCHAR + fbSemanticModelNumber(current.node->semantic_context))
		end if
		if( current.edge >= 3 ) then
			fbSemanticModelAppendDetail("K" + TABCHAR + "node" + TABCHAR + _
				hSemanticModelNumber(current.nodeid) + TABCHAR + "auxiliary-ordinal" + _
				TABCHAR + hSemanticModelNumber(current.ordinal))
			if( current.edge = 3 ) then
				fbSemanticModelExportRelation("node", current.nodeid, current.temporary, "copyback-temporary", current.ordinal)
			end if
		end if

		'' CALL has owned trees outside l/r. The copyback destination and
		'' temporary describe a deferred action, not a fabricated source CALL.
		'' Ordinals follow astLoadCALL's execution order even though this stack
		'' traverses them in reverse. Profiling trees have explicit edge roles.
		if( current.node->class = AST_NODECLASS_CALL ) then
			dim as AST_TMPSTRLIST_ITEM ptr copyback = current.node->call.strtail
			dim as longint ordinal = 0
			do while( (copyback <> NULL) and (semantic_model_module_failed = FALSE) )
				if( (copyback->srctree = NULL) or (copyback->sym = NULL) ) then
					fbSemanticModelFailAt("semantic-model.bas:2526")
					exit do
				end if
				if( hSemanticModelPushNode(copyback->srctree, current.nodeid, 3, ordinal, copyback->sym, _
					stack, stack_count, stack_capacity, next_node_id) = FALSE ) then exit do
				ordinal += 1
				copyback = copyback->prev
			loop
			fbSemanticModelAppendDetail("K" + TABCHAR + "node" + TABCHAR + _
				hSemanticModelNumber(current.nodeid) + TABCHAR + "copyback-count" + TABCHAR + hSemanticModelNumber(ordinal))
			if( hSemanticModelPushNode(current.node->call.profend, current.nodeid, 5, 0, NULL, _
				stack, stack_count, stack_capacity, next_node_id) = FALSE ) then exit do
			if( hSemanticModelPushNode(current.node->call.profbegin, current.nodeid, 4, 0, NULL, _
				stack, stack_count, stack_capacity, next_node_id) = FALSE ) then exit do
		end if
		if( hSemanticModelPushNode(current.node->r, current.nodeid, 2, 0, NULL, _
			stack, stack_count, stack_capacity, next_node_id) = FALSE ) then exit do
		if( hSemanticModelPushNode(current.node->l, current.nodeid, 1, 0, NULL, _
			stack, stack_count, stack_capacity, next_node_id) = FALSE ) then exit do
	loop

	deallocate(stack)
	return rootid
end function

'' -------------------------------------------------------------------------
'' Sidecar and module lifecycle
'' -------------------------------------------------------------------------

function fbSemanticModelBegin(byref filename as string, byval expressions_only as integer, _
	byval bindings_only as integer, byval macros_enabled as integer) as integer
	semantic_model_observation_identity = 0
	semantic_model_pending_scope_exit_valid = FALSE
	if( semantic_model_file_open ) then
		if( fbSemanticOutputFinish(semantic_model_output, FALSE) = 0 ) then
			semantic_model_output = NULL
			semantic_model_file_open = FALSE
			return FALSE
		end if
		semantic_model_output = NULL
		semantic_model_file_open = FALSE
	end if

	semantic_model_filename = filename
		semantic_model_source_bound_valid = FALSE
	semantic_model_source_scan_valid = FALSE
	semantic_model_expressions_only = (expressions_only <> FALSE)
	semantic_model_bindings_only = (bindings_only <> FALSE) and _
		(semantic_model_expressions_only = FALSE)
	semantic_model_macro_provenance_enabled = (macros_enabled <> FALSE)
	semantic_model_output = fbSemanticOutputOpen(strptr(filename))
	if( semantic_model_output = NULL ) then
		return FALSE
	end if

	semantic_model_file_open = TRUE
	semantic_model_module_open = FALSE
	semantic_model_any_failed = FALSE
	semantic_model_failure_reason = ""
	semantic_model_failure_summary = ""
	semantic_model_module_count = 0
	semantic_model_recovery_module_count = 0
	semantic_model_dependency_count = 0
	semantic_model_dependencies_complete = TRUE
	for index as integer = 0 to SEMANTIC_MODEL_MAX_DEPENDENCIES - 1
		semantic_model_dependencies(index) = ""
	next
	semantic_model_proc_count = 0
	semantic_model_total_symbol_count = 0
	semantic_model_total_type_fact_count = 0
	semantic_model_expression_count = 0
	semantic_model_binding_count = 0
	semantic_model_implicit_call_count = 0
	semantic_model_node_count = 0
	semantic_model_detail_count = 0
	semantic_model_macro_reference_count = 0
	semantic_model_visit = 0
	FbcSemRollback(semantic_binary_dictionary, 0)
	dim as string header = "FBCSEM" + TABCHAR + SEMANTIC_MODEL_SCHEMA + _
		TABCHAR + FB_VERSION + NEWLINE
	if( semantic_binary_text = FALSE ) then
		dim as string mode = "full"
		if( semantic_model_expressions_only ) then mode = "expressions"
		if( semantic_model_bindings_only ) then mode = "bindings"
		header = FbcSemHeader(FB_VERSION, mode, macros_enabled)
	end if
	if( fbSemanticOutputWrite(semantic_model_output, strptr(header), len(header)) = 0 ) then
		fbSemanticOutputFinish(semantic_model_output, FALSE)
		semantic_model_output = NULL
		semantic_model_file_open = FALSE
		return FALSE
	end if
	'' The semantic-model lifecycle owns this handle until fbSemanticModelEnd.
	'' fblint: disable-next-line FBL-IO-004
	return TRUE
end function

function fbSemanticModelEnabled() as integer
	return semantic_model_file_open
end function

sub fbSemanticModelSetExpressionOperatorOverride _
	( _
		byref source_start as LEX_LOCATION, _
		byref source_end as LEX_LOCATION, _
		byval operator_override as integer _
	)
	if( (semantic_model_file_open = FALSE) or _
		(semantic_model_expressions_only) or _
		(operator_override < 0) ) then
		exit sub
	end if
	semantic_model_pending_operator_start = source_start
	semantic_model_pending_operator_end = source_end
	semantic_model_pending_operator_override = operator_override
end sub

function fbSemanticModelExpressionsOnlyEnabled() as integer
	return abs(semantic_model_file_open and semantic_model_expressions_only)
end function

sub fbSemanticModelPushExpressionRange _
	( _
		byref source_start as LEX_LOCATION, _
		byval nonphysical_tokens_at_start as longint, _
		byref previous_start as LEX_LOCATION, _
		byref previous_nonphysical_tokens as longint _
	)

	if( fbSemanticModelEnabled( ) = FALSE ) then exit sub
	previous_start = semantic_model_active_expression_start
	previous_nonphysical_tokens = semantic_model_active_expression_nonphysical
	semantic_model_active_expression_start = source_start
	semantic_model_active_expression_nonphysical = nonphysical_tokens_at_start
end sub

sub fbSemanticModelPopExpressionRange _
	( _
		byref previous_start as LEX_LOCATION, _
		byval previous_nonphysical_tokens as longint _
	)

	if( fbSemanticModelEnabled( ) = FALSE ) then exit sub
	semantic_model_active_expression_start = previous_start
	semantic_model_active_expression_nonphysical = previous_nonphysical_tokens
end sub

sub fbSemanticModelExportCurrentExpressionPrefix(byval expr as ASTNODE ptr)
	if( fbSemanticModelEnabled( ) = FALSE ) then exit sub
	if( semantic_model_active_expression_start.start_line < 1 ) then
		if( expr <> NULL ) then fbSemanticModelStatementExpressionMissing( )
		exit sub
	end if
	dim as LEX_LOCATION source_end = lexGetLastLocation( )
	fbSemanticModelExportExpression(expr, semantic_model_active_expression_start, _
		source_end, semantic_model_active_expression_nonphysical, _
		lexGetNonphysicalTokenCount( ))
end sub

'' A field's declaring type is not necessarily the record written before
'' the selector: inherited and nested fields can erase that distinction during
'' address lowering. The parser supplies its original borrowed type/field;
'' only stable IDs survive this call. No AST or symbol pointer is retained.
sub fbSemanticModelExportCurrentMemberPrefix _
    (byval expr as ASTNODE ptr, byval fld as FBSYMBOL ptr, _
     byval receiver_dtype as integer, byval receiver_subtype as FBSYMBOL ptr)
    '' Assignment targets can be parsed without an active cExpression range.
    '' This optional receiver observation has no expression to annotate then;
    '' do not mark the enclosing statement incomplete merely for skipping it.
    if( semantic_model_active_expression_start.start_line < 1 ) then exit sub
    fbSemanticModelExportCurrentExpressionPrefix(expr)
    if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
    if( lex.ctx->semantic_probe ) then exit sub
    if( (expr = NULL) or (fld = NULL) or (receiver_subtype = NULL) ) then
        fbSemanticModelFailAt("member receiver lacks accepted storage/type")
        exit sub
    end if
    dim as longint expression_id = expr->semantic_expression
    '' The ordinary exporter may omit a prefix whose source range cannot be
    '' represented, particularly inside a compact macro expansion. It has
    '' already marked that omission on the statement; there is no expression
    '' identity to own a receiver fact in that case.
    if( expression_id = 0 ) then exit sub
    dim as longint statement_id = fbSemanticModelCurrentStatement( )
    '' Directive expressions have no parsed statement. The native PP marker
    '' below supplies their distinct context while preserving the receiver.
    dim as longint receiver_id = fbSemanticModelSymbolId(receiver_subtype)
    dim as longint field_id = fbSemanticModelSymbolId(fld)
    dim as integer is_preprocessor = fbGetIsPP( )
    if( (expression_id <= 0) or ((statement_id <= 0) and (is_preprocessor = FALSE)) or (receiver_id <= 0) or (field_id <= 0) or _
        (fld->class <> FB_SYMBCLASS_FIELD) or (receiver_subtype->class <> FB_SYMBCLASS_STRUCT) ) then
        fbSemanticModelFailAt("member receiver identity is incomplete: expression=" + _
            hSemanticModelNumber(expression_id) + ", statement=" + hSemanticModelNumber(statement_id) + _
            ", field=" + hSemanticModelNumber(field_id) + ", receiver=" + hSemanticModelNumber(receiver_id))
        exit sub
    end if
    fbSemanticModelExportSymbolDetails(receiver_subtype)
    fbSemanticModelExportSymbolDetails(fld)
    dim as string expression_text = hSemanticModelNumber(expression_id)
    dim as string receiver_text = hSemanticModelNumber(receiver_id)
    dim as string field_text = hSemanticModelNumber(field_id)
    '' Receiver dtype follows the same selectable ABI as E/T facts. Native
    '' enum slots can change when compiler types are added; do not leak them.
    dim as string payload = fbSemanticModelTypeNumber(culng(receiver_dtype)) + TABCHAR + receiver_text + _
        TABCHAR + field_text + TABCHAR + hSemanticModelNumber(statement_id)
    fbSemanticModelAppendDetail("K" + TABCHAR + "expression" + TABCHAR + expression_text + _
        TABCHAR + "member-receiver-input" + TABCHAR + hSemanticModelEscape(payload))
    fbSemanticModelAppendDetail("K" + TABCHAR + "expression" + TABCHAR + expression_text + _
        TABCHAR + "member-receiver-context" + TABCHAR + iif(is_preprocessor, "preprocessor", "statement"))
    fbSemanticModelAppendDetail("H" + TABCHAR + "expression" + TABCHAR + expression_text + _
        TABCHAR + "symbol" + TABCHAR + receiver_text + TABCHAR + "member-receiver-type" + TABCHAR + field_text)
end sub

sub fbSemanticModelExportCurrentExpressionPrefixNonPhysical(byval expr as ASTNODE ptr)
	if( fbSemanticModelEnabled( ) = FALSE ) then exit sub
	if( semantic_model_active_expression_start.start_line < 1 ) then exit sub
	dim as LEX_LOCATION source_start = semantic_model_active_expression_start
	dim as LEX_LOCATION source_end = lexGetLastLocation( )
	source_start.is_physical = FALSE
	source_end.is_physical = FALSE
	fbSemanticModelExportExpression(expr, source_start, source_end, _
		semantic_model_active_expression_nonphysical, lexGetNonphysicalTokenCount( ))
end sub

#include once "tooling/semantic-array-initializer-closure-api.bi"
#include once "tooling/semantic-literal-adjacency-export.bi"
'' Alias observations contain immutable IDs, never retained parser pointers.
'' Their global per-module ordinal and independent H records make omissions
'' distinguishable from a source which selected no typedef at all.
private dim shared as longint semantic_type_alias_count

private sub hSemanticModelTypeAlias _
	( byref kind as const string, byval identity as longint, byval alias_symbol as FBSYMBOL ptr )
	if( (fbSemanticModelFullEnabled( ) = FALSE) or (alias_symbol = NULL) ) then exit sub
	if( lex.ctx->semantic_probe ) then exit sub
	if( (identity <= 0) or (symbGetClass(alias_symbol) <> FB_SYMBCLASS_TYPEDEF) ) then
		fbSemanticModelFailAt("selected type alias identity")
		exit sub
	end if
	dim as longint aliasid = fbSemanticModelSymbolId(alias_symbol)
	semantic_type_alias_count += 1
	dim as string ordinal = fbSemanticModelNumber(semantic_type_alias_count)
	fbSemanticModelAppendDetail("K" + TABCHAR + kind + TABCHAR + fbSemanticModelNumber(identity) + _
		TABCHAR + "type-alias-input:" + ordinal + TABCHAR + fbSemanticModelNumber(aliasid))
	fbSemanticModelAppendDetail("H" + TABCHAR + kind + TABCHAR + fbSemanticModelNumber(identity) + _
		TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(aliasid) + TABCHAR + "type-alias-input" + TABCHAR + ordinal)
end sub

sub fbSemanticModelTypeAliasDeclaration(byval subject as FBSYMBOL ptr, byval alias_symbol as FBSYMBOL ptr)
	if( (fbSemanticModelFullEnabled( ) = FALSE) or (subject = NULL) or (alias_symbol = NULL) ) then exit sub
	dim as longint previous_count = semantic_type_alias_count
	hSemanticModelTypeAlias("symbol", fbSemanticModelSymbolId(subject), alias_symbol)
	if( semantic_type_alias_count = previous_count ) then exit sub
	if( fbSemanticModelMacroProvenanceEnabled( ) = FALSE ) then exit sub
	select case subject->class
	case FB_SYMBCLASS_VAR, FB_SYMBCLASS_CONST, FB_SYMBCLASS_PARAM, FB_SYMBCLASS_FIELD
	case else: exit sub
	end select
	dim as integer index = hSemanticModelFindSymbol(subject)
	if( index < 0 ) then fbSemanticModelFailAt("typedef declaration owner"): exit sub
	dim as string kind
	dim as longint identity = semantic_model_symbols[index].alias_site_identity
	select case semantic_model_symbols[index].alias_site_kind
	case 1: kind = "binding"
	case 2: kind = "macro-declaration"
	case 3: kind = "macro-reference"
	case else
		if( subject->class = FB_SYMBCLASS_PARAM ) then
			kind = "formal"
			identity = semantic_model_symbols[index].alias_formal_identity
			if( identity = 0 ) then
				'' Wholly expanded unnamed formals can lack DCL. Their later
				'' formal-start MR belongs to this exact parameter identity.
				kind = "formal-source"
				identity = fbSemanticModelCurrentSource( )
				semantic_model_symbols[index].alias_needs_formal_point = TRUE
			end if
		end if
	end select
	if( (len(kind) = 0) or (identity <= 0) ) then
		fbSemanticModelFailAt("typedef declaration source site")
		exit sub
	end if
	dim as integer rank = 0
	select case subject->class
	case FB_SYMBCLASS_VAR, FB_SYMBCLASS_FIELD
		rank = symbGetArrayDimensions(subject)
	case FB_SYMBCLASS_PARAM
		if( subject->param.mode = FB_PARAMMODE_BYDESC ) then rank = subject->param.bydescdimensions
	end select
	dim as string payload = kind + TABCHAR + fbSemanticModelNumber(identity) + TABCHAR + fbSemanticModelNumber(rank)
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(fbSemanticModelSymbolId(subject)) + _
		TABCHAR + "type-alias-declaration-site:" + fbSemanticModelNumber(semantic_type_alias_count) + TABCHAR + fbSemanticModelEscape(payload))
end sub

sub fbSemanticModelTypeAliasExpression(byval subject as ASTNODE ptr, byval alias_symbol as FBSYMBOL ptr)
	if( (fbSemanticModelFullEnabled( ) = FALSE) or (subject = NULL) or (alias_symbol = NULL) ) then exit sub
	hSemanticModelTypeAlias("expression", subject->semantic_expression, alias_symbol)
end sub

declare function fbSemanticModelStringIndexCount( ) as longint

declare function fbSemanticModelNativeByteCount( ) as longint

sub fbSemanticModelBeginModule(byref filename as string)
	semantic_parser_observation_count = 0
	semantic_pending_parser_observations = ""
	hResetHintTokens( )
	semantic_native_list_count = 0
	semantic_source_signature_count = 0
	fbSemanticLinkModule(filename)
	semantic_callback_count = 0
	fbSemanticModelResetNumericConversions( )
	semantic_literal_adjacency_count = 0
	fbSemanticModelResetArrayInitializerInputs( )
	fbSemanticDiagnosticsModule(filename)
	if( semantic_model_file_open = FALSE ) then exit sub
	fbSemanticModelResetContext( )
	fbSemanticModelResetSources( )
	fbSemanticModelResetPreprocessor( )
	fbSemanticModelResetMacros( )
	fbSemanticModelResetCoordinates( )
	fbSemanticModelResetComments( )
	fbSemanticModelResetVariableNames( )
	fbSemanticModelResetPrimitiveTypes( )
	fbSemanticModelResetTypeShapes( )
	fbSemanticModelResetArrayMutations( )
	fbSemanticModelResetData( )
	fbSemanticModelResetNamespaceVisibility( )
	fbSemanticModelResetLayouts( )
	fbSemanticModelResetAbi( )
	fbSemanticModelResetBackendAbi( )
	fbSemanticModelResetCallAbi( )
	fbSemanticModelResetObjectModel( )
	fbSemanticModelResetStartup( )
	fbSemanticModelResetDeclarations( )
	fbSemanticModelResetRecovery( )
	fbSemanticModelResetIntrinsics( )
	fbSemanticModelResetResolution( )
	fbSemanticModelResetLookup( )
	fbSemanticModelResetFilters( )
	fbSemanticModelResetPrototypes( )
	fbSemanticModelResetProcedureState( )
	fbSemanticModelResetTokens( )
	fbSemanticModelResetExtern( )
	fbSemanticModelResetDefaultTypes( )
	fbSemanticModelResetPragmas( )
	fbSemanticModelResetEvaluations( )
	fbSemanticModelResetObjectOperations( )
	fbSemanticModelResetIRFlow( )
	fbSemanticModelResetEffects( )
	fbSemanticModelResetBlocks( )
	fbSemanticModelResetLifetimes( )
	fbSemanticModelResetTemporaries( )
	fbSemanticModelResetLoads( )
	fbSemanticModelResetEmissionNames( )
	fbSemanticModelResetMemberNames( )
	fbSemanticModelResetConstructs( )
	fbSemanticModelResetExpressions( )
	fbSemanticModelResetStringSearches()
	fbSemanticModelResetAccess( )

	semantic_model_pending_scope_exit_valid = FALSE
	semantic_model_source_bound_valid = FALSE
	semantic_model_source_scan_valid = FALSE
	semantic_model_active_expression_start.start_line = 0
	semantic_model_active_expression_nonphysical = 0
	semantic_model_pending_operator_override = -1
	semantic_model_last_expression_fact = ""
	semantic_model_pending_expression_value = ""
	semantic_model_pending_expression_type = ""
	semantic_model_last_expression_shape = ""
	semantic_model_last_expression_had_operator_override = FALSE
	semantic_model_last_expression_buffer_start = 0
	semantic_model_module_buffer_len = 0
	semantic_binary_module_checkpoint = semantic_binary_dictionary.count
	semantic_binary_volatile_input = FALSE
	hSemanticModelReleaseDeclarationNames( )
	fbSemanticModelResetPreprocessor( )
	fbSemanticModelResetMacros( )
	semantic_model_symbol_count = 0
	if( semantic_model_symbol_index <> NULL ) then
		memset(semantic_model_symbol_index, 0, _
			semantic_model_symbol_index_capacity * sizeof(SEMANTIC_MODEL_SYMBOL_SLOT))
	end if
	semantic_model_module_failed = FALSE
	semantic_model_module_proc_count = 0
	semantic_model_module_type_fact_count = 0
	semantic_model_module_expression_count = 0
	semantic_model_module_binding_count = 0
	semantic_model_module_implicit_call_count = 0
	semantic_model_module_node_count = 0
	semantic_model_argument_input_count = 0
	semantic_model_call_target_input_count = 0
	semantic_model_module_construction_count = 0
	semantic_model_module_temporary_construction_count = 0
	semantic_model_module_memory_application_count = 0
	semantic_model_memory_context_depth = 0
	semantic_model_module_detail_count = 0
	semantic_model_module_member_selection_count = 0
	semantic_model_module_nonfield_member_selection_count = 0
	semantic_model_module_with_receiver_count = 0
	semantic_model_module_with_receiver_local_count = 0
	for event_slot as integer = 0 to 4
		semantic_model_pp_event_counts(event_slot) = 0
	next
	semantic_model_builtin_function_count = 0
	semantic_model_pp_assert_count = 0
	semantic_model_module_keyword_count = 0
	semantic_type_alias_count = 0
	semantic_model_module_open = TRUE
	semantic_model_module_source = filename
	fbSemanticModelBeginSource(filename, 0)
	hSemanticModelAppendLine("M" + TABCHAR + hSemanticModelEscape(filename))
	'' Availability describes this export mode and observed compiler phase.
	'' END confirms publication; it cannot certify unimplemented analyses.
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + _
        TABCHAR + "subscript-replacement-inputs" + TABCHAR + iif(fbSemanticModelFullEnabled( ), "available", "unavailable"))
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + _
        TABCHAR + "container-data-pointer-inputs" + TABCHAR + iif(fbSemanticModelFullEnabled( ), "available", "unavailable"))
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity()) + _
		TABCHAR + "numeric-literal-closure" + TABCHAR + iif(fbSemanticModelFullEnabled(), "available", "unavailable"))
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity()) + _
		TABCHAR + "literal-token-source-origins" + TABCHAR + iif(fbSemanticModelFullEnabled() and fbSemanticExtraFactsEnabled(FB_SEMEXTRA_LITERAL_GROUPS), "available", "unavailable"))
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity()) + _
		TABCHAR + "parsed-string-input-closure" + TABCHAR + iif(fbSemanticModelFullEnabled(), "available", "unavailable"))
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity()) + _
		TABCHAR + "qb-raw-data-inputs" + TABCHAR + iif(fbSemanticModelFullEnabled(), "available", "unavailable"))
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity()) + _
		TABCHAR + "parsed-constant-atom-closure" + TABCHAR + iif(fbSemanticModelFullEnabled(), "available", "unavailable"))
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity()) + _
		TABCHAR + "parsed-group-inputs" + TABCHAR + iif(fbSemanticModelFullEnabled(), "available", "unavailable"))
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity()) + _
		TABCHAR + "pointer-address-input-closure" + TABCHAR + iif(fbSemanticModelFullEnabled(), "available", "unavailable"))
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity()) + _
		TABCHAR + "accepted-block-comment-spans" + TABCHAR + iif(fbSemanticModelFullEnabled(), "available", "unavailable"))
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity()) + _
		TABCHAR + "procedure-header-parameter-inputs" + TABCHAR + iif(fbSemanticModelFullEnabled(), "available", "unavailable"))
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity()) + _
		TABCHAR + "original-iif-arm-structures" + TABCHAR + iif(fbSemanticModelFullEnabled(), "available", "unavailable"))
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity()) + _
		TABCHAR + "original-string-search-inputs" + TABCHAR + iif(fbSemanticModelFullEnabled(), "available", "unavailable"))
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity()) + _
        TABCHAR + "written-procedure-overload-inputs" + TABCHAR + iif(fbSemanticModelFullEnabled(), "available", "unavailable"))
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + _
        TABCHAR + "applied-namespace-lookup-inputs" + TABCHAR + iif(fbSemanticModelFullEnabled( ), "available", "unavailable"))
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + _
		TABCHAR + "pre-backend-procedure-inputs" + TABCHAR + iif(fbSemanticModelFullEnabled( ), "available", "unavailable"))
	for capability as integer = 0 to 188
		dim as string feature, coverage
		select case capability
		case 0: feature = "symbol-identities": coverage = iif(semantic_model_expressions_only, "unavailable", "available")
		case 1: feature = "typed-source-expressions": coverage = iif(semantic_model_bindings_only, "unavailable", "available")
		case 2: feature = "lowered-ast": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 3: feature = "expression-node-links": coverage = iif(fbSemanticModelFullEnabled( ), "partial", "unavailable")
		case 4: feature = "argument-default-origin": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 5: feature = "source-constructs": coverage = "partial"
		case 6: feature = "macro-expansions": coverage = iif(fbSemanticModelMacroProvenanceEnabled( ), "available", "unavailable")
		case 7: feature = "external-call-effects": coverage = "unavailable"
		case 8: feature = "alias-analysis": coverage = "unavailable"
		case 9: feature = "source-lifetime-graph": coverage = "partial"
		case 10: feature = "source-access-roles": coverage = iif(semantic_model_expressions_only, "unavailable", "partial")
		case 11: feature = "source-operand-graph": coverage = iif(semantic_model_bindings_only, "unavailable", "partial")
		case 12: feature = "formal-parameter-spans": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 13: feature = "macro-reference-origins": coverage = iif(fbSemanticModelFullEnabled( ) and fbSemanticModelMacroProvenanceEnabled( ), "available", "unavailable")
		case 14: feature = "implicit-call-coordinates": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 15: feature = "procedure-linkage": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 16: feature = "statement-opening-tokens": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 17: feature = "option-base-occurrences": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 18: feature = "formal-passing-modes": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 19: feature = "for-counter-writes": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 20: feature = "direct-source-writes": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 21: feature = "for-counter-identities": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 22: feature = "parsed-numeric-suffixes": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 23: feature = "numeric-assignment-targets": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 24: feature = "size-query-inputs": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 25: feature = "parsed-pointer-addresses": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 26: feature = "parsed-storage-families": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 27: feature = "parsed-expression-origins": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 28: feature = "parsed-macro-expressions": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 29: feature = "parsed-compound-operators": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 30: feature = "selected-numeric-operands": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 31: feature = "parsed-numeric-literals": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 32: feature = "parsed-pointer-dereferences": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 33: feature = "procedure-prototype-statements": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 34: feature = "parsed-pointer-indexes": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 35: feature = "selected-call-argument-inputs": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 36: feature = "scalar-for-step-inputs": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 37: feature = "file-transfer-inputs": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 38: feature = "pointer-index-lvalues": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 39: feature = "scalar-for-step-sites": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 40: feature = "enum-for-step-inputs": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 41: feature = "scalar-for-bound-inputs": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 42: feature = "scalar-for-selected-steps": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 43: feature = "parsed-string-intrinsics": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 44: feature = "string-initializer-targets": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 45: feature = "loop-condition-inputs": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 46: feature = "array-subscript-inputs": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 47: feature = "array-bound-query-inputs": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 48: feature = "procedure-exit-labels": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 50: feature = "sequence-tail-branch-contracts": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 51: feature = "c-target-wide-literal-prefixes": coverage = iif(fbSemanticModelFullEnabled( ) and (env.clopt.backend = FB_BACKEND_GCC), "available", "unavailable")
		case 52: feature = "explicit-cast-inputs": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 53: feature = "unevaluated-query-inputs": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 57: feature = "declaration-typing-inputs": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 58: feature = "procedure-typing-inputs": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 59: feature = "aggregate-access-sections": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 60: feature = "scalar-string-declarations": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 61: feature = "declaration-repetition-inputs": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 62: feature = "procedure-callback-inputs": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 63: feature = "aggregate-field-order": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 64: feature = "procedure-object-symbol-observations": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 65: feature = "statement-control-operations": coverage = "available"
		case 66: feature = "source-assignment-targets": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 67: feature = "formal-default-inputs": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 68: feature = "parsed-constant-symbols": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 69: feature = "source-call-bindings": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 70: feature = "bound-expression-symbols": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 71: feature = "enum-declaration-inputs": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 72: feature = "original-iif-inputs": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 73: feature = "if-condition-inputs": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 74: feature = "numeric-function-result-inputs": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 75: feature = "original-array-initializer-inputs": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 76: feature = "pointer-access-origins": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 77: feature = "array-storage-inputs": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 78: feature = "if-arm-inputs": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 79: feature = "source-assignment-inputs": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 80: feature = "assignment-storage-trees": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 81: feature = "assignment-initializers": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 82: feature = "let-destination-inputs": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 83: feature = "procedure-abi-policy-inputs": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 84: feature = "source-header-policy-inputs": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 85: feature = "namespace-declaration-inputs": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 86: feature = "namespace-import-recipient-inputs": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 87: feature = "function-result-inputs": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 88: feature = "procedure-exit-inputs": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 89: feature = "option-declaration-routes": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 90: feature = "array-dimension-inputs": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 91: feature = "string-literal-inputs": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 92: feature = "implicit-construction-inputs": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 93: feature = "temporary-construction-inputs": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 94: feature = "source-include-once-inputs": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 95: feature = "string-literal-lexemes": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 96: feature = "type-declaration-spellings": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 97: feature = "macro-expression-token-inputs": coverage = iif(fbSemanticModelFullEnabled( ) and fbSemanticModelMacroProvenanceEnabled( ), "available", "unavailable")
		case 98: feature = "preprocessor-identifier-inputs": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 99: feature = "source-va-list-operations": coverage = iif(semantic_model_bindings_only, "unavailable", "available")
		case 100: feature = "accepted-line-comment-markers": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 101: feature = "scalar-for-entry-results": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 102: feature = "variable-declaration-spellings": coverage = iif(fbSemanticModelFullEnabled( ) and fbSemanticModelMacroProvenanceEnabled( ), "available", "unavailable")
		case 103: feature = "original-logical-storage-trees": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 104: feature = "procedure-declaration-spellings": coverage = iif(fbSemanticModelFullEnabled( ) and fbSemanticModelMacroProvenanceEnabled( ), "available", "unavailable")
		case 105: feature = "original-comparison-storage-trees": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 106: feature = "member-declaration-spellings": coverage = iif(fbSemanticModelFullEnabled( ) and fbSemanticModelMacroProvenanceEnabled( ), "available", "unavailable")
		case 107: feature = "original-string-storage-trees": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 108: feature = "parsed-string-format-inputs": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 109: feature = "parsed-unary-prefixes": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 110: feature = "original-float-literal-inputs": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 111: feature = "parsed-expression-input-coverage": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 112: feature = "parsed-iif-input-counts": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 113: feature = "macro-numeric-payloads": coverage = iif(fbSemanticModelFullEnabled( ) and fbSemanticModelMacroProvenanceEnabled( ), "available", "unavailable")
		'' Older construction exporters do not include REDIM callbacks. Consumers
		'' need a separate coverage claim before treating their absence as proof.
		case 114: feature = "redim-constructor-selections": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 115: feature = "selected-member-roles": coverage = iif(fbSemanticModelFullEnabled( ) and fbSemanticModelMacroProvenanceEnabled( ), "available", "unavailable")
		case 116: feature = "source-memory-applications": coverage = iif(fbSemanticModelFullEnabled( ) and fbSemanticModelMacroProvenanceEnabled( ), "available", "unavailable")
		case 117: feature = "selected-nonfield-member-roles": coverage = iif(fbSemanticModelFullEnabled( ) and fbSemanticModelMacroProvenanceEnabled( ), "available", "unavailable")
		case 118: feature = "source-call-macro-references": coverage = iif(fbSemanticModelFullEnabled( ) and fbSemanticModelMacroProvenanceEnabled( ), "available", "unavailable")
		case 119: feature = "accepted-primitive-type-inputs": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 120: feature = "accepted-primitive-type-layouts": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 132: feature = "parser-expression-observations": coverage = iif(fbSemanticModelTypedExpressionsEnabled( ), "available", "unavailable")
		case 133: feature = "member-receiver-contexts": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 134: feature = "source-data-streams": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 135: feature = "selected-emission-names": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 136: feature = "namespace-import-observations": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 137: feature = "binding-scope-contexts": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 138: feature = "named-symbol-flags": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 139: feature = "primitive-type-policy": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 140: feature = "normalized-type-closure": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 141: feature = "aggregate-packing-inputs": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 142: feature = "native-aggregate-layout": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 143: feature = "frontend-procedure-abi": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 144: feature = "selected-backend-abi": coverage = iif(fbSemanticModelFullEnabled( ) and _
			((env.clopt.backend = FB_BACKEND_GCC) or (env.clopt.backend = FB_BACKEND_CLANG) or _
			(env.clopt.backend = FB_BACKEND_LLVM)), "available", "unavailable")
		case 145: feature = "selected-call-abi": coverage = iif(fbSemanticModelFullEnabled( ) and _
			((env.clopt.backend = FB_BACKEND_GCC) or (env.clopt.backend = FB_BACKEND_CLANG) or _
			(env.clopt.backend = FB_BACKEND_LLVM)), "available", "unavailable")
		case 146: feature = "llvm-builtin-call-lowering": coverage = iif(fbSemanticModelFullEnabled( ) and _
			(env.clopt.backend = FB_BACKEND_LLVM), "available", "unavailable")
		case 147: feature = "native-object-model": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 148: feature = "native-startup-lifecycle": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 149: feature = "accepted-declarator-order": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 150: feature = "native-block-structure": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 151: feature = "native-block-provenance": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 152: feature = "native-lexical-cleanup": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 153: feature = "native-temporary-lifetime-events": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 154: feature = "native-temporary-cleanup-nodes": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 155: feature = "native-ast-load-actions": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 156: feature = "native-ast-load-payloads": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 157: feature = "native-asm-load-emission": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 158: feature = "accepted-source-declaration-order": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 159: feature = "accepted-macro-declaration-order": coverage = iif(fbSemanticModelFullEnabled( ) and fbSemanticModelMacroProvenanceEnabled( ), "available", "unavailable")
		case 160: feature = "native-object-operations": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 161: feature = "native-base-subobject-fields": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 162: feature = "native-ir-control-flow": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 163: feature = "preload-root-transfer-policies": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 164: feature = "native-effect-contracts": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 165: feature = "reported-diagnostic-contexts": coverage = "available"
		case 166: feature = "reported-diagnostic-counts": coverage = "available"
		case 167: feature = "reported-warning-levels": coverage = "available"
		case 168: feature = "native-expression-recovery-steps": coverage = iif(fbSemanticModelTypedExpressionsEnabled( ), "partial", "unavailable")
		case 169: feature = "native-token-skip-steps": coverage = iif(fbSemanticModelTypedExpressionsEnabled( ), "partial", "unavailable")
		case 170: feature = "native-type-recovery-steps": coverage = iif(fbSemanticModelTypedExpressionsEnabled( ), "partial", "unavailable")
		case 171: feature = "native-symbol-recovery-steps": coverage = iif(fbSemanticModelTypedExpressionsEnabled( ), "partial", "unavailable")
		case 172: feature = "native-source-validity": coverage = "available"
		case 173: feature = "native-intrinsic-dispatch": coverage = "available"
		case 174: feature = "native-overload-explanations": coverage = iif(fbSemanticModelTypedExpressionsEnabled( ), "available", "unavailable")
		case 175: feature = "native-resolution-contexts": coverage = iif(fbSemanticModelTypedExpressionsEnabled( ), "available", "unavailable")
		case 176: feature = "native-name-lookups": coverage = iif(fbSemanticModelTypedExpressionsEnabled( ), "available", "unavailable")
		case 177: feature = "native-symbol-filters": coverage = iif(fbSemanticModelTypedExpressionsEnabled( ), "available", "unavailable")
		case 178: feature = "native-prototype-comparisons": coverage = iif(fbSemanticModelTypedExpressionsEnabled( ), "available", "unavailable")
		case 179: feature = "native-qualified-filter-links": coverage = iif(fbSemanticModelTypedExpressionsEnabled( ), "available", "unavailable")
		case 180: feature = "complete-effective-contexts": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 181: feature = "native-procedure-runtime-state": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 182: feature = "parser-consumed-tokens": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 183: feature = "extern-mangling-contexts": coverage = iif(fbSemanticModelTypedExpressionsEnabled( ), "available", "unavailable")
		case 184: feature = "native-default-type-policy": coverage = iif(fbSemanticModelTypedExpressionsEnabled( ), "available", "unavailable")
		case 185: feature = "native-pragma-history": coverage = iif(fbSemanticModelTypedExpressionsEnabled( ), "available", "unavailable")
		case 186: feature = "native-evaluation-contexts": coverage = iif(fbSemanticModelTypedExpressionsEnabled( ), "available", "unavailable")
		case 187: feature = "native-evaluation-lexer-buffers": coverage = iif(fbSemanticModelTypedExpressionsEnabled( ), "available", "unavailable")
		'' Capability 188 closes original WITH receivers and scope-owned locals.
		case 188: feature = "with-receiver-inputs": coverage = iif(fbSemanticModelFullEnabled( ) and fbSemanticModelMacroProvenanceEnabled( ), "available", "unavailable")
		case 121: feature = "string-subscript-inputs": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 122: feature = "selected-type-alias-inputs": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 123: feature = "type-alias-declaration-sites": coverage = iif(fbSemanticModelFullEnabled( ) and fbSemanticModelMacroProvenanceEnabled( ), "available", "unavailable")
		case 124: feature = "member-receiver-inputs": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 125: feature = "written-type-shapes": coverage = iif(fbSemanticModelFullEnabled( ) and fbSemanticModelMacroProvenanceEnabled( ) and fbSemanticExtraFactsEnabled(FB_SEMEXTRA_TYPE_SHAPES), "available", "unavailable")
		case 126: feature = "native-byte-conversion-inputs": coverage = iif(fbSemanticModelFullEnabled( ) and fbSemanticExtraFactsEnabled(FB_SEMEXTRA_NATIVE_BYTES), "available", "unavailable")
		case 127: feature = "written-type-root-origins": coverage = iif(fbSemanticModelFullEnabled( ) and fbSemanticModelMacroProvenanceEnabled( ) and fbSemanticExtraFactsEnabled(FB_SEMEXTRA_TYPE_SHAPES), "available", "unavailable")
		case 128: feature = "source-numeric-conversions": coverage = iif(fbSemanticModelFullEnabled( ) and fbSemanticExtraFactsEnabled(FB_SEMEXTRA_NUMERIC_CONVERSIONS), "available", "unavailable")
		case 129: feature = "source-numeric-truth-inputs": coverage = iif(fbSemanticModelFullEnabled( ) and fbSemanticExtraFactsEnabled(FB_SEMEXTRA_NUMERIC_CONVERSIONS), "available", "unavailable")
		case 130: feature = "counted-preprocessor-assertions": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 131: feature = "driver-module-inputs": coverage = iif(fbSemanticModelFullEnabled( ) and fbSemanticModelDriverReady( ), "available", "unavailable")
		case 54: feature = "select-case-inputs": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 55: feature = "select-case-lowering-inputs": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		case 56: feature = "target-wide-literal-prefixes": coverage = iif(fbSemanticModelFullEnabled( ) and _
			((env.clopt.backend = FB_BACKEND_GCC) or (env.clopt.backend = FB_BACKEND_GAS) or _
			 (env.clopt.backend = FB_BACKEND_GAS64)), "available", "unavailable")
		case 49: feature = "string-initializer-copy-contracts": coverage = iif(fbSemanticModelFullEnabled( ), "available", "unavailable")
		end select
		fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + _
			TABCHAR + feature + TABCHAR + coverage)
	next
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity()) + _
		TABCHAR + "original-float-width-inputs" + TABCHAR + iif(fbSemanticModelFullEnabled(), "available", "unavailable"))
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity()) + _
		TABCHAR + "visible-math-catalog-inputs" + TABCHAR + iif(fbSemanticModelFullEnabled(), "available", "unavailable"))
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity()) + _
		TABCHAR + "visible-math-constant-inputs" + TABCHAR + iif(fbSemanticModelFullEnabled(), "available", "unavailable"))
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + _
		TABCHAR + "string-compare-contract-inputs" + TABCHAR + iif(fbSemanticModelFullEnabled( ), "available", "unavailable"))
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + _
		TABCHAR + "collection-empty-method-inputs" + TABCHAR + iif(fbSemanticModelFullEnabled( ), "available", "unavailable"))
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + _
		TABCHAR + "collection-empty-comparison-inputs" + TABCHAR + iif(fbSemanticModelFullEnabled( ), "available", "unavailable"))
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + _
		TABCHAR + "constructor-string-inputs" + TABCHAR + iif(fbSemanticModelFullEnabled( ), "available", "unavailable"))
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + _
		TABCHAR + "native-index-conversion-inputs" + TABCHAR + iif(fbSemanticModelFullEnabled( ), "available", "unavailable"))
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity()) + _
		TABCHAR + "macro-replacement-tokens" + TABCHAR + iif(fbSemanticModelFullEnabled(), "available", "unavailable"))
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity()) + _
		TABCHAR + "inferred-initializer-targets" + TABCHAR + iif(fbSemanticModelFullEnabled() and fbSemanticModelMacroProvenanceEnabled(), "available", "unavailable"))
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity()) + _
		TABCHAR + "declaration-initializer-ranges" + TABCHAR + iif(fbSemanticModelFullEnabled() and fbSemanticModelMacroProvenanceEnabled(), "available", "unavailable"))
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity()) + _
		TABCHAR + "constant-initializer-targets" + TABCHAR + iif(fbSemanticModelFullEnabled(), "available", "unavailable"))
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity()) + _
		TABCHAR + "enum-selected-numeric-operands" + TABCHAR + iif(fbSemanticModelFullEnabled(), "available", "unavailable"))
	'' Exact automatic-variable cleanup is independent of partial lifetime graphs.
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + _
		TABCHAR + "variable-cleanup-inputs" + TABCHAR + iif(fbSemanticModelFullEnabled( ), "available", "unavailable"))
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity()) + _
		TABCHAR + "value-initializer-copies" + TABCHAR + iif(fbSemanticModelFullEnabled(), "available", "unavailable"))
	'' Extra source observations are available only when requested by the client.
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + _
		TABCHAR + "extended-integer-type-abi" + TABCHAR + "available")
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + _
		TABCHAR + "stable-primitive-type-abi-v1" + TABCHAR + iif(fbSemanticTypeAbiStable( ), "available", "unavailable"))
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + _
		TABCHAR + "for-step-style-inputs" + TABCHAR + iif(fbSemanticModelFullEnabled( ), "available", "unavailable"))
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + _
		TABCHAR + "external-variable-linkage" + TABCHAR + iif(fbSemanticModelFullEnabled( ), "available", "unavailable"))
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + _
		TABCHAR + "identifier-type-hints" + TABCHAR + iif(fbSemanticModelFullEnabled( ) and _
		fbSemanticExtraFactsEnabled(FB_SEMEXTRA_HINTS), "available", "unavailable"))
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + _
		TABCHAR + "consumed-lexical-keywords" + TABCHAR + iif(fbSemanticModelFullEnabled( ) and _
		fbSemanticExtraFactsEnabled(FB_SEMEXTRA_KEYWORDS), "available", "unavailable"))
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + _
		TABCHAR + "macro-source-access-roles" + TABCHAR + _
		iif(fbSemanticModelFullEnabled( ) and fbSemanticModelMacroProvenanceEnabled( ) and _
		fbSemanticExtraFactsEnabled(FB_SEMEXTRA_MACRO_ACCESS), "available", "unavailable"))
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + _
		TABCHAR + "macro-source-access-node-bindings" + TABCHAR + _
		iif(fbSemanticModelFullEnabled( ) and fbSemanticModelMacroProvenanceEnabled( ) and _
		fbSemanticExtraFactsEnabled(FB_SEMEXTRA_MACRO_ACCESS), "available", "unavailable"))
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + _
		TABCHAR + "native-array-variable-mutation-inputs" + TABCHAR + _
		iif(fbSemanticModelFullEnabled( ) and fbSemanticModelMacroProvenanceEnabled( ), "available", "unavailable"))
	'' Declaration lists retain independent closure, alongside the older groups.
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + _
		TABCHAR + "native-declarator-lists" + TABCHAR + iif(fbSemanticModelFullEnabled( ) and _
		fbSemanticExtraFactsEnabled(FB_SEMEXTRA_DECLARATORS), "available", "unavailable"))
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + _
		TABCHAR + "source-formal-list-closure" + TABCHAR + iif(fbSemanticModelFullEnabled( ) and _
		fbSemanticExtraFactsEnabled(FB_SEMEXTRA_DECLARATORS), "available", "unavailable"))
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + _
		TABCHAR + "counted-builtin-function-uses" + TABCHAR + _
		iif(fbSemanticExtraFactsEnabled(FB_SEMEXTRA_BUILTINS) and fbSemanticModelFullEnabled( ) and _
			fbSemanticModelMacroProvenanceEnabled( ), "available", "unavailable"))
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + _
		TABCHAR + "counted-include-requests" + TABCHAR + _
		iif(fbSemanticExtraFactsEnabled(FB_SEMEXTRA_INCLUDES) and fbSemanticModelFullEnabled( ), "available", "unavailable"))
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + _
		TABCHAR + "include-request-scopes" + TABCHAR + _
		iif(fbSemanticExtraFactsEnabled(FB_SEMEXTRA_INCLUDES) and fbSemanticModelFullEnabled( ), "available", "unavailable"))
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + _
		TABCHAR + "string-literal-adjacency-inputs" + TABCHAR + _
		iif(fbSemanticExtraFactsEnabled(FB_SEMEXTRA_LITERAL_GROUPS) and fbSemanticModelFullEnabled( ), "available", "unavailable"))
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + _
		TABCHAR + "counted-preprocessor-events" + TABCHAR + _
		iif(fbSemanticExtraFactsEnabled(FB_SEMEXTRA_PREPROCESSOR) and fbSemanticModelFullEnabled( ) and _
			fbSemanticModelMacroProvenanceEnabled( ), "available", "unavailable"))
	fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + _
		TABCHAR + "array-initializer-input-closure" + TABCHAR + _
		iif(fbSemanticExtraFactsEnabled(FB_SEMEXTRA_INITIALIZERS) and fbSemanticModelFullEnabled( ), "available", "unavailable"))
	fbSemanticModelExportDriverInputs( )
	fbSemanticModelBeginDefaultTypes( )
	fbSemanticModelBeginFlags( )
end sub

sub fbSemanticModelFinishModule(byval commit as integer)
	if( semantic_model_module_open = FALSE ) then exit sub
	if( commit and (semantic_model_module_expression_count > 0) ) then
		hFlushParserObservations( )
		fbSemanticModelAppendProvenance("K" + TABCHAR + "expression" + TABCHAR + _
			hSemanticModelNumber(semantic_model_expression_count + semantic_model_module_expression_count) + TABCHAR + _
			"parser-observation-count" + TABCHAR + hSemanticModelNumber(semantic_parser_observation_count))
	end if
	semantic_pending_parser_observations = ""
	if( commit and (len(semantic_model_pending_expression_type) > 0) ) then
		dim as string pending_type = semantic_model_pending_expression_type
		semantic_model_pending_expression_type = ""
		fbSemanticModelAppendDetail(pending_type)
	end if
	semantic_model_pending_expression_type = ""
	if( commit ) then fbSemanticModelExportAccess( )
	if( commit ) then fbSemanticModelMacroReplacementCounts()
	if( commit ) then fbSemanticModelMathConstantCounts()
	if( commit ) then fbSemanticModelExportArrayInitializerInputCount( )
	if( commit ) then fbSemanticModelExportSubscriptReplacementCount( )
	if( commit ) then fbSemanticModelExportContainerDataPointerCount( )
	if( commit ) then fbSemanticModelExportCompareContractCount( )
	if( commit ) then fbSemanticModelExportCollectionEmptyCount( )
	if( commit ) then fbSemanticModelConstructorStringCount( )
	if( commit ) then fbSemanticModelIndexConversionCounts( )
	if( commit ) then fbSemanticModelNumberLiteralCounts()
	if( commit ) then fbSemanticModelConstantAtomCounts()
	if( commit ) then fbSemanticModelGroupInputCounts()
	if( commit ) then fbSemanticModelPointerAddressCounts()
	if( commit and fbSemanticModelFullEnabled() ) then
		'' Count actual source-argument emissions, independently of consumers.
		'' Optional/default and compiler-created arguments are not source inputs.
		fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + _
			fbSemanticModelNumber(fbSemanticModelSymbolId(@symbGetGlobalNamespc())) + TABCHAR + _
			"parsed-call-argument-count:" + fbSemanticModelNumber(fbSemanticModelModuleIdentity()) + TABCHAR + _
			fbSemanticModelNumber(semantic_model_argument_input_count))
		fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + _
			fbSemanticModelNumber(fbSemanticModelSymbolId(@symbGetGlobalNamespc())) + TABCHAR + _
			"parsed-call-target-count:" + fbSemanticModelNumber(fbSemanticModelModuleIdentity()) + TABCHAR + _
			fbSemanticModelNumber(semantic_model_call_target_input_count))
	end if
	if( commit ) then fbSemanticModelStringInputCounts()
	if( commit and fbSemanticExtraFactsEnabled(FB_SEMEXTRA_PREPROCESSOR) and fbSemanticModelFullEnabled( ) and _
		fbSemanticModelMacroProvenanceEnabled( ) ) then
		dim as string event_counts = ""
		for event_slot as integer = 0 to 4
			if( event_slot > 0 ) then event_counts += TABCHAR
			event_counts += fbSemanticModelNumber(semantic_model_pp_event_counts(event_slot))
		next
		fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + _
			fbSemanticModelNumber(fbSemanticModelSymbolId(@symbGetGlobalNamespc( ))) + TABCHAR + _
			"preprocessor-event-counts:" + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + TABCHAR + _
			fbSemanticModelEscape(event_counts))
	end if
	if( commit and fbSemanticExtraFactsEnabled(FB_SEMEXTRA_LITERAL_GROUPS) and fbSemanticModelFullEnabled( ) ) then
		fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + _
			fbSemanticModelNumber(fbSemanticModelSymbolId(@symbGetGlobalNamespc( ))) + _
			TABCHAR + "string-literal-adjacency-count" + TABCHAR + fbSemanticModelNumber(semantic_literal_adjacency_count))
	end if
	if( commit ) then fbSemanticModelExportStringInitializerCopies( )
	if( commit ) then fbSemanticModelFinishNumericConversions( )
	if( commit ) then fbSemanticModelFinishComments( )
	if( commit and fbSemanticModelFullEnabled( ) and fbSemanticExtraFactsEnabled(FB_SEMEXTRA_KEYWORDS) ) then
		dim as string keyword_count_row = "K" + TABCHAR + "symbol" + TABCHAR + _
			fbSemanticModelNumber(fbSemanticModelSymbolId(@symbGetGlobalNamespc( ))) + _
			TABCHAR + "consumed-keyword-count:" + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + _
			TABCHAR + fbSemanticModelNumber(semantic_model_module_keyword_count)
		fbSemanticModelAppendDetail(keyword_count_row)
	end if
	if( commit and fbSemanticModelFullEnabled( ) ) then
		fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + _
			fbSemanticModelNumber(fbSemanticModelSymbolId(@symbGetGlobalNamespc( ))) + TABCHAR + _
			"pp-assert-count:" + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + TABCHAR + _
			fbSemanticModelNumber(semantic_model_pp_assert_count))
	end if
	if( commit ) then fbSemanticModelFinishVariableNames( )
	if( commit ) then fbSemanticModelFinishPrimitiveTypes( )
	if( commit ) then fbSemanticModelFinishStringSearches()
	if( commit ) then fbSemanticModelFinishTypeShapes( )
	if( commit ) then fbSemanticModelFinishArrayMutations( )
	if( commit ) then fbSemanticModelFinishData( )
	if( commit ) then hFinishIdentifierHints( )
	if( commit ) then hSemanticModelFinishNativeLists( )
	if( commit ) then fbSemanticModelFinishMemberNames( )
	if( commit and fbSemanticExtraFactsEnabled(FB_SEMEXTRA_BUILTINS) and _
		fbSemanticModelFullEnabled( ) and fbSemanticModelMacroProvenanceEnabled( ) ) then
		fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + _
			fbSemanticModelNumber(fbSemanticModelSymbolId(@symbGetGlobalNamespc( ))) + TABCHAR + _
			"builtin-function-use-count:" + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + TABCHAR + _
			fbSemanticModelNumber(semantic_model_builtin_function_count))
	end if
	if( commit ) then fbSemanticModelExportModuleLibraries( )
	if( (commit <> FALSE) and (len(semantic_model_pending_expression_value) > 0) ) then
		dim as string pending_value = semantic_model_pending_expression_value
		semantic_model_pending_expression_value = ""
		fbSemanticModelAppendDetail(pending_value)
	end if
	semantic_model_pending_expression_value = ""

	if( commit and fbSemanticModelFullEnabled( ) and (semantic_model_memory_context_depth <> 0) ) then
		fbSemanticModelFailAt("source memory context remains open at module finish")
	end if
	if( commit and fbSemanticModelFullEnabled( ) ) then
		if( fbSemanticModelMacroProvenanceEnabled( ) ) then
			fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + _
				fbSemanticModelNumber(fbSemanticModelSymbolId(@symbGetGlobalNamespc( ))) + _
				TABCHAR + "selected-member-count:" + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + _
				TABCHAR + fbSemanticModelNumber(semantic_model_module_member_selection_count))
			fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + _
				fbSemanticModelNumber(fbSemanticModelSymbolId(@symbGetGlobalNamespc( ))) + _
				TABCHAR + "selected-nonfield-count:" + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + _
				TABCHAR + fbSemanticModelNumber(semantic_model_module_nonfield_member_selection_count))
			fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + _
				fbSemanticModelNumber(fbSemanticModelSymbolId(@symbGetGlobalNamespc( ))) + _
				TABCHAR + "with-receiver-input-count:" + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + _
				TABCHAR + fbSemanticModelNumber(semantic_model_module_with_receiver_count))
			fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + _
				fbSemanticModelNumber(fbSemanticModelSymbolId(@symbGetGlobalNamespc( ))) + _
				TABCHAR + "with-receiver-local-count:" + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + _
				TABCHAR + fbSemanticModelNumber(semantic_model_module_with_receiver_local_count))
		end if
		fbSemanticModelAppendProvenance("CAP" + TABCHAR + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + _
			TABCHAR + "cache-stable-inputs" + TABCHAR + iif(semantic_binary_volatile_input, "unavailable", "available"))
		fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + _
			hSemanticModelNumber(fbSemanticModelSymbolId(@symbGetGlobalNamespc( ))) + _
			TABCHAR + "construction-observation-count:" + hSemanticModelNumber(fbSemanticModelModuleIdentity( )) + _
			TABCHAR + hSemanticModelNumber(semantic_model_module_construction_count))
		fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + _
			hSemanticModelNumber(fbSemanticModelSymbolId(@symbGetGlobalNamespc( ))) + _
			TABCHAR + "temporary-construction-count:" + hSemanticModelNumber(fbSemanticModelModuleIdentity( )) + _
			TABCHAR + hSemanticModelNumber(semantic_model_module_temporary_construction_count))
		if( fbSemanticExtraFactsEnabled(FB_SEMEXTRA_NATIVE_BYTES) ) then
			fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + _
				fbSemanticModelNumber(fbSemanticModelSymbolId(@symbGetGlobalNamespc( ))) + _
				TABCHAR + "native-byte-count:" + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + _
				TABCHAR + fbSemanticModelNumber(fbSemanticModelNativeByteCount( )))
		end if
		fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + _
			fbSemanticModelNumber(fbSemanticModelSymbolId(@symbGetGlobalNamespc( ))) + _
			TABCHAR + "string-index-count:" + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + _
			TABCHAR + fbSemanticModelNumber(fbSemanticModelStringIndexCount( )))
		fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + _
			fbSemanticModelNumber(fbSemanticModelSymbolId(@symbGetGlobalNamespc( ))) + _
			TABCHAR + "type-alias-count:" + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + _
			TABCHAR + fbSemanticModelNumber(semantic_type_alias_count))
		if( fbSemanticModelMacroProvenanceEnabled( ) ) then
			fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + _
				hSemanticModelNumber(fbSemanticModelSymbolId(@symbGetGlobalNamespc( ))) + _
				TABCHAR + "source-memory-application-count" + TABCHAR + _
				hSemanticModelNumber(semantic_model_module_memory_application_count))
		end if
	end if

	if( commit ) then
		fbSemanticModelFinishEmissionNames( )
	else
		fbSemanticModelResetEmissionNames( )
	end if
	fbSemanticModelFinishNamespaceVisibility(commit)
	fbSemanticModelFinishFlags(commit)
	fbSemanticModelFinishLayouts(commit)
	fbSemanticModelFinishAbi(commit)
	fbSemanticModelFinishBackendAbi(commit)
	fbSemanticModelFinishCallAbi(commit)
	fbSemanticModelFinishObjectModel(commit)
	fbSemanticModelFinishStartup(commit)
	fbSemanticModelFinishDeclarations(commit)
	fbSemanticModelFinishRecovery(commit)
	fbSemanticModelFinishIntrinsics(commit)
	fbSemanticModelFinishResolution(commit)
	fbSemanticModelFinishLookup(commit)
	fbSemanticModelFinishFilters(commit)
	fbSemanticModelFinishPrototypes(commit)
	fbSemanticModelFinishProcedureState(commit)
	fbSemanticModelFinishTokens(commit)
	fbSemanticModelFinishExtern(commit)
	fbSemanticModelFinishDefaultTypes(commit)
	fbSemanticModelFinishPragmas(commit)
	fbSemanticModelFinishEvaluations(commit)
	fbSemanticModelFinishSourceValidity(commit)
	fbSemanticModelFinishObjectOperations(commit)
	fbSemanticModelFinishIRFlow(commit)
	fbSemanticModelFinishEffects(commit)
	fbSemanticModelFinishBlocks(commit)
	fbSemanticModelFinishLifetimes(commit)
	fbSemanticModelFinishTemporaries(commit)
	fbSemanticModelFinishLoads(commit)
	if( (commit <> FALSE) and (semantic_model_module_failed = FALSE) ) then
		if( semantic_model_module_buffer_len > 0 ) then
			if( fbSemanticOutputWrite(semantic_model_output, semantic_model_module_buffer, _
				semantic_model_module_buffer_len) = 0 ) then fbSemanticModelFailAt("semantic-model.bas:2796")
		end if
	end if
	if( (commit <> FALSE) and (semantic_model_module_failed = FALSE) ) then
		semantic_model_module_count += 1
		semantic_model_proc_count += semantic_model_module_proc_count
		semantic_model_total_symbol_count += semantic_model_symbol_count
		semantic_model_total_type_fact_count += semantic_model_module_type_fact_count
		semantic_model_expression_count += semantic_model_module_expression_count
		semantic_model_binding_count += semantic_model_module_binding_count
		semantic_model_implicit_call_count += semantic_model_module_implicit_call_count
		semantic_model_node_count += semantic_model_module_node_count
		semantic_model_detail_count += semantic_model_module_detail_count
	end if

	semantic_model_module_buffer_len = 0
	semantic_model_module_open = FALSE
	if( (commit = FALSE) or semantic_model_module_failed ) then
		FbcSemRollback(semantic_binary_dictionary, semantic_binary_module_checkpoint)
	end if
	fbSemanticModelEndSource(0)
	hSemanticModelReleaseDeclarationNames( )
	semantic_model_symbol_count = 0
	semantic_model_module_expression_count = 0
	semantic_model_module_binding_count = 0
	semantic_model_module_implicit_call_count = 0
	semantic_model_module_memory_application_count = 0
	semantic_model_memory_context_depth = 0
end sub

'' Commit expression-only facts from a module whose parser recovered with
'' errors. The R record distinguishes this incomplete module from a normal
'' module; consumers must also reject source ranges that overlap recovery.
sub fbSemanticModelFinishRecoveryModule( )
	if( semantic_model_module_open = FALSE ) then exit sub
	if( semantic_model_expressions_only = FALSE ) then
		fbSemanticModelFinishModule(FALSE)
		exit sub
	end if
	if( semantic_model_module_failed ) then
		fbSemanticModelFinishModule(FALSE)
		exit sub
	end if

	hSemanticModelAppendLine("R" + TABCHAR + SEMANTIC_MODEL_SCHEMA + _
		TABCHAR + hSemanticModelNumber(semantic_model_module_expression_count))
	if( semantic_model_module_failed ) then
		fbSemanticModelFinishModule(FALSE)
		exit sub
	end if

	fbSemanticModelFinishModule(TRUE)
	semantic_model_recovery_module_count += 1
end sub

sub fbSemanticModelExportProc(byval proc as FBSYMBOL ptr, byval astproc as ASTNODE ptr, byval emitted as integer)
	dim as ASTNODE ptr node
	dim as integer proc_start_line = 0, proc_end_line = 0
	dim as string filename, procname
	dim as zstring ptr sourcefileptr
	dim as integer source_line = 0
	dim as longint procid, next_node_id

	if( (semantic_model_file_open = FALSE) or (semantic_model_module_open = FALSE) or _
		(semantic_model_expressions_only) or (semantic_model_bindings_only) or _
		(semantic_model_module_failed) ) then
		exit sub
	end if
	if( (hSemanticModelHasSymbol(proc) = FALSE) or (astproc = NULL) ) then exit sub

	procid = hSemanticModelSymbolId(proc)
	'' A backend may request the same body while lowering an error owner.
	'' Keep the first, pre-rewrite tree. Store the flag in the module-owned
	'' symbol table, which already resets identities between translation units.
	'' Do not keep a pointer into this table while exporting symbols: it grows.
	dim as integer procedure_index = hSemanticModelFindSymbol(proc)
	if( (procid = 0) or (procedure_index < 0) ) then
		fbSemanticModelFailAt("unavailable procedure snapshot identity")
		exit sub
	end if
	if( semantic_model_symbols[procedure_index].procedure_exported ) then exit sub
	semantic_model_symbols[procedure_index].procedure_exported = TRUE
	if( proc->id.name <> NULL ) then procname = *proc->id.name
	if( proc->proc.ext <> NULL ) then
		proc_start_line = proc->proc.ext->dbg.iniline
		proc_end_line = proc->proc.ext->dbg.endline
	end if
	'' Capture local and nested tables before flushing recycles their symbols.
	fbSemanticModelExportSymbolDetails(proc, TRUE)
	fbSemanticModelExportSymbols(symbGetProcHeadParam(proc))
	fbSemanticModelExportSymbols(symbGetProcSymbTbHead(proc))
	fbSemanticModelProcedureBlock(astproc)
	'' The exit label is a compiler-owned target. Its identity distinguishes
	'' routine returns from EXIT FOR/DO/WHILE and arbitrary source labels,
	'' even after scope cleanup has replaced the original break node.
	fbSemanticModelExportRelation("symbol", procid, astproc->block.exitlabel, "procedure-exit-label")
	next_node_id = semantic_model_node_count + semantic_model_module_node_count
	'' Symbol details can export default arguments and variable initializers.
	'' Those are declaration-owned trees, not actions in this procedure's
	'' body. Start the observed phase only after their trees are complete.
	dim as longint phase = fbSemanticModelPhaseBegin(proc, "pre-load", emitted)

	if( (proc->proc.ext <> NULL) and _
		(proc->proc.ext->dbg.incfile <> NULL) ) then
		filename = *proc->proc.ext->dbg.incfile
	end if

	hSemanticModelAppendLine("P" + TABCHAR + hSemanticModelNumber(procid) + TABCHAR + _
		hSemanticModelEscape(procname) + TABCHAR + hSemanticModelNumber(proc->class) + TABCHAR + _
		fbSemanticModelTypeNumber(culng(proc->typ)) + TABCHAR + _
		hSemanticModelNumber(hSemanticModelSymbolId(proc->subtype)) + _
		TABCHAR + hSemanticModelNumber(proc_start_line) + TABCHAR + _
		hSemanticModelNumber(proc_end_line) + TABCHAR + hSemanticModelEscape(filename))
	semantic_model_module_proc_count += 1

	node = astproc->l
	while( node <> NULL )
		if( node->class = AST_NODECLASS_DBG ) then
			if( node->dbg.op = AST_OP_DBG_LINEINI ) then
				source_line = node->dbg.ex
				filename = ""
				if( node->dbg.filename <> NULL ) then
					filename = *node->dbg.filename
				end if
			end if
		end if
		sourcefileptr = NULL
		if( len(filename) > 0 ) then sourcefileptr = strptr(filename)
		fbSemanticModelExportTree(node, procid, next_node_id, source_line, _
			sourcefileptr)
		node = node->next
	wend
	fbSemanticModelExportFlow(phase)
	fbSemanticModelPhaseEnd( )
end sub

sub fbSemanticModelExportGlobals(byval symbol as FBSYMBOL ptr)
	if( (semantic_model_file_open = FALSE) or (semantic_model_module_open = FALSE) or _
		(semantic_model_expressions_only) or (semantic_model_bindings_only) ) then
		exit sub
	end if
	fbSemanticModelExportContext(semantic_model_module_source)
	fbSemanticModelExportSymbols(symbol)
end sub

function fbSemanticModelEnd(byval succeeded as integer) as integer
	if( semantic_model_file_open = FALSE ) then return TRUE

	if( semantic_model_module_open ) then
		fbSemanticModelFinishModule(FALSE)
	end if
	hSemanticModelWriteDependencies()

	dim as string footer
	if( (succeeded <> FALSE) and (semantic_model_any_failed = FALSE) ) then
		footer = "END" + TABCHAR + SEMANTIC_MODEL_SCHEMA + _
			TABCHAR + hSemanticModelNumber(semantic_model_module_count) + TABCHAR + _
			hSemanticModelNumber(semantic_model_proc_count) + TABCHAR + _
			hSemanticModelNumber(semantic_model_total_symbol_count) + TABCHAR + _
			hSemanticModelNumber(semantic_model_total_type_fact_count) + TABCHAR + _
			hSemanticModelNumber(semantic_model_node_count) + TABCHAR + _
			hSemanticModelNumber(semantic_model_expression_count) + TABCHAR + _
			hSemanticModelNumber(semantic_model_binding_count) + TABCHAR + _
			hSemanticModelNumber(semantic_model_implicit_call_count) + TABCHAR + _
			hSemanticModelNumber(semantic_model_dependency_count) + TABCHAR + _
			hSemanticModelNumber(abs(semantic_model_dependencies_complete)) + TABCHAR + _
			hSemanticModelNumber(semantic_model_detail_count)
	elseif( semantic_model_expressions_only and _
		(semantic_model_recovery_module_count > 0) and _
		(semantic_model_any_failed = FALSE) ) then
		'' RECOVERY is a bounded expression snapshot, not a complete semantic model.
		footer = "RECOVERY" + TABCHAR + _
			SEMANTIC_MODEL_SCHEMA + TABCHAR + _
			hSemanticModelNumber(semantic_model_module_count) + TABCHAR + _
			hSemanticModelNumber(semantic_model_expression_count) + TABCHAR + _
			hSemanticModelNumber(semantic_model_recovery_module_count) + TABCHAR + _
			hSemanticModelNumber(semantic_model_binding_count) + TABCHAR + _
			hSemanticModelNumber(semantic_model_dependency_count) + TABCHAR + _
			hSemanticModelNumber(abs(semantic_model_dependencies_complete))
	end if

	if( len(footer) > 0 ) then
		if( semantic_binary_text ) then
			footer += NEWLINE
		else
			footer = FbcSemEncodeRecord(semantic_binary_dictionary, footer)
		end if
		if( fbSemanticOutputWrite(semantic_model_output, strptr(footer), len(footer)) = 0 ) then fbSemanticModelFailAt("semantic-model.bas:2958")
	end if
	'' Publication follows all writes and the checked close. Parser errors can
	'' retain the historical incomplete/recovery snapshot, but transport errors
	'' preserve the destination and make the compiler report failure.
	dim as integer published = fbSemanticOutputFinish(semantic_model_output, semantic_model_any_failed = FALSE)
	semantic_model_output = NULL
	dim as integer model_complete = abs((published <> 0) and (semantic_model_any_failed = FALSE))
	function = model_complete
	if( model_complete = FALSE ) then
		if( len(semantic_model_failure_summary) = 0 ) then
			semantic_model_failure_summary = "compiler rejected the semantic module"
		end if
		print "error: semantic model failure: "; semantic_model_failure_summary; _
			" dependencies="; semantic_model_dependency_count
	end if
	semantic_model_file_open = FALSE
	semantic_model_module_open = FALSE
	semantic_model_macro_provenance_enabled = FALSE
	semantic_model_module_buffer_len = 0
	semantic_model_filename = ""
	semantic_model_module_source = ""
	for index as integer = 0 to semantic_model_dependency_count - 1
		semantic_model_dependencies(index) = ""
	next
	semantic_model_dependency_count = 0
	if( semantic_model_module_buffer <> NULL ) then
		deallocate(semantic_model_module_buffer)
		semantic_model_module_buffer = NULL
	end if
	semantic_model_module_buffer_capacity = 0
	if( semantic_model_symbols <> NULL ) then
		deallocate(semantic_model_symbols)
		semantic_model_symbols = NULL
	end if
	if( semantic_model_symbol_index <> NULL ) then
		deallocate(semantic_model_symbol_index)
		semantic_model_symbol_index = NULL
	end if
	semantic_model_symbol_capacity = 0
	semantic_model_symbol_count = 0
	semantic_model_symbol_index_capacity = 0
	fbSemanticModelResetConstructs( )
	fbSemanticModelResetExpressions( )
	fbSemanticModelResetAccess( )
	fbSemanticModelResetMacros( )
	fbSemanticModelDriverReset( )
end function

sub fbSemanticModelObserveArgumentInput()
	if( fbSemanticModelFullEnabled() ) then semantic_model_argument_input_count += 1
end sub

sub fbSemanticModelObserveCallTargetInput()
	if( fbSemanticModelFullEnabled() ) then semantic_model_call_target_input_count += 1
end sub

'' end of tooling/semantic-model.bas
