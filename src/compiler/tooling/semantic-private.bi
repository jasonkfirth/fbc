'' Project: FreeBASIC compiler - semantic sidecar
'' File: tooling/semantic-private.bi
'' Purpose: Share the exporter contract between its serialization modules.
'' Responsibilities: Expose checked staging, identities, and metadata traversal.
'' This file intentionally does NOT contain: parser or backend interfaces.

#include once "core/fbint.bi"
#include once "tooling/semantic-type-abi.bi"
#include once "ast/ast.bi"
#include once "tooling/semantic-hooks.bi"
#include once "lexer/lex.bi"

'' The exporters also build independently for the native guard tests.
'' Keep these two stateless checks here so each uses the same limits
'' and recovery sentinel without linking the complete serializer.
const FB_SEM_TABLE_INITIAL = 128
const FB_SEM_SMALL_TABLE_INITIAL = 64
private const SEMANTIC_MODEL_GROWTH = 2

'' Callers check their record limit before appending. Clamp the last
'' growth step before multiplying, including on 32-bit hosts.
private function fbSemanticModelNextCapacity( byval capacity as integer, byval maximum as integer, _
	byval initial as integer = FB_SEM_TABLE_INITIAL ) as integer
	assert( (capacity >= 0) and (maximum > 0) and (initial > 0) )
	if( capacity = 0 ) then return iif( initial < maximum, initial, maximum )
	if( capacity > maximum \ SEMANTIC_MODEL_GROWTH ) then return maximum
	return capacity * SEMANTIC_MODEL_GROWTH
end function

'' An unresolved symbol may be absent. The recovery sentinel is distinct
'' from NULL and cannot be exported as a native symbol.
private function fbSemanticModelInvalidSymbol( byval sym as FBSYMBOL ptr ) as integer
	return sym = cast( FBSYMBOL ptr, INVALID )
end function

declare function fbSemanticModelFullEnabled( ) as integer
declare function fbSemanticModelTypedExpressionsEnabled( ) as integer
declare function fbSemanticModelMacroProvenanceEnabled( ) as integer
declare sub fbSemanticModelResetContext( )
declare function fbSemanticModelNextDetailIdentity( ) as longint
declare function fbSemanticModelModuleIdentity( ) as longint
declare sub fbSemanticModelBindContext( byref domain as const string, byval identity as longint )
declare function fbSemanticModelNumber( byval value as longint ) as string

declare sub fbSemanticModelExportSelectedExpression(byval expr as ASTNODE ptr, byref anchor as LEX_LOCATION)
declare function fbSemanticModelEscape( byref value as const string ) as string
declare sub fbSemanticModelAppendDetail( byref value as string )
declare sub fbSemanticModelAppendProvenance( byref value as const string )
declare sub fbSemanticModelQueueParserProvenance( byref value as const string )
declare sub fbSemanticModelFail( )
declare sub fbSemanticModelFailAt( byref reason as const string )
declare sub fbSemanticModelMarkSourceRemapped( byval depth as integer )
declare function fbSemanticModelClaimWideLiteralPrefix( byval sym as FBSYMBOL ptr ) as integer
declare function fbSemanticModelNextVisit( ) as ulongint
declare function fbSemanticModelVisitSymbol _
	( byval sym as FBSYMBOL ptr, byval visit as ulongint ) as integer
declare function fbSemanticModelSymbolOrigin( byval sym as FBSYMBOL ptr ) as string
declare function fbSemanticModelDeclarationName( byval sym as FBSYMBOL ptr ) as string
declare function fbSemanticModelParameterVariable _
	( byval param as FBSYMBOL ptr, byval variables_live as integer ) as longint
declare function fbSemanticModelTypeKind( byval sym as FBSYMBOL ptr ) as string
declare function fbSemanticModelOperatorCode( byval op as integer ) as string
'' The serializer pushes children in reverse visit order. Control flow
'' records left and right directly, and links the remaining call actions
'' in a separate list for evaluation before or after the call.
enum SEMANTIC_FLOW_EDGE
	FLOW_ROOT
	FLOW_LEFT
	FLOW_RIGHT
	FLOW_COPYBACK
	FLOW_PROFILE_BEGIN
	FLOW_PROFILE_END
end enum

declare sub fbSemanticModelExportFlow( byval phase as longint )
declare sub fbSemanticModelFlowNode( byval node as ASTNODE ptr, byval identity as longint, byval parent as longint, byval edge as SEMANTIC_FLOW_EDGE )
declare function fbSemanticModelPhaseBegin( byval proc as FBSYMBOL ptr, byref phase as const string, byval emitted as integer ) as longint
declare sub fbSemanticModelPhaseEnd( )
declare sub fbSemanticModelExportType( byref domain as const string, byval identity as longint, byval dtype as integer, byval subtype as FBSYMBOL ptr, byval storage_bytes as longint = 0, byref role as const string = "value" )
declare function fbSemanticModelTypeFact( byref domain as const string, byval identity as longint, byval dtype as integer, byval subtype as FBSYMBOL ptr, byval storage_bytes as longint = 0, byref role as const string = "value" ) as string
declare function fbSemanticModelKnownStorageBytes( byval expr as ASTNODE ptr ) as longint
declare sub fbSemanticModelExportVariable( byval sym as FBSYMBOL ptr )
declare sub fbSemanticModelExportContext( byref filename as string )
declare sub fbSemanticModelExportInitializer _
	( byval sym as FBSYMBOL ptr, byval root as ASTNODE ptr, _
	  byref kind as const string )
declare sub fbSemanticModelExportSymbols _
	( byval head as FBSYMBOL ptr )
declare sub fbSemanticModelExportNodeDetails _
	( byval node as ASTNODE ptr, byval nodeid as longint )
declare function fbSemanticModelExportTree _
	( byval root as ASTNODE ptr, byval parentid as longint, _
	  byref next_node_id as longint, byval source_line as integer, _
	  byval filename as zstring ptr, byval statement_id as longint = 0 ) as longint
declare sub fbSemanticModelExportValue _
	( byref domain as const string, byval identity as longint, _
	  byval dtype as integer, byval value as FBVALUE ptr )
'' Counted input includes any embedded zero units in decoded literals.
declare function fbSemanticModelWideText _
	( byval text as const wstring ptr, byval units as integer ) as string
declare function fbSemanticModelFormatValue _
	( byval dtype as integer, byval value as FBVALUE ptr, _
	  byref value_kind as string, byref value_text as string ) as integer

'' end of tooling/semantic-private.bi
