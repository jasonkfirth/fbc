'' Project: FreeBASIC compiler - BASIC declaration grammar
'' -----------------------------------------
''
'' File: parser/declarations/parser-decl-typedef.bas
''
'' Purpose:
''
''     Parse typedef (TYPE foo AS bar) declarations.
''
'' Responsibilities:
''
''     - parse the declaration family described below
''     - resolve types and symbols and build typed initializers
''
'' This file intentionally does NOT contain:
''
''     - symbol table allocation or target instruction selection
''

'' typedef (TYPE foo AS bar) declarations
''
'' chng: sep/2004 written [v1ctor]


#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "parser/parser.bi"
#include once "tooling/semantic-recovery.bi"

declare function parserGetLastTypeAlias( ) as FBSYMBOL ptr
declare sub fbSemanticModelTypeAliasDeclaration(byval subject as FBSYMBOL ptr, byval alias_symbol as FBSYMBOL ptr)


declare sub fbSemanticModelDeclarationRepeat(byval sym as FBSYMBOL ptr, byref kind as const string, _
	byval repeated as integer, byref source as LEX_LOCATION)

declare sub fbSemanticModelTypeDeclarationSpelling(byval sym as FBSYMBOL ptr, byval spelling as const zstring ptr, _
	byref kind as const string, byref source as LEX_LOCATION)

declare sub fbSemanticModelExportBinding _
	( _
		byval sym as FBSYMBOL ptr, _
		byref source as LEX_LOCATION, _
		byval is_declaration as integer _
	)

private sub hPtrDecl(byref dtype as integer)
	dim as integer ptr_cnt = 0

	'' (CONST (PTR|POINTER) | (PTR|POINTER))*
	do
		select case as const lexGetToken( )
		'' CONST PTR?
		case FB_TK_CONST
			lexSkipToken( LEXCHECK_POST_SUFFIX )

			select case lexGetToken( )
			case FB_TK_PTR, FB_TK_POINTER
				if( ptr_cnt >= FB_DT_PTRLEVELS ) then
					errReport( FB_ERRMSG_TOOMANYPTRINDIRECTIONS )
				else
					dtype = typeSetIsConst( typeAddrOf( dtype ) )
					ptr_cnt += 1
				end if

				lexSkipToken( LEXCHECK_POST_SUFFIX )

			case else
				errReport( FB_ERRMSG_EXPECTEDPTRORPOINTER )
				exit do
			end select

		'' PTR|POINTER?
		case FB_TK_PTR, FB_TK_POINTER
			if( ptr_cnt >= FB_DT_PTRLEVELS ) then
				errReport( FB_ERRMSG_TOOMANYPTRINDIRECTIONS )
			else
				dtype = typeAddrOf( dtype )
				ptr_cnt += 1
			end if

			lexSkipToken( LEXCHECK_POST_SUFFIX )

		case else
			exit do
		end select
	loop
end sub

private function hReadType _
	( _
		byref dtype as integer, _
		byref subtype as FBSYMBOL ptr, _
		byref lgt as longint, _
		byref is_fixlenstr as integer, _
		byref forward_site as LEX_LOCATION _
	) as zstring ptr

	static as zstring * FB_MAXNAMELEN+1 tname
	forward_site.start_line = 0

	if( cSymbolType( dtype, subtype, lgt, is_fixlenstr, FB_SYMBTYPEOPT_ALLOWFORWARD ) ) then
		return NULL
	end if

	'' Everything not recognized by cSymbolType() is either still undefined,
	'' so we'll make it a forward ref, or it's an existing forward ref, and
	'' we'll look it up.
	'' Note: cSymbolType() could have parsed a CONST before the unknown typname

	'' Get the forward ref's name
	'' The forward reference identifier can be anything that's valid for
	'' UDTs. The UDT must be declared to resolve the forward reference, and
	'' there's no point allowing names that couldn't be used then.
	select case( lexGetClass( ) )
	case FB_TKCLASS_IDENTIFIER, FB_TKCLASS_QUIRKWD
		forward_site = lexGetCurrentLocation( )
		tname = *lexGetText( )
		lexSkipToken( LEXCHECK_POST_SUFFIX )
	case else
		errReport( FB_ERRMSG_EXPECTEDIDENTIFIER )
		tname = *symbUniqueId( )
		hSkipStmt( )
	end select

	'' Parse any PTR's since cSymbolType() didn't handle it
	'' dtype is modified as needed
	hPtrDecl( dtype )

	return @tname
end function

private sub hAddForwardRef _
	( _
		byval pid as zstring ptr, _
		byval pfwdname as zstring ptr, _
		byref dtype as integer, _
		byref subtype as FBSYMBOL ptr, _
		byref lgt as longint, _
		byref is_fixlenstr as integer, _
		byval attrib as FB_SYMBATTRIB _
	)

	dim as integer ptrcount = typeGetPtrCnt( dtype )
	dim as integer constmask = typeGetConstMask( dtype )

	'' Pointing to itself (TYPE X AS X)? Then it's a void...
	hUcase( pfwdname, pfwdname )
	hUcase( pid, pid )
	if( *pfwdname = *pid ) then

		''dtype = typeJoin( dtype, FB_DATATYPE_VOID )
		dtype = FB_DATATYPE_VOID

		/'
		dtype = (dtype and not FB_DT_TYPEMASK) or FB_DATATYPE_VOID
		'/

		subtype = NULL
		lgt = 0
		is_fixlenstr = FALSE
	else

		'' The typeJoin()'s will remove the PTR's off the typedef's type, but we
		'' want to preserve them, so we need to restore them later.
		'' But typeJoin() doesn't adjust the CONST mask -- that seems wrong...
		'' (if PTR's are removed, their CONST should be removed aswell, if set)
		'' Because of that the type will seem to be const even though it isn't
		'' (CONST bits are set but ptrcount is 0),
		'' and the typeMultAddrOf() will preserve this error when adding back the
		'' pointer count...
		''dtype = typeJoin( dtype, FB_DATATYPE_FWDREF )

		'' So how about that: (dtype will be FB_DATATYPE_INVALID for fwdref's
		'' anyways, at best cSymbolType() and/or hPtrDecl() added CONST's/PTR's)
		dtype = FB_DATATYPE_FWDREF

		/'
		'' Or this way: Replace only the type but preserve everything else
		dtype = (dtype and not FB_DT_TYPEMASK) or FB_DATATYPE_FWDREF
		'/

		'' Create a forward reference
		subtype = symbAddFwdRef( pfwdname )
		lgt = -1

		if( subtype ) then
			'' set visibility flags
			subtype->attrib or= (attrib and FB_SYMBATTRIB_VIS_PRIVATE)
			subtype->attrib or= (attrib and FB_SYMBATTRIB_VIS_PROTECTED)
		end if

		'' Already exists? (happens e.g. with the multiple declaration syntax)
		if( subtype = NULL ) then
			'' Lookup the existing one
			subtype = symbLookupByNameAndClass( symbGetCurrentNamespc( ), _
			                                    pfwdname, _
			                                    FB_SYMBCLASS_FWDREF, _
			                                    TRUE, _
			                                    FALSE )

			if( subtype = NULL ) then
				errReport( FB_ERRMSG_DUPDEFINITION )
				'' error recovery: fake a symbol
				subtype = symbAddFwdRef( symbUniqueLabel( ) )

			end if
		end if
	end if

	'' Restore the PTR's & CONST's on the type
	dtype = typeMultAddrOf( dtype, ptrcount ) or constmask
end sub

private function hReadTypedefAlignment( byref typealign as integer ) as integer
	typealign = 0
	if( lexGetToken( ) <> FB_TK_FIELD ) then
		return TRUE
	end if

	'' FIELD = ConstExpression raises the alias's minimum natural alignment.
	lexSkipToken( LEXCHECK_POST_SUFFIX )
	if( cAssignToken( ) = FALSE ) then
		errReport( FB_ERRMSG_SYNTAXERROR )
		return FALSE
	end if

	dim as ASTNODE ptr expr = cExpression( )
	if( expr = NULL ) then
		errReport( FB_ERRMSG_EXPECTEDEXPRESSION )
		return FALSE
	end if
	if( astIsCONST( expr ) = FALSE ) then
		errReport( FB_ERRMSG_EXPECTEDCONST )
		astDelTree( expr )
		return FALSE
	end if

	dim as longint requested = astConstFlushToInt( expr )
	if( (requested < 1) or (requested > 16) or _
	    ((requested and (requested - 1)) <> 0) ) then
		errReport( FB_ERRMSG_INVALIDSIZE, TRUE )
		return FALSE
	end if

	typealign = requested
	return TRUE
end function

private sub hAddTypedef _
	( _
		byval pid as zstring ptr, _
		byval pfwdname as zstring ptr, _
		byval dtype as integer, _
		byval subtype as FBSYMBOL ptr, _
		byval lgt as longint, _
		byval is_fixlenstr as integer, _
		byval attrib as FB_SYMBATTRIB, _
		byref semantic_site as LEX_LOCATION, _
		byval has_site as integer, _
		byref forward_site as LEX_LOCATION, _
		byval semantic_type_alias as FBSYMBOL ptr, _
		byval requested_typealign as integer _
	)

	dim as integer typealign = requested_typealign
	if( typeGetPtrCnt(dtype) = 0 andalso semantic_type_alias <> NULL ) then
		if( semantic_type_alias->typealign > typealign ) then
			typealign = semantic_type_alias->typealign
		end if
	end if

	'' Forward ref? Note: may update dtype & co
	if( pfwdname <> NULL ) then
		hAddForwardRef( pid, pfwdname, dtype, subtype, lgt, is_fixlenstr, attrib )
		if( (subtype <> NULL) and (forward_site.start_line > 0) ) then
			'' The chosen forward symbol exists only after the compiler has
			'' completed this step. Observing it here preserves the first use
			'' without changing lookup by creating a symbol prematurely.
			fbSemanticModelExportBinding(subtype, forward_site, FALSE)
		end if
	end if

	dim as FBSYMBOL ptr typedef = symbAddTypedef( pid, dtype, subtype, lgt )
	if( typedef ) then
		'' Alignment belongs to the alias. Forward users resolve to the
		'' underlying type independently of this declaration's override.
		typedef->typealign = typealign
		fbSemanticModelTypeAliasDeclaration(typedef, semantic_type_alias)
		if( is_fixlenstr ) then
			symbSetIsFixLenStr( typedef )
		end if

		'' set visibility flags
		typedef->attrib or= (attrib and FB_SYMBATTRIB_VIS_PRIVATE)
		typedef->attrib or= (attrib and FB_SYMBATTRIB_VIS_PROTECTED)
		if( has_site ) then
			fbSemanticModelExportBinding(typedef, semantic_site, TRUE)
			fbSemanticModelTypeDeclarationSpelling(typedef, pid, "alias", semantic_site)
			fbSemanticModelDeclarationRepeat(typedef, "typedef", FALSE, semantic_site)
		end if
	else
		'' check if the dup definition is different
		dim as integer isdup = TRUE
		dim as FBSYMBOL ptr sym = any

		sym = symbLookupByNameAndClass( symbGetCurrentNamespc( ), _
		                                pid, _
		                                FB_SYMBCLASS_TYPEDEF, _
		                                FALSE, _
		                                FALSE )

		if( sym <> NULL ) then
			if( symbGetFullType( sym ) = dtype ) then
				if( symbGetSubType( sym ) = subtype ) then
					if( sym->typealign = typealign ) then isdup = FALSE
				end if
			end if
		end if

		if( isdup ) then
			errReport( FB_ERRMSG_DUPDEFINITION, TRUE )
		elseif( has_site ) then
			fbSemanticModelExportBinding(sym, semantic_site, TRUE)
			fbSemanticModelTypeDeclarationSpelling(sym, pid, "alias", semantic_site)
			fbSemanticModelDeclarationRepeat(sym, "typedef", _
				(sym->lgt = lgt) and (symbGetIsFixLenStr(sym) = is_fixlenstr), semantic_site)
		end if
	end if
end sub

private function hReadId _
	( _
		byref semantic_site as LEX_LOCATION, _
		byref has_site as integer _
	) as zstring ptr

	static as zstring * FB_MAXNAMELEN+1 id

	'' Namespace identifier if it matches the current namespace
	cCurrentParentId()
	has_site = FALSE

	select case as const lexGetClass( )
	case FB_TKCLASS_IDENTIFIER, FB_TKCLASS_KEYWORD, FB_TKCLASS_QUIRKWD
		semantic_site = lexGetCurrentLocation( )
		has_site = TRUE

		if( fbLangOptIsSet( FB_LANG_OPT_PERIODS ) ) then
			'' if inside a namespace, symbols can't contain periods (.)'s
			if( symbIsGlobalNamespc( ) = FALSE ) then
				if( lexGetPeriodPos( ) > 0 ) then
					errReport( FB_ERRMSG_CANTINCLUDEPERIODS )
				end if
			end if
		end if

		id = *lexGetText( )
		lexSkipToken( LEXCHECK_POST_SUFFIX )

	case else
		errReport( FB_ERRMSG_EXPECTEDIDENTIFIER )
		'' error recovery: fake an id
		id = *symbUniqueLabel( )
		fbSemanticModelRecoveryName(id, __FUNCTION__, _
			"parser/declarations/parser-decl-typedef.bas", __LINE__)
	end select

	function = @id

end function

'' MultipleTypedef  =  TYPE AS SymbolType symbol (',' symbol)*
sub cTypedefMultDecl( byval attrib as FB_SYMBATTRIB )
	if( cCompStmtIsAllowed( FB_CMPSTMT_MASK_DECL or FB_CMPSTMT_MASK_CODE ) = FALSE ) then
		hSkipStmt( )
		exit sub
	end if

	'' AS
	lexSkipToken( LEXCHECK_POST_SUFFIX )

	'' SymtolType
	dim as integer dtype, is_fixlenstr
	dim as longint lgt
	dim as FBSYMBOL ptr subtype
	dim as LEX_LOCATION forward_site
	var pfwdname = hReadType( dtype, subtype, lgt, is_fixlenstr, forward_site )
	dim as FBSYMBOL ptr semantic_type_alias = parserGetLastTypeAlias( )
	dim as integer requested_typealign
	if( hReadTypedefAlignment( requested_typealign ) = FALSE ) then
		hSkipStmt( )
		exit sub
	end if

	do
		'' Parse the ID
		dim as LEX_LOCATION semantic_site
		dim as integer has_site
		var pid = hReadId( semantic_site, has_site )

		hAddTypedef( pid, pfwdname, dtype, subtype, lgt, is_fixlenstr, attrib, _
		             semantic_site, has_site, forward_site, semantic_type_alias, _
		             requested_typealign )

		'' ','?
	loop while( hMatch( CHAR_COMMA ) )
end sub

'' SingleTypedef  =  TYPE symbol AS SymbolType (',' symbol AS SymbolType)*
sub cTypedefSingleDecl _
	( _
		byval attrib as FB_SYMBATTRIB, _
		byval pid as zstring ptr, _
		byref semantic_site as LEX_LOCATION, _
		byval has_site as integer _
	)
	'' note: given id can be Ucase()'d

	if( cCompStmtIsAllowed( FB_CMPSTMT_MASK_DECL or FB_CMPSTMT_MASK_CODE ) = FALSE ) then
		hSkipStmt( )
		exit sub
	end if

	do
		'' AS?
		if( hMatch( FB_TK_AS, LEXCHECK_POST_SUFFIX ) = FALSE ) then
			errReport( FB_ERRMSG_SYNTAXERROR )
		end if

		'' SymtolType
		dim as integer dtype, is_fixlenstr
		dim as longint lgt
		dim as FBSYMBOL ptr subtype
		dim as LEX_LOCATION forward_site
		var pfwdname = hReadType( dtype, subtype, lgt, is_fixlenstr, forward_site )
		dim as FBSYMBOL ptr semantic_type_alias = parserGetLastTypeAlias( )
		dim as integer requested_typealign
		if( hReadTypedefAlignment( requested_typealign ) = FALSE ) then
			hSkipStmt( )
			exit sub
		end if

		hAddTypedef( pid, pfwdname, dtype, subtype, lgt, is_fixlenstr, attrib, _
		             semantic_site, has_site, forward_site, semantic_type_alias, _
		             requested_typealign )

		'' ','?
		if( hMatch( CHAR_COMMA ) = FALSE ) then
			exit do
		end if

		'' Parse the next ID
		pid = hReadId( semantic_site, has_site )
	loop
end sub

'' end of parser/declarations/parser-decl-typedef.bas
