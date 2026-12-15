'' Project: FreeBASIC compiler - semantic expression associations
'' File: tooling/semantic-expressions.bi
'' Purpose: Associate parser-selected expression identities with surviving ASTs.
'' Responsibilities: Define checked module-lifetime expression/node observations.
'' This file intentionally does NOT contain: expression parsing or graph inference.

#ifndef __FB_SEMANTIC_EXPRESSIONS_BI__
#define __FB_SEMANTIC_EXPRESSIONS_BI__

#include once "ast/ast.bi"
#include once "lexer/lex.bi"
#include once "tooling/semantic-compare-contracts.bi"
#include once "tooling/semantic-collection-empty.bi"
#include once "tooling/semantic-constructor-string.bi"
#include once "tooling/semantic-index-conversion.bi"


const FB_SEM_GROUP_EQ = 1
const FB_SEM_GROUP_GT = 2
const FB_SEM_GROUP_INDEX = 4
const FB_SEM_GROUP_OPTIONAL = 8
const FB_SEM_GROUP_MASK = FB_SEM_GROUP_EQ or FB_SEM_GROUP_GT or FB_SEM_GROUP_INDEX or FB_SEM_GROUP_OPTIONAL

declare sub fbSemanticModelExportSubscriptReplacementCount( )
declare sub fbSemanticModelRetainCallReceiverType(byval reference as longint, byval dtype as integer)
declare sub fbSemanticModelRetainCallReceiver _
    ( byval reference as longint, byval receiver as FBSYMBOL ptr )
declare sub fbSemanticModelSubscriptReplacement _
    ( byval pointer_expr as ASTNODE ptr, byval index_expr as ASTNODE ptr, _
      byval pointer_id as longint, byval index_id as longint )

declare function fbSemanticModelContainerDataPointerCandidate _
    ( byval receiver_expr as ASTNODE ptr, byval indexer as FBSYMBOL ptr, _
      byval receiver_id as longint, byval index_id as longint ) as string
declare sub fbSemanticModelContainerDataPointerResult(byval result as ASTNODE ptr, byref payload as string, _
    byval receiver_id as longint, byval index_id as longint)
declare sub fbSemanticModelExportContainerDataPointerCount( )

declare sub fbSemanticModelResetExpressions( )

const FB_SEM_LITERAL_CONSTANT = 1
const FB_SEM_LITERAL_STATIC = 2
const FB_SEM_LITERAL_VARIABLE = 3
declare function fbSemanticModelBeginLiteralInitializer(byval kind as integer) as integer
declare sub fbSemanticModelEndLiteralInitializer(byval scope_id as integer, byval subject as FBSYMBOL ptr)

declare sub fbSemanticModelExplicitConstruction _
	( byval owner_type as FBSYMBOL ptr, byval selected as ASTNODE ptr, byref source as LEX_LOCATION )
declare sub fbSemanticModelAttachExpression(byval node as ASTNODE ptr, byval identity as longint)
declare sub fbSemanticModelTransferExpressionLinks(byval source_node as ASTNODE ptr, byval result_node as ASTNODE ptr)
declare sub fbSemanticModelExportExpressionLinks(byval node as ASTNODE ptr, byval identity as longint)
declare sub fbSemanticModelExportExpressionSource(byval node as ASTNODE ptr, byval identity as longint)
declare sub fbSemanticModelExportBoundExpression(byval node as ASTNODE ptr, byval identity as longint)
declare sub fbSemanticModelExportSizeQuerySources(byval node as ASTNODE ptr, byval identity as longint)
declare function fbSemanticModelExpressionCheckpoint( ) as longint
' These checkpoints enclose one parsed initializer before AST lowering changes its roots.
declare function fbSemanticModelInitializerDetailCheckpoint( ) as longint
'' Keep all three counters from the same parser position together.
type FB_INITIALIZER_CHECKPOINT
	expressions as longint
	bindings as longint
	details as longint
end type
declare function fbSemanticModelInitializerCheckpoint( ) as FB_INITIALIZER_CHECKPOINT
declare sub fbSemanticModelDeclarationInitializer _
	( byval subject as FBSYMBOL ptr, byref kind as const string, _
	  byref before_init as const FB_INITIALIZER_CHECKPOINT, byval root_expression as longint, _
	  byref after_init as const FB_INITIALIZER_CHECKPOINT )
declare sub fbSemanticModelUnevaluatedQuery(byval checkpoint as longint, byref query_kind as const string)
declare function fbSemanticModelCaptureOperands _
	( byval left_expr as ASTNODE ptr, byval right_expr as ASTNODE ptr, byref kind as const string, _
	  byval op as integer, byref source as LEX_LOCATION ) as longint

declare function fbSemanticModelCaptureLogicalStorage _
	( byval left_expr as ASTNODE ptr, byval right_expr as ASTNODE ptr ) as integer
declare sub fbSemanticModelAttachOperands(byval node as ASTNODE ptr, byval identity as longint)
declare sub fbSemanticModelExportOperands(byval node as ASTNODE ptr, byval identity as longint)
declare function fbSemanticModelCaptureCompoundOperands _
	( byval left_expr as ASTNODE ptr, byval right_expr as ASTNODE ptr, byval op as integer, _
	  byref source as LEX_LOCATION ) as longint
declare sub fbSemanticModelCompoundResult(byval result as ASTNODE ptr, byval operands as longint)
declare function fbSemanticModelCompoundTarget(byval operands as longint, byref kind as string) as longint
declare function fbSemanticModelSelectedOperationTarget _
	( byval expression as ASTNODE ptr, byref kind as string, byval assignment_sequence as integer = FALSE ) as longint
declare sub fbSemanticModelSelectedNumericOperands _
	( byval operands as longint, byval left_expr as ASTNODE ptr, byval right_expr as ASTNODE ptr, _
	  byval left_dtype as integer, byval right_dtype as integer )

declare function fbSemanticModelCaptureSelectOperands(byref source as LEX_LOCATION) as longint

declare sub fbSemanticModelSelectedCaseOperands _
	( byval generation as longint, byval left_expr as ASTNODE ptr, byval right_expr as ASTNODE ptr, _
	  byval left_dtype as integer, byval right_dtype as integer, byref kind as const string )

declare function fbSemanticModelSelectOperandSnapshot(byval generation as longint) as string

declare function fbSemanticModelAssignmentSymbol(byval target as ASTNODE ptr) as FBSYMBOL ptr
declare function fbSemanticModelCaptureAssignmentInputs _
	( byval left_expr as ASTNODE ptr, byval right_expr as ASTNODE ptr, byref source as LEX_LOCATION ) as string
declare function fbSemanticModelStatementSite( ) as LEX_LOCATION
declare sub fbSemanticModelAcceptAssignmentInputs _
	( byref inputs as const string, byval selected as ASTNODE ptr, byval op as integer, _
	  byref assignment_kind as const string, byref source as LEX_LOCATION, byval compound_operands as longint = 0, _
	  byval destination as LEX_LOCATION ptr = NULL )
declare sub fbSemanticModelRecordAssignmentInputs _
	( byref inputs as const string, byref assignment_kind as const string, byref code as const string, _
	  byref operation_kind as const string, byval target as longint, byref source as LEX_LOCATION, _
	  byval destination as LEX_LOCATION ptr = NULL )
declare sub fbSemanticModelAssignmentTarget _
	( byval expression_id as longint, byval target as FBSYMBOL ptr, byval dtype as integer, _
	  byval subtype as FBSYMBOL ptr, byref assignment_kind as const string )
declare sub fbSemanticModelArrayInitializer _
	( byval expression_id as longint, byval target as FBSYMBOL ptr, _
	  byval dimension as integer, byref input_kind as const string )
declare sub fbSemanticModelParameterDefault _
	( byval parameter as FBSYMBOL ptr, byval expression_id as longint )
declare sub fbSemanticModelStringInitializer _
	( byval expression_id as longint, byval target as FBSYMBOL ptr, byval dtype as integer, byval initializer as ASTNODE ptr )

declare sub fbSemanticModelStringInitializerCopy(byval initializer as ASTNODE ptr, byval is_static as integer)
declare sub fbSemanticModelExportStringInitializerCopies( )

declare sub fbSemanticModelSizeQuery _
	( byval expression_id as longint, byval dtype as integer, _
	  byval subtype as FBSYMBOL ptr, byval operand_id as longint, _
	  byref query_kind as const string, byref input_kind as const string )

declare sub fbSemanticModelPointerAddress _
	( byval result as ASTNODE ptr, byval operand_id as longint, byval dtype as integer, _
	  byval subtype as FBSYMBOL ptr, byval temporary_input as integer, byref address_kind as const string )
declare function fbSemanticModelAddressIsTemporary(byval node as ASTNODE ptr) as integer
declare sub fbSemanticModelPointerDereference _
	( byval result as ASTNODE ptr, byval operand_id as longint, byval dereferences as integer )
declare sub fbSemanticModelPointerIndex _
	( byval result as ASTNODE ptr, byval operand_id as longint, byval index_id as longint )
declare sub fbSemanticModelArraySubscripts _
	( byval result as ASTNODE ptr, byval array_symbol as FBSYMBOL ptr, _
	  indices() as longint, selected_indices() as longint, byval rank as integer, _
	  byref source_start as LEX_LOCATION, byval nonphysical_start as longint, _
	  byval receiver_id as longint = 0 )
declare function fbSemanticModelArrayReceiver _
	( byval array_symbol as FBSYMBOL ptr, byval receiver as ASTNODE ptr ) as longint
declare sub fbSemanticModelArrayStoragePrefix _
	( byval result as ASTNODE ptr, byval array_symbol as FBSYMBOL ptr, _
	  byval receiver_id as longint, byref source_start as LEX_LOCATION, _
	  byval nonphysical_start as longint )
declare function fbSemanticModelArrayStorageInput _
	( byval result as ASTNODE ptr, byval array_symbol as FBSYMBOL ptr ) as longint
declare function fbSemanticModelSelectedArrayIndex _
	( byval expr as ASTNODE ptr, byref source_start as LEX_LOCATION, byref source_end as LEX_LOCATION, _
	  byval nonphysical_start as longint, byval nonphysical_end as longint ) as longint
declare sub fbSemanticModelArrayBound _
	( byval result as ASTNODE ptr, byval array_symbol as FBSYMBOL ptr, byval tk as integer, _
	  byval original_dimension as longint, byval selected_dimension as longint, _
	  byref source_start as LEX_LOCATION, byval nonphysical_start as longint, _
	  byval receiver_id as longint = 0 )
declare function fbSemanticModelPointerIndexPrefix _
	( byval expr as ASTNODE ptr, byref source_start as LEX_LOCATION, _
	  byval nonphysical_tokens as longint ) as longint
declare sub fbSemanticModelNewStorage _
	( byval temporary as FBSYMBOL ptr, byval dtype as integer, byval subtype as FBSYMBOL ptr, _
	  byval elements as ASTNODE ptr, byval do_clear as integer, byval is_array as integer, _
	  byval placement as ASTNODE ptr )
declare sub fbSemanticModelDeleteStorage(byval operand as ASTNODE ptr, byval is_array as integer)

declare function fbSemanticModelFileTransferInput( byval operand as ASTNODE ptr ) as longint
declare sub fbSemanticModelFileTransfer _
	( byval call_expr as ASTNODE ptr, byval operand_id as longint, _
	  byref transfer_kind as const string, byval is_array as integer )

declare function fbSemanticModelOriginalExpression _
	( byval operand as ASTNODE ptr, byref source_start as LEX_LOCATION, _
	  byval nonphysical_tokens_at_start as longint, byref source_end as LEX_LOCATION, _
	  byval nonphysical_tokens_at_end as longint ) as longint
declare sub fbSemanticModelStringIntrinsic _
	( byval result as ASTNODE ptr, byref kind as const string, byval count as integer, _
	  arguments() as longint, byval is_any as integer, byref source_start as LEX_LOCATION, _
	  byval nonphysical_start as longint )

#endif

'' end of tooling/semantic-expressions.bi
