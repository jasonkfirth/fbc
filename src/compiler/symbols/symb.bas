'' Project: FreeBASIC compiler - symbol and type model
'' -----------------------------------------
''
'' File: symbols/symb.bas
''
'' Purpose:
''
''     Own symbol tables and resolve declarations, lookups, scopes, and
''     visibility.
''
'' Responsibilities:
''
''     - maintain the symbol family described below and its ownership
''     - resolve identity, visibility, types, layout, or ABI metadata
''
'' This file intentionally does NOT contain:
''
''     - token scanning or instruction text emission
''

'' symbol table core module
''
'' chng: sep/2004 written [v1ctor]


#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "tooling/semantic-resolution.bi"
#include once "tooling/semantic-lookup.bi"
#include once "tooling/semantic-filters.bi"
#include once "tooling/semantic-default-types.bi"
#include once "tooling/semantic-hooks.bi"
#include once "tooling/semantic-diagnostics.bi"
#include once "tooling/semantic-link.bi"
#include once "parser/parser.bi"
#include once "support/containers/hash.bi"
#include once "support/containers/list.bi"
#include once "support/containers/pool.bi"

declare sub         symbDelGlobalTb     ( )

declare sub         symbKeywordInit     ( )

declare sub         symbDefineInit      ( byval ismain as integer )

declare sub         symbDefineEnd       ( )

declare sub         symbFwdRefInit      ( )

declare sub         symbFwdRefEnd       ( )

declare sub         symbVarInit         ( )

declare sub         symbVarEnd          ( )

declare sub         symbProcInit        ( )

declare sub         symbProcEnd         ( )

declare sub         symbMangleInit      ( )

declare sub         symbMangleEnd       ( )

declare sub         symbCompInit        ( )

declare sub         symbCompEnd         ( )

declare sub         symbCompRTTIInit    ( )

declare sub         symbCompRTTIEnd     ( )

declare sub         symbKeywordConstsInit ( )

declare sub         symbKeywordTypeInit ( )

declare function hGetNamespacePrefix( byval sym as FBSYMBOL ptr ) as string

'' options when looking up symbols
enum FB_SYMBLOOKUPOPT
	FB_SYMBLOOKUPOPT_NONE          = &h00000000
	FB_SYMBLOOKUPOPT_PARENTS       = &h00000001  '' only search in parents and return inherited symbols
end enum

'' The symbol manager owns the namespace tree and lookup tables.
'' symbInitSymbols() starts each module with a fresh global namespace.
	dim shared as SYMBCTX symb

	dim shared as integer deftypeTB( 0 to (asc("_" ) - asc( "A" ) + 1) - 1 )

''::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::
'' init/end
''::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::

'':::::
sub symbHashTbInit( byref hashtb as FBHASHTB, byval owner as FBSYMBOL ptr, byval nodes as integer )
	hashtb.owner = owner
	hashtb.prev = NULL
	hashtb.next = NULL
	'' Unscoped enums can use their parent's name lookup without
	'' allocating a second hash table for their constants.
	if( nodes = 0 ) then
		clear( hashtb.tb, 0, sizeof( hashtb.tb ) )
	else
		hashInit( @hashtb.tb, nodes )
	end if
end sub

sub symbInitSymbols static

	'' symbols list
	listInit( @symb.symlist, FB_INITSYMBOLNODES, len( FBSYMBOL ), LIST_FLAGS_NOCLEAR )

	'' symbol id string pool
	poolInit( @symb.namepool, FB_INITSYMBOLNODES \ 8, FB_MAXNAMELEN\8+1, FB_MAXNAMELEN+1 )

	symb.chainpoolhead = 0

	'' namespace extension's list
	listInit( @symb.nsextlist, FB_INITSYMBOLNODES \ 16, len( FBNAMESPC_EXT ), LIST_FLAGS_CLEAR )

	'' global namespace - not complete, just a mock symbol
	symb.globnspc.class = FB_SYMBCLASS_NAMESPACE
	symb.globnspc.scope = FB_MAINSCOPE

	with symb.globnspc.nspc
		symbSymbTbInit( .ns.symtb, @symb.globnspc )
		symbHashTbInit( .ns.hashtb, @symb.globnspc, FB_INITSYMBOLNODES )
		.ns.ext = symbCompAllocExt( )
	end with

	''
	symb.namespc = @symb.globnspc
	symb.symtb = @symb.globnspc.nspc.ns.symtb
	symb.hashtb = @symb.globnspc.nspc.ns.hashtb

	''
	symb.hashlist.head = NULL
	symb.hashlist.tail = NULL

	symbHashListAdd( symb.hashtb )

	'' import (USING) shared hash/list
	hashInit( @symb.imphashtb, FB_INITSYMBOLNODES )
	listInit( @symb.imphashlist, FB_INITSYMBOLNODES \ 2, len( FBSYMCHAIN ), LIST_FLAGS_NOCLEAR )

	''
	symb.lastlbl = NULL

	symbDataInit( )

end sub

'':::::
private sub hInitDefTypeTb
	dim as integer dtype, i

	if( fbLangIsSet( FB_LANG_QB ) ) then
		dtype = FB_DATATYPE_SINGLE
	else
		dtype = FB_DATATYPE_INTEGER
	end if

	''
	for i = 0 to (asc("_")-asc("A")+1)-1
		deftypeTB(i) = dtype
	next

end sub

'':::::
sub symbInit _
	( _
		byval ismain as integer _
	)

	''
	if( symb.inited ) then
		exit sub
	end if

	'' vars, arrays, procs & consts
	symbInitSymbols( )

	''
	symbCompInit( )

	''
	symbMangleInit( )

	'' keywords
	symbKeywordInit( )

	'' defines
	symbDefineInit( ismain )

	'' forward refs
	symbFwdRefInit( )

	'' arrays dim tb
	symbVarInit( )

	''
	symbProcInit( )

	''
	hInitDefTypeTb( )

	''
	symbCompRTTIInit( )

	''
	symbKeywordConstsInit( )

	''
	symbKeywordTypeInit( )

	''
	symb.inited = TRUE

end sub

'':::::
sub symbEnd

	if( symb.inited = FALSE ) then
		exit sub
	end if

	''
	symbDelGlobalTb( )

	symbGetGlobalTb( ).head = NULL
	symbGetGlobalTb( ).tail = NULL
	symb.symtb = NULL

	''
	listEnd( @symb.imphashlist )
	hashEnd( @symb.imphashtb )

	hashEnd( @symb.globnspc.nspc.ns.hashtb.tb )

	''
	symbCompRTTIEnd( )

	''
	symbProcEnd( )

	symbVarEnd( )

	symbFwdRefEnd( )

	symbDefineEnd( )

	symbMangleEnd( )

	symbCompEnd( )

	''
	symbCompFreeExt( symb.globnspc.nspc.ns.ext )

	''
	listEnd( @symb.nsextlist )

	poolEnd( @symb.namepool )

	listEnd( @symb.symlist )

	''
	symb.inited = FALSE

end sub

''::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::
'' add
''::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::

'':::::
function symbIsDefineSet _
	( _
		byval id as const zstring ptr _
	) as integer

	dim as FBHASHTB ptr hashtb = @symbGetGlobalHashTb( )
	dim as FBSYMBOL ptr sym = hashLookupEx( @hashtb->tb, id, hashHash( id ) )

	while( sym )
		if( sym->class = FB_SYMBCLASS_DEFINE ) then
			return TRUE
		end if
		sym = sym->hash.next
	wend

	return FALSE
end function

function symbKeywordIsDisabledCommand _
	( _
		byval tk as integer _
	) as integer

	'' Existing libraries define their own UString type, including forward
	'' aliases that must resolve before its declaration. Let these projects
	'' retain the name without changing native USTRING's default meaning.
	if( tk = FB_TK_USTRING ) then
		return symbIsDefineSet( @"FB_NO_USTRING" )
	end if

	select case as const symbKeywordGetIllegalRedefErr( tk )
	case FB_ERRMSG_ILLEGALGFXLIBCOMMANDREDEF
		return symbIsDefineSet( @"FB_NO_GFXLIB" )

	case FB_ERRMSG_ILLEGALSFXLIBCOMMANDREDEF
		return symbIsDefineSet( @"FB_NO_SFXLIB" )

	case else
		return FALSE
	end select
end function

function symbIsDisabledCommand _
	( _
		byval sym as FBSYMBOL ptr _
	) as integer

	function = FALSE

	if( sym = NULL ) then
		exit function
	end if

	if( symbIsKeyword( sym ) ) then
		function = symbKeywordIsDisabledCommand( sym->key.id )
	elseif( symbIsSfxlibProc( sym ) ) then
		function = symbIsDefineSet( @"FB_NO_SFXLIB" )
	elseif( symbIsGfxlibProc( sym ) ) then
		function = symbIsDefineSet( @"FB_NO_GFXLIB" )
	end if
end function

function symbGetIllegalRedefErr _
	( _
		byval sym as FBSYMBOL ptr _
	) as FB_ERRMSG

	function = FB_ERRMSG_DUPDEFINITION

	if( sym = NULL ) then
		exit function
	end if

	'' A disabled library symbol is no longer the active conflict.  This
	'' matters for names such as BEEP, which also has an always-enabled
	'' system runtime overload.
	if( symbIsDisabledCommand( sym ) ) then
		exit function
	end if

	if( symbIsKeyword( sym ) ) then
		function = symbKeywordGetIllegalRedefErr( sym->key.id )
	elseif( symbIsSfxlibProc( sym ) ) then
		function = FB_ERRMSG_ILLEGALSFXLIBCOMMANDREDEF
	elseif( symbIsGfxlibProc( sym ) ) then
		function = FB_ERRMSG_ILLEGALGFXLIBCOMMANDREDEF
	end if
end function

'':::::
private function hSkipThreadKeyword( byval sym as FBSYMBOL ptr ) as FBSYMBOL ptr
	'' Keyword recognition has its own pass. Ordinary symbol searches must
	'' not let the contextual prefix hide a declaration or imported name.
	while( sym <> NULL andalso symbIsKeyword( sym ) andalso sym->key.id = FB_TK_THREAD )
		sym = sym->hash.next
	wend
	return sym
end function

private function hCanDuplicateConstOrProc _
	( _
		byval head_sym as FBSYMBOL ptr, _
		byval s as FBSYMBOL ptr _
	) as integer

	if( s = NULL ) then return FALSE
	do while( head_sym <> NULL )
		select case as const head_sym->class
		'' only dup allowed are labels and UDTs
		case FB_SYMBCLASS_LABEL, FB_SYMBCLASS_ENUM, _
		     FB_SYMBCLASS_TYPEDEF, FB_SYMBCLASS_FWDREF

		'' struct? only it's not unique
		case FB_SYMBCLASS_STRUCT
			if( symbGetIsUnique( head_sym ) ) then
				return FALSE
			end if

		'' only if the keyword or the rtl-proc has a string suffix
		case FB_SYMBCLASS_KEYWORD, FB_SYMBCLASS_PROC
			'' THREAD is contextual; retain its keyword entry beside user names.
			if( symbIsKeyword( head_sym ) andalso head_sym->key.id = FB_TK_THREAD ) then
				head_sym = head_sym->hash.next
				continue do
			end if

			if( symbIsDisabledCommand( head_sym ) ) then
				head_sym = head_sym->hash.next
				continue do
			end if

			if( env.clopt.lang <> FB_LANG_QB ) then
				return FALSE
			end if

			'' Procedures of the same name must stay on their overload
			'' chain. Only a keyword can use the QB suffix exception below.
			if( symbIsProc( head_sym ) ) then return FALSE

			'' In QB a string keyword can coexist with a non-string suffix.
			if( symbIsSuffixed( s ) ) then
				if( symbGetType( s ) = symbGetType( head_sym ) ) then
					return FALSE
				end if
			else
				if( not typeIsDynamicString( symbGetType( head_sym ) ) ) then
					return FALSE
				end if
			end if

		case else
			return FALSE
		end select

		head_sym = head_sym->hash.next
	loop
	return TRUE

end function

private function hCanDuplicate _
	( _
		byval head_sym as FBSYMBOL ptr, _
		byval s as FBSYMBOL ptr, _
		byref rejected_variable as FBSYMBOL ptr _
	) as integer

	rejected_variable = NULL
	if( s = NULL ) then return FALSE
	if( head_sym = NULL ) then return TRUE

	'' A contextual keyword must not reserve an otherwise unused name.
	'' Keep duplicate keyword registration and all actual user duplicates checked.
	if( s->class <> FB_SYMBCLASS_KEYWORD ) then
		while( symbIsKeyword( head_sym ) andalso head_sym->key.id = FB_TK_THREAD )
			head_sym = head_sym->hash.next
			if( head_sym = NULL ) then return TRUE
		wend
	end if

	select case as const s->class
	'' adding a define?
	case FB_SYMBCLASS_DEFINE
		do
			if( symbIsDisabledCommand( head_sym ) orelse symbCanMacroShadowKeyword( head_sym ) ) then
				head_sym = head_sym->hash.next
				continue do
			end if

			return FALSE
		loop while( head_sym <> NULL )

	'' adding a keyword, namespace, class or field?
	case FB_SYMBCLASS_KEYWORD, FB_SYMBCLASS_NAMESPACE, _
	     FB_SYMBCLASS_CLASS, FB_SYMBCLASS_FIELD

		'' no dups allowed
		return FALSE

	'' struct, enum or typedef?
	case FB_SYMBCLASS_STRUCT, FB_SYMBCLASS_ENUM, _
	     FB_SYMBCLASS_TYPEDEF

		'' note: if it's a struct, we don't have to check if it's unique,
		'' because that will be only set after the symbol is added

		do
			select case as const head_sym->class
			'' anything but a define or themselves is allowed (keywords
			'' (but quirk-keywords) are refused when parsing)
			case FB_SYMBCLASS_DEFINE, FB_SYMBCLASS_NAMESPACE, _
			     FB_SYMBCLASS_STRUCT, FB_SYMBCLASS_ENUM, _
			     FB_SYMBCLASS_TYPEDEF, FB_SYMBCLASS_CLASS, _
			     FB_SYMBCLASS_FIELD

				return FALSE
			end select

			head_sym = head_sym->hash.next
		loop while( head_sym <> NULL )

	'' forward ref?
	case FB_SYMBCLASS_FWDREF

		do
			select case head_sym->class
			'' anything but a define or another forward ref is allowed (keywords
			'' (but quirk-keywords) are refused when parsing)
			case FB_SYMBCLASS_DEFINE, FB_SYMBCLASS_NAMESPACE, _
			     FB_SYMBCLASS_FWDREF, FB_SYMBCLASS_CLASS

				return FALSE

			'' struct? only it's not unique
			case FB_SYMBCLASS_STRUCT
				if( symbGetIsUnique( head_sym ) ) then
					return FALSE
				end if
			end select

			head_sym = head_sym->hash.next
		loop while( head_sym <> NULL )

	'' constant or proc?
	case FB_SYMBCLASS_CONST, FB_SYMBCLASS_PROC
		return hCanDuplicateConstOrProc( head_sym, s )

	'' variable?
	case FB_SYMBCLASS_VAR

		do
			select case as const head_sym->class
			'' allow labels or UDTs as dups
			case FB_SYMBCLASS_LABEL, FB_SYMBCLASS_ENUM, _
			     FB_SYMBCLASS_TYPEDEF, FB_SYMBCLASS_FWDREF

			'' struct? only it's not unique
			case FB_SYMBCLASS_STRUCT
				if( symbGetIsUnique( head_sym ) ) then
					return FALSE
				end if

			'' only if the keyword or the rtl-proc has a string suffix
			case FB_SYMBCLASS_KEYWORD, FB_SYMBCLASS_PROC
				if( symbIsDisabledCommand( head_sym ) ) then
					head_sym = head_sym->hash.next
					continue do
				end if

				'' THREAD is a keyword only for the THREAD LOCAL storage prefix.
				if( symbIsKeyword( head_sym ) andalso _
				    (head_sym->key.id = FB_TK_THREAD) ) then
					head_sym = head_sym->hash.next
					continue do
				end if

				if( env.clopt.lang <> FB_LANG_QB ) then
					return FALSE
				end if

				'' only if it's a RTL function..
				if( symbIsProc( head_sym ) ) then
					if( symbGetIsRTL( head_sym ) = FALSE ) then
						return FALSE
					end if
				end if

				'' In QB a string keyword can coexist with a non-string suffix.
				if( symbIsSuffixed( s ) ) then
					if( symbGetType( s ) = symbGetType( head_sym ) ) then
						return FALSE
					end if
				else
					if( not typeIsDynamicString( symbGetType( head_sym ) ) ) then
						return FALSE
					end if
				end if

			'' allow fields dups, if in a different scope
			case FB_SYMBCLASS_FIELD
				'' same scope?
				if( s->scope = head_sym->scope ) then
					return FALSE
				end if

			'' and other vars if they have different suffixes -- if any
			'' with suffix exist, a suffix-less will not be accepted (and vice-versa)
			case FB_SYMBCLASS_VAR, FB_SYMBCLASS_RESERVED
				'' same scope?
				if( s->scope = head_sym->scope ) then
					if( env.clopt.lang = FB_LANG_FB ) then
						if( head_sym->class = FB_SYMBCLASS_VAR ) then rejected_variable = head_sym
						return FALSE
					end if

					'' same data type?
					if( symbGetType( head_sym ) = symbGetType( s ) ) then
						if( head_sym->class = FB_SYMBCLASS_VAR ) then rejected_variable = head_sym
						return FALSE
					end if

					'' neither has a suffix?
					if( ( symbIsSuffixed( head_sym ) = FALSE ) and ( symbIsSuffixed( s ) = FALSE ) ) then
						if( head_sym->class = FB_SYMBCLASS_VAR ) then rejected_variable = head_sym
						return FALSE
					end if

				end if

			case else
				return FALSE
			end select

			head_sym = head_sym->hash.next
		loop while( head_sym <> NULL )

	'' label?
	case FB_SYMBCLASS_LABEL

		do
			select case as const head_sym->class
			'' anything but a define, keyword or another label is allowed
			case FB_SYMBCLASS_DEFINE, FB_SYMBCLASS_NAMESPACE, _
			     FB_SYMBCLASS_KEYWORD, FB_SYMBCLASS_LABEL, _
			     FB_SYMBCLASS_CLASS

				return FALSE

			'' struct? only it's not unique
			case FB_SYMBCLASS_STRUCT
				if( symbGetIsUnique( head_sym ) ) then
					return FALSE
				end if
			end select

			head_sym = head_sym->hash.next
		loop while( head_sym <> NULL )

	'' param?
	case FB_SYMBCLASS_PARAM

		'' anything allowed, dups are only checked when adding params as variables

	'' reserved?
		exit select
	case FB_SYMBCLASS_RESERVED

		do
			select case as const head_sym->class
			'' only allow if it's in a different scope or namespace
			case FB_SYMBCLASS_DEFINE, FB_SYMBCLASS_NAMESPACE, _
			     FB_SYMBCLASS_VAR, FB_SYMBCLASS_CONST, _
			     FB_SYMBCLASS_RESERVED
				if( (s->scope = head_sym->scope) andalso (symbGetNamespace(s) = symbGetNamespace(head_sym)) ) then
					return FALSE
				end if

			case else
				return FALSE

			end select

			head_sym = head_sym->hash.next
		loop while( head_sym <> NULL )

	end select

	return TRUE

end function

'':::::
'' Preserve the existing duplicate-check interface. Symbol creation also needs
'' the actual conflicting variable for independent compiler observations.
function symbCanDuplicate( byval head_sym as FBSYMBOL ptr, byval s as FBSYMBOL ptr ) as integer
	dim as FBSYMBOL ptr rejected_variable
	return hCanDuplicate(head_sym, s, rejected_variable)
end function

function symbNewSymbol _
	( _
		byval options as FB_SYMBOPT, _
		byval s as FBSYMBOL ptr, _
		byval symtb as FBSYMBOLTB ptr, _
		byval hashtb as FBHASHTB ptr, _
		byval class_ as FB_SYMBCLASS, _
		byval id as const zstring ptr, _
		byval id_alias as const zstring ptr, _
		byval dtype as integer, _
		byval subtype as FBSYMBOL ptr, _
		byval attrib as FB_SYMBATTRIB, _
		byval pattrib as FB_PROCATTRIB _
	) as FBSYMBOL ptr

	dim as integer slen = any, delok = any

	function = NULL

	if( symtb = NULL ) then
		'' same as symbGetCurrentSymTb()
		symtb = symb.symtb

		'' parsing main?
		if( fbIsModLevel( )  ) then
			'' add to global tb, unless it's inside a scope block..
			if( parser.scope = FB_MAINSCOPE ) then
				'' not inside a namespace?
				if( symbIsGlobalNamespc( ) ) then
					'' symb.symbtb is pointing to main's symtb (due the
					'' implicit main function), so it can't be used
					symtb = @symbGetGlobalTb( )
				end if

				attrib and= not FB_SYMBATTRIB_LOCAL
			else
				attrib or= FB_SYMBATTRIB_LOCAL
			end if
		else
			attrib or= FB_SYMBATTRIB_LOCAL
		end if
	end if

	if( hashtb = NULL ) then
		hashtb = symb.hashtb
	end if

	'' An unnamed temporary does not need a hash entry. Resolve the
	'' owning tables before allocating the symbol or either name.
	if( symtb = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return NULL
	end if
	slen = iif( id <> NULL, len( *id ), 0 )
	if( slen = 0 ) then options and= not FB_SYMBOPT_DOHASH
	if( ((options and FB_SYMBOPT_DOHASH) <> 0) andalso (hashtb = NULL) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return NULL
	end if

	'' alloc symbol node?
	delok = FALSE
	if( s = NULL ) then
		delok = TRUE
		s = listNewNode( @symb.symlist )
		fbSemanticModelAllocateSymbol(s)
	elseif( s->semantic_model_identity = 0 ) then
		fbSemanticModelInitializeSymbol(s)
	end if

	''
	s->class = class_
	s->attrib = attrib
	s->pattrib = pattrib
	s->stats = 0
	s->mangling = parser.mangling

	s->typ = dtype
	s->subtype = subtype
	s->typealign = 0

	'' QB quirks
	if( (options and FB_SYMBOPT_UNSCOPE) <> 0 ) then
		if( (parser.currproc->stats and (FB_SYMBSTATS_MAINPROC or _
		                                 FB_SYMBSTATS_MODLEVELPROC)) <> 0 ) then
			s->scope = FB_MAINSCOPE
		else
			s->scope = parser.currproc->scope + 1
		end if
	else
		s->scope = parser.scope
	end if

	'' name
	if( slen > 0 ) then
		s->id.name = poolNewItem( @symb.namepool, slen + 1 ) 'ZstrAllocate( slen )
		if( (options and FB_SYMBOPT_PRESERVECASE) = 0 ) then
			hUcase( id, s->id.name )
		else
			*s->id.name = *id
		end if
	else
		s->id.name = NULL
	end if

	'' alias
	if( id_alias <> NULL ) then
		s->id.alias = ZstrAllocate( len( *id_alias ) )
		*s->id.alias = *id_alias
	else
		s->id.alias = NULL
	end if

	s->id.mangled = NULL

	''
	s->lgt = 0
	s->ofs = 0

	'' add to hash table
	s->hash.tb = hashtb

	if( (options and FB_SYMBOPT_DOHASH) <> 0 ) then
		dim as FBSYMBOL ptr head_sym = any

		s->hash.index = hashHash( s->id.name )

		'' doesn't exist yet?
		head_sym = hashLookupEx( @hashtb->tb, s->id.name, s->hash.index )
		if( head_sym = NULL ) then
			'' add to hash table
			s->hash.item = hashAdd( @hashtb->tb, s->id.name, s, s->hash.index )
			s->hash.prev = NULL
			s->hash.next = NULL

		else
			'' can it be duplicated?
			if( (options and FB_SYMBOPT_NODUPCHECK) = 0 ) then
				dim as FBSYMBOL ptr rejected_variable
				if( hCanDuplicate( head_sym, s, rejected_variable ) = FALSE ) then
					fbSemanticDiagnosticsVariableRejected(rejected_variable, id)
					poolDelItem( @symb.namepool, s->id.name ) 'ZstrFree( s->id.name )
					ZstrFree( s->id.alias )
					ZstrFree( s->id.mangled )
					if( delok ) then
						listDelNode( @symb.symlist, s )
					end if
					exit function
				end if
			end if

			s->hash.item = head_sym->hash.item

			'' add to head so no scope resolution is needed
			dim as FBSYMBOL ptr prev = NULL
			dim as integer addAtHead = TRUE

			'' QB mode?
			if( env.clopt.lang = FB_LANG_QB ) then
				'' keywords must stay at the head
				do while( symbIsKeyword( head_sym ) )
					prev = head_sym
					head_sym = head_sym->hash.next
					if( head_sym = NULL ) then
						exit do
					end if
				loop

				if( prev <> NULL ) then
					prev->hash.next = s
					s->hash.prev = prev
					s->hash.next = head_sym
					if( head_sym <> NULL ) then
						head_sym->hash.prev = s
					end if
					addAtHead = FALSE
				end if
			end if

			if( addAtHead ) then
				head_sym->hash.item->data = s
				head_sym->hash.item->name = s->id.name
				head_sym->hash.prev = s
				s->hash.prev = NULL
				s->hash.next = head_sym
			end if

		end if

	else
		s->hash.item = NULL
		s->hash.prev = NULL
		s->hash.next = NULL
	end if

	'' add to symbol table
	if( symtb->tail <> NULL ) then
		symtb->tail->next = s
	else
		symtb->head = s
	end if

	s->prev = symtb->tail
	s->next = NULL

	s->symtb = symtb

	symtb->tail = s

	s->parent = NULL
	fbSemanticDiagnosticsVariableCreated(s, id)

	'' forward type? add to the back-patch list..
	if( typeGetDtOnly( dtype ) = FB_DATATYPE_FWDREF ) then
		symbAddToFwdRef( subtype, s )
	end if

	''
	function = s

end function

''::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::
'' lookup
''::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::

'':::::
sub symbHashListAdd _
	( _
		byval hashtb as FBHASHTB ptr _
	)
	if( hashtb = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	if( symb.hashlist.tail <> NULL ) then
		symb.hashlist.tail->next = hashtb
	else
		symb.hashlist.head = hashtb
	end If

	hashtb->prev = symb.hashlist.tail
	hashtb->next = NULL

	symb.hashlist.tail = hashtb

end sub

'':::::
sub symbHashListAddBefore _
	( _
		byval lasttb as FBHASHTB ptr, _
		byval hashtb as FBHASHTB ptr _
	)
	if( (hashtb = NULL) orelse (lasttb = NULL) orelse (hashtb = lasttb) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	if( lasttb->prev = NULL ) then
		symb.hashlist.head = hashtb
	else
		lasttb->prev->next = hashtb
	end if

	hashtb->prev = lasttb->prev
	hashtb->next = lasttb

	lasttb->prev = hashtb

end sub

'':::::
sub symbHashListDel _
	( _
		byval hashtb as FBHASHTB ptr _
	)
	if( hashtb = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	assert( hashtb->prev <> NULL or hashtb->next <> NULL )

	if( hashtb->prev <> NULL ) then
		hashtb->prev->next = hashtb->next
	else
		symb.hashlist.head = hashtb->next
	end If

	if( hashtb->next <> NULL ) then
		hashtb->next->prev = hashtb->prev
	else
		symb.hashlist.tail = hashtb->prev
	end If

	hashtb->prev = NULL
	hashtb->next = NULL

end sub

'':::::
sub symbHashListInsertNamespace _
	( _
		byval ns as FBSYMBOL ptr, _
		byval src_head as FBSYMBOL ptr _
	)
	if( (ns = NULL) orelse (symbGetCompExt( ns ) = NULL) ) then exit sub

	dim as FBSYMCHAIN ptr imp_head = symbGetCompExt( ns )->impsym_head
	dim as FBSYMCHAIN ptr imp_tail = symbGetCompExt( ns )->impsym_tail

	'' for each symbol in the ns being imported..
	dim as FBSYMBOL ptr s = src_head
	do until( s = NULL )
		'' if symbol has a name..
		if( s->hash.item <> NULL ) then
			'' only add the head symbol if it's duplicated
			if( s->hash.prev = NULL ) then
				dim as FBSYMCHAIN ptr chain_ = listNewNode( @symb.imphashlist )
				chain_->sym = s
				chain_->prev = NULL
				chain_->isimport = TRUE

				dim as FBSYMCHAIN ptr head = _
					hashLookupEx( @symb.imphashtb, _
					              s->id.name, _
					              s->hash.index )
				'' not defined yet? create a new hash node
				if( head = NULL ) then
					chain_->item = hashAdd( @symb.imphashtb, _
					                        s->id.name, _
					                        chain_, _
					                        s->hash.index )
					chain_->next = NULL

				'' already defined..
				else
					chain_->item = head->item
					'' add to head
					head->item->data = chain_
					head->prev = chain_
					chain_->next = head
				end if

				''
				if( imp_tail <> NULL ) then
					imp_tail->imp_next = chain_
				else
					imp_head = chain_
				end if
				chain_->imp_next = NULL
				imp_tail = chain_
			end if
		end if

		s = s->next
	loop

	symbGetCompExt( ns )->impsym_head = imp_head
	symbGetCompExt( ns )->impsym_tail = imp_tail

end sub

'':::::
sub symbHashListRemoveNamespace _
	( _
		byval ns as FBSYMBOL ptr _
	)
	if( (ns = NULL) orelse (symbGetCompExt( ns ) = NULL) ) then exit sub

	dim as FBSYMCHAIN ptr chain_ = symbGetCompExt( ns )->impsym_head

	do until( chain_ = NULL )
		dim as FBSYMCHAIN ptr prv = any, nxt = any

		prv = chain_->prev
		nxt = chain_->next

		if( prv <> NULL ) then
			prv->next = nxt
			if( nxt <> NULL ) then
				nxt->prev = prv
			end if
		else
			'' symbol was the head node?
			if( nxt <> NULL ) then
				nxt->prev = NULL

				'' update list head
				chain_->item->data = nxt

			'' nothing left? remove from hash table
			else
				hashDel( @symb.imphashtb, chain_->item, chain_->sym->hash.index )
			end if
		end if

		nxt = chain_->imp_next
		listDelNode( @symb.imphashlist, chain_ )
		chain_ = nxt
	loop

	symbGetCompExt( ns )->impsym_head = NULL
	symbGetCompExt( ns )->impsym_tail = NULL

end sub

private function chainpoolNext() as FBSYMCHAIN ptr
	symb.chainpoolhead += 1
	if (symb.chainpoolhead >= CHAINPOOL_SIZE) then
		symb.chainpoolhead = 0
	end if
	return @symb.chainpool(symb.chainpoolhead)
end function

'':::::
function symbNewChainpool _
	( _
		byval sym as FBSYMBOL ptr _
	) as FBSYMCHAIN ptr

	assert( sym )

	dim as FBSYMCHAIN ptr chain_ = chainpoolNext()
	chain_->sym = sym
	chain_->next = NULL
	chain_->isimport = FALSE
	return chain_

end function

'':::::
private function hLookupImportList _
	( _
		byval ns as FBSYMBOL ptr, _
		byval id as const zstring ptr, _
		byval index as uinteger, _
		byval options as FB_SYMBLOOKUPOPT = FB_SYMBLOOKUPOPT_NONE _
	) as FBSYMCHAIN ptr

	dim as FBSYMBOL ptr parent = any
	dim as FBSYMCHAIN ptr head = NULL, tail = NULL
	dim as FBSYMCHAIN ptr chain_ = any
	dim as integer add = any

	'' for each namespace imported by this ns..
	dim as FBSYMBOL ptr imp_ = symbGetCompImportHead( ns )
	do while( imp_ <> NULL )
		dim as FBSYMBOL ptr sym = _
			hashLookupEx _
			( _
				@symbGetCompHashTb( _
				symbGetImportNamespc( imp_ ) ).tb, _
				id, _
				index _
			)
		fbSemanticModelLookupProbe("import-list", symbGetImportNamespc(imp_), sym)

		if( sym <> NULL ) then
			chain_ = chainpoolNext()
			add = FALSE

			if( (options and FB_SYMBLOOKUPOPT_PARENTS) <> 0 ) then
				'' only add the symbol if the symbol is imported from
				'' a parent namespace that is a base of the given
				'' namespace
				parent = symbGetParent( sym )
				select case symbGetType( parent )
				case FB_DATATYPE_STRUCT ', FB_DATATYPE_CLASS
					if( symbGetUDTBaseLevel( ns, parent ) > 0 ) then
						add = TRUE
					end if
				case FB_DATATYPE_ENUM
					add = TRUE
				end select
			else
				add = TRUE
			end if

			fbSemanticModelLookupDecision(iif(add, "import-accepted", "nonparent-import-rejected"), symbGetImportNamespc(imp_), sym)
			if( add = TRUE ) then
				chain_->sym = sym
				chain_->next = NULL
				chain_->isimport = TRUE

				if( head = NULL ) then
					head = chain_
				else
					tail->next = chain_
					'' it's ambiguous, instead of returning just the current head
					'' which would indicate that access is ambiguous, keep going
					'' and return all of the matches so we can show a better error
					'' message
				end if

				tail = chain_
			end if
		end if

		imp_ = symbGetImportNext( imp_ )
	loop

	return head
end function

private function hLookupActiveEnumImports _
	( _
		byval imports as FBSYMCHAIN ptr _
	) as FBSYMCHAIN ptr

	'' Namespace hash tables are not kept on the active hash-list while a
	'' procedure is parsed.  Walk the current namespace chain explicitly so
	'' an enum imported by an enclosing namespace still shadows a global name.
	dim as FBSYMBOL ptr current_ns = symbGetCurrentNamespc( )
	do while( (current_ns <> NULL) andalso _
	          (current_ns <> @symbGetGlobalNamespc( )) )
		dim as FBSYMCHAIN ptr head = NULL
		dim as FBSYMCHAIN ptr tail = NULL
		dim as FBSYMCHAIN ptr import_ = imports

		do while( import_ <> NULL )
			dim as FBSYMBOL ptr enum_ = symbGetParent( import_->sym )
			if( (enum_ <> NULL) andalso _
			    (symbGetType( enum_ ) = FB_DATATYPE_ENUM) andalso _
			    (symbGetParent( enum_ ) = current_ns) ) then
				fbSemanticModelLookupDecision("active-enum-member", current_ns, import_->sym)
				dim as FBSYMCHAIN ptr match = chainpoolNext( )
				match->sym = import_->sym
				match->next = NULL
				match->isimport = TRUE

				if( head = NULL ) then
					head = match
				else
					tail->next = match
				end if
				tail = match
			end if

			import_ = import_->next
		loop

		if( head <> NULL ) then
			return head
		end if

		current_ns = symbGetNamespace( current_ns )
	loop

	dim as FBHASHTB ptr hashtb = symb.hashlist.tail

	do while( hashtb <> NULL )
		if( hashtb->owner = @symbGetGlobalNamespc( ) ) then
			exit do
		end if

		dim as FBSYMCHAIN ptr head = NULL
		dim as FBSYMCHAIN ptr tail = NULL
		dim as FBSYMCHAIN ptr import_ = imports

		do while( import_ <> NULL )
			dim as FBSYMBOL ptr enum_ = symbGetParent( import_->sym )
			if( (enum_ <> NULL) andalso _
			    (symbGetType( enum_ ) = FB_DATATYPE_ENUM) andalso _
			    (symbGetParent( enum_ ) = hashtb->owner) ) then
				fbSemanticModelLookupDecision("active-hash-enum-member", hashtb->owner, import_->sym)
				dim as FBSYMCHAIN ptr match = chainpoolNext( )
				match->sym = import_->sym
				match->next = NULL
				match->isimport = TRUE

				if( head = NULL ) then
					head = match
				else
					tail->next = match
				end if
				tail = match
			end if

			import_ = import_->next
		loop

		if( head <> NULL ) then
			return head
		end if
		hashtb = hashtb->prev
	loop

	return NULL
end function

'':::::
private function hsymbLookupNS _
	( _
		byval id as zstring ptr, _
		byval index as uinteger _
	) as FBSYMCHAIN ptr

	dim as FBSYMBOL ptr sym = any, first_ancestor = NULL
	dim as FBSYMCHAIN ptr chain_ = any, imp_chain = any

	'' any symbol not in the global namespace or we are already in the global namespace?
	'' check the whole list before we check the imports
	dim as FBHASHTB ptr hashtb = symb.hashlist.tail
	do while( hashtb <> NULL )
		sym = hashLookupEx( @hashtb->tb, id, index )
		fbSemanticModelLookupProbe("lexical", hashtb->owner, sym)
		sym = hSkipThreadKeyword( sym )
		while( sym )
			'' return if it's not the global ns (as in C++, any nested
			'' symbol has precedence over any imported one, even if the
			'' latter was imported in the current ns)
			if( hashtb->owner <> @symbGetGlobalNamespc( ) ) then
				fbSemanticModelLookupDecision("lexical-selected", hashtb->owner, sym)
				return symbNewChainpool( sym )
			else
				'' also if we are at the global ns, no need to check the imports
				if( symbGetCurrentNamespc( ) = @symbGetGlobalNamespc( ) ) then
					fbSemanticModelLookupDecision("global-selected", hashtb->owner, sym)
					return symbNewChainpool( sym )
				else
					if( first_ancestor = NULL ) then
						first_ancestor = sym
						fbSemanticModelLookupDecision("defer-global-ancestor", hashtb->owner, sym)
					end if
				end if
			end if
			sym = sym->hash.next
		wend
		hashtb = hashtb->prev
	loop

	'' imports?
	imp_chain = hashLookupEx( @symb.imphashtb, id, index )
	dim as FBSYMBOL ptr semantic_import = NULL
	if( imp_chain <> NULL ) then semantic_import = imp_chain->sym
	fbSemanticModelLookupProbe("unqualified-imports", NULL, semantic_import)
	if( imp_chain <> NULL ) then

		''
		'' Non-explicit enum elements belong to the namespace that contains
		'' their enum.  The global import hash flattens those elements
		'' together with USING imports, so recover their active lexical
		'' scope before considering a global ancestor with the same name.
		''
		chain_ = hLookupActiveEnumImports( imp_chain )
		if( chain_ <> NULL ) then
			fbSemanticModelLookupDecision("active-enum-selected", NULL, chain_->sym)
			return chain_
		end if

		if( first_ancestor ) then
			chain_ = symbNewChainpool( first_ancestor )
			chain_->next = imp_chain
			fbSemanticModelLookupDecision("ancestor-before-imports", NULL, first_ancestor)
			return chain_
		end if

		'' No ancestor? Just return the imports.
		fbSemanticModelLookupDecision("imports-returned", NULL, imp_chain->sym)
		return imp_chain
	end if

	'' no imports? return only the first ancestor (if we already found it)
	if( first_ancestor ) then
		fbSemanticModelLookupDecision("ancestor-selected", NULL, first_ancestor)
		return symbNewChainpool( first_ancestor )
	end if

	'' never found
	return NULL

end function

'':::::
private function hsymbLookupTypeNS _
	( _
		byval id as zstring ptr, _
		byval index as uinteger, _
		byref ns as FBSYMBOL _
	) as FBSYMCHAIN ptr

	dim as FBSYMBOL ptr sym = any, parent = any
	dim as FBSYMCHAIN ptr chain_ = any, imp_chain = any

	'' Search locals - if we are in a procedure, and the symbol can be found
	'' directly, return the first one on the top of the stack
	dim as FBHASHTB ptr hashtb = symb.hashlist.tail
	do while( hashtb <> NULL )
		sym = hashLookupEx( @hashtb->tb, id, index )
		fbSemanticModelLookupProbe("type-locals", hashtb->owner, sym)
		sym = hSkipThreadKeyword( sym )
		while( sym )
			if( symbIsLocal( sym ) ) then
				'' but only if it's not main scoped local
				if( symbGetScope( sym ) > FB_MAINSCOPE ) then
					fbSemanticModelLookupDecision("local-selected", hashtb->owner, sym)
					return symbNewChainpool( sym )
				end if
			end if
			fbSemanticModelLookupDecision("local-pass-skipped", hashtb->owner, sym)
			sym = sym->hash.next
		wend
		hashtb = hashtb->prev
	loop

	'' search in UDT's (TYPE or CLASS) hash tb first
	sym = hashLookupEx( @symbGetCompHashTb( @ns ).tb, id, index )
	fbSemanticModelLookupProbe("type-own", @ns, sym)
	sym = hSkipThreadKeyword( sym )

	'' don't access locals in a TYPE's namespace
	while( sym )
		if( symbIsLocal( sym ) ) then
			fbSemanticModelLookupDecision("skip-type-local", @ns, sym)
			sym = sym->hash.next
		else
			exit while
		end if
	wend

	'' Found the symbol in the type's namespace?
	if( sym ) then
		chain_ = symbNewChainpool( sym )
		fbSemanticModelLookupDecision("type-own-selected", @ns, sym)
		return chain_
	end if

	'' Search symbols in the UDT's imports, but only if inherited from
	'' a parent UDT - don't check imports from non-UDT namespaces

	if( (symbGetCompExt( @ns ) <> NULL) andalso (symbGetCompImportHead( @ns ) <> NULL) ) then
		chain_ = hLookupImportList( @ns, id, index )
		sym = NULL

		'' search UDT members
		while ( chain_ )
			sym = chain_->sym
			while( sym )
				parent = symbGetParent( sym )
				select case symbGetType( parent )
				case FB_DATATYPE_STRUCT ', FB_DATATYPE_CLASS
					if( symbGetUDTBaseLevel( @ns, parent ) > 0 ) then
						fbSemanticModelLookupDecision("base-member-selected", parent, chain_->sym)
						return symbNewChainpool( chain_->sym )
					end if
				case FB_DATATYPE_ENUM
					''
					'' Non-explicit enums declared in a UDT are imported
					'' into that UDT.  Imports are copied through the base
					'' hierarchy, so their elements are inherited members.
					''
					fbSemanticModelLookupDecision("inherited-enum-selected", parent, chain_->sym)
					return symbNewChainpool( chain_->sym )
				end select
				sym = sym->hash.next
			wend

			chain_ = symbChainGetNext( chain_ )
		wend

	end if

	'' it's not any local or inherited UDT member, so we can now
	'' just search the current namespace for the first symbol found
	hashtb = symb.hashlist.tail
	do while( hashtb <> NULL )
		sym = hashLookupEx( @hashtb->tb, id, index )
		fbSemanticModelLookupProbe("type-fallback", hashtb->owner, sym)
		sym = hSkipThreadKeyword( sym )
		if( sym ) then
			fbSemanticModelLookupDecision("type-fallback-selected", hashtb->owner, sym)
			return symbNewChainpool( sym )
		end if
		hashtb = hashtb->prev
	loop

	'' still nothing? just return all the imports, which should only be from
	'' using statements
	imp_chain = hashLookupEx( @symb.imphashtb, id, index )
	dim as FBSYMBOL ptr semantic_import = NULL
	if( imp_chain <> NULL ) then semantic_import = imp_chain->sym
	fbSemanticModelLookupProbe("type-imports", NULL, semantic_import)

	return imp_chain

end function

'':::::
function symbLookup _
	( _
		byval id as zstring ptr, _
		byref tk as FB_TOKEN, _
		byref tk_class as FB_TKCLASS _
	) as FBSYMCHAIN ptr

	static as zstring * FB_MAXNAMELEN+1 sname

	'' assume it's an unknown identifier
	tk = FB_TK_ID
	tk_class = FB_TKCLASS_IDENTIFIER

	dim as longint semantic_lookup = fbSemanticModelLookupBegin("unqualified", id, symbGetCurrentNamespc( ), FALSE, TRUE)

	hUcase( *id, sname )
	id = @sname

	dim as uinteger index = hashHash( id )

	'' for each nested hash tb, starting from last
	dim as FBHASHTB ptr hashtb = any

	'' symbLookup() is used where we don't have an explicit namespace
	'' and we need to use the context of the lexer/parser to start our search
	''
	'' Make multiple passes on the hash lists to find the symbol.
	'' Because symbols are added in the order that they are defined,
	'' in some cases we can't just take the first symbol we find.

	'' keyword?
	hashtb = symb.hashlist.tail
	do while( hashtb <> NULL )
		dim as FBSYMBOL ptr sym = hashLookupEx( @hashtb->tb, id, index )
		fbSemanticModelLookupProbe("keywords", hashtb->owner, sym)
		while( sym )
			if( sym->class = FB_SYMBCLASS_KEYWORD ) then
				dim as integer semantic_disabled = symbIsDisabledCommand( sym )
				fbSemanticModelLookupDecision(iif(semantic_disabled, "keyword-disabled", "keyword-enabled"), hashtb->owner, sym)
				if( semantic_disabled = FALSE ) then
					tk = sym->key.id
					tk_class = sym->key.tkclass
					'' return if it's a KEYWORD or a OPERATOR token, they
					'' can't never be redefined, even inside namespaces
					if( tk_class <> FB_TKCLASS_QUIRKWD ) then
						if( symbCanMacroShadowKeyword( sym ) ) then
							var replacement = cptr( FBSYMBOL ptr, hashLookupEx( @hashtb->tb, id, index ) )
							fbSemanticModelLookupProbe("keyword-shadow", hashtb->owner, replacement)
							if( symbIsDefine( replacement ) ) then
								tk = FB_TK_ID
								tk_class = FB_TKCLASS_IDENTIFIER
								return fbSemanticModelLookupEnd(semantic_lookup, symbNewChainpool( replacement ), tk, tk_class, "macro-shadow")
							end if
						end if
						return fbSemanticModelLookupEnd(semantic_lookup, symbNewChainpool( sym ), tk, tk_class, "keyword")
					else
						fbSemanticModelLookupDecision("defer-quirk-keyword", hashtb->owner, sym)
					end if
				end if
			end if
			sym = sym->hash.next
		wend
		hashtb = hashtb->prev
	loop

	'' Keep the token ID for THREAD LOCAL lookahead, but permit THREAD in
	'' every ordinary identifier position, including procedure/type names.
	if( tk = FB_TK_THREAD ) then tk_class = FB_TKCLASS_IDENTIFIER

	'' In a TYPE's namespace?
	var ns = symbGetCurrentNamespc( )
	if( ns <> NULL ) then
		select case symbGetClass( ns )
		case FB_SYMBCLASS_STRUCT, FB_SYMBCLASS_CLASS
			return fbSemanticModelLookupEnd(semantic_lookup, hsymbLookupTypeNS( id, index, *ns ), tk, tk_class, "type-namespace")
		end select
	end if

	return fbSemanticModelLookupEnd(semantic_lookup, hsymbLookupNS( id, index ), tk, tk_class, "namespace")

end function

'':::::
private function hLookupImportHash _
	( _
		byval ns as FBSYMBOL ptr, _
		byval id as const zstring ptr, _
		byval index as uinteger _
	) as FBSYMCHAIN ptr

	dim as FBSYMCHAIN ptr chain_head = hashLookupEx( @symb.imphashtb, id, index )
	dim as FBSYMBOL ptr semantic_import = NULL
	if( chain_head <> NULL ) then semantic_import = chain_head->sym
	fbSemanticModelLookupProbe("global-import-hash", ns, semantic_import)
	if( chain_head = NULL ) then
		return NULL
	end if

	dim as FBSYMCHAIN ptr head = NULL, tail = NULL

	'' for each namespace found..
	dim as FBSYMCHAIN ptr chain_ = chain_head
	do
		'' for each namespace that imports that namespace..
		dim as FBSYMBOL ptr exp_ = symbGetCompExportHead( symbGetNamespace( chain_->sym ) )
		do
			if( symbGetExportNamespc( exp_ ) = ns ) then
				fbSemanticModelLookupDecision("export-to-namespace", ns, chain_->sym)
				dim as FBSYMCHAIN ptr node = chainpoolNext()

				node->sym = chain_->sym
				node->next = NULL
				node->isimport = TRUE

				if( head = NULL ) then
					head = node
				else
					tail->next = node
					'' it's ambiguous, instead of returning just the current head
					'' which would indicate that access is ambiguous, keep going
					'' and return all of the matches so we can show a better error
					'' message
				end if

				tail = node
			end if

			exp_ = symbGetExportNext( exp_ )
		loop while( exp_ <> NULL )

		chain_ = chain_->next
	loop while( chain_ <> NULL )

	return head

end function

'':::::
function symbLookupAt _
	( _
		byval ns as FBSYMBOL ptr, _
		byval id as const zstring ptr, _
		byval preserve_case as integer, _
		byval search_imports as integer _
	) as FBSYMCHAIN ptr
	if( (ns = NULL) orelse (id = NULL) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return NULL
	end if

	static as zstring * FB_MAXNAMELEN+1 sname

	assert( symbIsStruct( ns ) or symbIsNamespace( ns ) or symbIsEnum( ns ) )

	dim as longint semantic_lookup = fbSemanticModelLookupBegin("qualified", id, ns, preserve_case, search_imports)

	if( symbIsEnum( ns ) and (not symbEnumHasHashTb( ns )) ) then
		return fbSemanticModelNamespaceLookupApplied(fbSemanticModelLookupEnd(semantic_lookup, NULL, INVALID, INVALID, "enum-without-table"), "qualified")
	end if

	if( preserve_case = FALSE ) then
		hUcase( *id, sname )
		id = @sname
	end if

	dim as uinteger index = hashHash( id )

	'' search in UDT's (NAMESPACE, TYPE, CLASS or ENUM) hash tb first
	dim as FBSYMBOL ptr sym = hashLookupEx( @symbGetCompHashTb( ns ).tb, id, index )
	fbSemanticModelLookupProbe("qualified-own", ns, sym)
	sym = hSkipThreadKeyword( sym )

	''
	'' Imported names are considered only after the namespace's own symbols.
	'' Qualified UDT lookup is filtered below to inherited UDT members and
	'' nested enum elements, so THIS.PROC() cannot bind to a plain namespace
	'' import.
	''

	'' don't access local variables in an explicit namespace
	while( sym )
		if( symbIsLocal( sym ) and symbIsVar( sym ) ) then
			fbSemanticModelLookupDecision("skip-qualified-local", ns, sym)
			sym = sym->hash.next
		else
			exit while
		end if
	wend

	if( sym = NULL ) then
		if( search_imports = FALSE ) then
			return fbSemanticModelNamespaceLookupApplied(fbSemanticModelLookupEnd(semantic_lookup, NULL, INVALID, INVALID, "imports-disabled"), "qualified")
		end if

	else
		dim as FBSYMCHAIN ptr chain_ = symbNewChainpool( sym )
		return fbSemanticModelNamespaceLookupApplied(fbSemanticModelLookupEnd(semantic_lookup, chain_, INVALID, INVALID, "own-symbol"), "qualified")
	end if

	'' nothing found, now search the imports (if any)..
	if( symbGetCompExt( ns ) = NULL ) then
		return fbSemanticModelNamespaceLookupApplied(fbSemanticModelLookupEnd(semantic_lookup, NULL, INVALID, INVALID, "no-namespace-extension"), "qualified")
	end if

	if( symbGetCompImportHead( ns ) = NULL ) then
		return fbSemanticModelNamespaceLookupApplied(fbSemanticModelLookupEnd(semantic_lookup, NULL, INVALID, INVALID, "no-imports"), "qualified")
	end if

	'' special cases: the global ns
	if( ns = @symbGetGlobalNamespc( ) ) then
		return fbSemanticModelNamespaceLookupApplied(fbSemanticModelLookupEnd(semantic_lookup, hLookupImportHash( ns, id, index ), INVALID, INVALID, "global-imports"), "qualified")
	end if

	'' Are we in a type's namespace?  Only search for inherited members
	select case symbGetClass( ns )
	case FB_SYMBCLASS_STRUCT, FB_SYMBCLASS_CLASS
		return fbSemanticModelNamespaceLookupApplied(fbSemanticModelLookupEnd(semantic_lookup, hLookupImportList( ns, id, index, FB_SYMBLOOKUPOPT_PARENTS ), INVALID, INVALID, "parent-imports"), "qualified")
	end select

	return fbSemanticModelNamespaceLookupApplied(fbSemanticModelLookupEnd(semantic_lookup, hLookupImportList( ns, id, index ), INVALID, INVALID, "namespace-imports"), "qualified")

end function

'':::::
function symbLookupByNameAndClass _
	( _
		byval ns as FBSYMBOL ptr, _
		byval id as const zstring ptr, _
		byval class_ as integer, _
		byval preserve_case as integer, _
		byval search_imports as integer _
	) as FBSYMBOL ptr

	dim as FBSYMCHAIN ptr chain_ = any

	chain_ = symbLookupAt( ns, id, preserve_case, search_imports )
	dim as longint semantic_lookup = fbSemanticModelLastLookup( )
	dim as longint semantic_filter
	dim as FBSYMBOL ptr semantic_result = NULL

	'' any found?
	if( chain_ <> NULL ) then
		'' check if classes match
		semantic_result = symbFindByClass( chain_, class_ )
		semantic_filter = fbSemanticModelLastFilter( )
	end if

	fbSemanticModelQualifiedFilterUse(semantic_lookup, semantic_filter, class_, semantic_result)
	function = semantic_result

end function

'':::::
function symbFindByClass _
	( _
		byval chain_ as FBSYMCHAIN ptr, _
		byval class_ as integer _
	) as FBSYMBOL ptr

	dim as longint semantic_filter = fbSemanticModelFilterBegin("class", class_, FB_DATATYPE_INVALID, chain_)

	dim as FBSYMBOL ptr sym = any

	'' Return on the matching path so a missing chain never leaves an
	'' unassigned candidate for the access check.
	do while( chain_ <> NULL )
		sym = chain_->sym
		while( sym <> NULL )
			if( fbSemanticModelFilterCandidate(sym, sym->class = class_, "class") ) then
				if( symbIsVar( sym ) ) then
					if( fbSemanticModelFilterAccess(symbVarCheckAccess( sym )) = FALSE ) then return fbSemanticModelFilterEnd(semantic_filter, NULL, "denied")
				end if
				return fbSemanticModelFilterEnd(semantic_filter, sym, "selected")
			end if
			sym = sym->hash.next
		wend
		chain_ = chain_->next
	loop
	return fbSemanticModelFilterEnd(semantic_filter, NULL, "not-found")

end function

'':::::
function symbFindVarBySuffix _
	( _
		byval chain_ as FBSYMCHAIN ptr, _
		byval suffix as integer _
	) as FBSYMBOL ptr

	dim as longint semantic_filter = fbSemanticModelFilterBegin("suffix", FB_SYMBCLASS_VAR, suffix, chain_)

	'' A written $ suffix also accepts fixed-length and zero-terminated
	'' strings. Use the selected type without its top-level qualifiers.
	dim as integer string_suffix = (suffix = FB_DATATYPE_STRING)
	while( chain_ <> NULL )
		dim as FBSYMBOL ptr sym = chain_->sym
		while( sym <> NULL )
			dim as integer matches = FALSE
			if( symbIsVar( sym ) ) then
				if( string_suffix ) then
					select case symbGetType( sym )
					case FB_DATATYPE_STRING, FB_DATATYPE_USTRING, FB_DATATYPE_FIXSTR, FB_DATATYPE_CHAR
						matches = TRUE
					end select
				else
					matches = (symbGetType( sym ) = suffix)
				end if
			end if

			if( string_suffix ) then
				fbSemanticModelFilterCandidate( sym, matches, "suffix-string" )
			else
				fbSemanticModelFilterCandidate( sym, matches, "suffix-type" )
			end if
			if( matches ) then
				'' A denied match hides later candidates of the same name.
				if( fbSemanticModelFilterAccess( symbVarCheckAccess( sym ) ) = FALSE ) then
					return fbSemanticModelFilterEnd( semantic_filter, NULL, "denied" )
				end if
				return fbSemanticModelFilterEnd( semantic_filter, sym, "selected" )
			end if
			sym = sym->hash.next
		wend
		chain_ = chain_->next
	wend
	return fbSemanticModelFilterEnd( semantic_filter, NULL, "not-found" )
end function

'':::::
function symbFindVarByDefType _
	( _
		byval chain_ as FBSYMCHAIN ptr, _
		byval def_dtype as integer _
	) as FBSYMBOL ptr

	dim as longint semantic_filter = fbSemanticModelFilterBegin("default-type", FB_SYMBCLASS_VAR, def_dtype, chain_)

	'' An unsuffixed variable takes precedence over the current DEF type.
	'' For suffixed variables, the legacy string rule compares the full
	'' declared type, unlike an explicit $ suffix in the source.
	dim as integer string_default = (def_dtype = FB_DATATYPE_STRING)
	while( chain_ <> NULL )
		dim as FBSYMBOL ptr sym = chain_->sym
		while( sym <> NULL )
			dim as integer matches = FALSE
			dim as integer unsuffixed = FALSE
			if( symbIsVar( sym ) ) then
				unsuffixed = (symbIsSuffixed( sym ) = FALSE)
				if( unsuffixed ) then
					matches = TRUE
				elseif( string_default ) then
					select case sym->typ
					case FB_DATATYPE_STRING, FB_DATATYPE_USTRING, FB_DATATYPE_FIXSTR, FB_DATATYPE_CHAR
						matches = TRUE
					end select
				else
					matches = (symbGetType( sym ) = def_dtype)
				end if
			end if

			if( unsuffixed ) then
				fbSemanticModelFilterCandidate( sym, TRUE, "default-unsuffixed" )
			elseif( string_default ) then
				fbSemanticModelFilterCandidate( sym, matches, "default-string" )
			else
				fbSemanticModelFilterCandidate( sym, matches, "default-type" )
			end if
			if( matches ) then
				'' A denied match hides later candidates of the same name.
				if( fbSemanticModelFilterAccess( symbVarCheckAccess( sym ) ) = FALSE ) then
					return fbSemanticModelFilterEnd( semantic_filter, NULL, "denied" )
				end if
				return fbSemanticModelFilterEnd( semantic_filter, sym, "selected" )
			end if
			sym = sym->hash.next
		wend
		chain_ = chain_->next
	wend
	return fbSemanticModelFilterEnd( semantic_filter, NULL, "not-found" )
end function

function symbFindByClassAndType _
	( _
		byval chain_ as FBSYMCHAIN ptr, _
		byval symclass as integer, _
		byval dtype as integer _
	) as FBSYMBOL ptr

	dim as longint semantic_filter = fbSemanticModelFilterBegin("class-and-type", symclass, dtype, chain_)

	while( chain_ <> NULL )

		var sym = chain_->sym
		while( sym <> NULL )
			if( fbSemanticModelFilterCandidate(sym, (sym->class = symclass) andalso (symbGetFullType( sym ) = dtype), "class-and-type") ) then
				if( symclass = FB_SYMBCLASS_VAR ) then
					'' check if symbol isn't a non-shared module level one
					if( fbSemanticModelFilterAccess(symbVarCheckAccess( sym )) = FALSE ) then
						return fbSemanticModelFilterEnd(semantic_filter, NULL, "denied")
					end if
				end if
				return fbSemanticModelFilterEnd(semantic_filter, sym, "selected")
			end if

			sym = sym->hash.next
		wend

		chain_ = chain_->next
	wend

	return fbSemanticModelFilterEnd(semantic_filter, NULL, "not-found")

end function

''::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::
'' del
''::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::

'':::::
sub symbDelFromChainList _
	( _
		byval s as FBSYMBOL ptr _
	)
	if( s = NULL ) then exit sub

	dim as FBSYMBOL ptr prv = any, nxt = any

	'' note: symbols declared inside namespaces can't be
	'' removed by #undef or OPTION NOKEYWORD so the import
	'' chain doesn't have to be updated

	'' relink
	prv = s->hash.prev
	nxt = s->hash.next
	if( prv <> NULL ) then
		prv->hash.next = nxt

		if( nxt <> NULL ) then
			nxt->hash.prev = prv
		end if

	else
		'' symbol was the head node?
		if( nxt <> NULL ) then
			nxt->hash.prev = NULL

			'' update list head
			s->hash.item->data = nxt
			s->hash.item->name = nxt->id.name

		'' nothing left? remove from hash table
		else
			hashDel( @s->hash.tb->tb, s->hash.item, s->hash.index )
		end if
	end if

end sub

'':::::
sub symbDelFromHash _
	( _
		byval s as FBSYMBOL ptr _
	)

	if( (s = NULL) orelse (s->hash.item = NULL) ) then
		exit sub
	end if

	symbDelFromChainList( s )

	s->hash.item = NULL

end sub

'':::::
sub symbFreeSymbol _
	( _
		byval s as FBSYMBOL ptr _
	)
	if( s = NULL ) then exit sub

	'' Symbol has forward type? That means it was added to the fwdref's list
	'' of references/users for backpatching later. If the fwdref type is
	'' still here, that means no backpatching happened yet, so the fwdref node
	'' still exists and may do backpatching later.
	'' This symbol must be removed from the fwdref's user list, otherwise the
	'' fwdref could backpatch a deleted node and would then corrupt any symbol
	'' allocated at that address.
	if( typeGetDtOnly( s->typ ) = FB_DATATYPE_FWDREF ) then
		assert( s->subtype->class = FB_SYMBCLASS_FWDREF )
		symbRemoveFromFwdRef( s->subtype, s )
	end if

	'' remove from hash tb
	symbDelFromHash( s )

	symbFreeSymbol_UnlinkOnly( s )
	symbFreeSymbol_RemOnly( s )

end sub

'':::::
sub symbFreeSymbol_RemOnly _
	( _
		byval s as FBSYMBOL ptr _
	)
	if( s = NULL ) then exit sub

	'' remove from symbol tb
	fbSemanticLinkProcedureReleased(s)
	fbSemanticDiagnosticsVariableReleased(s)
	poolDelItem( @symb.namepool, s->id.name ) 'ZstrFree( s->id.name )

	ZstrFree( s->id.alias )
	ZstrFree( s->id.mangled )

	listDelNode( @symb.symlist, s )

end sub

'':::::
sub symbFreeSymbol_UnlinkOnly _
	( _
		byval s as FBSYMBOL ptr _
	)
	if( s = NULL ) then exit sub

	dim as FBSYMBOLTB ptr tb = any
	dim as FBSYMBOL ptr prv = any, nxt = any

	'' del from table
	tb = s->symtb

	prv = s->prev
	nxt = s->next
	if( prv <> NULL ) then
		prv->next = nxt
	else
		tb->head = nxt
	end if

	if( nxt <> NULL ) then
		nxt->prev = prv
	else
		tb->tail = prv
	end if

	s->prev = NULL
	s->next = NULL

end sub

sub symbDelSymbol _
	( _
		byval s as FBSYMBOL ptr, _
		byval is_tbdel as integer _
	)
	if( s = NULL ) then exit sub

	'' is_tbdel: If the whole symbol table of a scope or namespace is
	'' being deleted, we don't need to bother deleting symbols recursively,
	'' such as array descriptors attached to variables, because the symbol
	'' table deletion will catch them already. In fact, when deleting a
	'' symbol table, any attached symbols might be deleted *before* their
	'' parents, which then can not use the dangling pointers...

	select case as const( s->class )
	case FB_SYMBCLASS_VAR, FB_SYMBCLASS_FIELD : symbDelVar( s, is_tbdel )
	case FB_SYMBCLASS_CONST     : symbDelConst( s )
	case FB_SYMBCLASS_PROC      : symbDelPrototype( s )
	case FB_SYMBCLASS_DEFINE    : symbDelDefine( s )
	case FB_SYMBCLASS_LABEL     : symbDelLabel( s )
	case FB_SYMBCLASS_ENUM      : symbDelEnum( s )
	case FB_SYMBCLASS_STRUCT    : symbDelStruct( s )
	case FB_SYMBCLASS_SCOPE     : symbDelScope( s )
	case FB_SYMBCLASS_NAMESPACE : symbDelNamespace( s )
	case FB_SYMBCLASS_NSIMPORT  : symbNamespaceRemove( s, FALSE )
	case else                   : symbFreeSymbol( s )
	end select

end sub

function symbCloneSymbol( byval s as FBSYMBOL ptr ) as FBSYMBOL ptr
	if( s = NULL ) then return NULL
	dim as integer arraydtype = any
	dim as FBSYMBOL ptr arraysubtype = any

	'' assuming only non-complex symbols will be passed,
	'' for use by astTypeIniClone() mainly

	select case as const s->class
	case FB_SYMBCLASS_PROC
		'' Only procptr subtype PROC symbols, but no real PROCs,
		'' should appear in TYPEINI scopes.
		assert( symbGetIsFuncPtr( s ) )
		return symbAddProcPtrFromFunction( s )

	case FB_SYMBCLASS_VAR
		return symbCloneVar( s )

	case FB_SYMBCLASS_CONST
		return symbCloneConst( s )

	case FB_SYMBCLASS_LABEL
		return symbCloneLabel( s )

	case FB_SYMBCLASS_STRUCT

		'' Assuming only simple UDTS (like array descriptor types) will ever be cloned
		'' (most other structs would be too complex, especially classes)

		assert( (s->udt.ext = NULL) )

		if( symbIsDescriptor( s ) ) then
			symbGetDescTypeArrayDtype( s, arraydtype, arraysubtype )
			return symbAddArrayDescriptorType( symbGetDescTypeDimensions( s ), arraydtype, arraysubtype )
		else
			return symbCloneSimpleStruct( s )
		end if

	case else
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return NULL
	end select

end function

'':::::
sub symbDelGlobalTb( )

	do
		'' starting from last (an USING must be removed before
		'' the ns in the same scope it's referencing)
		dim as FBSYMBOL ptr s = symbGetGlobalTb( ).tail
		if( s = NULL ) then
			exit do
		end if

		symbDelSymbol( s, TRUE )
	loop

end sub

'':::::
sub symbDelSymbolTb _
	( _
		byval tb as FBSYMBOLTB ptr, _
		byval hashonly as integer _
	)
	if( tb = NULL ) then exit sub

	'' del from hash tb only?
	if( hashonly ) then
		dim as FBSYMBOL ptr s = tb->head
		while( s )
			symbDelFromHash( s )

			if( s->class = FB_SYMBCLASS_NSIMPORT ) then
				symbNamespaceRemove( s, TRUE )
			end if

			s = s->next
		wend
	'' del from hash and symbol tb's
	else
		do
			'' starting from last because USING's can be referencing
			'' namespace symbols in the same scope block
			dim as FBSYMBOL ptr s = tb->tail
			if( s = NULL ) then
				exit do
			end if

			symbDelSymbol( s, TRUE )
		loop

	end if

end sub

''::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::
'' misc
''::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::::

function symbHasCtor( byval sym as FBSYMBOL ptr ) as integer
	if( sym = NULL ) then return FALSE
	'' shouldn't be called on structs - can directly use symbGetCompCtorHead()
	assert( symbIsStruct( sym ) = FALSE )
	'' Handle vars, params, function results, etc.
	return typeHasCtor( sym->typ, sym->subtype )
end function

function symbHasDefCtor( byval sym as FBSYMBOL ptr ) as integer
	if( sym = NULL ) then return FALSE
	assert( symbIsStruct( sym ) = FALSE )
	return typeHasDefCtor( sym->typ, sym->subtype )
end function

function symbHasDtor( byval sym as FBSYMBOL ptr ) as integer
	if( sym = NULL ) then return FALSE
	assert( symbIsStruct( sym ) = FALSE )
	return typeHasDtor( sym->typ, sym->subtype )
end function

function symbIsDataDesc( byval sym as FBSYMBOL ptr ) as integer
	if( sym = NULL ) then return FALSE
	if( symbGetType( sym ) <> FB_DATATYPE_STRUCT ) then return FALSE
	return (symbGetSubtype( sym ) = ast.data.desc)
end function

function symbIsArray( byval sym as FBSYMBOL ptr ) as integer
	if( sym = NULL ) then return FALSE
	select case sym->class
	case FB_SYMBCLASS_VAR, FB_SYMBCLASS_FIELD
		assert( iif( symbGetIsDynamic( sym ), (symbGetArrayDimensions( sym ) <> 0), TRUE ) )
		return (symbGetArrayDimensions( sym ) <> 0)
	case else
		return FALSE
	end select
end function

'':::::
function symbIsString _
	( _
		byval dtype as integer _
	) as integer

	select case as const dtype
	case FB_DATATYPE_STRING, FB_DATATYPE_USTRING, FB_DATATYPE_FIXSTR, FB_DATATYPE_CHAR, FB_DATATYPE_WCHAR
		function = TRUE
	case else
		function = FALSE
	end select

end function

function symbGetStrLength( byval sym as FBSYMBOL ptr ) as longint
	if( sym = NULL ) then return 0
	assert( symbIsString( symbGetType( sym ) ) )
	select case as const symbGetType( sym )
	case FB_DATATYPE_CHAR
		return (sym)->lgt - 1
	case FB_DATATYPE_WCHAR
		return ((sym)->lgt \ typeGetSize( env.target.wchar )) - 1
	case FB_DATATYPE_STRING, FB_DATATYPE_USTRING, FB_DATATYPE_FIXSTR
		return sym->lgt
	end select
end function

function symbGetWstrLength( byval sym as FBSYMBOL ptr ) as longint
	if( sym = NULL ) then return 0
	assert( symbGetType( sym ) = FB_DATATYPE_WCHAR )
	return ((sym)->lgt \ typeGetSize( env.target.wchar )) - 1
end function

'':::::
function symbGetValistType _
	( _
		byval dtype as integer, _
		byval subtype as FBSYMBOL ptr _
	) as FB_CVA_LIST_TYPEDEF

	'' use dtype/subtype to determine what kind
	'' of __builtin_va_list we have, or maybe none
	''
	'' if gcc's builtin va_list is a pointer type, then it must
	'' have the mangle modifer on the dtype to get recognized.
	''
	'' if it's just an ANY PTR without any mangle modifer
	'' then it might be used for va_list on the target,
	'' but we don't know, and it doesn't matter anyway
	'' so just return FB_CVA_LIST_NONE
	''
	'' for va_list structure type, we might be looking at a dtype
	'' with a UDT subtype, or we might be looking at the UDT
	'' itself.  Either way, we must look at the UDT itself to
	'' determine if it is a struct, a struct array type
	'' or std::va_list type using
	''   - symbGetUdtValistType()

	function = FB_CVA_LIST_NONE

	'' mangle modifier?
	if( typeGetMangleDt( dtype ) = FB_DATATYPE_VA_LIST ) then
		select case typeGetDtOnly( dtype )
		case FB_DATATYPE_VOID
			if( typeIsPtr( dtype ) ) then
				select case fbGetBackendValistType()
				case FB_CVA_LIST_BUILTIN_VOID_POINTER
					function = FB_CVA_LIST_BUILTIN_VOID_POINTER
				case else
					function = FB_CVA_LIST_BUILTIN_POINTER
				end select
			end if

		case FB_DATATYPE_STRUCT
			if( subtype ) then
				function = symbGetUdtValistType( subtype )
			end if

		case else
			if( typeGetClass( dtype ) = FB_DATACLASS_INTEGER ) then
				if( typeIsPtr( dtype ) ) then
					function = FB_CVA_LIST_POINTER
				end if
			end if

		end select

	end if

end function

function symbTypeToStr _
	( _
		byval dtype as integer, _
		byval subtype as FBSYMBOL ptr, _
		byval length as longint, _
		byval is_fixlenstr as integer _
	) as string

	dim as string s
	dim as DZSTRING pointers
	DZstrZero( pointers )

	if( dtype = FB_DATATYPE_INVALID ) then
		exit function
	end if

	if( length <= 0 ) then
		length = symbCalcLen( dtype, subtype )
	end if

	var ptrcount = typeGetPtrCnt( dtype )
	var dtypeonly = typeGetDtOnly( dtype )

	if( typeIsConstAt( dtype, ptrcount ) ) then
		s = "const "
	else
		s = ""
	end if

	select case as const( dtypeonly )
	case FB_DATATYPE_FWDREF, FB_DATATYPE_STRUCT, FB_DATATYPE_ENUM
		s += hGetNamespacePrefix( subtype )
		s += *symbGetName( subtype )

	case FB_DATATYPE_CHAR, FB_DATATYPE_WCHAR, FB_DATATYPE_FIXSTR
		s += *symbGetDatatypeInfo(dtypeonly).name
		if( is_fixlenstr or (length <> symbGetDatatypeInfo(dtypeonly).size) ) then
			select case( dtypeonly )
			case FB_DATATYPE_WCHAR
				'' Convert bytes back to chars
				length \= typeGetSize( env.target.wchar )
			end select
			s += " * " + str( length )
		end if

	case FB_DATATYPE_FUNCTION
		'' Procedure pointer

		'' The sub() or function() already implies one PTR, unless
		'' we are dumping this from AST in which case the SYM could
		'' refer the the procedure type itself with no pointer.
		if( ptrcount > 0 ) then
			ptrcount -= 1
		end if

		'' If there are any more PTRs, i.e. a PTR to a proc PTR,
		'' then it must be emitted inside a typeof():
		''    typeof( function( ) as integer ) ptr
		'' otherwise, the PTR would be seen as part of the
		'' function result type:
		''    function( ) as integer ptr
		if( ptrcount > 0 ) then
			s += "typeof("
		end if

		s += symbProcPtrToStr( subtype )

		if( ptrcount > 0 ) then
			s += ")"
		end if

	case FB_DATATYPE_INTEGER128
		'' Canonical types are also used by tooling and diagnostics. These
		'' primitives require the width modifier, not their internal names.
		s += "integer<128>"

	case FB_DATATYPE_UINTEGER128
		s += "uinteger<128>"

	case else
		s += *symbGetDatatypeInfo(dtypeonly).name
	end select

	for i as integer = ptrcount-1 to 0 step -1
		if( typeIsConstAt( dtype, i ) ) then
			DZstrConcatAssign( pointers, " const" )
		end if
		DZstrConcatAssign( pointers, " ptr" )
	next
	if( pointers.data <> NULL ) then
		s += *pointers.data
	end if
	DZstrAllocate( pointers, 0 )

	function = s
end function

'':::::
function symbGetDefType _
	( _
		byval symbol as const zstring ptr _
	) as integer

	dim as integer c = any
	dim as integer i = any

	c = symbol[0][0]

	'' to upper
	if( (c >= asc("a")) andalso (c <= asc("z")) ) then
		c -= (asc("a") - asc("A"))
	end if

	i = c - asc("A")

	'' if lead character is not on the table, use the dialect default
	'' (error recovery may create a temporary symbol name)
	if( (i < lbound(deftypeTB)) orelse (i > ubound(deftypeTB)) ) then
		if( fbLangIsSet( FB_LANG_QB ) ) then
			function = FB_DATATYPE_SINGLE
		else
			function = FB_DATATYPE_INTEGER
		end if
	else
		function = deftypeTB(i)
	end if

end function

'':::::
sub symbSetDefType _
	( _
		byval ichar as integer, _
		byval echar as integer, _
		byval dtype as integer _
	)

	dim as integer i = any
	dim as integer semantic_first = ichar
	dim as integer semantic_last = echar
	dim as integer semantic_changed
	dim as longint semantic_context = fbSemanticModelCurrentContext( )

	if( ichar < asc("A") ) then
		ichar = asc("A")
	elseif( ichar > asc("_") ) then
		ichar = asc("_")
	end if

	if( echar < asc("A") ) then
		echar = asc("A")
	elseif( echar > asc("_") ) then
		echar = asc("_")
	end if

	if( ichar > echar ) then
		swap ichar, echar
	end if

	for i = ichar to echar
		if( deftypeTB(i - asc("A")) <> dtype ) then semantic_changed = TRUE
		deftypeTB(i - asc("A")) = dtype
	next
	fbSemanticModelDefaultTypeRange(semantic_first, semantic_last, ichar, echar, dtype, semantic_changed, semantic_context)

end sub

'' Recalculate the length, to be used after the symbol's type was set/changed
sub symbRecalcLen( byval sym as FBSYMBOL ptr )
	if( sym->class = FB_SYMBCLASS_PARAM ) then
		sym->lgt = symbCalcParamLen( sym->typ, sym->subtype, sym->param.mode )
	else
		sym->lgt = symbCalcLen( sym->typ, sym->subtype )
	end if
end sub

sub symbSetType _
	( _
		byval sym as FBSYMBOL ptr, _
		byval dtype as integer, _
		byval subtype as FBSYMBOL ptr _
	)

	sym->typ = dtype
	sym->subtype = subtype

	symbRecalcLen( sym )

	'' If it's a procedure, the real dtype must be updated too
	if( symbIsProc( sym ) ) then
		symbProcRecalcRealType( sym )
	end if

	'' If setting type to a fwdref, register symbol for back-patching
	'' (e.g. when substituting a fwdref by another fwdref)
	if( typeGetDtOnly( dtype ) = FB_DATATYPE_FWDREF ) then
		symbAddToFwdRef( subtype, sym )
	end if

end sub

function symbCalcLen _
	( _
		byval dtype as integer, _
		byval subtype as FBSYMBOL ptr _
	) as longint

	dtype = typeGet( dtype )

	select case as const( dtype )
	case FB_DATATYPE_FIXSTR
		function = 0  '' zero-length literal-strings

	case FB_DATATYPE_STRUCT
		function = subtype->lgt

	case else
		function = typeGetSize( dtype )
	end select

end function

function symbCalcDerefLen _
	( _
		byval dtype as integer, _
		byval subtype as FBSYMBOL ptr  _
	) as longint

	dim as longint length = any

	assert( typeIsPtr( dtype ) )

	length = symbCalcLen( typeDeref( dtype ), subtype )

	'' incomplete type?
	if( length = 0 ) then
		'' ANY PTR?
		if( dtype = typeAddrOf( FB_DATATYPE_VOID ) ) then
			'' treat as BYTE PTR
			length = 1
		end if
		'' (for anything else, we return 0 to indicate the error)
	end if

	function = length
end function

function symbIsParentNamespace _
	( _
		byval dtype as FB_DATATYPE, _
		byval subtype as FBSYMBOL ptr,  _
		byval start_ns as FBSYMBOL ptr _
	) as integer

	'' Check if dtype/subtype is a parent of namespace (ns)
	'' if namespace (ns) not given, then default to the current namespace
	'' This check is used in some places to determine if a symbol
	'' can be used without causing a circular reference.
	'' For example, fields of struct can't be typed as a parent
	'' (though pointer types of the parent can).
	''

	dim context as FBSYMBOL ptr = any

	if( typeGetDtAndPtrOnly( dtype ) <> FB_DATATYPE_STRUCT ) then
		return FALSE
	end if

	if( subtype = NULL ) then
		return FALSE
	end if

	if( start_ns ) then
		context = start_ns
	else
		context = symbGetCurrentNamespc( )
	end if

	'' no nested types? check current namespace / context only
	if( symbGetUdtHasNested( subtype ) = FALSE ) then
		return ( context = subtype )
	end if

	while( context <> @symbGetGlobalNamespc( ) )
		if( symbGetClass( context ) = FB_SYMBCLASS_STRUCT ) then
			if( context = subtype ) then
				return TRUE
			end if
		end if
		context = symbGetParent( context )
	wend

	return FALSE

end function

private function hsymbCheckAccessParent _
	( _
		byval sym as FBSYMBOL ptr, _
		byval parent as FBSYMBOL ptr _
	) as integer

	dim as FBSYMBOL ptr context = any

	'' Check against the current context, only allowing...
	'' - private access from inside the symbol's parent UDT namespace,
	''   i.e. the UDT body, a method, or a namespace nested inside either.
	'' - protected access from inside the namespace of an UDT that was
	''   derived from the symbol's real parent UDT.

	'' For all nested namespaces in the current parsing context,
	'' from the current namespace up to the toplevel one...
	context = symbGetCurrentNamespc( )
	while( context <> @symbGetGlobalNamespc( ) )

		'' Is it an UDT namespace? (i.e. a method or UDT body?)
		if( symbIsStruct( context ) ) then
			'' Ok if same namespace for private/protected
			if( context = parent ) then
				'' We're inside the parent
				return TRUE
			end if

			'' Protected additionally allows derived UDTs
			if( sym->attrib and FB_SYMBATTRIB_VIS_PROTECTED ) then
				if( symbGetUDTBaseLevel( context, parent ) > 0 ) then
					'' We're inside an UDT derived from the parent
					return TRUE
				end if
			end if
		end if

		context = symbGetNamespace( context )
	wend

end function

function symbCheckAccess _
	( _
		byval sym as FBSYMBOL ptr _
	) as integer

	dim as FBSYMBOL ptr parent = any

	'' Neither private nor protected? Always ok.
	if( (sym->attrib and (FB_SYMBATTRIB_VIS_PRIVATE or FB_SYMBATTRIB_VIS_PROTECTED)) = 0 ) then
		return fbSemanticModelResolutionAccess(sym, TRUE, "member")
	end if

	'' Notes:
	''  - Only UDT members will have visibility flags
	''  - Private/protected members can *only* be accessed from inside
	''    member procedures or the UDT body
	''  - There may be nested namespaces inside those procedures,
	''    from which accesses are possible
	''      (e.g. enum constant initializers)
	''  - UDTs may contain nested namespaces whose members should be
	''    affected by visibility too (e.g. named enums)
	''  - There are no nested procedures
	''  - All UDTs are also namespaces

	'' Walk upwards the symbol's parent namespaces until we find the
	'' symbol's parent UDT. (Usually it's the first parent, but e.g. with
	'' named enums inside UDTs there can be another namespace in between)
	parent = sym
	do
		assert( parent <> @symbGetGlobalNamespc( ) )
		parent = symbGetNamespace( parent )
	loop while( not symbIsStruct( parent ) )

	'' check access based on parent
	return fbSemanticModelResolutionAccess(sym, hsymbCheckAccessParent( sym, parent ), "member")

end function

function symbCheckAccessStruct _
	( _
		byval sym as FBSYMBOL ptr _
	) as integer

	'' - called from hMaybeComplainTypeUsage()
	'' - no early exit and we check all the parents
	'' - neither of symbCheckAccess() nor symbCheckAccessStruct() are
	''   fully correct for every context of access check, so more
	''   work is still needed to get correct access checks.

	dim as FBSYMBOL ptr parent = any

	'' Symbol and all parents have no protected or private?
	parent = sym
	do
		'' symbol (or parents) have private or protected?, do a full check below
		if( (parent->attrib and (FB_SYMBATTRIB_VIS_PRIVATE or FB_SYMBATTRIB_VIS_PROTECTED)) <> 0 ) then
			exit do
		end if

		'' move to parent namespace
		parent = symbGetNamespace( parent )

		'' symbols must have a namespace
		assert( parent <> NULL )

		'' are we at the top namespace that needs to be checked?
		'' then no need to search additional parents
		if( parent = @symbGetGlobalNamespc() ) then
			return fbSemanticModelResolutionAccess(sym, TRUE, "type-chain")
		end if
	loop

	parent = sym
	do
		assert( parent <> @symbGetGlobalNamespc( ) )
		parent = symbGetNamespace( parent )
	loop while( not symbIsStruct( parent ) )

	'' Find the common ancenstor between the symbol to be checked and the
	'' current namespace context.
	do
		'' check access based on parent
		if( hsymbCheckAccessParent( sym, parent ) ) then
			return fbSemanticModelResolutionAccess(sym, TRUE, "type-chain")
		end if

		parent = symbGetNamespace( parent )
	loop while( parent <> @symbGetGlobalNamespc( ) )

	return fbSemanticModelResolutionAccess(sym, FALSE, "type-chain")
end function

function symbCheckConstAssignTopLevel _
	( _
		byval ldtype as FB_DATATYPE, _
		byval rdtype as FB_DATATYPE, _
		byval mode as FB_PARAMMODE, _
		byref matches as integer _
	) as integer

	dim as integer i = any, lcount = any, rcount = any, rmatches = any
	dim as integer lconst = any, rconst = any

	''
	'' Toplevel const:
	''
	''       T := const T    ok (byval copy)
	'' const T :=       T    ok in initialization, not later
	''
	'' T       ptr := T const ptr    ok (byval copy)
	'' T const ptr := T       ptr    ok in initialization, not later
	''
	''
	'' Nested consts:
	''
	'' const T ptr := const T ptr    ok
	'' const T ptr :=       T ptr    ok
	''       T ptr := const T ptr    not ok
	''
	'' Basically the lhs may add CONSTs, but not remove them.
	''
	'' If pointer indirection levels differ, then the check stops at the
	'' last level that they still have in common, for example:
	''
	''     T ptr ptr := const T ptr
	''     (rhs is a pointer to something const, but lhs is a ptr to
	''     something non-const, so they're incompatible)
	''
	''     T ptr := const T ptr ptr
	''     (rhs is a pointer to a non-const "const T ptr"; lhs is a pointer
	''     to something non-const aswell, match)
	''
	''     const T ptr := T const ptr ptr
	''     (rhs is a pointer to a const "T ptr"; lhs is a pointer to a
	''     const something, match)
	''

	matches = 0

	'' no consts? short-circuit
	if( (typeGetConstMask( ldtype ) or typeGetConstMask( rdtype )) = 0 ) then
		return TRUE
	end if

	'' vararg? they aren't type safe anyway
	if( mode = FB_PARAMMODE_VARARG ) then
		return TRUE
	end if

	lcount = typeGetPtrCnt( ldtype )
	rcount = typeGetPtrCnt( rdtype )
	i = 0
	rmatches = rcount

	select case( mode )
	'' byval params need extra matching for overload resolution
	case FB_PARAMMODE_BYVAL
		i = 1
		matches = rcount + 1
		'' top-level const gets precedence...
		if( typeIsConst( ldtype ) ) then
			matches += 1
		end if

	'' just a variable assignment?
	case 0
		i = 1

	'' byref/bydesc param, check every level
	case else
		rmatches += 1
	end select

	'' Walk along all the CONST flags. It's an error if the rhs is CONST
	'' while the lhs isn't, i.e. the lhs "loses" CONSTness.
	while( (i <= lcount) andalso (i <= rcount) )
		lconst = typeIsConstAt( ldtype, i )
		rconst = typeIsConstAt( rdtype, i )

		if( lconst = rconst ) then
			if( matches < rmatches ) then
				matches = rmatches
			end if
		end if

		if( rconst and (not lconst) ) then
			return FALSE
		end if

		rmatches -= 1
		i += 1
	wend

	return TRUE
end function

function symbHasUnsafeConstAddition _
	( _
		byval ldtype as FB_DATATYPE, _
		byval rdtype as FB_DATATYPE, _
		byval mode as FB_PARAMMODE _
	) as integer

	'' Adding a deeper CONST is safe only if every intervening target
	'' pointer is itself CONST. Otherwise an alias can install a pointer
	'' to read-only storage into a slot the original owner treats as writable.
	'' BYREF/BYDESC add an outer indirection, so the slot's own CONST bit
	'' also participates. This predicate must not diagnose overload candidates.
	if( typeIsPtr(ldtype) = FALSE ) then return FALSE
	if( typeGetDtAndPtrOnly(ldtype) <> typeGetDtAndPtrOnly(rdtype) ) then return FALSE
	if( mode = FB_PARAMMODE_VARARG ) then return FALSE

	dim as integer first_level = 1
	if( mode = FB_PARAMMODE_BYREF orelse mode = FB_PARAMMODE_BYDESC ) then first_level = 0
	for level as integer = first_level to typeGetPtrCnt(ldtype)
		if( typeIsConstAt(ldtype, level) andalso typeIsConstAt(rdtype, level) = FALSE ) then
			for intermediate as integer = first_level to level - 1
				if( typeIsConstAt(ldtype, intermediate) = FALSE ) then return TRUE
			next
		end if
	next
	return FALSE
end function

private function hSymbCheckConstAssignFuncPtr _
	( _
		byval lsubtype as FBSYMBOL ptr, _
		byval rsubtype as FBSYMBOL ptr, _
		byref wrnmsg as FB_WARNINGMSG = 0 _
	) as integer

	'' return value:
	'' TRUE = assignment is compatible
	'' FALSE = assignment is not compatible

	function = FALSE

	assert( symbIsProc( lsubtype ) )
	assert( symbIsProc( rsubtype ) )

	''
	'' This is deliberately separate from symbCalcProcMatch().  Overload
	'' resolution needs a ranked match score, while assignment checking
	'' needs the precise warning that explains an incompatible function
	'' pointer.  Sharing either result would couple two different policies.
	''

	'' check for identical return type
	var match = typeCalcMatch( lsubtype->typ, lsubtype->subtype, _
	                           iif( symbIsReturnByRef( lsubtype ), FB_PARAMMODE_BYREF, FB_PARAMMODE_BYVAL ), _
	                           rsubtype->typ, rsubtype->subtype )
	if( match = FB_OVLPROC_NO_MATCH ) then
		wrnmsg = FB_WARNINGMSG_RETURNTYPEMISMATCH
		exit function
	end if

	'' Does one have a BYREF result, but not the other?
	if( symbIsReturnByRef( lsubtype ) <> symbIsReturnByRef( rsubtype ) ) then
		wrnmsg = FB_WARNINGMSG_RETURNMETHODMISMATCH
		exit function
	end if

	'' Different calling convention?
	if( symbAreProcModesEqual( lsubtype, rsubtype ) = FALSE ) then
		wrnmsg = FB_WARNINGMSG_CALLINGCONVMISMATCH
		exit function
	end if

	'' not same number of args
	if( symbGetProcParams( lsubtype ) <> symbGetProcParams( rsubtype ) ) then
		wrnmsg = FB_WARNINGMSG_ARGCNTMISMATCH
		exit function
	end if

	'' Check each parameter
	var lparam = symbGetProcHeadParam( lsubtype )
	var rparam = symbGetProcHeadParam( rsubtype )

	while( lparam )

		'' reverse the assignment checking parameter vs parameter
		'' we want to check that it is safe to access argument using
		'' right hand side parameter type, as if we were assigning
		'' left side to right side.
		var r = symbGetFullType( lparam )
		var l = symbGetFullType( rparam )
		var rs = symbGetSubType( lparam )
		var ls = symbGetSubType( rparam )
		var m = symbGetParamMode( lparam )

		if( symbCheckConstAssign( l, r, ls, rs, m, , wrnmsg ) = FALSE ) then
			exit function
		end if

		lparam = lparam->next
		rparam = rparam->next
	wend

	function = TRUE
end function

function symbCheckConstAssign _
	( _
		byval ldtype as FB_DATATYPE, _
		byval rdtype as FB_DATATYPE, _
		byval lsubtype as FBSYMBOL ptr, _
		byval rsubtype as FBSYMBOL ptr, _
		byval mode as FB_PARAMMODE, _
		byref matches as integer, _
		byref wrnmsg as FB_WARNINGMSG _
	) as integer

	dim ret as integer = any

	'' Only function-pointer mismatches set a specific warning. All other
	'' paths must clear the output, including recursive parameter checks.
	wrnmsg = 0

	''
	'' Const-level compatibility is also used directly by overload
	'' resolution, where function-pointer signatures are ranked separately.
	'' Assignment and conversion paths call this full check so they can
	'' receive a specific function-pointer warning through WRNMSG.
	''
	ret = symbCheckConstAssignTopLevel( ldtype, rdtype, mode, matches )

	if( ret ) then
		'' both types function pointer?
		if( ( typeGetDtOnly( ldType ) = FB_DATATYPE_FUNCTION ) andalso ( typeGetDtOnly( rdType ) = FB_DATATYPE_FUNCTION ) ) then
			ret and= hSymbCheckConstAssignFuncPtr( lsubtype, rsubtype, wrnmsg )
		end if
	end if

	function = ret

end function

private sub hForEachGlobal _
	( _
		byval sym as FBSYMBOL ptr, _
		byval symclass as integer, _
		byval callback as sub( byval as FBSYMBOL ptr ) _
	)

	while( sym )
		select case( symbGetClass( sym ) )
		case FB_SYMBCLASS_NAMESPACE
			hForEachGlobal( symbGetNamespaceTbHead( sym ), symclass, callback )

		case FB_SYMBCLASS_STRUCT
			hForEachGlobal( symbGetCompSymbTb( sym ).head, symclass, callback )

		case FB_SYMBCLASS_SCOPE
			hForEachGlobal( symbGetScopeSymbTbHead( sym ), symclass, callback )

		case symclass
			callback( sym )
		end select

		sym = sym->next
	wend

end sub

sub symbForEachGlobal _
	( _
		byval symclass as integer, _
		byval callback as sub( byval as FBSYMBOL ptr ) _
	)

	assert( callback <> NULL )
	if( callback = NULL ) then exit sub
	hForEachGlobal( symbGetGlobalTbHead( ), symclass, callback )

end sub

private function hGetNamespacePrefix( byval sym as FBSYMBOL ptr ) as string
	dim as FBSYMBOL ptr ns = any
	dim as string s

	if( (sym = NULL) orelse (symbGetHashtb( sym ) = NULL) ) then
		return "<no hash tb>"
	end if

	ns = symbGetNamespace( sym )
	while( (ns <> NULL) andalso (ns <> @symbGetGlobalNamespc( )) )
		s = *symbGetName( ns ) + "." + s

		if( symbGetHashtb( ns ) = NULL ) then
			exit while
		end if

		ns = symbGetNamespace( ns )
	wend

	return s
end function

#if (__FB_DEBUG__ <> 0) orelse defined(__GAS64_DEBUG__)
static shared as const zstring ptr classnames(FB_SYMBCLASS_VAR to FB_SYMBCLASS_NSIMPORT) = _
{ _
	@"var"      , _
	@"const"    , _
	@"proc"     , _
	@"param"    , _
	@"define"   , _
	@"keyword"  , _
	@"label"    , _
	@"namespace", _
	@"enum"     , _
	@"struct"   , _
	@"class"    , _
	@"field"    , _
	@"typedef"  , _
	@"fwdref"   , _
	@"scope"    , _
	@"reserved" , _
	@"nsimport"   _
}

'' For debugging
function typeDumpToStr _
	( _
		byval dtype as integer, _
		byval subtype as FBSYMBOL ptr, _
		byval verbose as boolean _
	) as string

	dim as string dump
	dim as integer ok = any, ptrcount = any, dtypeonly = any
	dim as DZSTRING pointers
	DZstrZero( pointers )

	dump = "["

	if( dtype and FB_DATATYPE_INVALID ) then
		dump += "invalid"
		ok = (subtype = NULL)
	else
		ptrcount = typeGetPtrCnt( dtype )
		assert( ptrcount >= 0 )

		if( typeIsRef( dtype ) ) then
			dump += "byref "
		end if

		if( typeIsConstAt( dtype, ptrcount ) ) then
			dump += "const "
		end if

		dtypeonly = typeGetDtOnly( dtype )
		select case( dtypeonly )
		case FB_DATATYPE_STRUCT
			dump += "struct"
		case FB_DATATYPE_WCHAR
			dump += "wchar"
		case FB_DATATYPE_FIXSTR
			dump += "fixstr"
		case else
			if( (dtypeonly >= 0) and (dtypeonly < FB_DATATYPES) ) then
				dump += *symbGetDatatypeInfo(dtypeonly).name
			else
				dump += "<invalid dtype " & dtypeonly & ">"
			end if
		end select

		if( typeHasMangleDt( dtype ) ) then
			dump += " alias """

			select case typeGetMangleDt( dtype )
			case FB_DATATYPE_CHAR
				dump += "char"
			case FB_DATATYPE_INTEGER, FB_DATATYPE_UINT
				dump += "long"
			case FB_DATATYPE_VA_LIST
				dump += "va_list"
			case else
				dump += "<" & typeGetMangleDt( dtype ) & ">"
			end select

			dump += """"
		end if

		'' UDT name
		select case( typeGetDtOnly( dtype ) )
		case FB_DATATYPE_STRUCT, FB_DATATYPE_ENUM
			if( subtype ) then
				if( symbIsStruct( subtype ) ) then
					dump += " "
					dump += hGetNamespacePrefix( subtype )
					dump += *symbGetName( subtype )
				end if
			end if

		case FB_DATATYPE_NAMESPC
			if( subtype ) then
				if( symbIsNamespace( subtype ) ) then
					if( subtype = @symbGetGlobalNamespc( ) ) then
						dump += " <global namespace>"
					else
						dump += " " + *symbGetName( subtype )
					end if
				end if
			end if
		end select

		for i as integer = (ptrcount-1) to 0 step -1
			if( typeIsConstAt( dtype, i ) ) then
				DZstrConcatAssign( pointers, " const" )
			end if
			DZstrConcatAssign( pointers, " ptr" )
		next
		if( pointers.data <> NULL ) then
			dump += *pointers.data
		end if
		DZstrAllocate( pointers, 0 )

		'' Report unusual subtypes
		if( subtype ) then
			select case( typeGetDtOnly( dtype ) )
			case FB_DATATYPE_STRUCT
				ok = symbIsStruct( subtype )
			case FB_DATATYPE_ENUM
				ok = symbIsEnum( subtype )
			case FB_DATATYPE_NAMESPC
				ok = symbIsNamespace( subtype )
			case FB_DATATYPE_FUNCTION
				ok = symbIsProc( subtype )
			case FB_DATATYPE_FWDREF
				ok = symbIsFwdref( subtype )
			case else
				ok = FALSE
			end select
		else
			select case( typeGetDtOnly( dtype ) )
			case FB_DATATYPE_STRUCT, FB_DATATYPE_ENUM, _
			     FB_DATATYPE_NAMESPC, _
			     FB_DATATYPE_FUNCTION, FB_DATATYPE_FWDREF
				ok = FALSE
			case else
				ok = TRUE
			end select
		end if
	end if

	if( ok = FALSE ) then
		dump += ", "
		if( subtype ) then
			if( (subtype->class >= FB_SYMBCLASS_VAR) and _
			    (subtype->class <  FB_SYMBCLASS_NSIMPORT) ) then
				dump += *classnames(subtype->class)
			else
				dump += str( subtype->class )
			end if
		else
			dump += "NULL"
		end if
	end if

	dump += "]"

	if( verbose ) then
		'' function pointer?
		if( typeGetDtOnly( dtype ) = FB_DATATYPE_FUNCTION ) then
			dump += "{" & symbDumpToStr( subtype, verbose ) & "}"
		end if
	end if

	function = dump
end function

sub typeDump( byval dtype as integer, byval subtype as FBSYMBOL ptr )
	print typeDumpToStr( dtype, subtype )
end sub

private sub hDumpName( byref s as string, byval sym as FBSYMBOL ptr )
	if( sym = @symbGetGlobalNamespc( ) ) then
		s += "<global namespace>"
	else
		s += hGetNamespacePrefix( sym )
	end if

	if( sym->id.name ) then
		s += *sym->id.name
	else
		s += "<unnamed>"
	end if

	if( sym->id.alias ) then
		s += " alias """ + *sym->id.alias + """"
	end if

#if 0
	'' Note: symbGetMangledName() will mangle the proc and set the
	'' "mangled" flag. If this is done too early though, before the proc is
	'' setup properly, then the mangled name will be empty or wrong.
	s += " mangled """ + *symbGetMangledName( sym ) + """"
#endif
end sub

private sub hDumpSymbolFlags( byref s as string, byval sym as FBSYMBOL ptr )

#if 1
	if( (sym->class < FB_SYMBCLASS_VAR) or (sym->class > FB_SYMBCLASS_NSIMPORT) ) then
		s += "<bad class " + str( sym->class ) + "> "
	else
		s += *classnames(sym->class) + " "
	end if
#endif

#if 1
	#macro checkAttrib( ID )
		if( sym->attrib and FB_SYMBATTRIB_##ID ) then
			s += lcase( #ID ) + " "
		end if
	#endmacro

	checkAttrib( SHARED )
	checkAttrib( STATIC )
	checkAttrib( DYNAMIC )
	checkAttrib( COMMON )
	checkAttrib( EXTERN )
	checkAttrib( PUBLIC )
	checkAttrib( PRIVATE )
	checkAttrib( LOCAL )
	checkAttrib( EXPORT )
	checkAttrib( IMPORT )
	checkAttrib( INSTANCEPARAM )
	checkAttrib( PARAMVARBYDESC )
	checkAttrib( PARAMVARBYVAL )
	checkAttrib( PARAMVARBYREF )
	checkAttrib( LITERAL )
	checkAttrib( CONST )
	checkAttrib( TEMP )
	checkAttrib( DESCRIPTOR )
	checkAttrib( FUNCRESULT )
	checkAttrib( REF )
	checkAttrib( VIS_PRIVATE )
	checkAttrib( VIS_PROTECTED )
	checkAttrib( SUFFIXED )

	#macro checkPattrib( ID )
		if( sym->pattrib and FB_PROCATTRIB_##ID ) then
			s += lcase( #ID ) + " "
		end if
	#endmacro

	checkPAttrib( OVERLOADED )
	checkPAttrib( METHOD )
	checkPAttrib( CONSTRUCTOR )
	checkPAttrib( DESTRUCTOR1 )
	checkPAttrib( DESTRUCTOR0 )
	checkPAttrib( OPERATOR )
	checkPAttrib( PROPERTY )
	checkPAttrib( RETURNBYREF )
	checkPAttrib( STATICLOCALS )
	checkPAttrib( ABSTRACT )
	checkPAttrib( VIRTUAL )
	checkPAttrib( NOTHISCONSTNESS )
#endif

#if 1
	#macro checkStat( ID )
		if( sym->stats and FB_SYMBSTATS_##ID ) then
			s += lcase( #ID ) + " "
		end if
	#endmacro

	checkStat( ACCESSED )
	checkStat( CTORINITED )
	checkStat( DECLARED )
	checkStat( IMPLICIT )
	checkStat( RTL )
	checkStat( THROWABLE )
	checkStat( PARSED )
	checkStat( RTTITABLE )
	checkStat( HASALIAS )
	checkStat( VTABLE )
	if( symbIsProc( sym ) ) then
		checkStat( EXCLPARENT )
	else
		checkStat( DONTINIT )
	end if
	checkStat( MAINPROC )
	checkStat( MODLEVELPROC )
	checkStat( FUNCPTR )
	checkStat( JUMPTB )
	checkStat( GLOBALCTOR )
	checkStat( GLOBALDTOR )
	checkStat( CANTDUP )
	if( symbIsProc( sym ) ) then
		checkStat( CANBECLONED )
	else
		checkStat( ARGV )
	end if
	checkStat( HASRTTI )
	checkStat( CANTUNDEF )
	if( symbIsField( sym ) ) then
		checkStat( UNIONFIELD )
	elseif( symbIsProc( sym ) ) then
		checkStat( PROCEMITTED )
	else
		checkStat( TEMPORARY )
	end if

	checkStat( EMITTED )
	checkStat( BEINGEMITTED )
#endif

end sub

function symbDumpToStr _
	( _
		byval sym as FBSYMBOL ptr, _
		byval verbose as boolean _
	) as string

	dim as string s

	if( sym = NULL ) then
		return "<NULL>"
	end if

#if 0
	s += "[" & hex( sym ) & "] "
#endif

	hDumpSymbolFlags( s, sym )

	if( sym->class = FB_SYMBCLASS_NSIMPORT ) then
		s += "from: "
		s += symbDumpToStr( sym->nsimp.imp_ns, verbose )
		return s
	end if

	select case( sym->class )
	case FB_SYMBCLASS_PROC
		s += *symbGetFullProcName( sym )

		select case( symbGetProcMode( sym ) )
		case FB_FUNCMODE_STDCALL    : s += " stdcall"
		case FB_FUNCMODE_STDCALL_MS : s += " stdcallms"
		case FB_FUNCMODE_PASCAL     : s += " pascal"
		case FB_FUNCMODE_CDECL      : s += " cdecl"
		case FB_FUNCMODE_THISCALL   : s += " thiscall"
		case FB_FUNCMODE_FASTCALL   : s += " fastcall"
		case FB_FUNCMODE_FBCALL
			'' The compiler's default calling convention needs no suffix here.
			exit select
		case else
			errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		end select

		if( verbose ) then
			'' Dump parameters recursively (if any)
			s += "("
			dim as DZSTRING params
			DZstrZero( params )
			var param = symbGetProcHeadParam( sym )
			while( param )
				DZstrConcatAssign( params, symbDumpToStr( param, verbose ) )
				param = param->next
				if( param ) then
					DZstrConcatAssign( params, ", " )
				end if
			wend
			if( params.data <> NULL ) then
				s += *params.data
			end if
			DZstrAllocate( params, 0 )
			s += ")"
		end if

	case FB_SYMBCLASS_PARAM
		select case( symbGetParamMode( sym ) )
		case FB_PARAMMODE_BYVAL  : s += "byval "
		case FB_PARAMMODE_BYREF  : s += "byref "
		case FB_PARAMMODE_BYDESC : s += "bydesc "
		case FB_PARAMMODE_VARARG : s += "vararg "
		case else
			errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		end select

		hDumpName( s, sym )

		if( sym->param.mode = FB_PARAMMODE_BYDESC ) then
			s += hDumpDynamicArrayDimensions( sym->param.bydescdimensions )
		end if

		if( sym->param.optexpr <> NULL ) then
			s += "?"
		end if


	case FB_SYMBCLASS_VAR, FB_SYMBCLASS_FIELD
		hDumpName( s, sym )

		'' Array dimensions, if any
		if( symbGetIsDynamic( sym ) ) then
			s += hDumpDynamicArrayDimensions( symbGetArrayDimensions( sym ) )
		elseif( symbGetArrayDimensions( sym ) > 0 ) then
			s += "("
			dim as DZSTRING dimensions
			DZstrZero( dimensions )
			for i as integer = 0 to symbGetArrayDimensions( sym ) - 1
				if( i > 0 ) then
					DZstrConcatAssign( dimensions, ", " )
				end if
				DZstrConcatAssign( dimensions, str( symbArrayLbound( sym, i ) ) )
				DZstrConcatAssign( dimensions, " to " )
				if( symbArrayUbound( sym, i ) = FB_ARRAYDIM_UNKNOWN ) then
					DZstrConcatAssign( dimensions, "..." )
				else
					DZstrConcatAssign( dimensions, str( symbArrayUbound( sym, i ) ) )
				end if
			next
			if( dimensions.data <> NULL ) then
				s += *dimensions.data
			end if
			DZstrAllocate( dimensions, 0 )
			s += ")"
		end if

	case else
		hDumpName( s, sym )
	end select

	s += " "

	if( sym->typ and FB_DATATYPE_INVALID ) then
		if( sym->class = FB_SYMBCLASS_KEYWORD ) then
			s += "<keyword>"
		else
			s += "<invalid>"
		end if
	else
		'' UDTs themselves are FB_DATATYPE_STRUCT, but with NULL subtype,
		'' so treat that as special case, so symbTypeToStr() doesn't crash.
		if( sym->subtype = NULL ) then
			select case as const( sym->typ )
			case FB_DATATYPE_FWDREF
				s += "<fwdref>"
			case FB_DATATYPE_STRUCT
				if( symbIsStruct( sym ) ) then
					if( symbGetUDTIsUnion( sym ) ) then
						s += "<union>"
					else
						s += "<struct>"
					end if
				else
					s += "<struct>"
				end if
			case FB_DATATYPE_ENUM
				s += "<enum>"
			case else
				s += typeDumpToStr( sym->typ, NULL )
			end select
		else
			s += typeDumpToStr( sym->typ, sym->subtype, verbose )
		end if
	end if

	if( symbIsField( sym ) ) then
		if( sym->var_.bits > 0 ) then
			s += " bitfield : " & sym->var_.bits & " (" & sym->var_.bitpos & ".." & sym->var_.bitpos + sym->var_.bits - 1 & ")"
		end if

		s += " offset=" & sym->ofs
	end if

	function = s
end function

sub symbDump( byval sym as FBSYMBOL ptr, byval verbose as integer = 0 )
	print "symbDump [" + hex( sym ) + "]:"
	if( sym = NULL ) then
		exit sub
	end if
	print symbDumpToStr( sym, verbose )
end sub

sub symbDumpNamespace( byval ns as FBSYMBOL ptr )
	print "symbDumpNamespace [" + hex( ns ) + "]:"
	if( ns = NULL ) then
		exit sub
	endif
	select case( ns->class )
	case FB_SYMBCLASS_STRUCT, FB_SYMBCLASS_ENUM, FB_SYMBCLASS_NAMESPACE
		exit select

	case else
		print "symbDumpNamespace(): not a namespace"
	end select

	print symbDumpToStr( ns ) + ":"

	var i = symbGetCompSymbTb( ns ).head
	while( i )
		print "    symtb: " + symbDumpToStr( i )
		i = i->next
	wend

	'' For each bucket in the hashtb...
	var hash = @symbGetCompHashTb( ns ).tb
	for index as integer = 0 to hash->nodes-1
		'' For each item in this bucket...
		'' (can have multiple items in case of hash collisions)
		var hashitem = hash->list[index].head
		while( hashitem )
			'' The user data stored in the hashtb entry is the "head" symbol.
			'' It can link to more symbols through its FBSYMBOL.hash.next field.
			'' symbNewSymbol() prepends new symbols to that list, so they shadow the previous ones.
			''   1st/head symbol = the one from the current scope
			''   other symbols   = shadowed symbols from parent scopes
			dim as FBSYMBOL ptr sym = hashitem->data
			var bucketprefix = "    hashtb[" & index & "]: "
			print bucketprefix + *hashitem->name + " = " + symbDumpToStr( sym )
			while( sym->hash.next )
				sym = sym->hash.next
				print space(len(bucketprefix)) + "next: " + symbDumpToStr( sym )
			wend
			hashitem = hashitem->next
		wend
	next
end sub

sub symbDumpChain( byval chain_ as FBSYMCHAIN ptr )
	print "symchain [" + hex( chain_ ) + "]:"
	if( chain_ ) then
		'' Also printing the "index" in the chain, so we can differentiate between
		'' symbols from the same FBSYMCHAIN node (linked by their FBSYMBOL.hash.next fields),
		'' and symbols in different FBSYMCHAIN nodes (linked via symbChainGetNext()).
		var i = 0
		do
			var sym = chain_->sym
			do
				print "   " & i & "  " + symbDumpToStr( sym )
				sym = sym->hash.next
			loop while( sym )
			i += 1
			chain_ = symbChainGetNext( chain_ )
		loop while( chain_ )
	end if
end sub

sub symbDumpLookup( byval id as zstring ptr )

	static as zstring * FB_MAXNAMELEN+1 sname
	'' hUcase( *id, sname )
	sname = *id
	id = @sname

	print "symbol: " & *id

	if( symbGetCurrentNamespc( ) <> NULL ) then
		print "namespace: " & symbDumpToStr( symbGetCurrentNamespc( ) )
	else
		print "global namespace"
	end if

	dim as uinteger index = hashHash( id )
	dim as FBHASHTB ptr hashtb = any
	hashtb = symb.hashlist.tail
	do while( hashtb <> NULL )
		dim as FBSYMBOL ptr sym = hashLookupEx( @hashtb->tb, id, index )
		while( sym )
			print symbDumpToStr( sym )
			sym = sym->hash.next
		wend
		hashtb = hashtb->prev
	loop

	dim as FBSYMCHAIN ptr imp_chain = hashLookupEx( @symb.imphashtb, id, index )
	symbDumpChain( imp_chain )

end sub
#endif '' __FB_DEBUG__

dim shared as const zstring ptr classnamesPretty(FB_SYMBCLASS_VAR to FB_SYMBCLASS_NSIMPORT) = _
{ _
	@"variable", _
	@"constant", _
	@"procedure", _
	@"parameter", _
	@"#define", _
	@"keyword", _
	@"label", _
	@"namespace", _
	@"enum", _
	@"type", _
	@"class", _
	@"field", _
	@"type alias", _
	@"forward reference", _
	@"scope", _
	@"reserved", _
	@"namespace import" _
}

function symbDumpPrettyToStr( byval sym as FBSYMBOL ptr ) as string
	function = *classnamesPretty(sym->class) + " " + *sym->id.name
end function

'' end of symbols/symb.bas
