'' Project: FreeBASIC compiler - semantic expression associations
'' File: tooling/semantic-expressions.bas
'' Purpose: Preserve observed source expressions through AST cloning and lowering.
'' Responsibilities: Own immutable association chains and export surviving links.
'' Ownership: Module reset releases shared association buffers; assignment tree
'' traversal allocates its own stack and releases it before returning.
'' This file intentionally does NOT contain: inferred expression parents or execution claims.

#include once "tooling/semantic-private.bi"
#include once "parser/parser.bi"
#include once "tooling/semantic-expressions.bi"
#include once "tooling/semantic-constructs.bi"
#include once "tooling/semantic-source.bi"
#include once "tooling/semantic-coordinates.bi"
#include once "tooling/semantic-location-store.bi"
#include once "tooling/semantic-macros.bi"
#include once "tooling/semantic-math-constant.bi"
#include once "tooling/semantic-preprocessor.bi"
#include once "symbols/symb.bi"
#include once "tooling/semantic-extra-facts.bi"
#include once "tooling/semantic-numeric-conversions.bi"
#include once "tooling/semantic-array-initializer-closure-export.bi"

'' Parser literal events, not folded CONST nodes. Reset for each module;
'' independent closure prevents removal of an entire number receipt family.
dim shared as longint semantic_number_literal_count, semantic_constant_atom_count, semantic_group_input_count

declare sub fbSemanticModelLiteralTokenSource(byval expression as longint, byval token as FBTOKEN ptr)
declare sub fbSemanticModelExportCurrentExpressionPrefix(byval expr as ASTNODE ptr)
declare sub fbSemanticModelExportCurrentExpressionPrefixNonPhysical(byval expr as ASTNODE ptr)
declare sub fbSemanticModelExportExpressionDistinct _
	( byval expr as ASTNODE ptr, byref source_start as LEX_LOCATION, byref source_end as LEX_LOCATION, _
	  byval nonphysical_tokens_at_start as longint, byval nonphysical_tokens_at_end as longint )
declare sub fbSemanticModelExportExpression _
	( byval expr as ASTNODE ptr, byref source_start as LEX_LOCATION, byref source_end as LEX_LOCATION, _
	  byval nonphysical_tokens_at_start as longint, byval nonphysical_tokens_at_end as longint, _
	  byval semantic_operator_override as integer = -1, byval force_nonphysical_range as integer = FALSE )
declare function fbSemanticModelExpressionsOnlyEnabled( ) as integer

'' Undefined PP identifiers become string constants in hCheckId. Retain
'' that actual lookup result, including a zero symbol, before folding loses
'' the distinction between an identifier and a quoted string with the same
'' value. Named constants reuse their already exported atom receipt.
sub fbSemanticModelPPIdentifier _
	( byval expr as ASTNODE ptr, byval sym as FBSYMBOL ptr, byref spelling as const string, _
	  byref source as LEX_LOCATION, byval nonphysical_tokens as longint )
if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( expr = NULL ) then exit sub
	if( lex.ctx->semantic_probe or (fbGetIsPP( ) = FALSE) ) then exit sub
	dim as longint branch = fbSemanticModelPPCurrentBranch( )
	if( branch = 0 ) then exit sub
	if( expr->semantic_expression = 0 ) then fbSemanticModelExportExpressionDistinct(expr, source, source, nonphysical_tokens, nonphysical_tokens)
	dim as longint identity = expr->semantic_expression
	if( identity = 0 ) then fbSemanticModelFailAt("preprocessor identifier identity unavailable"): exit sub
	dim as string prefix = "K" + TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(identity) + TABCHAR
	fbSemanticModelAppendDetail(prefix + "pp-identifier-name" + TABCHAR + fbSemanticModelEscape(spelling))
	fbSemanticModelAppendDetail(prefix + "pp-identifier-symbol" + TABCHAR + fbSemanticModelNumber(fbSemanticModelSymbolId(sym)))
	fbSemanticModelAppendDetail(prefix + "pp-identifier-branch" + TABCHAR + fbSemanticModelNumber(branch))
end sub

'' A named constant is lowered to a value-only CONST node. Observe its
'' selected symbol at the atom parser, before enclosing operations can
'' fold into the same allocation. The identity belongs to this E receipt,
'' not to every later expression associated with that AST allocation.
sub fbSemanticModelConstantExpression _
	( byval expr as ASTNODE ptr, byval sym as FBSYMBOL ptr, byref source as LEX_LOCATION, _
	  byval nonphysical_tokens as longint )
if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( expr = NULL ) then exit sub
	if( sym = NULL ) then exit sub
	if( lex.ctx->semantic_probe or (sym->class <> FB_SYMBCLASS_CONST) ) then exit sub
	fbSemanticModelExportExpressionDistinct(expr, source, source, nonphysical_tokens, nonphysical_tokens)
	dim as longint identity = expr->semantic_expression
	dim as longint symbol_id = fbSemanticModelSymbolId(sym)
	if( (identity = 0) orelse (symbol_id = 0) ) then
		fbSemanticModelFailAt("constant atom identity unavailable")
		exit sub
	end if
	dim as string kind = "named-constant"
	if( (symbGetFullType(sym) = FB_DATATYPE_BOOLEAN) and ((sym->attrib and FB_SYMBATTRIB_LITERAL) <> 0) ) then
		kind = "boolean-literal"
	end if
	dim as string prefix = "K" + TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(identity) + TABCHAR
	semantic_constant_atom_count += 1
	fbSemanticModelAppendDetail(prefix + "constant-symbol" + TABCHAR + fbSemanticModelNumber(symbol_id))
	fbSemanticModelAppendDetail(prefix + "constant-atom-kind" + TABCHAR + kind)
end sub

'' An implicit BYREF dereference still names the declared input variable.
'' Explicit dereferences and computed array indexing have no simple named
'' value here. Consumers must inspect EX before treating later folded results
'' as atoms; this receipt does not declare enclosing operations transparent.
sub fbSemanticModelExportBoundExpression(byval node as ASTNODE ptr, byval identity as longint)
if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( node = NULL ) then exit sub
	if( identity = 0 ) then exit sub
	dim as FBSYMBOL ptr sym = NULL
	select case node->class
	case AST_NODECLASS_VAR, AST_NODECLASS_FIELD
		sym = node->sym
	case AST_NODECLASS_DEREF
		if( node->l = NULL ) then exit sub
		if( node->l->class <> AST_NODECLASS_VAR ) then exit sub
		sym = node->l->sym
	case else
		exit sub
	end select
	if( sym = NULL ) then exit sub
	if( node->class = AST_NODECLASS_DEREF ) then
		if( sym->typ <> node->dtype ) then exit sub
		if( (symbIsParamVarByRef(sym) = FALSE) andalso (symbIsRef(sym) = FALSE) andalso (symbIsImport(sym) = FALSE) ) then exit sub
	end if
	'' A string literal has backing VAR storage, but does not name a variable
	'' in the caller. Named string constants have a separate constant receipt.
	if( (sym->attrib and FB_SYMBATTRIB_LITERAL) <> 0 ) then exit sub
	select case sym->class
	case FB_SYMBCLASS_VAR, FB_SYMBCLASS_FIELD
		'' Whole arrays are storage inputs, rather than scalar named arguments.
		if( symbGetArrayDimensions(sym) <> 0 ) then exit sub
	case else
		exit sub
	end select
	dim as longint symbol_id = fbSemanticModelSymbolId(sym)
	if( symbol_id = 0 ) then fbSemanticModelFailAt("bound expression identity unavailable"): exit sub
	fbSemanticModelAppendDetail("K" + TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(identity) + _
		TABCHAR + "bound-value-symbol" + TABCHAR + fbSemanticModelNumber(symbol_id))
end sub

'' -------------------------------------------------------------------------
'' Parser-selected numeric suffix spellings
'' -------------------------------------------------------------------------

sub fbSemanticModelNumericLiteral( byval token as FBTOKEN ptr )
if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( token = NULL ) then exit sub
	if( lex.ctx->semantic_probe or (len(token->numeric_suffix) = 0) ) then exit sub
	'' Canonical numeric token text drops the suffix and can fold leading zeros.
	'' Record only the suffix actually consumed by the native number lexer, and
	'' only when the parser constructs a numeric literal. Expanded argument text,
	'' skipped branches and assembler operands do not establish literal meaning.
	'' The global namespace owns these module observations; no synthetic symbol
	'' or AST allocation is introduced. Unknown K properties remain compatible
	'' with existing schema-27 readers, while CAP advertises complete retention.
	dim as longint owner = fbSemanticModelSymbolId(@symbGetGlobalNamespc( ))
	dim as longint identity = fbSemanticModelNextDetailIdentity( )
	if( (owner = 0) orelse (identity = 0) ) then
		fbSemanticModelFailAt("semantic-expressions.bas:37")
		exit sub
	end if
	dim as string property_name = "parsed-numeric-suffix-" + fbSemanticModelNumber(identity)
	dim as string value = fbSemanticModelNumber(token->source.source_context) + TABCHAR + _
		fbSemanticModelNumber(fbSemanticModelCurrentContext( )) + TABCHAR + _
		fbSemanticModelNumber(token->source.macro_identity) + TABCHAR + _
		fbSemanticModelTypeNumber(culng(token->dtype)) + TABCHAR + token->numeric_suffix
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(owner) + _
		TABCHAR + property_name + TABCHAR + fbSemanticModelEscape(value))
	fbSemanticModelExportCoordinates("source-context", token->source.source_context, property_name, token->source, token->source)
	fbSemanticModelMacroOrigin("symbol", owner, token->source.macro_identity, property_name)
end sub

'' Initializer scopes belong to the parser thread. They retain only immutable
'' expression IDs until the declaration has an accepted symbol; no AST pointer
'' survives folding. The fixed scope stack and checked link pool reset with the
'' module's other expression observations.
type SEMANTIC_LITERAL_SCOPE
	kind as integer
	head as integer
end type
type SEMANTIC_LITERAL_LINK
	expression as longint
	previous as integer
end type
const SEMANTIC_LITERAL_SCOPE_LIMIT = 128
const SEMANTIC_LITERAL_LINK_LIMIT = 1000000
const SEMANTIC_NUMBER_LITERAL_LIMIT = 1000000
dim shared as SEMANTIC_LITERAL_SCOPE literal_scopes(0 to SEMANTIC_LITERAL_SCOPE_LIMIT - 1)
dim shared as integer literal_scope_depth, literal_link_count, literal_link_capacity
dim shared as SEMANTIC_LITERAL_LINK ptr literal_links

function fbSemanticModelBeginLiteralInitializer(byval kind as integer) as integer
	if( fbSemanticModelFullEnabled( ) = FALSE ) then return 0
	if( (kind <> FB_SEM_LITERAL_CONSTANT) andalso (kind <> FB_SEM_LITERAL_STATIC) andalso (kind <> FB_SEM_LITERAL_VARIABLE) ) then
		fbSemanticModelFailAt("invalid float literal initializer kind"): return 0
	end if
	if( literal_scope_depth >= SEMANTIC_LITERAL_SCOPE_LIMIT ) then
		fbSemanticModelFailAt("float literal initializer scope limit exceeded"): return 0
	end if
	literal_scopes(literal_scope_depth).kind = kind
	literal_scopes(literal_scope_depth).head = 0
	literal_scope_depth += 1
	return literal_scope_depth
end function

private sub hFloatLiteralInitializer(byval expression as longint, byref kind as const string, byval subject as longint)
	dim as string prefix = "K" + TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(expression) + TABCHAR
	fbSemanticModelAppendDetail(prefix + "original-float-initializer" + TABCHAR + kind)
	fbSemanticModelAppendDetail(prefix + "original-float-initializer-symbol" + TABCHAR + fbSemanticModelNumber(subject))
end sub

sub fbSemanticModelEndLiteralInitializer(byval scope_id as integer, byval subject as FBSYMBOL ptr)
	if( scope_id = 0 ) then exit sub
	if( scope_id <> literal_scope_depth ) then
		fbSemanticModelFailAt("unbalanced float literal initializer scope"): exit sub
	end if
	dim as integer link = literal_scopes(scope_id - 1).head
	if( link > 0 ) then
		dim as longint symbol_id = fbSemanticModelSymbolId(subject)
		if( symbol_id = 0 ) then
			fbSemanticModelFailAt("float literal initializer subject unavailable")
		else
			dim as string kind = iif(literal_scopes(scope_id - 1).kind = FB_SEM_LITERAL_CONSTANT, "constant", "static")
			'' AUTO/VAR adds its symbol after parsing the input. Main-scope VAR
			'' can still have automatic storage in the generated main procedure.
			'' Use the accepted symbol, not the parser's current nesting depth.
			if( literal_scopes(scope_id - 1).kind = FB_SEM_LITERAL_VARIABLE ) then
				if( symbIsLocal(subject) and (symbIsStatic(subject) = FALSE) ) then
					kind = "value": symbol_id = 0
				end if
			end if
			while( link > 0 )
				if( (link > literal_link_count) orelse (literal_links[link - 1].previous >= link) ) then
					fbSemanticModelFailAt("invalid float literal initializer chain"): exit while
				end if
				hFloatLiteralInitializer(literal_links[link - 1].expression, kind, symbol_id)
				link = literal_links[link - 1].previous
			wend
		end if
	end if
	literal_scope_depth -= 1
end sub

private sub hFloatLiteralContext(byval identity as longint)
	if( literal_scope_depth = 0 ) then
		hFloatLiteralInitializer(identity, "value", 0): exit sub
	end if
	if( literal_link_count >= SEMANTIC_LITERAL_LINK_LIMIT ) then
		fbSemanticModelFailAt("float literal initializer link limit exceeded"): exit sub
	end if
	if( literal_link_count = literal_link_capacity ) then
		dim as integer capacity = fbSemanticModelNextCapacity( literal_link_capacity, SEMANTIC_LITERAL_LINK_LIMIT, FB_SEM_SMALL_TABLE_INITIAL )
		dim as SEMANTIC_LITERAL_LINK ptr resized = reallocate(literal_links, cuint(capacity) * sizeof(SEMANTIC_LITERAL_LINK))
		if( resized = NULL ) then
			fbSemanticModelFailAt("float literal initializer allocation failed"): exit sub
		end if
		literal_links = resized: literal_link_capacity = capacity
	end if
	literal_links[literal_link_count].expression = identity
	literal_links[literal_link_count].previous = literal_scopes(literal_scope_depth - 1).head
	literal_link_count += 1
	literal_scopes(literal_scope_depth - 1).head = literal_link_count
end sub

'' Literal identity is a parser fact, independent of the constant's value.
'' Named constants and folded calculations can have the same C value but do
'' not become direct literals. Canonical token text excludes type suffixes;
'' the completeness flag prevents exact-decimal proofs on truncated text.
sub fbSemanticModelNumericLiteralExpression(byval expr as ASTNODE ptr, byval token as FBTOKEN ptr)
if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( expr = NULL ) then exit sub
	if( token = NULL ) then exit sub
	if( lex.ctx->semantic_probe ) then exit sub
	if( (token->class <> FB_TKCLASS_NUMLITERAL) or (expr->class <> AST_NODECLASS_CONST) ) then exit sub
	dim as longint counter = lex.ctx->nonphysical_token_count
	fbSemanticModelExportExpression(expr, token->source, token->source, counter, counter)
	dim as longint identity = expr->semantic_expression
	if( identity = 0 ) then exit sub
	if( semantic_number_literal_count >= SEMANTIC_NUMBER_LITERAL_LIMIT ) then
		fbSemanticModelFailAt("number literal observation limit exceeded"): exit sub
	end if
	semantic_number_literal_count += 1
	fbSemanticModelLiteralTokenSource(identity, token)

	dim as string token_text = token->text
	if( (len(token_text) = 0) or (len(token_text) > FB_MAXLITLEN) ) then
		fbSemanticModelFailAt("invalid numeric literal token length")
		exit sub
	end if
	dim as string literal_kind = "integer"
	dim as string literal_base = "decimal"
	if( typeGetClass(token->dtype) = FB_DATACLASS_FPOINT ) then
		fbSemanticModelMathConstantInputs(identity)
		literal_kind = "float"
	end if
	'' Decimal tokens are the common case. Avoid allocating two temporary
	'' strings to inspect an optional radix prefix.
	if( (token_text[0] = CHAR_AMP) andalso (len(token_text) > 1) ) then
		select case token_text[1]
		case CHAR_HUPP, CHAR_HLOW: literal_base = "hex"
		case CHAR_OUPP, CHAR_OLOW: literal_base = "octal"
		case CHAR_BUPP, CHAR_BLOW: literal_base = "binary"
		end select
	end if
	dim as string prefix = "K" + TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(identity) + TABCHAR
	fbSemanticModelAppendDetail(prefix + "numeric-literal-kind" + TABCHAR + literal_kind)
	fbSemanticModelAppendDetail(prefix + "numeric-literal-base" + TABCHAR + literal_base)
	fbSemanticModelAppendDetail(prefix + "numeric-literal-text" + TABCHAR + fbSemanticModelEscape(token_text))
	fbSemanticModelAppendDetail(prefix + "numeric-literal-text-complete" + TABCHAR + _
		fbSemanticModelNumber(abs(len(token_text) < FB_MAXNUMLEN)))
	if( (literal_kind = "float") and (literal_base = "decimal") ) then
		if( token->numeric_original_length < 0 ) then
			fbSemanticModelFailAt("original float literal token unavailable"): exit sub
		end if
		dim as string original_text = token->numeric_original
		if( len(original_text) = 0 ) then original_text = "0"
		fbSemanticModelAppendDetail(prefix + "original-float-text" + TABCHAR + fbSemanticModelEscape(original_text))
		fbSemanticModelAppendDetail(prefix + "original-float-text-complete" + TABCHAR + _
			fbSemanticModelNumber(abs(token->numeric_original_length <= FB_MAXNUMSPELLING)))
		'' Retained separately by the lexer; textual precision must not lose it.
		fbSemanticModelAppendDetail(prefix + "original-float-leading-zeros" + TABCHAR + fbSemanticModelNumber(token->numeric_original_leading_zeros))
		fbSemanticModelAppendDetail(prefix + "original-float-digits" + TABCHAR + fbSemanticModelNumber(token->numeric_original_digits))
		fbSemanticModelAppendDetail(prefix + "original-float-exponent" + TABCHAR + fbSemanticModelNumber(abs(token->numeric_original_exponent)))
		if( fbSemanticModelMacroProvenanceEnabled( ) ) then
			'' Source and transported payloads describe the written input. A
			'' generated payload describes only newly re-lexed replacement text;
			'' consumers must not mistake its complete prefix for original text.
			dim as string provenance = "source"
			dim as longint expansion = token->source.macro_identity
			dim as longint offset = 0
			if( expansion <> 0 ) then
				provenance = iif(token->numeric_payload > 0, "transported", "generated")
				if( token->source.macro_unit_valid ) then offset = token->source.macro_start_unit
			end if
			fbSemanticModelAppendDetail(prefix + "original-float-provenance" + TABCHAR + _
				fbSemanticModelEscape(provenance + TABCHAR + fbSemanticModelNumber(expansion) + TABCHAR + fbSemanticModelNumber(offset)))
		end if
		hFloatLiteralContext(identity)
	end if
end sub

'' Several precedence results can describe the same AST node. Immutable
'' module-lifetime chains retain them all, and cloned ASTs can share a chain
'' without introducing ownership into the compiler's ordinary AST lifecycle.
type SEMANTIC_EXPRESSION_LINK
	expression as longint
	previous as longint
	array_symbol as longint
	array_receiver as longint
end type

'' One source result can be observed on more than one AST allocation while
'' parser layers deduplicate their facts. Bound these associations separately
'' from the one-million-expression and sixteen-million-detail budgets.
const SEMANTIC_EXPRESSION_MAX_LINKS = 4000000
dim shared as SEMANTIC_EXPRESSION_LINK ptr expression_links
dim shared as integer expression_link_count, expression_link_capacity
'' A new identity above this maximum cannot occur in any existing chain.
'' Clones can share old links and transfers can replay older IDs out of order.
dim shared as longint highest_linked_expression

'' Operand records borrow both filenames and operator codes from this store.
dim shared as SEMANTIC_LOCATION_STORE operator_text

'' AST builders can consume or rewrite both operands, including folding a
'' complete operation into an existing constant allocation. Keep their typed
'' source identities before entering the builder.
const SEMANTIC_KIND_CAPACITY = 24
const SEMANTIC_OPCODE_CAPACITY = 64
enum SEMANTIC_COMPOUND_SELECTION
	SEMANTIC_COMPOUND_NONE
	SEMANTIC_COMPOUND_BUILTIN
	SEMANTIC_COMPOUND_OVERLOAD
end enum

type SEMANTIC_EXPRESSION_OPERANDS
	left as longint
	right as longint
	result as longint
	group_input_operands as longint
	group_context as integer
	kind as zstring * SEMANTIC_KIND_CAPACITY
	code as const zstring ptr
	source as SEMANTIC_STORED_LOCATION
	numeric_inputs as integer
	selected_left_dtype as integer
	selected_right_dtype as integer
	selected_numeric as integer
	selected_left_expression as longint
	selected_right_expression as longint
	compound_selection as SEMANTIC_COMPOUND_SELECTION
	compound_target as longint

	logical_storage as integer
	comparison_storage as integer
	string_storage as integer
end type

const SEMANTIC_EXPRESSION_MAX_OPERANDS = 1000000
dim shared as SEMANTIC_EXPRESSION_OPERANDS ptr expression_operands
dim shared as integer expression_operand_count, expression_operand_capacity

'' Logical builders consume their inputs while constructing short-circuit
'' branches; comparison builders replace field and converted input trees.
'' String builders can also replace mixed narrow/wide inputs with RTL calls.
'' All use one bounded pool of observations, never retained AST pointers.
'' Keep BASIC strings outside the reallocatable fixed-buffer operand array.
type SEMANTIC_LOGICAL_STORAGE
	left_root as integer
	right_root as integer
	node_count as integer
	records as string
end type

const SEMANTIC_LOGICAL_STORAGE_BYTES = 64 * 1024 * 1024
dim shared as SEMANTIC_LOGICAL_STORAGE logical_storage_snapshots()
dim shared as integer logical_storage_count, logical_storage_capacity
dim shared as longint logical_storage_bytes

'' SELECT lowering builds one comparison at a time on the parser thread. This
'' allocation-free snapshot owns no ASTs and is consumed before another CASE
'' comparison begins. A checked generation is passed through the AST builder;
'' unrelated or recursively built operations cannot overwrite its operands.
'' These observations are not parsed EX operators: CASE supplies grammar
'' alternatives, rather than a binary operator written between two operands.
type SEMANTIC_SELECT_OPERANDS
	generation as longint
	source as LEX_LOCATION
	kind as zstring * (len("unclassified") + 1)
	left_dtype as integer
	right_dtype as integer
	left_expression as longint
	right_expression as longint
end type

dim shared as SEMANTIC_SELECT_OPERANDS select_operands
dim shared as longint select_operand_generation

'' Size queries can be observed again while precedence layers unwind. Keep
'' their original IDs separately from operand/result values. Association chains
'' can outlive a folded operand, but never own or retain an AST allocation.
dim shared as longint ptr size_query_ids
dim shared as integer size_query_count, size_query_capacity
dim shared as longint size_query_work_left
const SEMANTIC_SIZE_QUERY_WORK_LIMIT = 8000000
dim shared as longint pointer_observation_work_left
'' Bound aggregate merge work across one module, independently of AST ownership.
const SEMANTIC_EXPRESSION_TRANSFER_WORK = 8000000
dim shared as longint expression_transfer_work_left

'' The index owns no ASTs and uses at most one byte per expression. A cloned
'' TYPEINI can select more than one copy contract; keep that ambiguity instead
'' of letting the last lowering overwrite the first observation.
'' Each byte belongs to one expression. A declaration sets the first bit.
'' Clones can select different lowering paths. Only a single distinct path
'' has a definite copy contract, regardless of the number of visits.
const COPY_DECLARED as ubyte = 1
const COPY_RUNTIME_TERMINATED as ubyte = 2
const COPY_RUNTIME_COUNTED as ubyte = 4
const COPY_RUNTIME_WIDE as ubyte = 8
const COPY_STATIC_BYTES as ubyte = 16
const COPY_STATIC_WIDE as ubyte = 32
const COPY_UNKNOWN as ubyte = 64
dim shared as ubyte ptr string_initializer_copies
dim shared as integer string_initializer_copy_capacity

'' Module-local count is reset with every full/off/bindings compilation unit.
'' This compiler is single-threaded; no parser AST or source buffer is retained.
private dim shared as longint semantic_string_index_count

function fbSemanticModelStringIndexCount( ) as longint
	return semantic_string_index_count
end function

'' Native byte receipts own IDs, not parser AST pointers. They describe
'' the selected grammar operation even if CV folds to an integer constant.
private dim shared as longint semantic_native_byte_count

function fbSemanticModelNativeByteCount( ) as longint
	return semantic_native_byte_count
end function

sub fbSemanticModelNativeByteInput _
	( byval result as ASTNODE ptr, byval operand_id as longint, _
	  byval token_id as integer, byval byte_width as integer, _
	  byref kind as const string, byref source_start as LEX_LOCATION, _
	  byval nonphysical_start as longint )
if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( result = NULL ) then exit sub
	if( fbSemanticExtraFactsEnabled(FB_SEMEXTRA_NATIVE_BYTES) = FALSE ) then exit sub
	if( lex.ctx->semantic_probe ) then exit sub
	dim as LEX_LOCATION source_end = lexGetLastLocation( )
	fbSemanticModelExportExpressionDistinct(result, source_start, source_end, _
		nonphysical_start, lexGetNonphysicalTokenCount( ))
	dim as longint identity = result->semantic_expression
	if( (operand_id <= 0) orelse (identity <= operand_id) orelse _
		((byte_width <> sizeof(short)) andalso (byte_width <> sizeof(long)) andalso (byte_width <> sizeof(longint))) ) then
		fbSemanticModelFailAt("native byte conversion inputs")
		exit sub
	end if
	'' Preserve the chosen keyword independently of a generated operand range.
	fbSemanticModelExportCoordinates("expression", identity, "operator", source_start, source_start)
	fbSemanticModelMacroOrigin("expression", identity, source_start.macro_identity, "operator")
	dim as string prefix = "K" + TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(identity) + TABCHAR
	fbSemanticModelAppendDetail(prefix + "native-byte-kind" + TABCHAR + kind)
	fbSemanticModelAppendDetail(prefix + "native-byte-width" + TABCHAR + fbSemanticModelNumber(byte_width))
	fbSemanticModelAppendDetail(prefix + "native-byte-token" + TABCHAR + fbSemanticModelNumber(token_id))
	fbSemanticModelAppendDetail(prefix + "native-byte-operand" + TABCHAR + fbSemanticModelNumber(operand_id))
	'' CVI may wrap fb_CVL/fb_CVLONGINT in a native INTEGER conversion.
	'' Preserve the selected procedure before that wrapper is lowered away.
	dim as ASTNODE ptr selected_call = result
	if( selected_call->class = AST_NODECLASS_CONV ) then selected_call = selected_call->l
	dim as longint callee_id
	if( selected_call <> NULL ) then
		if( selected_call->class = AST_NODECLASS_CALL ) then callee_id = fbSemanticModelSymbolId(selected_call->sym)
	end if
	fbSemanticModelAppendDetail(prefix + "native-byte-callee" + TABCHAR + fbSemanticModelNumber(callee_id))
	fbSemanticModelAppendDetail("H" + TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(identity) + _
		TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(operand_id) + _
		TABCHAR + "native-byte-input" + TABCHAR + fbSemanticModelNumber(token_id))
	semantic_native_byte_count += 1
end sub

#include once "tooling/semantic-subscript-replacements.bi"
#include once "tooling/semantic-container-data-pointer.bi"
#include once "tooling/semantic-compare-contracts-impl.bi"
#include once "tooling/semantic-collection-empty-impl.bi"
#include once "tooling/semantic-constructor-string-impl.bi"
#include once "tooling/semantic-index-conversion-impl.bi"

dim shared as longint semantic_pointer_address_input_count

sub fbSemanticModelResetExpressions( )
	semantic_pointer_address_input_count = 0
	semantic_group_input_count = 0
	semantic_constant_atom_count = 0
	semantic_number_literal_count = 0
	hResetSubscriptReceivers( )
	hResetContainerDataPointer( )
	hResetCompareContracts( )
	hResetCollectionEmpty( )
	hResetConstructorString( )
	hResetIndexConversion( )
	semantic_native_byte_count = 0
	semantic_string_index_count = 0
	expression_transfer_work_left = SEMANTIC_EXPRESSION_TRANSFER_WORK

	deallocate(literal_links)
	literal_links = NULL
	literal_link_count = 0: literal_link_capacity = 0: literal_scope_depth = 0
	erase logical_storage_snapshots
	logical_storage_count = 0: logical_storage_capacity = 0: logical_storage_bytes = 0
	deallocate(string_initializer_copies)
	string_initializer_copies = NULL
	string_initializer_copy_capacity = 0
	deallocate(expression_links)
	expression_links = NULL
	highest_linked_expression = 0
	expression_link_count = 0
	expression_link_capacity = 0
	deallocate(expression_operands)
	expression_operands = NULL
	fbSemanticResetLocationStore(operator_text)
	expression_operand_count = 0
	expression_operand_capacity = 0
	deallocate(size_query_ids)
	size_query_ids = NULL
	size_query_count = 0
	size_query_capacity = 0
	size_query_work_left = SEMANTIC_SIZE_QUERY_WORK_LIMIT
	pointer_observation_work_left = SEMANTIC_SIZE_QUERY_WORK_LIMIT
	select_operands.generation = 0
	select_operand_generation = 0
end sub

private function hSizeQueryIdentity(byval identity as longint) as integer
	dim as integer first = 0
	dim as integer last = size_query_count - 1
	while( first <= last )
		dim as integer middle = first + (last - first) \ 2
		if( size_query_ids[middle] = identity ) then return TRUE
		if( size_query_ids[middle] < identity ) then
			first = middle + 1
		else
			last = middle - 1
		end if
	wend
	return FALSE
end function

private sub hRememberSizeQuery(byval identity as longint)
	'' Expression identities are published monotonically. Reject a broken
	'' ordering rather than make binary lookup silently miss an observation.
	if( size_query_count > 0 ) then
		if( size_query_ids[size_query_count - 1] = identity ) then exit sub
		if( size_query_ids[size_query_count - 1] > identity ) then
			fbSemanticModelFailAt("semantic-expressions.bas:169")
			exit sub
		end if
	end if
	if( size_query_count >= SEMANTIC_EXPRESSION_MAX_OPERANDS ) then
		fbSemanticModelFailAt("semantic-expressions.bas:174")
		exit sub
	end if
	if( size_query_count = size_query_capacity ) then
		dim as integer capacity = fbSemanticModelNextCapacity( size_query_capacity, SEMANTIC_EXPRESSION_MAX_OPERANDS )
		dim as longint ptr storage = reallocate(size_query_ids, cuint(capacity) * sizeof(longint))
		if( storage = NULL ) then
			fbSemanticModelFailAt("semantic-expressions.bas:182")
			exit sub
		end if
		size_query_ids = storage
		size_query_capacity = capacity
	end if
	size_query_ids[size_query_count] = identity
	size_query_count += 1
end sub

sub fbSemanticModelExportSizeQuerySources(byval node as ASTNODE ptr, byval identity as longint)
if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( node = NULL ) then exit sub
	if( size_query_count = 0 ) then exit sub
	dim as longint link = node->semantic_expressions
	while( link <> 0 )
		size_query_work_left -= 1
		if( (link < 1) orelse (link > expression_link_count) orelse (size_query_work_left < 0) ) then
			fbSemanticModelFailAt("semantic-expressions.bas:198")
			exit sub
		end if
		dim as longint source_id = expression_links[link - 1].expression
		if( (source_id < identity) and hSizeQueryIdentity(source_id) ) then
			'' This is contributing parser provenance, not equality of values.
			'' Folding can reuse an operand allocation for a different result.
			fbSemanticModelAppendDetail("H" + TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(identity) + _
				TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(source_id) + _
				TABCHAR + "size-query-source" + TABCHAR + "0")
		end if
		link = expression_links[link - 1].previous
	wend
end sub

'' Keep one predecessor instead of repeatedly exporting every contribution.
'' This is parser provenance. Reusing an operand during folding can change
'' the value and type, so the relationship is never an equivalence claim.
sub fbSemanticModelExportExpressionSource(byval node as ASTNODE ptr, byval identity as longint)
if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( node = NULL ) then exit sub
	dim as longint link = node->semantic_expressions
	if( link = 0 ) then exit sub
	if( (link < 1) orelse (link > expression_link_count) ) then
		fbSemanticModelFailAt("semantic-expressions.bas:221")
		exit sub
	end if
	dim as longint source_id = expression_links[link - 1].expression
	if( source_id >= identity ) then exit sub
	fbSemanticModelAppendDetail("H" + TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(identity) + _
		TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(source_id) + _
		TABCHAR + "parsed-expression-source" + TABCHAR + "0")
end sub

'' Return the exact link so a merge can annotate it without searching again.
'' The link index stays valid even when growing the array moves its storage.
private function hAttachExpression _
	( byref node as ASTNODE, byval identity as longint, byval merging as integer ) as longint
	dim as longint prior_expression = node.semantic_expression
	node.semantic_expression = identity
	dim as longint link = node.semantic_expressions
	if( (link < 0) orelse (link > expression_link_count) ) then
		fbSemanticModelFailAt("invalid expression association head")
		return 0
	end if
	if( identity <= highest_linked_expression ) then
		while( link <> 0 )
			if( merging ) then
				expression_transfer_work_left -= 1
				if( expression_transfer_work_left < 0 ) then
					fbSemanticModelFailAt("expression association merge exceeds its bounds")
					return 0
				end if
			end if
			with expression_links[link - 1]
				if( .expression = identity ) then return link
				if( (.previous < 0) or (.previous >= link) ) then
					fbSemanticModelFailAt("invalid expression association predecessor")
					return 0
				end if
				link = .previous
			end with
		wend
	end if
	'' A BYREF call's value is represented by a dereference around the
	'' selected CALL. Record that source relationship while both nodes still
	'' exist; later unused-result optimization may discard the dereference.
	if( (prior_expression = 0) andalso (node.class = AST_NODECLASS_DEREF) ) then
		dim as ASTNODE ptr call_node = node.l
		if( call_node <> NULL ) then
			if( (call_node->class = AST_NODECLASS_CALL) andalso (call_node->sym <> NULL) ) then
				if( symbIsReturnByRef(call_node->sym) andalso (call_node->semantic_binding > 0) ) then
					fbSemanticModelAppendDetail("H" + TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(identity) + _
						TABCHAR + "binding" + TABCHAR + fbSemanticModelNumber(call_node->semantic_binding) + TABCHAR + "byref-result-binding" + TABCHAR + "0")
				end if
			end if
		end if
	end if
	if( expression_link_count >= SEMANTIC_EXPRESSION_MAX_LINKS ) then
		fbSemanticModelFailAt("expression association limit exceeded")
		return 0
	end if
	if( expression_link_count = expression_link_capacity ) then
		dim as integer capacity = fbSemanticModelNextCapacity( expression_link_capacity, SEMANTIC_EXPRESSION_MAX_LINKS )
		dim as SEMANTIC_EXPRESSION_LINK ptr storage = reallocate(expression_links, cuint(capacity) * sizeof(SEMANTIC_EXPRESSION_LINK))
		if( storage = NULL ) then
			fbSemanticModelFailAt("expression association allocation failed")
			return 0
		end if
		expression_links = storage
		expression_link_capacity = capacity
	end if
	expression_links[expression_link_count].expression = identity
	expression_links[expression_link_count].previous = node.semantic_expressions
	expression_links[expression_link_count].array_symbol = 0
	expression_links[expression_link_count].array_receiver = 0
	expression_link_count += 1
	node.semantic_expressions = expression_link_count
	if( identity > highest_linked_expression ) then highest_linked_expression = identity
	return expression_link_count
end function

sub fbSemanticModelAttachExpression(byval node as ASTNODE ptr, byval identity as longint)
	if( node = NULL ) then exit sub
	if( identity = 0 ) then exit sub
	if( fbSemanticModelFullEnabled( ) ) then
		hAttachExpression(*node, identity, FALSE)
	else
		node->semantic_expression = identity
	end if
end sub

'' The optimizer calls this before deleting an equivalent scalar wrapper.
'' Association identities and predecessor links do not own AST nodes. Sharing
'' an empty destination's chain allocates nothing; otherwise merge identities
'' and their storage annotations without losing either node's provenance.
sub fbSemanticModelTransferExpressionLinks(byval source_node as ASTNODE ptr, byval result_node as ASTNODE ptr)
	if( source_node = NULL ) then exit sub
	if( result_node = NULL ) then exit sub
	if( source_node = result_node ) then exit sub
	if( fbSemanticModelFullEnabled( ) ) then
		if( result_node->semantic_expressions = 0 ) then
			result_node->semantic_expressions = source_node->semantic_expressions
		else
			dim as longint link = source_node->semantic_expressions
			while( link <> 0 )
				expression_transfer_work_left -= 1
				if( (link < 1) orelse (link > expression_link_count) orelse (expression_transfer_work_left < 0) ) then
					fbSemanticModelFailAt("expression association transfer exceeds its bounds")
					exit sub
				end if
				dim as SEMANTIC_EXPRESSION_LINK observation = expression_links[link - 1]
				if( observation.previous >= link ) then
					fbSemanticModelFailAt("expression association transfer has a cyclic predecessor")
					exit sub
				end if
				dim as longint target_link = hAttachExpression(*result_node, observation.expression, TRUE)
				if( target_link = 0 ) then exit sub
				if( observation.array_symbol <> 0 ) then
					with expression_links[target_link - 1]
						if( (.array_symbol <> 0) and ((.array_symbol <> observation.array_symbol) or _
						    (.array_receiver <> observation.array_receiver)) ) then
							fbSemanticModelFailAt("expression association merge changes array storage")
							exit sub
						end if
						.array_symbol = observation.array_symbol
						.array_receiver = observation.array_receiver
					end with
				end if
				link = observation.previous
			wend
		end if
	end if
	if( source_node->semantic_expression > 0 ) then result_node->semantic_expression = source_node->semantic_expression
end sub

sub fbSemanticModelExportExpressionLinks(byval node as ASTNODE ptr, byval identity as longint)
	if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( node = NULL ) then exit sub
	dim as longint link = node->semantic_expressions
	while( link <> 0 )
		if( (link < 1) orelse (link > expression_link_count) orelse (expression_links[link - 1].previous >= link) ) then
			fbSemanticModelFailAt("invalid expression association during export")
			exit sub
		end if
		fbSemanticModelAppendDetail("H" + TABCHAR + "node" + TABCHAR + fbSemanticModelNumber(identity) + _
			TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(expression_links[link - 1].expression) + _
			TABCHAR + "source-expression" + TABCHAR + "0")
		link = expression_links[link - 1].previous
	wend
end sub

private function hPrimitiveNumeric(byval dtype as integer, byval subtype as FBSYMBOL ptr = NULL) as integer
	if( typeGetPtrCnt(dtype) or (subtype <> NULL) ) then return FALSE
	select case typeGetDtOnly(dtype)
	case FB_DATATYPE_BOOLEAN, FB_DATATYPE_BYTE, FB_DATATYPE_UBYTE, FB_DATATYPE_SHORT, FB_DATATYPE_USHORT, _
		FB_DATATYPE_INTEGER, FB_DATATYPE_UINT, FB_DATATYPE_LONG, FB_DATATYPE_ULONG, _
		FB_DATATYPE_LONGINT, FB_DATATYPE_ULONGINT, _
		FB_DATATYPE_INTEGER128, FB_DATATYPE_UINTEGER128, _
		FB_DATATYPE_SINGLE, FB_DATATYPE_DOUBLE
		return TRUE
	end select
	return FALSE
end function

private function hSelectedNumericSource(byval dtype as integer, byval subtype as FBSYMBOL ptr) as integer
	'' An enum is a source domain, not a selected arithmetic representation.
	'' Permit its original typed input here; the selected-operand observer still
	'' requires primitive converted types after the builder chooses coercions.
	if( (typeGetPtrCnt(dtype) = 0) andalso (typeGetDtOnly(dtype) = FB_DATATYPE_ENUM) ) then
		if( subtype <> NULL ) then return (subtype->class = FB_SYMBCLASS_ENUM)
		return FALSE
	end if
	return hPrimitiveNumeric(dtype, subtype)
end function

function fbSemanticModelCaptureOperands _
	( byval left_expr as ASTNODE ptr, byval right_expr as ASTNODE ptr, byref kind as const string, _
	  byval op as integer, byref source as LEX_LOCATION ) as longint
	if( fbSemanticModelEnabled( ) = FALSE ) then return 0
	dim as longint left_id = 0, right_id = 0
	if( left_expr <> NULL ) then left_id = left_expr->semantic_expression
	if( right_expr <> NULL ) then right_id = right_expr->semantic_expression
	if( fbSemanticModelFullEnabled( ) and (kind = "binary") ) then
		'' The parser owns these typed children before astNewBOP can fold or
		'' promote them. Export missing identities at the operator anchor so
		'' the EX receipt remains complete without claiming their exact spans.
		dim as LEX_LOCATION anchor = source
		anchor.is_physical = FALSE
		if( (left_expr <> NULL) andalso (left_id = 0) ) then
			fbSemanticModelExportSelectedExpression(left_expr, anchor)
			left_id = left_expr->semantic_expression
		end if
		if( (right_expr <> NULL) andalso (right_id = 0) ) then
			fbSemanticModelExportSelectedExpression(right_expr, anchor)
			right_id = right_expr->semantic_expression
		end if
	end if
	fbSemanticModelStatementOperandCapture((left_id > 0) andalso _
		((right_expr = NULL) orelse (right_id > 0)))
	'' Bindings-only exports never assign expression IDs. Missing observations
	'' remain zero instead of being guessed from a node address or source range.
	if( (left_id = 0) andalso (right_id = 0) ) then return 0
	dim as string code = fbSemanticModelOperatorCode(op)
	select case kind
	case "group": code = "parentheses"
	case "cast": code = "cast"
	end select
	if( (len(kind) >= SEMANTIC_KIND_CAPACITY) orelse (len(code) >= SEMANTIC_OPCODE_CAPACITY) orelse (len(code) = 0) ) then
		fbSemanticModelFailAt("semantic-expressions.bas:307")
		return 0
	end if
	if( expression_operand_count >= SEMANTIC_EXPRESSION_MAX_OPERANDS ) then
		fbSemanticModelFailAt("semantic-expressions.bas:311")
		return 0
	end if
	if( expression_operand_count = expression_operand_capacity ) then
		dim as integer capacity = fbSemanticModelNextCapacity( expression_operand_capacity, SEMANTIC_EXPRESSION_MAX_OPERANDS )
		dim as SEMANTIC_EXPRESSION_OPERANDS ptr storage = reallocate(expression_operands, cuint(capacity) * sizeof(SEMANTIC_EXPRESSION_OPERANDS))
		if( storage = NULL ) then
			fbSemanticModelFailAt("semantic-expressions.bas:319")
			return 0
		end if
		expression_operands = storage
		expression_operand_capacity = capacity
	end if
	with expression_operands[expression_operand_count]
		.left = left_id
		.right = right_id
		.result = 0
		'' Parentheses reuse the exact AST allocation, but replace its current
		'' parser receipt. Retain that allocation's earlier operation separately;
		'' arbitrary provenance links cannot establish value equivalence.
		.group_input_operands = 0
		.group_context = 0
		if( kind = "group" ) then
			if( (op and not FB_SEM_GROUP_MASK) <> 0 ) then
				fbSemanticModelFailAt("invalid parser grouping context")
				return 0
			end if
			.group_context = op
			if( fbSemanticModelFullEnabled() ) then semantic_group_input_count += 1
		end if
		if( (kind = "group") andalso (left_expr <> NULL) ) then
			.group_input_operands = left_expr->semantic_operands
		end if
		.kind = kind
		.code = fbSemanticKeepText(operator_text, code)
		if( .code = NULL ) then return 0
		if( fbSemanticSaveLocation(operator_text, .source, source) = FALSE ) then return 0
		.source.is_physical = fbSemanticModelLocationIsPhysical(source)
		.numeric_inputs = FALSE
		.selected_left_dtype = 0
		.selected_right_dtype = 0
		.selected_numeric = FALSE
		.selected_left_expression = 0
		.selected_right_expression = 0
		.compound_selection = SEMANTIC_COMPOUND_NONE
		.compound_target = 0
		.logical_storage = 0
		.comparison_storage = 0
		.string_storage = 0
		if( fbSemanticModelFullEnabled( ) andalso (kind = "binary") andalso _
		    ((op = AST_OP_ANDALSO) orelse (op = AST_OP_ORELSE)) ) then
			.logical_storage = fbSemanticModelCaptureLogicalStorage(left_expr, right_expr)
		end if
		if( fbSemanticModelFullEnabled( ) and (kind = "binary") ) then
			select case op
			case AST_OP_EQ, AST_OP_NE, AST_OP_LT, AST_OP_LE, AST_OP_GT, AST_OP_GE
				.comparison_storage = fbSemanticModelCaptureLogicalStorage(left_expr, right_expr)
			end select
		end if
		if( fbSemanticModelFullEnabled( ) and (kind = "binary") and _
		    ((code = "add") or (code = "concatenate")) ) then
			if( (left_expr <> NULL) andalso (right_expr <> NULL) ) then
				dim as integer left_type = typeGetDtAndPtrOnly(astGetFullType(left_expr))
				dim as integer right_type = typeGetDtAndPtrOnly(astGetFullType(right_expr))
				if( ((left_type = FB_DATATYPE_STRING) orelse (left_type = FB_DATATYPE_FIXSTR) orelse _
				     (left_type = FB_DATATYPE_CHAR) orelse (left_type = FB_DATATYPE_WCHAR)) andalso _
				    ((right_type = FB_DATATYPE_STRING) orelse (right_type = FB_DATATYPE_FIXSTR) orelse _
				     (right_type = FB_DATATYPE_CHAR) orelse (right_type = FB_DATATYPE_WCHAR)) ) then
					.string_storage = fbSemanticModelCaptureLogicalStorage(left_expr, right_expr)
				end if
			end if
		end if
		if( (left_expr <> NULL) andalso (right_expr <> NULL) andalso (.left > 0) andalso (.right > 0) ) then
			.numeric_inputs = hSelectedNumericSource(astGetFullType(left_expr), astGetSubType(left_expr)) and _
				hSelectedNumericSource(astGetFullType(right_expr), astGetSubType(right_expr))
		end if
	end with
	expression_operand_count += 1
	return expression_operand_count
end function

'' Compound assignment inputs survive until the AST builder has selected the
'' operation. The result must be observed before assignment narrows its type.
'' These E ranges are logical operator anchors; EX retains the actual op= token.
function fbSemanticModelCaptureCompoundOperands _
	( byval left_expr as ASTNODE ptr, byval right_expr as ASTNODE ptr, byval op as integer, _
	  byref source as LEX_LOCATION ) as longint
if( fbSemanticModelFullEnabled( ) = FALSE ) then return 0
	if( left_expr = NULL ) then return 0
	if( right_expr = NULL ) then return 0
	if( lex.ctx->semantic_probe ) then return 0
	if( left_expr->semantic_expression = 0 ) then
		dim as LEX_LOCATION anchor = source
		anchor.is_physical = FALSE
		fbSemanticModelExportExpression(left_expr, anchor, anchor, 0, 0)
	end if
	return fbSemanticModelCaptureOperands(left_expr, right_expr, "binary", op, source)
end function

sub fbSemanticModelSelectedNumericOperands _
	( byval operands as longint, byval left_expr as ASTNODE ptr, byval right_expr as ASTNODE ptr, _
	  byval left_dtype as integer, byval right_dtype as integer )
	if( (fbSemanticModelFullEnabled( ) = FALSE) orelse (operands = 0) ) then exit sub
	if( (operands < 1) orelse (operands > expression_operand_count) ) then
		fbSemanticModelFailAt("semantic-expressions.bas:369")
		exit sub
	end if
	if( (left_expr = NULL) orelse (right_expr = NULL) ) then exit sub
	if( (expression_operands[operands - 1].numeric_inputs = FALSE) orelse _
		(hPrimitiveNumeric(left_dtype) = FALSE) or (hPrimitiveNumeric(right_dtype) = FALSE) ) then exit sub
	'' Reuse typed E/C observations for selected constants too. This preserves
	'' conversions such as a floating shift count before its later normalization.
	'' Logical operator anchors do not claim editable operand source extents.
	dim as LEX_LOCATION anchor
	fbSemanticRestoreLocation(anchor, expression_operands[operands - 1].source)
	anchor.is_physical = FALSE
	fbSemanticModelExportSelectedExpression(left_expr, anchor)
	dim as longint left_identity = left_expr->semantic_expression
	fbSemanticModelExportSelectedExpression(right_expr, anchor)
	dim as longint right_identity = right_expr->semantic_expression
	if( (left_identity = 0) orelse (right_identity = 0) ) then exit sub
	with expression_operands[operands - 1]
		.selected_left_dtype = left_dtype
		.selected_right_dtype = right_dtype
		.selected_left_expression = left_identity
		.selected_right_expression = right_identity
		.selected_numeric = TRUE
	end with
end sub

function fbSemanticModelCaptureSelectOperands(byref source as LEX_LOCATION) as longint
	if( fbSemanticModelFullEnabled( ) = FALSE ) then return 0
	if( lex.ctx->semantic_probe ) then return 0
	if( (select_operands.generation <> 0) orelse (select_operand_generation >= SEMANTIC_EXPRESSION_MAX_OPERANDS) ) then
		fbSemanticModelFailAt("invalid select operand snapshot lifetime")
		return 0
	end if
	select_operand_generation += 1
	with select_operands
		.generation = select_operand_generation
		.source = source
		.source.is_physical = FALSE
		.kind = "unclassified"
		.left_dtype = 0
		.right_dtype = 0
		.left_expression = 0
		.right_expression = 0
	end with
	return select_operand_generation
end function

sub fbSemanticModelSelectedCaseOperands _
	( byval generation as longint, byval left_expr as ASTNODE ptr, byval right_expr as ASTNODE ptr, _
	  byval left_dtype as integer, byval right_dtype as integer, byref kind as const string )
	if( generation = 0 ) then exit sub
	if( (generation <> select_operands.generation) orelse (left_expr = NULL) orelse (right_expr = NULL) ) then
		fbSemanticModelFailAt("invalid selected case operands")
		exit sub
	end if
	'' String comparisons subsequently become an integer strcmp result compared
	'' with zero. Preserve the selected text inputs, not that generated wrapper.
	if( select_operands.kind <> "unclassified" ) then exit sub
	if( (kind <> "scalar") and (kind <> "narrow") and (kind <> "wide") and (kind <> "unicode") ) then
		fbSemanticModelFailAt("invalid selected case operand kind")
		exit sub
	end if
	dim as LEX_LOCATION anchor = select_operands.source
	fbSemanticModelExportSelectedExpression(left_expr, anchor)
	dim as longint left_identity = left_expr->semantic_expression
	fbSemanticModelExportSelectedExpression(right_expr, anchor)
	dim as longint right_identity = right_expr->semantic_expression
	if( (left_identity <= 0) orelse (right_identity <= 0) ) then
		fbSemanticModelFailAt("unavailable selected case operand identity")
		exit sub
	end if
	with select_operands
		.kind = kind
		.left_dtype = left_dtype
		.right_dtype = right_dtype
		.left_expression = left_identity
		.right_expression = right_identity
	end with
end sub

function fbSemanticModelSelectOperandSnapshot(byval generation as longint) as string
	if( (generation <= 0) or (generation <> select_operands.generation) ) then
		fbSemanticModelFailAt("invalid select operand snapshot generation")
		return ""
	end if
	'' An overloaded or recursively coerced UDT comparison does not reach the
	'' built-in selection hook. Its explicit unclassified receipt is complete,
	'' but does not claim the types or meaning of a built-in comparison.
	dim as string value = select_operands.kind + TABCHAR + fbSemanticModelTypeNumber(culng(select_operands.left_dtype)) + _
		TABCHAR + fbSemanticModelTypeNumber(culng(select_operands.right_dtype)) + TABCHAR + _
		fbSemanticModelNumber(select_operands.left_expression) + TABCHAR + fbSemanticModelNumber(select_operands.right_expression)
	select_operands.generation = 0
	return value
end function

sub fbSemanticModelCompoundResult(byval result as ASTNODE ptr, byval operands as longint)
if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( result = NULL ) then exit sub
	if( operands = 0 ) then exit sub
	if( (operands < 1) orelse (operands > expression_operand_count) ) then
		fbSemanticModelFailAt("semantic-expressions.bas:397")
		exit sub
	end if
	dim as LEX_LOCATION anchor
	fbSemanticRestoreLocation(anchor, expression_operands[operands - 1].source)
	anchor.is_physical = FALSE
	'' A compound update can lower through an overloaded arithmetic call and
	'' then a different LET overload. Preserve the arithmetic selection here,
	'' before the final store hides it behind an assignment or statement link.
	dim as string kind
	with expression_operands[operands - 1]
		.compound_target = fbSemanticModelSelectedOperationTarget(result, kind)
		.compound_selection = iif(kind = "overloaded", SEMANTIC_COMPOUND_OVERLOAD, SEMANTIC_COMPOUND_BUILTIN)
	end with
	fbSemanticModelAttachOperands(result, operands)
	fbSemanticModelExportExpression(result, anchor, anchor, 0, 0)
end sub

function fbSemanticModelCompoundTarget(byval operands as longint, byref kind as string) as longint
	kind = ""
	if( (operands < 1) orelse (operands > expression_operand_count) ) then
		fbSemanticModelFailAt("invalid compound operation selection identity")
		return 0
	end if
	with expression_operands[operands - 1]
		select case .compound_selection
		case SEMANTIC_COMPOUND_BUILTIN
			kind = "builtin"
		case SEMANTIC_COMPOUND_OVERLOAD
			kind = "overloaded"
		case else
			fbSemanticModelFailAt("compound operation selection is missing")
			return 0
		end select
		return .compound_target
	end with
end function

sub fbSemanticModelAttachOperands(byval node as ASTNODE ptr, byval identity as longint)
	if( node = NULL ) then exit sub
	if( identity = 0 ) then
		node->semantic_operands = 0
		exit sub
	end if
	if( (identity < 1) orelse (identity > expression_operand_count) ) then
		fbSemanticModelFailAt("semantic-expressions.bas:413")
		exit sub
	end if
	node->semantic_operands = identity
end sub

private sub hExportLogicalStorage _
	( byval expression as longint, byref storage_kind as const string, byval snapshot as integer )
	if( (expression <= 0) orelse (snapshot <= 0) orelse (snapshot > logical_storage_count) ) then
		fbSemanticModelFailAt("original logical storage has an invalid observation ticket")
		exit sub
	end if
	with logical_storage_snapshots(snapshot - 1)
		dim as string prefix = "K" + TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(expression) + TABCHAR
		fbSemanticModelAppendDetail(prefix + storage_kind + "-storage" + TABCHAR + fbSemanticModelEscape( _
			fbSemanticModelNumber(.left_root) + TABCHAR + fbSemanticModelNumber(.right_root) + TABCHAR + fbSemanticModelNumber(.node_count)))
		dim as integer first = 1
		dim as integer count = 0
		while( first <= len(.records) )
			dim as integer ending = instr(first, .records, LFCHAR)
			dim as integer separator = instr(first, .records, TABCHAR)
			if( (ending = 0) orelse (separator = 0) orelse (separator >= ending) ) then
				fbSemanticModelFailAt("original logical storage has an invalid node record")
				exit sub
			end if
			fbSemanticModelAppendDetail(prefix + storage_kind + "-tree:" + mid(.records, first, separator - first) + TABCHAR + _
				fbSemanticModelEscape(mid(.records, separator + 1, ending - separator - 1)))
			first = ending + 1: count += 1
		wend
		if( count <> .node_count ) then fbSemanticModelFailAt("original logical storage has an incomplete forest")
	end with
end sub

sub fbSemanticModelExportOperands(byval node as ASTNODE ptr, byval identity as longint)
	if( (node = NULL) orelse (node->semantic_operands = 0) ) then exit sub
	dim as longint index = node->semantic_operands - 1
	if( (index < 0) orelse (index >= expression_operand_count) ) then
		fbSemanticModelFailAt("semantic-expressions.bas:423")
		exit sub
	end if
	with expression_operands[index]
		'' Clones and precedence unwinding share this actual source operation.
		'' Bind it once to its first observed typed result; later allocations
		'' retain their existing source-expression links without inventing ops.
		if( .result <> 0 ) then exit sub
		.result = identity
		fbSemanticModelStatementOperandExport( )
		if( .kind = "group" andalso fbSemanticModelFullEnabled() ) then
			fbSemanticModelAppendDetail("K" + TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(identity) + _
				TABCHAR + "group-parse-context" + TABCHAR + fbSemanticModelNumber(.group_context))
		end if
		if( .selected_numeric ) then
			fbSemanticModelAppendDetail("K" + TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(identity) + _
				TABCHAR + "numeric-selected-left-dtype" + TABCHAR + fbSemanticModelTypeNumber(culng(.selected_left_dtype)))
			fbSemanticModelAppendDetail("K" + TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(identity) + _
				TABCHAR + "numeric-selected-right-dtype" + TABCHAR + fbSemanticModelTypeNumber(culng(.selected_right_dtype)))
			fbSemanticModelAppendDetail("K" + TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(identity) + _
				TABCHAR + "numeric-selected-left-expression" + TABCHAR + fbSemanticModelNumber(.selected_left_expression))
			fbSemanticModelAppendDetail("K" + TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(identity) + _
				TABCHAR + "numeric-selected-right-expression" + TABCHAR + fbSemanticModelNumber(.selected_right_expression))
		end if
		dim as LEX_LOCATION site
		fbSemanticRestoreLocation(site, .source)
		dim as longint source_id = site.source_context
		if( source_id = 0 ) then source_id = fbSemanticModelCurrentSource( )
		fbSemanticModelAppendProvenance("EX" + TABCHAR + fbSemanticModelNumber(identity) + TABCHAR + .kind + _
			TABCHAR + *.code + TABCHAR + fbSemanticModelNumber(.left) + TABCHAR + fbSemanticModelNumber(.right) + _
			TABCHAR + fbSemanticModelNumber(source_id) + TABCHAR + fbSemanticModelNumber(abs(site.is_physical)) + _
			TABCHAR + fbSemanticModelEscape(site.source_file) + TABCHAR + fbSemanticModelNumber(site.start_line) + _
			TABCHAR + fbSemanticModelNumber(site.start_column) + TABCHAR + fbSemanticModelNumber(site.end_line) + _
			TABCHAR + fbSemanticModelNumber(site.end_column))
		fbSemanticModelExportCoordinates("expression", identity, "operator", site, site)
		fbSemanticModelMacroOrigin("expression", identity, site.macro_identity, "operator")
		if( .logical_storage ) then hExportLogicalStorage(identity, "logical", .logical_storage)
		if( .comparison_storage ) then hExportLogicalStorage(identity, "comparison", .comparison_storage)
		if( .string_storage ) then hExportLogicalStorage(identity, "string", .string_storage)
	end with
end sub

'' Resolve only the storage symbol actually selected by source assignment
'' grammar. Transparent wrappers and implicit parameter dereferences retain
'' their variable; an explicit pointer dereference has no named destination.
function fbSemanticModelAssignmentSymbol(byval target as ASTNODE ptr) as FBSYMBOL ptr
	if( fbSemanticModelFullEnabled( ) = FALSE ) then return NULL
	dim as integer depth = 0
	while( target <> NULL )
		select case target->class
		case AST_NODECLASS_CONV, AST_NODECLASS_ADDROF, AST_NODECLASS_NIDXARRAY
			target = target->l
		case AST_NODECLASS_DEREF
			'' Dynamic strings and BYREF parameters have an implicit DEREF.
			'' Requiring the declared and lvalue types to agree distinguishes it
			'' from an explicit assignment through a user pointer.
			if( target->l = NULL ) then return NULL
			if( target->l->class <> AST_NODECLASS_VAR ) then return NULL
			if( target->l->sym = NULL ) then return NULL
			if( target->l->sym->typ <> target->dtype ) then return NULL
			if( symbIsParamVar(target->l->sym) = FALSE ) then return NULL
			target = target->l
		case AST_NODECLASS_VAR, AST_NODECLASS_IDX, AST_NODECLASS_FIELD
			return target->sym
		case else
			return NULL
		end select
		depth += 1
		if( depth > 64 ) then return NULL
	wend
	return NULL
end function

'' An assignment builder can consume both operands, including string and UDT
'' places. Retain their immutable typed observations while the parser still owns
'' the ASTs. Synthetic lvalue observations use a logical operator anchor; their
'' lack of physical coordinates is explicit and never recovered from spelling.
'' Original value/place trees are metadata, not executable N roots. Publishing
'' them as ordinary AST roots would make data-flow consumers observe reads
'' which optimization removed. A depth limit leaves an explicit opaque node;
'' the node budget fails the transaction rather than silently losing inputs.
const SEMANTIC_ASSIGNMENT_TREE_DEPTH = 64
const SEMANTIC_ASSIGNMENT_TREE_NODES = 65536

'' Only parentheses preserve this allocation and operation without conversion.
'' Receipts are allocated before enclosing groups, so strictly older links
'' bound the walk and cannot cycle. Other rewrites keep an opaque CALL leaf.
private function hAssignmentValueOperands(byval node as ASTNODE ptr) as longint
	dim as longint identity = node->semantic_operands
	for depth as integer = 0 to SEMANTIC_ASSIGNMENT_TREE_DEPTH
		if( (identity < 1) orelse (identity > expression_operand_count) ) then return 0
		with expression_operands[identity - 1]
			if( .kind <> "group" ) then return identity
			if( (.group_input_operands < 1) or (.group_input_operands >= identity) ) then return 0
			identity = .group_input_operands
		end with
	next
	return 0
end function

private function hAssignmentTree _
	( byval node as ASTNODE ptr, byref count as integer, byref records as string, byval depth as integer = 0 ) as integer
	if( node = NULL ) then return 0
	if( count >= SEMANTIC_ASSIGNMENT_TREE_NODES ) then
		fbSemanticModelFailAt("assignment storage tree exceeds its node bound")
		return 0
	end if
	count += 1
	dim as integer identity = count
	dim as integer complete = (depth < SEMANTIC_ASSIGNMENT_TREE_DEPTH)
	dim as longint left_id = 0, right_id = 0, options = 0, offset = 0, scale = 0
	dim as integer conversion = 0, narrowing = 0, const_conversion = 0
	dim as ASTNODE ptr left_child = node->l
	dim as ASTNODE ptr right_child = node->r
	dim as ASTNODE ptr implicit_index = NULL
	dim as string code
	dim as string value_kind = "none"
	dim as string value_text
	select case node->class
	case AST_NODECLASS_CONST
		fbSemanticModelFormatValue(node->dtype, @node->val.value, value_kind, value_text)
		if( len(value_kind) = 0 ) then complete = FALSE: value_kind = "none"
	case AST_NODECLASS_VAR: offset = node->var_.ofs
	case AST_NODECLASS_OFFSET
		offset = node->ofs.ofs
		'' OFFSET keeps its original address operand for executable AST
		'' optimizations. The storage snapshot already has the symbol and
		'' byte offset, so its address atom must not export that child as
		'' a second value computation. Do not change the executable node.
		left_child = NULL: right_child = NULL
	case AST_NODECLASS_IDX
		offset = node->idx.ofs: scale = node->idx.mult
		'' Constant indexes can be absorbed entirely into the byte offset.
		'' The remaining scaled index is exactly zero. Make that implicit
		'' value explicit in metadata without changing the executable AST.
		if( complete and (left_child = NULL) ) then
			implicit_index = astNewCONSTi(0, FB_DATATYPE_INTEGER)
			left_child = implicit_index
		end if
	case AST_NODECLASS_DEREF: offset = node->ptr.ofs
	case AST_NODECLASS_BOP, AST_NODECLASS_UOP
		code = fbSemanticModelOperatorCode(node->op.op): options = node->op.options
		'' Backend-only operations without a conceptual code have no complete
		'' value contract. Keep their typed root as an explicit opaque leaf.
		if( len(code) = 0 ) then complete = FALSE
	case AST_NODECLASS_CONV
		conversion = abs(node->cast.doconv <> FALSE)
		narrowing = abs(node->cast.do_convfd2fs <> FALSE)
		const_conversion = abs(node->cast.convconst <> FALSE)
	case AST_NODECLASS_ADDROF, AST_NODECLASS_FIELD
	case AST_NODECLASS_CALL
		complete = FALSE
		'' Numeric exponentiation can lower directly to a runtime call. Its
		'' parser operand receipt identifies that selected built-in operation;
		'' an arbitrary call, even with the same name, has no such contract.
		dim as longint value_operands = hAssignmentValueOperands(node)
		if( node->call.isrtl and (node->call.args = 2) and (value_operands > 0) ) then
			with expression_operands[value_operands - 1]
				if( (.kind = "binary") and (*.code = "power") and .selected_numeric ) then
					dim as ASTNODE ptr first_arg = node->r
					dim as ASTNODE ptr second_arg
					if( first_arg <> NULL ) then second_arg = first_arg->r
					if( (first_arg <> NULL) andalso (second_arg <> NULL) ) then
						if( (first_arg->class = AST_NODECLASS_ARG) and (second_arg->class = AST_NODECLASS_ARG) and _
						    (second_arg->r = NULL) and (symbGetProcMode(node->sym) = FB_FUNCMODE_CDECL) ) then
							code = "power": complete = (depth < SEMANTIC_ASSIGNMENT_TREE_DEPTH)
							'' CALL's cdecl ARG list is reversed. The snapshot keeps
							'' mathematical base/exponent order, not push order.
							left_child = second_arg->l: right_child = first_arg->l
						end if
					end if
				end if
			end with
		end if
	case else: complete = FALSE
	end select
	if( complete ) then
		left_id = hAssignmentTree(left_child, count, records, depth + 1)
		right_id = hAssignmentTree(right_child, count, records, depth + 1)
	end if
	if( implicit_index <> NULL ) then astDelTree(implicit_index)
	dim as FBSYMBOL ptr observed_symbol = node->sym
	if( (node->class = AST_NODECLASS_CALL) andalso (node->call.semantic_target <> NULL) ) then
		'' Virtual dispatch uses a generated procedure-pointer signature in the
		'' executable CALL. The original E receipt names the source procedure;
		'' its storage snapshot must retain that same selected declaration.
		observed_symbol = node->call.semantic_target
	end if
	dim as string payload = fbSemanticModelNumber(node->class) + TABCHAR + fbSemanticModelTypeNumber(culng(node->dtype)) + _
		TABCHAR + fbSemanticModelNumber(fbSemanticModelSymbolId(node->subtype)) + _
		TABCHAR + fbSemanticModelNumber(fbSemanticModelSymbolId(observed_symbol)) + TABCHAR + code + _
		TABCHAR + fbSemanticModelNumber(options) + TABCHAR + fbSemanticModelNumber(offset) + TABCHAR + fbSemanticModelNumber(scale) + _
		TABCHAR + fbSemanticModelNumber(conversion) + TABCHAR + fbSemanticModelNumber(narrowing) + TABCHAR + fbSemanticModelNumber(const_conversion) + _
		TABCHAR + value_kind + TABCHAR + value_text + TABCHAR + fbSemanticModelNumber(left_id) + TABCHAR + fbSemanticModelNumber(right_id) + _
		TABCHAR + iif(complete, "complete", "opaque")
	records += fbSemanticModelNumber(identity) + TABCHAR + payload + LFCHAR
	return identity
end function

'' Short-circuit builders replace their inputs with branches and an IIF value.
'' Observe original logical, comparison and string storage at the EX boundary.
'' These forests describe input values, not additional executable reads.
function fbSemanticModelCaptureLogicalStorage _
	( byval left_expr as ASTNODE ptr, byval right_expr as ASTNODE ptr ) as integer
	if( fbSemanticModelFullEnabled( ) = FALSE ) then return 0
	if( lex.ctx->semantic_probe ) then return 0
	if( (left_expr = NULL) orelse (right_expr = NULL) ) then return 0
	if( logical_storage_count >= SEMANTIC_EXPRESSION_MAX_OPERANDS ) then
		fbSemanticModelFailAt("original logical storage exceeds its observation bound")
		return 0
	end if
	dim as SEMANTIC_LOGICAL_STORAGE observation
	observation.left_root = hAssignmentTree(left_expr, observation.node_count, observation.records)
	observation.right_root = hAssignmentTree(right_expr, observation.node_count, observation.records)
	dim as integer capacity = logical_storage_capacity
	if( logical_storage_count = capacity ) then
		capacity = fbSemanticModelNextCapacity( capacity, SEMANTIC_EXPRESSION_MAX_OPERANDS, FB_SEM_SMALL_TABLE_INITIAL )
	end if
	dim as longint bytes = len(observation.records) + _
		clngint(capacity - logical_storage_capacity) * sizeof(SEMANTIC_LOGICAL_STORAGE)
	'' The 64 MiB budget includes managed array slots and serialized payloads.
	'' One forest is separately bounded by hAssignmentTree's node/depth limits.
	if( bytes > SEMANTIC_LOGICAL_STORAGE_BYTES - logical_storage_bytes ) then
		fbSemanticModelFailAt("original logical storage exceeds its byte bound")
		return 0
	end if
	if( capacity <> logical_storage_capacity ) then
		redim preserve logical_storage_snapshots(0 to capacity - 1)
		logical_storage_capacity = capacity
	end if
	logical_storage_snapshots(logical_storage_count) = observation
	logical_storage_bytes += bytes
	logical_storage_count += 1
	return logical_storage_count
end function

function fbSemanticModelCaptureAssignmentInputs _
	( byval left_expr as ASTNODE ptr, byval right_expr as ASTNODE ptr, byref source as LEX_LOCATION ) as string
	if( fbSemanticModelFullEnabled( ) = FALSE ) then return ""
	if( lex.ctx->semantic_probe ) then return ""
	if( (left_expr = NULL) orelse (right_expr = NULL) ) then return ""
	dim as LEX_LOCATION anchor = source
	anchor.is_physical = FALSE
	anchor.raw_valid = FALSE
	'' Member lvalues can keep the identity of a parsed base expression after
	'' the AST has grown to the final field. Snapshot the actual destination root
	'' with its own typed identity; the nonphysical anchor leaves source reporting
	'' to the separate assignment-operator and destination origins.
	fbSemanticModelExportExpressionDistinct(left_expr, anchor, anchor, 0, 0)
	if( right_expr->semantic_expression = 0 ) then
		fbSemanticModelExportExpression(right_expr, anchor, anchor, 0, 0)
	end if
	if( (left_expr->semantic_expression <= 0) or (right_expr->semantic_expression <= 0) ) then
		fbSemanticModelFailAt("source assignment operand observation is missing")
		return ""
	end if
	dim as integer count = 0
	dim as string records
	dim as integer left_id = hAssignmentTree(left_expr, count, records)
	dim as integer right_id = hAssignmentTree(right_expr, count, records)
	return fbSemanticModelNumber(left_expr->semantic_expression) + TABCHAR + fbSemanticModelNumber(right_expr->semantic_expression) + _
		TABCHAR + fbSemanticModelNumber(left_id) + TABCHAR + fbSemanticModelNumber(right_id) + TABCHAR + fbSemanticModelNumber(count) + LFCHAR + records
end function

'' Record accepted source assignments before their original operand types are
'' lost to conversion, constant folding, or TYPEINI lowering. The caller keeps
'' an expression identity and target symbol, never an AST pointer that a builder
'' may have freed. Source target identity is independent of the older numeric
'' destination receipt, so string and aggregate consumers do not infer names.
sub fbSemanticModelAssignmentTarget _
	( byval expression_id as longint, byval target as FBSYMBOL ptr, byval dtype as integer, _
	  byval subtype as FBSYMBOL ptr, byref assignment_kind as const string )
	if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( expression_id <= 0 ) then exit sub
	if( (assignment_kind <> "assignment") and (assignment_kind <> "initializer") ) then
		fbSemanticModelFailAt("invalid source assignment kind")
		exit sub
	end if
	if( target <> NULL ) then
		dim as integer source_target = FALSE
		select case target->class
		case FB_SYMBCLASS_VAR
			'' Parser-owned parameter variables are compiler symbols, but their G
			'' record provides the exact source formal. Other generated variables
			'' and temporaries are not source assignment destinations.
			source_target = ((fbSemanticModelSymbolOrigin(target) = "source") or symbIsParamVar(target))
		case FB_SYMBCLASS_CONST, FB_SYMBCLASS_PARAM, FB_SYMBCLASS_FIELD
			source_target = (fbSemanticModelSymbolOrigin(target) = "source")
		end select
		if( source_target ) then
			dim as longint target_id = fbSemanticModelSymbolId(target)
			if( target_id > 0 ) then
				fbSemanticModelAppendDetail("K" + TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(expression_id) + _
					TABCHAR + "source-assignment-symbol" + TABCHAR + fbSemanticModelNumber(target_id))
				fbSemanticModelAppendDetail("K" + TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(expression_id) + _
					TABCHAR + "source-assignment-kind" + TABCHAR + assignment_kind)
			end if
		end if
	end if
	if( typeGetPtrCnt(dtype) <> 0 ) then exit sub
	if( subtype <> NULL ) then exit sub
	select case typeGetDtOnly(dtype)
	case FB_DATATYPE_BOOLEAN, FB_DATATYPE_BYTE, FB_DATATYPE_UBYTE, _
		FB_DATATYPE_SHORT, FB_DATATYPE_USHORT, FB_DATATYPE_INTEGER, FB_DATATYPE_UINT, _
		FB_DATATYPE_LONG, FB_DATATYPE_ULONG, FB_DATATYPE_LONGINT, FB_DATATYPE_ULONGINT, _
		FB_DATATYPE_INTEGER128, FB_DATATYPE_UINTEGER128, _
		FB_DATATYPE_SINGLE, FB_DATATYPE_DOUBLE
	case else
		exit sub
	end select
	'' K expression properties preserve the original NT value role. Consumers
	'' must support expression properties, rather than overwrite the RHS type
	'' with its destination. Y supplies the target-selected storage widths.
	fbSemanticModelAppendDetail("K" + TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(expression_id) + _
		TABCHAR + "assignment-target-dtype" + TABCHAR + fbSemanticModelTypeNumber(culng(dtype)))
	fbSemanticModelAppendDetail("K" + TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(expression_id) + _
		TABCHAR + "assignment-kind" + TABCHAR + assignment_kind)
end sub

'' Array elements can reach TYPEINI through either assignment or constructor
'' lowering. Record the original input at both accepted paths, while the parser
'' still owns the array context. A field's scalar initializer is not an array
'' element merely because its enclosing record belongs to an array.
sub fbSemanticModelArrayInitializer _
	( byval expression_id as longint, byval target as FBSYMBOL ptr, _
	  byval dimension as integer, byref input_kind as const string )
	if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( lex.ctx->semantic_probe or (expression_id <= 0) or (dimension < 0) ) then exit sub
	if( target = NULL ) then
		fbSemanticModelFailAt("array initializer has no target")
		exit sub
	end if
	if( (symbIsVar(target) = FALSE) and (symbIsField(target) = FALSE) ) then
		fbSemanticModelFailAt("array initializer has invalid target class")
		exit sub
	end if
	if( fbSemanticModelSymbolOrigin(target) <> "source" ) then exit sub
	dim as integer rank = symbGetArrayDimensions(target)
	if( (rank < 1) orelse (rank > FB_MAXARRAYDIMS) orelse (dimension <> rank - 1) ) then
		fbSemanticModelFailAt("array initializer has invalid element dimension")
		exit sub
	end if
	if( (input_kind <> "assignment") and (input_kind <> "constructor") ) then
		fbSemanticModelFailAt("array initializer has invalid input kind")
		exit sub
	end if
	dim as longint target_id = fbSemanticModelSymbolId(target)
	if( target_id <= 0 ) then
		fbSemanticModelFailAt("array initializer target identity unavailable")
		exit sub
	end if
	dim as string prefix = "K" + TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(expression_id) + TABCHAR
	fbSemanticModelAppendDetail(prefix + "array-initializer-symbol" + TABCHAR + fbSemanticModelNumber(target_id))
	'' Dimensions use the same one-based convention as array subscript inputs.
	fbSemanticModelAppendDetail(prefix + "array-initializer-dimension" + TABCHAR + fbSemanticModelNumber(dimension + 1))
	fbSemanticModelAppendDetail(prefix + "array-initializer-kind" + TABCHAR + input_kind)
	if( fbSemanticExtraFactsEnabled(FB_SEMEXTRA_INITIALIZERS) ) then
		semantic_array_initializer_input_count += 1
		fbSemanticModelAppendDetail("H" + TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(expression_id) + _
			TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(target_id) + TABCHAR + _
			"array-initializer-target" + TABCHAR + fbSemanticModelNumber(dimension + 1))
	end if
end sub

'' Optional-argument lowering clones or converts its AST before later export.
'' Retain the original parsed expression on the source formal while it is live.
sub fbSemanticModelParameterDefault _
	( byval parameter as FBSYMBOL ptr, byval expression_id as longint )
	if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( (parameter = NULL) orelse (expression_id <= 0) ) then exit sub
	if( parameter->class <> FB_SYMBCLASS_PARAM ) then
		fbSemanticModelFailAt("invalid formal default parameter")
		exit sub
	end if
	dim as longint parameter_id = fbSemanticModelSymbolId(parameter)
	if( parameter_id <= 0 ) then
		fbSemanticModelFailAt("unavailable formal default parameter identity")
		exit sub
	end if
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(parameter_id) + _
		TABCHAR + "formal-default-expression" + TABCHAR + fbSemanticModelNumber(expression_id))
end sub

'' Fixed character capacity belongs to the selected declaration, not its
'' primitive dtype. TYPEINI and static emission can consume the literal and
'' target independently. Keep their accepted association before that happens.
'' The symbol's length is one element's storage, including a Z/W terminator;
'' array dimensions do not multiply this initializer's element capacity.
sub fbSemanticModelStringInitializer _
	( byval expression_id as longint, byval target as FBSYMBOL ptr, byval dtype as integer, byval initializer as ASTNODE ptr )
	if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( target = NULL ) then exit sub
	if( lex.ctx->semantic_probe or (expression_id <= 0) ) then exit sub
	if( typeGetPtrCnt(dtype) <> 0 ) then exit sub
	select case typeGetDtOnly(dtype)
	case FB_DATATYPE_CHAR, FB_DATATYPE_WCHAR, FB_DATATYPE_FIXSTR
	case else: exit sub
	end select
	if( (symbIsVar(target) = FALSE) and (symbIsField(target) = FALSE) ) then exit sub
	if( symbIsRef(target) ) then exit sub
	if( initializer = NULL ) then exit sub
	if( initializer->class <> AST_NODECLASS_TYPEINI_ASSIGN ) then exit sub
	if( expression_id > SEMANTIC_EXPRESSION_MAX_OPERANDS ) then
		fbSemanticModelFailAt("string initializer copy identity limit")
		exit sub
	end if
	if( expression_id >= string_initializer_copy_capacity ) then
		dim as integer capacity = string_initializer_copy_capacity
		'' Slot zero is reserved. The largest permitted identity needs one extra slot.
		do
			capacity = fbSemanticModelNextCapacity( capacity, SEMANTIC_EXPRESSION_MAX_OPERANDS + 1 )
		loop while( capacity <= expression_id )
		dim as ubyte ptr storage = reallocate(string_initializer_copies, cuint(capacity))
		if( storage = NULL ) then
			fbSemanticModelFailAt("string initializer copy allocation")
			exit sub
		end if
		clear storage[string_initializer_copy_capacity], 0, cuint(capacity - string_initializer_copy_capacity)
		string_initializer_copies = storage
		string_initializer_copy_capacity = capacity
	end if
	string_initializer_copies[expression_id] or= COPY_DECLARED
	'' TYPEINI_ASSIGN already carries the parser result in the common semantic
	'' field. This association remains separate from the initializer RHS chains.
	initializer->semantic_expression = expression_id

	dim as longint target_id = fbSemanticModelSymbolId(target)
	if( target_id = 0 ) then exit sub
	dim as string prefix = "K" + TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(expression_id) + TABCHAR
	fbSemanticModelAppendDetail(prefix + "string-initializer-symbol" + TABCHAR + fbSemanticModelNumber(target_id))
	fbSemanticModelAppendDetail(prefix + "string-initializer-dtype" + TABCHAR + fbSemanticModelTypeNumber(culng(dtype)))
	fbSemanticModelAppendDetail(prefix + "string-initializer-bytes" + TABCHAR + fbSemanticModelNumber(target->lgt))
	fbSemanticModelAppendDetail("H" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(target_id) + _
		TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(expression_id) + TABCHAR + "string-initializer" + TABCHAR + "0")
end sub

'' Static emission copies the literal payload. Runtime character input is
'' zero terminated, while String descriptors and fixed String inputs retain
'' their counted length. These are selected lowering facts, not storage-name
'' guesses. Unselected/dead initializers retain an explicit unknown contract.
sub fbSemanticModelStringInitializerCopy(byval initializer as ASTNODE ptr, byval is_static as integer)
	if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( initializer = NULL ) then exit sub
	if( initializer->class <> AST_NODECLASS_TYPEINI_ASSIGN ) then exit sub
	dim as longint identity = initializer->semantic_expression
	if( (identity <= 0) orelse (identity >= string_initializer_copy_capacity) ) then exit sub
	if( (string_initializer_copies[identity] and COPY_DECLARED) = 0 ) then exit sub
	dim as ubyte kind = COPY_UNKNOWN
	if( initializer->l <> NULL ) then
		select case astGetFullType(initializer->l)
		case FB_DATATYPE_CHAR: kind = iif(is_static, COPY_STATIC_BYTES, COPY_RUNTIME_TERMINATED)
		case FB_DATATYPE_STRING, FB_DATATYPE_FIXSTR: if( is_static = FALSE ) then kind = COPY_RUNTIME_COUNTED
		case FB_DATATYPE_WCHAR: kind = iif(is_static, COPY_STATIC_WIDE, COPY_RUNTIME_WIDE)
		end select
	end if
	string_initializer_copies[identity] or= kind
end sub

sub fbSemanticModelExportStringInitializerCopies( )
	if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	for identity as integer = 1 to string_initializer_copy_capacity - 1
		if( (string_initializer_copies[identity] and COPY_DECLARED) = 0 ) then continue for
		dim as string kind = "ambiguous"
		select case string_initializer_copies[identity]
		case COPY_DECLARED: kind = "unselected"
		case COPY_DECLARED or COPY_RUNTIME_TERMINATED: kind = "runtime-terminated"
		case COPY_DECLARED or COPY_RUNTIME_COUNTED: kind = "runtime-counted"
		case COPY_DECLARED or COPY_RUNTIME_WIDE: kind = "runtime-wide"
		case COPY_DECLARED or COPY_STATIC_BYTES: kind = "static-bytes"
		case COPY_DECLARED or COPY_STATIC_WIDE: kind = "static-wide"
		end select
		fbSemanticModelAppendDetail("K" + TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(identity) + _
			TABCHAR + "string-initializer-copy" + TABCHAR + kind)
	next
end sub

'' LEN/SIZEOF can discard an unevaluated operand and replace it with a size
'' constant. Keep the parser's selected input type and expression identity;
'' neither the constant value nor the generated AST can recover that meaning.
sub fbSemanticModelSizeQuery _
	( byval expression_id as longint, byval dtype as integer, _
	  byval subtype as FBSYMBOL ptr, byval operand_id as longint, _
	  byref query_kind as const string, byref input_kind as const string )
	if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( expression_id <= 0 ) then exit sub
	hRememberSizeQuery(expression_id)
	dim as longint subtype_id = fbSemanticModelSymbolId(subtype)
	if( subtype <> NULL ) then fbSemanticModelExportSymbolDetails(subtype)
	dim as string prefix = "K" + TABCHAR + "expression" + TABCHAR + _
		fbSemanticModelNumber(expression_id) + TABCHAR
	fbSemanticModelAppendDetail(prefix + "size-query-kind" + TABCHAR + query_kind)
	fbSemanticModelAppendDetail(prefix + "size-query-dtype" + TABCHAR + fbSemanticModelTypeNumber(culng(dtype)))
	fbSemanticModelAppendDetail(prefix + "size-query-subtype" + TABCHAR + fbSemanticModelNumber(subtype_id))
	fbSemanticModelAppendDetail(prefix + "size-query-operand" + TABCHAR + fbSemanticModelNumber(operand_id))
	fbSemanticModelAppendDetail(prefix + "size-query-input" + TABCHAR + input_kind)
end sub

'' -------------------------------------------------------------------------
'' Accepted address and allocation selections before lowering
'' -------------------------------------------------------------------------

'' These snapshots retain values and identities, never owned AST pointers.
'' TEMP is a compiler storage attribute. A source name or generated spelling
'' does not establish temporary lifetime. Walk only the selected storage base.
function fbSemanticModelAddressIsTemporary(byval node as ASTNODE ptr) as integer
	if( fbSemanticModelFullEnabled( ) = FALSE ) then
		return FALSE
	end if
	if( lex.ctx->semantic_probe ) then
		return FALSE
	end if
	dim as integer depth = 0
	dim as integer follow_address = FALSE
	while( node <> NULL )
		pointer_observation_work_left -= 1
		depth += 1
		if( (pointer_observation_work_left < 0) orelse (depth > 128) ) then
			fbSemanticModelFailAt("semantic-expressions.bas:548")
			return FALSE
		end if
		if( follow_address ) then
			select case node->class
			case AST_NODECLASS_ADDROF
				node = node->l
				follow_address = FALSE
			case AST_NODECLASS_BOP
				if( (node->op.op <> AST_OP_ADD) and (node->op.op <> AST_OP_SUB) ) then
					return FALSE
				end if
				if( typeIsPtr(astGetFullType(node)) = FALSE ) then
					return FALSE
				end if
				node = node->l
			case else
				return FALSE
			end select
			continue while
		end if
		select case node->class
		case AST_NODECLASS_TYPEINI, AST_NODECLASS_CALLCTOR
			return TRUE
		case AST_NODECLASS_VAR
			if( node->sym = NULL ) then
				return FALSE
			end if
			return symbIsTemp(node->sym)
		case AST_NODECLASS_FIELD, AST_NODECLASS_CONV
			node = node->l
		case AST_NODECLASS_DEREF
			'' A temporary pointer value does not own its pointed-to storage.
			'' Only direct addressing preserves the constructed storage base.
			'' Recovered dereference nodes can lack a value child, while
			'' astSkipNoConvCAST() requires a non-null AST node.
			if( node->l = NULL ) then
				return FALSE
			end if
			node = astSkipNoConvCAST(node->l)
			follow_address = TRUE
		case AST_NODECLASS_IDX
			node = node->r
		case AST_NODECLASS_LINK
			select case node->link.ret
			case AST_LINK_RETURN_LEFT: node = node->l
			case AST_LINK_RETURN_RIGHT: node = node->r
			case else: return FALSE
			end select
		case else
			return FALSE
		end select
	wend
	return FALSE
end function

sub fbSemanticModelPointerAddress _
	( byval result as ASTNODE ptr, byval operand_id as longint, byval dtype as integer, _
	  byval subtype as FBSYMBOL ptr, byval temporary_input as integer, byref address_kind as const string )
if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( result = NULL ) then exit sub
	if( lex.ctx->semantic_probe ) then exit sub
	if( (address_kind <> "address-of") and (lexGetToken( ) = CHAR_RPRNT) ) then
		'' VARPTR and STRPTR/SADD build their result before their closing token.
		'' Keep the result identity and selected address facts, but not a partial
		'' range that could be mistaken for the completed intrinsic call.
		fbSemanticModelExportCurrentExpressionPrefixNonPhysical(result)
	else
		fbSemanticModelExportCurrentExpressionPrefix(result)
	end if
	dim as longint identity = result->semantic_expression
	if( (identity <= 0) orelse (operand_id <= 0) ) then
		fbSemanticModelFailAt("semantic-expressions.bas:601")
		exit sub
	end if
	dim as longint subtype_id = fbSemanticModelSymbolId(subtype)
	if( subtype <> NULL ) then fbSemanticModelExportSymbolDetails(subtype)
	dim as string prefix = "K" + TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(identity) + TABCHAR
	semantic_pointer_address_input_count += 1
	fbSemanticModelAppendDetail(prefix + "pointer-address-kind" + TABCHAR + address_kind)
	fbSemanticModelAppendDetail(prefix + "pointer-address-dtype" + TABCHAR + fbSemanticModelTypeNumber(culng(dtype)))
	fbSemanticModelAppendDetail(prefix + "pointer-address-subtype" + TABCHAR + fbSemanticModelNumber(subtype_id))
	fbSemanticModelAppendDetail(prefix + "pointer-address-operand" + TABCHAR + fbSemanticModelNumber(operand_id))
	fbSemanticModelAppendDetail(prefix + "pointer-address-temporary" + TABCHAR + fbSemanticModelNumber(abs(temporary_input <> FALSE)))
end sub

'' astBuildMultiDeref can cancel an address expression or consume its AST.
'' Preserve the parsed input identity before that lowering. The result carries
'' its own source range; no AST pointer survives this observation.
sub fbSemanticModelPointerDereference _
	( byval result as ASTNODE ptr, byval operand_id as longint, byval dereferences as integer )
if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( result = NULL ) then exit sub
	if( lex.ctx->semantic_probe ) then exit sub
	dim as longint identity = result->semantic_expression
	'' @ on a maximum-depth declaration creates one additional temporary
	'' pointer level. Its accepted dereference must remain exportable too.
	if( (identity <= 0) orelse (operand_id <= 0) orelse (dereferences < 1) orelse (dereferences > FB_DT_PTRLEVELS + 1) ) then
		fbSemanticModelFailAt("semantic-expressions.bas:623")
		exit sub
	end if
	dim as string prefix = "K" + TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(identity) + TABCHAR
	fbSemanticModelAppendDetail(prefix + "pointer-dereference-operand" + TABCHAR + fbSemanticModelNumber(operand_id))
	fbSemanticModelAppendDetail(prefix + "pointer-dereference-count" + TABCHAR + fbSemanticModelNumber(dereferences))
	'' The independent origin links let readers check group coverage. Property
	'' validation alone cannot distinguish a missing group from an absent access.
	fbSemanticModelAppendDetail("H" + TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(identity) + _
		TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(operand_id) + _
		TABCHAR + "pointer-dereference-input" + TABCHAR + fbSemanticModelNumber(dereferences))
end sub

'' Built-in indexing scales its input and may fold the resulting address.
'' Record the original pointer and index before that transformation. A field
'' following [] can have a different result type from the indexed pointee.
function fbSemanticModelPointerIndexPrefix _
	( byval expr as ASTNODE ptr, byref source_start as LEX_LOCATION, _
	  byval nonphysical_tokens as longint ) as longint
	if( (fbSemanticModelFullEnabled( ) = FALSE) orelse (expr = NULL) ) then
		return 0
	end if
	if( lex.ctx->semantic_probe ) then
		return 0
	end if
	fbSemanticModelExportCurrentExpressionPrefix(expr)
	'' Assignment targets enter the variable parser without cExpression's
	'' active range. Preserve their accepted AST with the parser's observed
	'' prefix anchor, so a later read can be related to an actual prior store.
	if( expr->semantic_expression = 0 ) then
		dim as LEX_LOCATION source_end = lexGetLastLocation( )
		fbSemanticModelExportExpression(expr, source_start, source_end, _
			nonphysical_tokens, lexGetNonphysicalTokenCount( ))
	end if
	return expr->semantic_expression
end function

'' String storage has its own contract, independent of pointer-index facts.
'' Each original operand and index has a stable earlier E identity and the
'' result owns the group, including unevaluated LEN/SIZEOF access contexts.
sub fbSemanticModelStringIndex _
	( byval result as ASTNODE ptr, byval operand_id as longint, byval index_id as longint, _
	  byval selected_id as longint, byref source_start as LEX_LOCATION, byval nonphysical_start as longint )
if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( result = NULL ) then exit sub
	if( lex.ctx->semantic_probe ) then exit sub
	'' Folding can reuse the operand AST for the indexed result. Give the
	'' result its own occurrence after the selected index was recorded.
	if( (selected_id > 0) andalso (result->semantic_expression <= selected_id) ) then
		dim as LEX_LOCATION source_end = lexGetLastLocation( )
		fbSemanticModelExportExpressionDistinct(result, source_start, source_end, _
			nonphysical_start, lexGetNonphysicalTokenCount( ))
	end if
	dim as longint identity = result->semantic_expression
	if( (identity <= 0) orelse (operand_id <= 0) orelse (index_id <= 0) ) then
		fbSemanticModelFailAt("string subscript original inputs")
		exit sub
	end if
	dim as string prefix = "K" + TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(identity) + TABCHAR
	fbSemanticModelAppendDetail(prefix + "string-index-operand" + TABCHAR + fbSemanticModelNumber(operand_id))
	fbSemanticModelAppendDetail(prefix + "string-index-index" + TABCHAR + fbSemanticModelNumber(index_id))
	fbSemanticModelAppendDetail("H" + TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(identity) + _
		TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(operand_id) + _
		TABCHAR + "string-index-input" + TABCHAR + fbSemanticModelNumber(index_id))
	semantic_string_index_count += 1
end sub

sub fbSemanticModelPointerIndex _
	( byval result as ASTNODE ptr, byval operand_id as longint, byval index_id as longint )
if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( result = NULL ) then exit sub
	if( lex.ctx->semantic_probe ) then exit sub
	dim as longint identity = result->semantic_expression
	if( (identity <= 0) orelse (operand_id <= 0) orelse (index_id <= 0) ) then
		fbSemanticModelFailAt("invalid numeric literal token length7")
		exit sub
	end if
	dim as string prefix = "K" + TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(identity) + TABCHAR
	fbSemanticModelAppendDetail(prefix + "pointer-index-operand" + TABCHAR + fbSemanticModelNumber(operand_id))
	fbSemanticModelAppendDetail(prefix + "pointer-index-index" + TABCHAR + fbSemanticModelNumber(index_id))
	fbSemanticModelAppendDetail("H" + TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(identity) + _
		TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(operand_id) + _
		TABCHAR + "pointer-index-input" + TABCHAR + fbSemanticModelNumber(index_id))
end sub

'' Index expressions are captured before integer conversion and byte-offset
'' construction. The parser keeps only their immutable IDs, never their ASTs.
'' Export the selected element as the group owner so SIZEOF/LEN provenance can
'' distinguish an unevaluated access from an emitted read or write.
function fbSemanticModelSelectedArrayIndex _
	( byval expr as ASTNODE ptr, byref source_start as LEX_LOCATION, byref source_end as LEX_LOCATION, _
	  byval nonphysical_start as longint, byval nonphysical_end as longint ) as longint
if( fbSemanticModelFullEnabled( ) = FALSE ) then return 0
	if( expr = NULL ) then return 0
	if( lex.ctx->semantic_probe ) then return 0
	'' This is the compiler-selected value after integer conversion. The source
	'' range identifies its original operand, not a separately written value.
	dim as LEX_LOCATION selected_start = source_start
	dim as LEX_LOCATION selected_end = source_end
	if( (selected_start.start_line < 1) or (selected_start.start_column < 0) or _
		(selected_end.end_line < selected_start.start_line) or (selected_end.end_column < 0) or _
		((selected_end.end_line = selected_start.start_line) and _
		 (selected_end.end_column <= selected_start.start_column)) ) then
		dim as LEX_LOCATION invocation
		if( fbSemanticModelMacroExpressionLocation(source_start, source_end, _
			nonphysical_start, nonphysical_end, invocation) = FALSE ) then
			fbSemanticModelFailAt("semantic-expressions.bas:675 invalid selected range")
			return 0
		end if
		selected_start = invocation
		selected_end = invocation
	end if
	selected_start.is_physical = FALSE
	selected_end.is_physical = FALSE
	fbSemanticModelExportExpression(expr, selected_start, selected_end, _
		nonphysical_start, nonphysical_end, -1, TRUE)
	if( expr->semantic_expression <= 0 ) then
		fbSemanticModelFailAt("semantic-expressions.bas:675 selected=" + _
			fbSemanticModelNumber(source_start.start_line) + ":" + _
			fbSemanticModelNumber(source_start.start_column) + "-" + _
			fbSemanticModelNumber(source_end.end_line) + ":" + _
			fbSemanticModelNumber(source_end.end_column))
	end if
	return expr->semantic_expression
end function

'' The parser observes storage before indexing or bound-query folding. A plain
'' array needs only its canonical symbol. Fields additionally retain the record
'' address; the snapshot's node IDs are independent of later emitted accesses.
private sub hArrayStorageDetails _
	( byval identity as longint, byval array_symbol as FBSYMBOL ptr, byval receiver_id as longint )
	dim as longint symbol_id = fbSemanticModelSymbolId(array_symbol)
	if( (identity <= 0) orelse (symbol_id <= 0) orelse (receiver_id < 0) ) then
		fbSemanticModelFailAt("array storage lacks its selected expression")
		exit sub
	end if
	dim as integer is_field = (array_symbol->class = FB_SYMBCLASS_FIELD)
	if( is_field <> (receiver_id > 0) ) then
		fbSemanticModelFailAt("array storage lacks its original receiver")
		exit sub
	end if
	dim as string prefix = "K" + TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(identity) + TABCHAR
	fbSemanticModelAppendDetail(prefix + "array-storage-symbol" + TABCHAR + fbSemanticModelNumber(symbol_id))
	fbSemanticModelAppendDetail(prefix + "array-storage-kind" + TABCHAR + iif(is_field, "field", "variable"))
	fbSemanticModelAppendDetail(prefix + "array-storage-receiver" + TABCHAR + fbSemanticModelNumber(receiver_id))
	fbSemanticModelAppendDetail("H" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(symbol_id) + TABCHAR + _
		"expression" + TABCHAR + fbSemanticModelNumber(identity) + TABCHAR + "array-storage-selection" + TABCHAR + "0")
	if( receiver_id > 0 ) then
		fbSemanticModelAppendDetail("H" + TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(identity) + TABCHAR + _
			"node" + TABCHAR + fbSemanticModelNumber(receiver_id) + TABCHAR + "array-storage-input" + TABCHAR + "0")
	end if
end sub

'' Unindexed fields are consumed by LBOUND/UBOUND and BYDESC argument lowering.
'' Store only IDs in the existing immutable association chain. Clones share it
'' and module reset releases it, without changing AST layout or deletion rules.
sub fbSemanticModelArrayStoragePrefix _
	( byval result as ASTNODE ptr, byval array_symbol as FBSYMBOL ptr, _
	  byval receiver_id as longint, byref source_start as LEX_LOCATION, _
	  byval nonphysical_start as longint )
	if( result = NULL ) then exit sub
	if( (fbSemanticModelFullEnabled( ) = FALSE) and _
	    (fbSemanticModelExpressionsOnlyEnabled( ) = FALSE) ) then exit sub
	if( lex.ctx->semantic_probe ) then exit sub
	dim as LEX_LOCATION source_end = lexGetLastLocation( )
	fbSemanticModelExportExpressionDistinct(result, source_start, source_end, nonphysical_start, lexGetNonphysicalTokenCount( ))
	'' Compact expression models retain the typed written field prefix without
	'' exporting the full model's array symbol and receiver relationships.
	if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	hArrayStorageDetails(result->semantic_expression, array_symbol, receiver_id)
	dim as longint link = result->semantic_expressions
	if( (link < 1) orelse (link > expression_link_count) ) then
		fbSemanticModelFailAt("array storage prefix lacks its association")
		exit sub
	end if
	expression_links[link - 1].array_symbol = fbSemanticModelSymbolId(array_symbol)
	expression_links[link - 1].array_receiver = receiver_id
end sub

function fbSemanticModelArrayStorageInput _
	( byval result as ASTNODE ptr, byval array_symbol as FBSYMBOL ptr ) as longint
if( fbSemanticModelFullEnabled( ) = FALSE ) then return 0
	if( result = NULL ) then return 0
	if( array_symbol = NULL ) then return 0
	if( lex.ctx->semantic_probe ) then return 0
	if( array_symbol->class <> FB_SYMBCLASS_FIELD ) then return 0
	dim as longint symbol_id = fbSemanticModelSymbolId(array_symbol)
	dim as longint link = result->semantic_expressions
	while( link <> 0 )
		if( (link < 1) orelse (link > expression_link_count) ) then exit while
		if( expression_links[link - 1].array_symbol = symbol_id ) then
			return expression_links[link - 1].array_receiver
		end if
		link = expression_links[link - 1].previous
	wend
	fbSemanticModelFailAt("array query lacks its original receiver association")
	return 0
end function

sub fbSemanticModelArraySubscripts _
	( byval result as ASTNODE ptr, byval array_symbol as FBSYMBOL ptr, _
	  indices() as longint, selected_indices() as longint, byval rank as integer, _
	  byref source_start as LEX_LOCATION, byval nonphysical_start as longint, _
	  byval receiver_id as longint )
if( fbSemanticModelEnabled( ) = FALSE ) then exit sub
	if( result = NULL ) then exit sub
	if( rank = 0 ) then exit sub
	if( lex.ctx->semantic_probe ) then exit sub
	'' Assignment-side array elements still need a typed source expression when
	'' expressions-only output intentionally omits symbol and subscript details.
	if( fbSemanticModelFullEnabled( ) = FALSE ) then
		dim as LEX_LOCATION source_end = lexGetLastLocation( )
		fbSemanticModelExportExpression(result, source_start, source_end, _
			nonphysical_start, lexGetNonphysicalTokenCount( ))
		exit sub
	end if
	if( (array_symbol = NULL) orelse (rank < 1) orelse (rank > FB_MAXARRAYDIMS) ) then
		fbSemanticModelFailAt("semantic-expressions.bas:686")
		exit sub
	end if
	if( (lbound(indices) <> 0) or (ubound(indices) < rank - 1) or _
		(lbound(selected_indices) <> 0) or (ubound(selected_indices) < rank - 1) ) then
		fbSemanticModelFailAt("semantic-expressions.bas:691")
		exit sub
	end if
	for dimension as integer = 0 to rank - 1
		if( (indices(dimension) <= 0) or (selected_indices(dimension) <= 0) ) then
			fbSemanticModelFailAt("semantic-expressions.bas:696")
			exit sub
		end if
	next
	'' An earlier field or subscript can already own a prefix observation.
	'' Statement-side lvalues have no active cExpression frame. Explicit
	'' parser locations cover writes as well as expression-side reads.
	dim as LEX_LOCATION source_end = lexGetLastLocation( )
	fbSemanticModelExportExpression(result, source_start, source_end, nonphysical_start, lexGetNonphysicalTokenCount( ))
	dim as longint identity = result->semantic_expression
	dim as longint symbol_id = fbSemanticModelSymbolId(array_symbol)
	if( (identity <= 0) orelse (symbol_id <= 0) ) then
		fbSemanticModelFailAt("semantic-expressions.bas:708")
		exit sub
	end if
	fbSemanticModelExportSymbolDetails(array_symbol)
	dim as string prefix = "K" + TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(identity) + TABCHAR
	hArrayStorageDetails(identity, array_symbol, receiver_id)
	fbSemanticModelAppendDetail(prefix + "array-subscript-symbol" + TABCHAR + fbSemanticModelNumber(symbol_id))
	fbSemanticModelAppendDetail(prefix + "array-subscript-rank" + TABCHAR + fbSemanticModelNumber(rank))
	for dimension as integer = 0 to rank - 1
		fbSemanticModelAppendDetail(prefix + "array-subscript-index:" + fbSemanticModelNumber(dimension) + TABCHAR + fbSemanticModelNumber(indices(dimension)))
		fbSemanticModelAppendDetail(prefix + "array-subscript-selected-index:" + fbSemanticModelNumber(dimension) + TABCHAR + fbSemanticModelNumber(selected_indices(dimension)))
		fbSemanticModelIndexConversion(result, "array", indices(dimension), selected_indices(dimension), dimension, rank)
	next
	fbSemanticModelAppendDetail("H" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(symbol_id) + TABCHAR + _
		"expression" + TABCHAR + fbSemanticModelNumber(identity) + TABCHAR + "array-subscript" + TABCHAR + "0")
end sub

'' A fixed array query can fold to a plain constant. Keep its intrinsic kind
'' and resolved array independently of that value, including the dimension
'' before and after INTEGER conversion. Runtime queries use the same group.
sub fbSemanticModelArrayBound _
	( byval result as ASTNODE ptr, byval array_symbol as FBSYMBOL ptr, byval tk as integer, _
	  byval original_dimension as longint, byval selected_dimension as longint, _
	  byref source_start as LEX_LOCATION, byval nonphysical_start as longint, _
	  byval receiver_id as longint )
if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( result = NULL ) then exit sub
	if( lex.ctx->semantic_probe ) then exit sub
	if( (array_symbol = NULL) orelse (original_dimension < 0) orelse (selected_dimension <= 0) orelse _
		((tk <> FB_TK_LBOUND) andalso (tk <> FB_TK_UBOUND)) ) then
		fbSemanticModelFailAt("semantic-expressions.bas:734")
		exit sub
	end if
	dim as LEX_LOCATION source_end = lexGetLastLocation( )
	'' The omitted dimension and a folded bound can have identical values and
	'' nonphysical ranges. Keep the query result distinct from its input.
	fbSemanticModelExportExpressionDistinct(result, source_start, source_end, nonphysical_start, lexGetNonphysicalTokenCount( ))
	dim as longint identity = result->semantic_expression
	dim as longint symbol_id = fbSemanticModelSymbolId(array_symbol)
	if( (identity <= 0) orelse (symbol_id <= 0) ) then
		fbSemanticModelFailAt("semantic-expressions.bas:742")
		exit sub
	end if
	fbSemanticModelExportSymbolDetails(array_symbol)
	dim as string prefix = "K" + TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(identity) + TABCHAR
	fbSemanticModelAppendDetail(prefix + "array-bound-kind" + TABCHAR + iif(tk = FB_TK_LBOUND, "lower", "upper"))
	hArrayStorageDetails(identity, array_symbol, receiver_id)
	fbSemanticModelAppendDetail(prefix + "array-bound-symbol" + TABCHAR + fbSemanticModelNumber(symbol_id))
	fbSemanticModelAppendDetail(prefix + "array-bound-dimension" + TABCHAR + fbSemanticModelNumber(original_dimension))
	'' A zero dimension ID means the optional source argument was omitted; the
	'' compiler-selected dimension still has its own positive expression ID.
	fbSemanticModelAppendDetail(prefix + "array-bound-dimension-explicit" + TABCHAR + _
		iif(original_dimension > 0, "1", "0"))
	fbSemanticModelAppendDetail(prefix + "array-bound-selected-dimension" + TABCHAR + fbSemanticModelNumber(selected_dimension))
	fbSemanticModelAppendDetail("H" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(symbol_id) + TABCHAR + _
		"expression" + TABCHAR + fbSemanticModelNumber(identity) + TABCHAR + "array-bound-query" + TABCHAR + "0")
end sub

sub fbSemanticModelNewStorage _
	( byval temporary as FBSYMBOL ptr, byval dtype as integer, byval subtype as FBSYMBOL ptr, _
	  byval elements as ASTNODE ptr, byval do_clear as integer, byval is_array as integer, _
	  byval placement as ASTNODE ptr )
if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( temporary = NULL ) then exit sub
	if( lex.ctx->semantic_probe ) then exit sub
	dim as longint identity = fbSemanticModelSymbolId(temporary)
	dim as longint subtype_id = fbSemanticModelSymbolId(subtype)
	fbSemanticModelExportSymbolDetails(temporary)
	if( subtype <> NULL ) then fbSemanticModelExportSymbolDetails(subtype)
	dim as string count_text = "unknown"
	if( elements <> NULL ) then
		if( elements->class = AST_NODECLASS_CONST ) then count_text = ltrim(str(culngint(elements->val.i)))
	end if
	dim as longint placement_id = 0
	if( placement <> NULL ) then
		if( placement->semantic_expression = 0 ) then fbSemanticModelExportCurrentExpressionPrefix(placement)
		placement_id = placement->semantic_expression
		if( placement_id = 0 ) then
			fbSemanticModelFailAt("semantic-expressions.bas:774")
			exit sub
		end if
	end if
	dim as string prefix = "K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(identity) + TABCHAR
	fbSemanticModelAppendDetail(prefix + "memory-new-kind" + TABCHAR + iif(is_array, "array", "scalar"))
	fbSemanticModelAppendDetail(prefix + "memory-new-dtype" + TABCHAR + fbSemanticModelTypeNumber(culng(dtype)))
	fbSemanticModelAppendDetail(prefix + "memory-new-subtype" + TABCHAR + fbSemanticModelNumber(subtype_id))
	fbSemanticModelAppendDetail(prefix + "memory-new-elements" + TABCHAR + count_text)
	fbSemanticModelAppendDetail(prefix + "memory-new-clear" + TABCHAR + fbSemanticModelNumber(abs(do_clear <> FALSE)))
	fbSemanticModelAppendDetail(prefix + "memory-new-placement" + TABCHAR + fbSemanticModelNumber(abs(placement <> NULL)))
	fbSemanticModelAppendDetail(prefix + "memory-new-placement-operand" + TABCHAR + fbSemanticModelNumber(placement_id))
end sub

sub fbSemanticModelDeleteStorage(byval operand as ASTNODE ptr, byval is_array as integer)
if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( operand = NULL ) then exit sub
	if( lex.ctx->semantic_probe ) then exit sub
	if( operand->semantic_expression = 0 ) then fbSemanticModelExportCurrentExpressionPrefix(operand)
	if( operand->semantic_expression = 0 ) then
		fbSemanticModelFailAt("semantic-expressions.bas:793")
		exit sub
	end if
	fbSemanticModelAppendDetail("K" + TABCHAR + "expression" + TABCHAR + _
		fbSemanticModelNumber(operand->semantic_expression) + TABCHAR + "memory-release-kind" + TABCHAR + _
		iif(is_array, "array", "scalar"))
end sub

'' GET/PUT lower a typed object to a BYREF AS ANY runtime argument. Preserve
'' that object before lowering so consumers can review the actual disk layout.
'' String overloads transfer character contents; this receipt alone never
'' asserts that a descriptor or a pointed-to allocation was transferred.
function fbSemanticModelFileTransferInput( byval operand as ASTNODE ptr ) as longint
if( fbSemanticModelFullEnabled( ) = FALSE ) then return 0
	if( operand = NULL ) then return 0
	if( lex.ctx->semantic_probe ) then return 0
	if( operand->semantic_expression = 0 ) then fbSemanticModelExportCurrentExpressionPrefix(operand)
	if( operand->semantic_expression = 0 ) then
		fbSemanticModelFailAt("semantic-expressions.bas:810")
		return 0
	end if
	return operand->semantic_expression
end function

sub fbSemanticModelFileTransfer _
	( byval call_expr as ASTNODE ptr, byval operand_id as longint, _
	  byref transfer_kind as const string, byval is_array as integer )
if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( call_expr = NULL ) then exit sub
	if( lex.ctx->semantic_probe ) then exit sub
	if( operand_id <= 0 ) then
		fbSemanticModelFailAt("semantic-expressions.bas:822")
		exit sub
	end if
	'' Statement intrinsics run after cExpression() has closed its active
	'' range. Anchor the selected call at the last accepted token; the separate
	'' operand receipt supplies the object's precise source range.
	dim as LEX_LOCATION anchor = lexGetLastLocation( )
	fbSemanticModelExportExpression(call_expr, anchor, anchor, 0, 0)
	if( call_expr->semantic_expression = 0 ) then
		fbSemanticModelFailAt("semantic-expressions.bas:831")
		exit sub
	end if
	'' This call identity later links to an executable N snapshot. A parsed
	'' GET/PUT inside SIZEOF has no such snapshot and cannot prove a transfer.
	dim as string prefix = "K" + TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(call_expr->semantic_expression) + TABCHAR
	fbSemanticModelAppendDetail(prefix + "file-transfer-kind" + TABCHAR + transfer_kind)
	fbSemanticModelAppendDetail(prefix + "file-transfer-storage" + TABCHAR + iif(is_array, "array", "scalar"))
	fbSemanticModelAppendDetail(prefix + "file-transfer-operand" + TABCHAR + fbSemanticModelNumber(operand_id))
end sub

'' -------------------------------------------------------------------------
'' Parsed string intrinsics before folding and argument lowering
'' -------------------------------------------------------------------------

function fbSemanticModelOriginalExpression _
	( byval operand as ASTNODE ptr, byref source_start as LEX_LOCATION, _
	  byval nonphysical_tokens_at_start as longint, byref source_end as LEX_LOCATION, _
	  byval nonphysical_tokens_at_end as longint ) as longint
if( fbSemanticModelFullEnabled( ) = FALSE ) then return 0
	if( operand = NULL ) then return 0
	if( lex.ctx->semantic_probe ) then return 0
	if( operand->semantic_expression = 0 ) then _
		fbSemanticModelExportExpression(operand, source_start, source_end, _
			nonphysical_tokens_at_start, nonphysical_tokens_at_end)
	if( operand->semantic_expression <= 0 ) then
		dim as string failure_reason = "original expression identity unavailable at " + _
			source_start.source_file + ":" + fbSemanticModelNumber(source_start.start_line) + ":" + _
			fbSemanticModelNumber(source_start.start_column) + "-" + _
			fbSemanticModelNumber(source_end.end_line) + ":" + _
			fbSemanticModelNumber(source_end.end_column) + " macro=" + _
			fbSemanticModelNumber(source_start.macro_identity) + "/" + _
			fbSemanticModelNumber(source_end.macro_identity) + " physical=" + _
			fbSemanticModelNumber(abs(source_start.is_physical <> FALSE)) + "/" + _
			fbSemanticModelNumber(abs(source_end.is_physical <> FALSE)) + " ast=" + _
			fbSemanticModelNumber(operand->class) + " dtype=" + _
			fbSemanticModelTypeNumber(culng(astGetFullType(operand)))
		fbSemanticModelFailAt(failure_reason)
	end if
	return operand->semantic_expression
end function

'' CHR can consume every argument while producing a literal, while MID lowers
'' a missing length to a synthetic runtime argument. TRIM lowers ANY to a
'' runtime selection. Capture immutable E identities before those paths consume
'' AST storage; this module never owns the parser's argument ASTs.
sub fbSemanticModelStringIntrinsic _
	( byval result as ASTNODE ptr, byref kind as const string, byval count as integer, _
	  arguments() as longint, byval is_any as integer, byref source_start as LEX_LOCATION, _
	  byval nonphysical_start as longint )
if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( result = NULL ) then exit sub
	if( lex.ctx->semantic_probe ) then exit sub
	'' CHR has the widest argument list among these string intrinsics.
	if( (count < 1) orelse (count > FB_MAXCHRARGS) orelse (lbound(arguments) <> 0) orelse (ubound(arguments) < count - 1) ) then
		fbSemanticModelFailAt("semantic-expressions.bas:865")
		exit sub
	end if
	for ordinal as integer = 0 to count - 1
		if( arguments(ordinal) <= 0 ) then
			fbSemanticModelFailAt("semantic-expressions.bas:870")
			exit sub
		end if
	next
	dim as LEX_LOCATION source_end = lexGetLastLocation( )
	fbSemanticModelExportExpression(result, source_start, source_end, nonphysical_start, lexGetNonphysicalTokenCount( ))
	if( result->semantic_expression = 0 ) then
		fbSemanticModelFailAt("semantic-expressions.bas:877")
		exit sub
	end if
	dim as string prefix = "K" + TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(result->semantic_expression) + TABCHAR
	'' The module marker preserves occurrence membership independently of the
	'' property group, including intrinsics folded to ordinary string literals.
	dim as longint module_owner = fbSemanticModelSymbolId(@symbGetGlobalNamespc( ))
	if( module_owner = 0 ) then
		fbSemanticModelFailAt("semantic-expressions.bas:885")
		exit sub
	end if
	fbSemanticModelAppendDetail("H" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(module_owner) + _
		TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(result->semantic_expression) + TABCHAR + "parsed-string-intrinsic" + TABCHAR + "0")
	fbSemanticModelAppendDetail(prefix + "string-intrinsic-kind" + TABCHAR + kind)
	fbSemanticModelAppendDetail(prefix + "string-intrinsic-count" + TABCHAR + fbSemanticModelNumber(count))
	fbSemanticModelAppendDetail(prefix + "string-intrinsic-any" + TABCHAR + fbSemanticModelNumber(abs(is_any <> FALSE)))
	for ordinal as integer = 0 to count - 1
		fbSemanticModelAppendDetail(prefix + "string-intrinsic-argument-" + fbSemanticModelNumber(ordinal + 1) + _
			TABCHAR + fbSemanticModelNumber(arguments(ordinal)))
	next
end sub

'' -------------------------------------------------------------------------
'' Original conditional-expression inputs before branch lowering
'' -------------------------------------------------------------------------

sub fbSemanticModelIifInputs _
	( byval result as ASTNODE ptr, byval condition_id as longint, byval true_id as longint, _
	  byval false_id as longint, byref source_start as LEX_LOCATION, byref source_end as LEX_LOCATION, _
	  byval nonphysical_start as longint, byval nonphysical_end as longint )
if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( result = NULL ) then exit sub
	if( lex.ctx->semantic_probe ) then exit sub
	fbSemanticModelStatementIifInput( )
	if( (condition_id <= 0) orelse (true_id <= condition_id) orelse (false_id <= true_id) ) then
		fbSemanticModelFailAt("original IIf operands unavailable")
		exit sub
	end if
	'' Give a folded result its own occurrence. The selected arm may have the
	'' same AST allocation, but it remains a different original expression.
	fbSemanticModelExportExpressionDistinct(result, source_start, source_end, nonphysical_start, nonphysical_end)
	dim as longint identity = result->semantic_expression
	dim as longint module_owner = fbSemanticModelSymbolId(@symbGetGlobalNamespc( ))
	if( (identity <= false_id) orelse (module_owner = 0) ) then
		fbSemanticModelFailAt("completed IIf expression unavailable")
		exit sub
	end if
	dim as string payload = fbSemanticModelNumber(condition_id) + TABCHAR + _
		fbSemanticModelNumber(true_id) + TABCHAR + fbSemanticModelNumber(false_id)
	fbSemanticModelAppendDetail("H" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(module_owner) + _
		TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(identity) + TABCHAR + "parsed-iif" + TABCHAR + "0")
	fbSemanticModelAppendDetail("K" + TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(identity) + _
		TABCHAR + "original-iif-inputs" + TABCHAR + fbSemanticModelEscape(payload))
end sub

'' -------------------------------------------------------------------------
'' Shared source numeric conversion inputs
'' -------------------------------------------------------------------------


'' The compiler exports modules synchronously. This counter belongs to one
'' module, is reset even for disabled capture, and never owns AST storage.
private dim shared as longint semantic_numeric_conversion_count

sub fbSemanticModelNumericConversion _
	( byval expr as ASTNODE ptr, byval target_dtype as integer, _
	byval target_subtype as FBSYMBOL ptr, byval options as AST_CONVOPT )
if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( expr = NULL ) then exit sub
	if( fbSemanticExtraFactsEnabled(FB_SEMEXTRA_NUMERIC_CONVERSIONS) = FALSE ) then exit sub
	if( lex.ctx->semantic_probe ) then exit sub
	if( (options and AST_CONVOPT_SEMANTIC_TRANSPORT) <> 0 ) then exit sub
	if( (expr->semantic_expression <= 0) or (fbSemanticModelCurrentStatement( ) <= 0) ) then exit sub
	if( hPrimitiveNumeric(astGetFullType(expr), expr->subtype) = FALSE ) then exit sub
	if( hPrimitiveNumeric(target_dtype, target_subtype) = FALSE ) then exit sub

	'' Parser identities survive some implicit casts. Snapshot the actual
	'' AST input now, rather than treating its old source type/value as the
	'' current value. The original identity owns the eventual diagnostic site.
	'' These are metadata observations, never another executable AST root.
	dim as longint original = expr->semantic_expression
	dim as longint saved_links = expr->semantic_expressions
	dim as longint saved_operands = expr->semantic_operands
	dim as longint saved_source = expr->semantic_source
	dim as longint saved_binding = expr->semantic_binding
	dim as LEX_LOCATION anchor = fbSemanticModelStatementSite( )
	anchor.is_physical = FALSE
	expr->semantic_operands = 0
	expr->semantic_binding = 0
	fbSemanticModelExportSelectedExpression(expr, anchor)
	dim as longint selected = expr->semantic_expression
	expr->semantic_expression = original
	expr->semantic_expressions = saved_links
	expr->semantic_operands = saved_operands
	expr->semantic_source = saved_source
	expr->semantic_binding = saved_binding
	if( selected <= original ) then
		fbSemanticModelFailAt("numeric conversion snapshot identity")
		exit sub
	end if

	semantic_numeric_conversion_count += 1

	'' A separate occurrence edge makes a removed input property observable.
	'' The payload is original expression, selected target dtype, explicit bit.
	dim as string payload = fbSemanticModelNumber(original) + TABCHAR + _
		fbSemanticModelTypeNumber(culng(target_dtype)) + TABCHAR + _
		fbSemanticModelNumber(abs((options and AST_CONVOPT_EXACT_CAST) <> 0))
	fbSemanticModelAppendDetail("K" + TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(selected) + _
		TABCHAR + "numeric-conversion-input" + TABCHAR + fbSemanticModelEscape(payload))
	fbSemanticModelAppendDetail("H" + TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(original) + _
		TABCHAR + "expression" + TABCHAR + fbSemanticModelNumber(selected) + _
		TABCHAR + "parsed-numeric-conversion" + TABCHAR + "0")
end sub

sub fbSemanticModelResetNumericConversions( )
	semantic_numeric_conversion_count = 0
end sub

sub fbSemanticModelFinishNumericConversions( )
	if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( fbSemanticExtraFactsEnabled(FB_SEMEXTRA_NUMERIC_CONVERSIONS) = FALSE ) then exit sub
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + _
		fbSemanticModelNumber(fbSemanticModelSymbolId(@symbGetGlobalNamespc( ))) + TABCHAR + _
		"numeric-conversion-count:" + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + TABCHAR + _
		fbSemanticModelNumber(semantic_numeric_conversion_count))
end sub

sub fbSemanticModelNumericConversionSource _
	( byval expr as ASTNODE ptr, byval target_dtype as integer, _
	  byval target_subtype as FBSYMBOL ptr, byval options as AST_CONVOPT, _
	  byval original_expression as longint )
	if( expr = NULL ) then exit sub
	if( original_expression <= 0 ) then exit sub
	'' A generated scalar cast can borrow its written operand's provenance.
	'' The actual snapshot still supplies type/value. Restore the call's own
	'' identity before any later AST export observes executable associations.
	dim as longint saved_expression = expr->semantic_expression
	expr->semantic_expression = original_expression
	fbSemanticModelNumericConversion(expr, target_dtype, target_subtype, options)
	expr->semantic_expression = saved_expression
end sub

sub fbSemanticModelNumberLiteralCounts( )
	if( fbSemanticModelFullEnabled() = FALSE ) then exit sub
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + _
		fbSemanticModelNumber(fbSemanticModelSymbolId(@symbGetGlobalNamespc())) + TABCHAR + _
		"number-literal-count:" + fbSemanticModelNumber(fbSemanticModelModuleIdentity()) + TABCHAR + _
		fbSemanticModelNumber(semantic_number_literal_count))
end sub

'' Each actual parser atom has one kind and one resolved symbol. Keep a
'' module total independently of K rows so absent atoms cannot look clean.
sub fbSemanticModelConstantAtomCounts()
	if( fbSemanticModelFullEnabled() = FALSE ) then exit sub
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + _
		fbSemanticModelNumber(fbSemanticModelSymbolId(@symbGetGlobalNamespc())) + TABCHAR + _
		"parsed-constant-atom-count:" + fbSemanticModelNumber(fbSemanticModelModuleIdentity()) + TABCHAR + _
		fbSemanticModelNumber(semantic_constant_atom_count))
end sub

'' Group receipts are bound once, before AST clones share their source
'' links. Require every typed grammar capture to reach its exported EX group.
sub fbSemanticModelGroupInputCounts()
	if( fbSemanticModelFullEnabled() = FALSE ) then exit sub
	dim as longint observed = 0
	for index as integer = 0 to expression_operand_count - 1
		with expression_operands[index]
			if( .kind = "group" ) then
				if( .result <= 0 ) then fbSemanticModelFailAt("typed group has no exported expression"): exit sub
				observed += 1
			end if
		end with
	next
	if( observed <> semantic_group_input_count ) then fbSemanticModelFailAt("typed group closure mismatch"): exit sub
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + _
		fbSemanticModelNumber(fbSemanticModelSymbolId(@symbGetGlobalNamespc())) + TABCHAR + _
		"parsed-group-count:" + fbSemanticModelNumber(fbSemanticModelModuleIdentity()) + TABCHAR + _
		fbSemanticModelNumber(semantic_group_input_count))
end sub

'' Count actual address observations independently of any consumer. The
'' existing kind/type/operand/temporary fields remain the only value inputs.
sub fbSemanticModelPointerAddressCounts()
	if( fbSemanticModelFullEnabled() = FALSE ) then exit sub
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + _
		fbSemanticModelNumber(fbSemanticModelSymbolId(@symbGetGlobalNamespc())) + TABCHAR + _
		"parsed-pointer-address-count:" + fbSemanticModelNumber(fbSemanticModelModuleIdentity()) + TABCHAR + _
		fbSemanticModelNumber(semantic_pointer_address_input_count))
end sub

'' end of tooling/semantic-expressions.bas
