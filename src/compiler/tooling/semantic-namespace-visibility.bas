'' Project: FreeBASIC compiler - semantic namespace visibility
'' File: tooling/semantic-namespace-visibility.bas
'' Purpose: Retain source import order and native relationship lifetime.
'' Responsibilities: Copy live identities, observe applied chains and order import lifetimes.
'' Ownership: Visibility reset deletes the import records for this module.
''            The symbol table owns the namespaces themselves.
'' This file intentionally does NOT contain: independent resolution or inferred global visibility.

#include once "tooling/semantic-private.bi"
#include once "tooling/semantic-lookup.bi"
#include once "tooling/semantic-namespace-visibility.bi"
#include once "tooling/semantic-constructs.bi"
#include once "tooling/semantic-source.bi"
#include once "tooling/semantic-coordinates.bi"
#include once "tooling/semantic-macros.bi"

'' Imports live until module reset, even after their native symbols disappear.
'' Chain array indexes by semantic symbol ID. Growing the array preserves the
'' creation order used to pair each removal with its original import.
private type SEMANTIC_NAMESPACE_IMPORT
	symbol_id as longint
	next_import as long
	removed as integer
end type

'' Match the reader's source-event bound. The staging budget also bounds
'' total output. Four thousand buckets keep ordinary import sets inexpensive.
private const NAMESPACE_VISIBILITY_LIMIT = 1000000
private const NAMESPACE_VISIBILITY_BUCKETS = 4096
private const INITIAL_IMPORTS = 32
private dim shared as long namespace_heads(0 to NAMESPACE_VISIBILITY_BUCKETS - 1)
private dim shared as SEMANTIC_NAMESPACE_IMPORT namespace_imports()
private dim shared as longint namespace_using_count, namespace_import_count, namespace_remove_count, namespace_refresh_count
private dim shared as longint namespace_active_using, namespace_using_import_start, namespace_active_refresh
private dim shared as longint namespace_refresh_import_start
private dim shared as longint namespace_binding_count
private dim shared as longint namespace_applied_count, namespace_candidate_count, namespace_event_count

sub fbSemanticModelResetNamespaceVisibility( )
	if( namespace_import_count > 0 ) then
		erase namespace_imports
		erase namespace_heads
	end if
	namespace_using_count = 0
	namespace_import_count = 0
	namespace_remove_count = 0
	namespace_refresh_count = 0
	namespace_active_using = 0
	namespace_using_import_start = 0
	namespace_active_refresh = 0
	namespace_refresh_import_start = 0
	namespace_binding_count = 0
	namespace_applied_count = 0
	namespace_candidate_count = 0
	namespace_event_count = 0
end sub

private function hNext( byref count as longint ) as longint
	if( count >= NAMESPACE_VISIBILITY_LIMIT ) then
		fbSemanticModelFailAt("namespace visibility observation limit exceeded")
		return 0
	end if
	count += 1
	return count
end function

private sub hProperty( byref key as const string, byref value as const string )
	dim as longint event_id = hNext(namespace_event_count)
	if( event_id = 0 ) then exit sub
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + _
		fbSemanticModelNumber(fbSemanticModelSymbolId(@symbGetGlobalNamespc( ))) + TABCHAR + _
		"namespace-event:" + fbSemanticModelNumber(event_id) + TABCHAR + fbSemanticModelEscape(key))
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + _
		fbSemanticModelNumber(fbSemanticModelSymbolId(@symbGetGlobalNamespc( ))) + TABCHAR + _
		key + TABCHAR + fbSemanticModelEscape(value))
end sub

private function hObservationContext( ) as string
	return fbSemanticModelNumber(fbSemanticModelCurrentStatement( )) + TABCHAR + _
		fbSemanticModelNumber(fbSemanticModelCurrentSource( )) + TABCHAR + _
		fbSemanticModelNumber(fbSemanticModelCurrentCompound( ))
end function

/'
	A cached identifier chain can be populated speculatively while reading
	A.Member. Only its parser request, or an explicit qualified lookup, is
	evidence that a native name search was applied. Record every request,
	including an empty chain, and preserve every import candidate. Candidate
	presence is conservative: later overload filtering may choose another one.

	The model owns copied IDs only. Iterating the live chain here consumes no
	chain-pool entries and returns the same pointer used by the parser.
'/
function fbSemanticModelNamespaceLookupApplied _
	( byval chain_ as FBSYMCHAIN ptr, byref kind as const string ) as FBSYMCHAIN ptr
	function = chain_
	if( fbSemanticModelFullEnabled( ) = FALSE ) then exit function
	if( (lex.ctx = NULL) orElse lex.ctx->semantic_probe ) then exit function
	if( fbSemanticModelModuleIdentity( ) = 0 ) then exit function
	dim as longint native_lookup
	if( kind = "parser-token" ) then
		native_lookup = lex.ctx->head->semantic_lookup
	else
		native_lookup = fbSemanticModelLastLookup( )
	end if
	dim as longint identity = hNext(namespace_applied_count)
	dim as longint count = 0
	if( identity = 0 ) then exit function
	dim as FBSYMCHAIN ptr item = chain_
	while( item <> NULL )
		if( (item->sym = NULL) orelse (count >= CHAINPOOL_SIZE) ) then
			fbSemanticModelFailAt("applied namespace chain exceeds its native bounds")
			exit function
		end if
		count += 1
		if( hNext(namespace_candidate_count) = 0 ) then exit function
		hProperty("namespace-applied-candidate:" + fbSemanticModelNumber(identity) + ":" + _
			fbSemanticModelNumber(count), fbSemanticModelNumber(fbSemanticModelSymbolId(item->sym)) + _
			TABCHAR + fbSemanticModelNumber(abs(item->isimport <> FALSE)))
		item = item->next
	wend
	hProperty("namespace-applied-chain:" + fbSemanticModelNumber(identity), kind + TABCHAR + _
		fbSemanticModelNumber(native_lookup) + TABCHAR + hObservationContext( ) + TABCHAR + fbSemanticModelNumber(count))
end function

function fbSemanticModelUsingBegin _
	( byval ns as FBSYMBOL ptr, byref first as LEX_LOCATION, byref last as LEX_LOCATION, _
	  byval first_nonphysical as longint, byval last_nonphysical as longint, _
	  byval first_binding as longint, byval last_binding as longint ) as longint
	if( fbSemanticModelFullEnabled( ) = FALSE ) then return 0
	if( (namespace_active_using <> 0) orelse (namespace_active_refresh <> 0) orelse (ns = NULL) ) then
		fbSemanticModelFailAt("overlapping or missing USING observation")
		return 0
	end if
	dim as FBSYMBOLTB ptr table = symbGetCurrentSymTb( )
	if( (table = NULL) orelse (fbSemanticModelCurrentStatement( ) = 0) orelse _
	    (fbSemanticModelCurrentSource( ) = 0) orelse (ns->class <> FB_SYMBCLASS_NAMESPACE) ) then
		fbSemanticModelFailAt("USING observation has no accepted parser context")
		return 0
	end if
	dim as longint identity = hNext(namespace_using_count)
	if( identity = 0 ) then return 0
	namespace_active_using = identity
	namespace_using_import_start = namespace_import_count
	if( first_binding > last_binding ) then
		first_binding = 0
		last_binding = 0
	end if
	dim as string role = "namespace-using:" + fbSemanticModelNumber(identity)
	dim as string spelling = "written"
	if( (first_nonphysical <> last_nonphysical) or (first.is_physical = FALSE) or (last.is_physical = FALSE) ) then spelling = "expanded"
	hProperty(role, hObservationContext( ) + TABCHAR + fbSemanticModelNumber(fbSemanticModelSymbolId(table->owner)) + _
		TABCHAR + fbSemanticModelNumber(fbSemanticModelSymbolId(symbGetCurrentNamespc( ))) + _
		TABCHAR + fbSemanticModelNumber(fbSemanticModelSymbolId(ns)) + TABCHAR + _
		fbSemanticModelNumber(first_binding) + TABCHAR + fbSemanticModelNumber(last_binding) + TABCHAR + spelling)
	dim as LEX_LOCATION observed_first = first
	if( spelling = "expanded" ) then observed_first.is_physical = FALSE
	fbSemanticModelExportCoordinates("source-context", fbSemanticModelCurrentSource( ), role, observed_first, last)
	return identity
end function

sub fbSemanticModelUsingEnd( byval identity as longint, byval native_result as integer )
	if( identity = 0 ) then exit sub
	if( identity <> namespace_active_using ) then
		fbSemanticModelFailAt("USING observation closes another request")
		exit sub
	end if
	hProperty("namespace-using-result:" + fbSemanticModelNumber(identity), _
		fbSemanticModelNumber(abs(native_result <> FALSE)) + TABCHAR + _
		fbSemanticModelNumber(namespace_import_count - namespace_using_import_start))
	namespace_active_using = 0
end sub

private function hImport( byval imported as FBSYMBOL ptr, byref origin as const string ) as longint
	if( (imported = NULL) orElse (imported->class <> FB_SYMBCLASS_NSIMPORT) ) then
		fbSemanticModelFailAt("invalid native namespace import")
		return 0
	end if
	dim as longint symbol_id = fbSemanticModelSymbolId(imported)
	if( symbol_id <= 0 ) then return 0
	dim as integer bucket = cint(symbol_id mod NAMESPACE_VISIBILITY_BUCKETS)
	dim as long item = namespace_heads(bucket)
	while( item <> 0 )
		with namespace_imports(item)
			if( .symbol_id = symbol_id ) then return item
			item = .next_import
		end with
	wend
	dim as longint identity = hNext(namespace_import_count)
	if( identity = 0 ) then return 0
	if( identity > ubound(namespace_imports) ) then
		dim as integer capacity = ubound(namespace_imports) * 2
		if( capacity < INITIAL_IMPORTS ) then capacity = INITIAL_IMPORTS
		if( capacity > NAMESPACE_VISIBILITY_LIMIT ) then capacity = NAMESPACE_VISIBILITY_LIMIT
		redim preserve namespace_imports(1 to capacity)
		if( ubound(namespace_imports) < identity ) then
			fbSemanticModelFailAt("namespace import observation allocation failed")
			return 0
		end if
	end if
	item = clng(identity)
	namespace_imports(item).symbol_id = symbol_id
	namespace_imports(item).next_import = namespace_heads(bucket)
	namespace_heads(bucket) = item
	dim as longint owner = 0
	if( imported->symtb <> NULL ) then owner = fbSemanticModelSymbolId(imported->symtb->owner)
	'' The import's lexical table owns removal. exp_ns instead owns the native
	'' namespace import list; procedure/block USING can therefore have distinct
	'' lexical and lookup owners. Neither one alone implies global visibility.
	fbSemanticModelExportSymbolDetails(imported)
	hProperty("namespace-import:" + fbSemanticModelNumber(identity), fbSemanticModelNumber(symbol_id) + TABCHAR + _
		fbSemanticModelNumber(fbSemanticModelSymbolId(imported->nsimp.imp_ns)) + TABCHAR + _
		fbSemanticModelNumber(fbSemanticModelSymbolId(imported->nsimp.exp_ns)) + TABCHAR + _
		fbSemanticModelNumber(owner) + TABCHAR + fbSemanticModelNumber(namespace_active_using) + TABCHAR + _
		fbSemanticModelNumber(namespace_active_refresh) + TABCHAR + hObservationContext( ) + TABCHAR + origin)
	return identity
end function

sub fbSemanticModelNamespaceImportAdded( byval imported as FBSYMBOL ptr )
	if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	hImport(imported, "created")
end sub

sub fbSemanticModelNamespaceImportRemoved( byval imported as FBSYMBOL ptr, byval hashonly as integer )
	if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	'' Some compiler-initialized relationships can predate module capture.
	'' Snapshot those before removal without inventing an earlier creation.
	dim as longint identity = hImport(imported, "preexisting")
	if( identity = 0 ) then exit sub
	if( namespace_imports(identity).removed ) then
		fbSemanticModelFailAt("namespace import removed twice")
		exit sub
	end if
	namespace_imports(identity).removed = TRUE
	namespace_remove_count += 1
	hProperty("namespace-import-remove:" + fbSemanticModelNumber(identity), _
		hObservationContext( ) + TABCHAR + fbSemanticModelNumber(abs(hashonly <> FALSE)))
end sub

sub fbSemanticModelNamespaceRefresh( byval ns as FBSYMBOL ptr, byval entering as integer )
	if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( entering ) then
		if( (namespace_active_refresh <> 0) orelse (namespace_active_using <> 0) orelse (ns = NULL) ) then
			fbSemanticModelFailAt("overlapping namespace refresh observation")
			exit sub
		end if
		namespace_active_refresh = hNext(namespace_refresh_count)
		if( namespace_active_refresh = 0 ) then exit sub
		namespace_refresh_import_start = namespace_import_count
		hProperty("namespace-refresh:" + fbSemanticModelNumber(namespace_active_refresh), _
			fbSemanticModelNumber(fbSemanticModelSymbolId(ns)) + TABCHAR + hObservationContext( ))
	else
		if( namespace_active_refresh = 0 ) then
			fbSemanticModelFailAt("namespace refresh has no opening")
			exit sub
		end if
		hProperty("namespace-refresh-result:" + fbSemanticModelNumber(namespace_active_refresh), _
			fbSemanticModelNumber(namespace_import_count - namespace_refresh_import_start))
		namespace_active_refresh = 0
	end if
end sub

sub fbSemanticModelBindingScopeContext( byval binding as longint )
	if( fbSemanticModelFullEnabled( ) = FALSE ) then exit sub
	if( (binding <= 0) or (hNext(namespace_binding_count) = 0) ) then
		fbSemanticModelFailAt("binding scope context has no source occurrence")
		exit sub
	end if
	dim as FBSYMBOLTB ptr table = symbGetCurrentSymTb( )
	dim as FBHASHTB ptr hash_table = symbGetCurrentHashTb( )
	dim as longint lexical = 0, lookup_hash = 0
	if( table <> NULL ) then lexical = fbSemanticModelSymbolId(table->owner)
	if( hash_table <> NULL ) then lookup_hash = fbSemanticModelSymbolId(hash_table->owner)
	'' Capture the parser's live context, not the selected symbol's owner.
	'' Qualified lookup and WITH/member receivers remain separate facts. In
	'' particular, a procedure table does not become a lookup namespace.
	hProperty("namespace-binding:" + fbSemanticModelNumber(binding), hObservationContext( ) + TABCHAR + _
		fbSemanticModelNumber(lexical) + TABCHAR + _
		fbSemanticModelNumber(fbSemanticModelSymbolId(symbGetCurrentNamespc( ))) + TABCHAR + _
		fbSemanticModelNumber(lookup_hash))
end sub

sub fbSemanticModelFinishNamespaceVisibility( byval commit as integer )
	if( commit and fbSemanticModelFullEnabled( ) ) then
		if( (namespace_active_using <> 0) orelse (namespace_active_refresh <> 0) ) then
			fbSemanticModelFailAt("namespace visibility observation remains open")
		end if
		for identity as longint = 1 to namespace_import_count
			hProperty("namespace-import-state:" + fbSemanticModelNumber(identity), _
				iif(namespace_imports(identity).removed, "removed", "retained"))
		next
		hProperty("namespace-visibility-counts:" + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )), _
			fbSemanticModelNumber(namespace_using_count) + TABCHAR + fbSemanticModelNumber(namespace_import_count) + _
			TABCHAR + fbSemanticModelNumber(namespace_remove_count) + TABCHAR + fbSemanticModelNumber(namespace_refresh_count))
		hProperty("namespace-applied-count:" + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )), _
            fbSemanticModelNumber(namespace_applied_count) + TABCHAR + fbSemanticModelNumber(namespace_candidate_count))
		hProperty("namespace-binding-count:" + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )), _
			fbSemanticModelNumber(namespace_binding_count))
	end if
	if( commit and fbSemanticModelFullEnabled( ) ) then
		fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + _
			fbSemanticModelNumber(fbSemanticModelSymbolId(@symbGetGlobalNamespc( ))) + TABCHAR + _
			"namespace-event-count:" + fbSemanticModelNumber(fbSemanticModelModuleIdentity( )) + TABCHAR + _
			fbSemanticModelNumber(namespace_event_count))
	end if
	fbSemanticModelResetNamespaceVisibility( )
end sub

'' end of tooling/semantic-namespace-visibility.bas
