'' Project: FreeBASIC compiler - BASIC declaration grammar
'' -----------------------------------------
''
'' File: parser/declarations/parser-decl-enum.bas
''
'' Purpose:
''
''     Parse enumerator (ENUM) declarations.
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

'' enumerator (ENUM) declarations
''
'' chng: sep/2004 written [v1ctor]
'' chng: jul/2021 don't allow ENUM between SELECT and CASE [jeffm]


#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "parser/parser.bi"
#include once "tooling/semantic-constructs.bi"
#include once "ast/ast.bi"
#include once "tooling/semantic-recovery.bi"

declare sub fbSemanticModelExportBinding _
	( _
		byval sym as FBSYMBOL ptr, _
		byref source as LEX_LOCATION, _
		byval is_declaration as integer _
	)

declare sub fbSemanticModelEnumElement _
	( byval owner as FBSYMBOL ptr, byval member as FBSYMBOL ptr, _
	  byval explicit_initializer as integer, byval initializer as longint )

declare sub fbSemanticModelEnumDeclaration _
	( byval owner as FBSYMBOL ptr, byval statement as longint )

declare sub fbSemanticModelTypeDeclarationSpelling(byval sym as FBSYMBOL ptr, byval spelling as const zstring ptr, _
	byref kind as const string, byref source as LEX_LOCATION)

'':::
''EnumConstDecl     =   ID ('=' ConstExpression)? .
''
private sub hEnumConstDecl _
	( byval id as zstring ptr, byref value as longint, _
	  byref semantic_explicit as integer, byref semantic_initializer as longint )
	dim as ASTNODE ptr expr = any
	semantic_explicit = FALSE
	semantic_initializer = 0

	'' '='?
	if( cAssignToken( ) ) then
		semantic_explicit = TRUE
		'' ConstExpression
		expr = cExpression( )
		if( expr = NULL ) then
			errReport( FB_ERRMSG_EXPECTEDCONST )
			'' error recovery: skip till next ','
			hSkipUntil( CHAR_COMMA )
			return
		end if

		if( astIsCONST( expr ) = FALSE ) then
			errReport( FB_ERRMSG_EXPECTEDCONST )
			'' error recovery: no value change
			astDelTree( expr )
			return
		end if

		'' not an integer? (CHAR or WCHAR will fail in astIsCONST())
		if( astGetDataClass( expr ) <> FB_DATACLASS_INTEGER ) then
			errReportWarn( FB_WARNINGMSG_IMPLICITCONVERSION, id )
		end if

		'' Flushing consumes this AST. Retain its original parsed expression
		'' identity before conversion to the enum's selected integer storage.
		semantic_initializer = expr->semantic_expression
		value = astConstFlushToInt( expr )
	end if
end sub

'':::::
''EnumBody      =   (EnumDecl (',' EnumDecl)? Comment? SttSeparator)+ .
''
private sub hEnumBody( byref owner as FBSYMBOL, byval attrib as FB_SYMBATTRIB )
	static as zstring * FB_MAXNAMELEN+1 id
	dim as longint value = any
	dim as LEX_LOCATION semantic_site

	value = 0

	do
		'' Both parsers consume tokens. Always check for a separator after
		'' a comment, including when the comment itself was consumed.
		do
			dim as integer comment_found = cComment( )
			dim as integer separator_found = cStmtSeparator( )
			if( (comment_found = FALSE) andalso (separator_found = FALSE) ) then exit do
		loop until lexGetToken( ) = FB_TK_EOF

		select case lexGetToken( )
		case FB_TK_EOF, FB_TK_END
			exit do

		case else
			dim as LEX_LOCATION statement_source = lexGetCurrentLocation( )
			dim as integer statement_errors = errGetCount( )
			dim as longint statement = fbSemanticModelStatementBegin(statement_source, lexGetToken( ), lexGetClass( ))

			'' ID ConstDecl (',' ID ConstDecl)*
			do
				dim as integer has_site = FALSE
				'' ID?
				select case lexGetClass( )
				case FB_TKCLASS_IDENTIFIER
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

				case FB_TKCLASS_QUIRKWD
					'' only if inside a ns and if not local
					if( symbIsGlobalNamespc( ) orelse (parser.scope > FB_MAINSCOPE) ) then
						errReport( FB_ERRMSG_DUPDEFINITION )
						'' error recovery: fake an id
						id = *symbUniqueLabel( )
						fbSemanticModelRecoveryName(id, __FUNCTION__, _
							"parser/declarations/parser-decl-enum.bas", __LINE__)
					else
						semantic_site = lexGetCurrentLocation( )
						has_site = TRUE
						id = *lexGetText( )
					end if

				case else
					exit do
				end select

				lexSkipToken( LEXCHECK_POST_SUFFIX )

				'' ConstDecl
				dim as integer semantic_explicit
				dim as longint semantic_initializer
				hEnumConstDecl( @id, value, semantic_explicit, semantic_initializer )

				dim as FBSYMBOL ptr enum_element = symbAddEnumElement( @owner, @id, value, attrib )
				if( enum_element = NULL ) then
					errReportEx( FB_ERRMSG_DUPDEFINITION, id )
				else
					if( has_site ) then
						fbSemanticModelExportBinding(enum_element, semantic_site, TRUE)
						fbSemanticModelTypeDeclarationSpelling(enum_element, @id, "enum-member", semantic_site)
					end if
					fbSemanticModelEnumElement(@owner, enum_element, semantic_explicit, semantic_initializer)
				end if

				value += 1

				'' ','?
				if( lexGetToken( ) <> CHAR_COMMA ) then
					exit do
				end if

				lexSkipToken( )
			loop

			dim as LEX_LOCATION statement_ending = lexGetLastLocation( )
			fbSemanticModelStatementEnd(statement, "enumerator", statement_ending, statement_errors)
			'' Comment? SttSeparator
			cComment( )

			'' emit the current line in text form
			hEmitCurrLine( )

			if( cStmtSeparator( ) = FALSE ) then
				errReport( FB_ERRMSG_EXPECTEDEOL )
				'' error recovery: skip until next line or stmt
				hSkipUntil( INVALID, TRUE )
			end if
		end select
	loop

	'' nothing added?
	if( symbGetEnumElements( @owner ) = 0 ) then
		errReport( FB_ERRMSG_NOELEMENTSDEFINED )
	end if
end sub

'' EnumDecl  =
''  ENUM ID? (ALIAS LITSTR)? EXPLICIT?
''      EnumLine+
''  END ENUM .
sub cEnumDecl( byval attrib as FB_SYMBATTRIB )
	static as zstring * FB_MAXNAMELEN+1 id
	dim as FBSYMBOL ptr e = any
	dim as LEX_LOCATION semantic_site
	dim as integer has_site = FALSE
	dim as longint semantic_statement = fbSemanticModelCurrentStatement( )

	'' ENUM doesn't generate any code, but should not be allowed between SELECT and CASE
	if( cCompStmtIsAllowed( FB_CMPSTMT_MASK_DECL or FB_CMPSTMT_MASK_CODE ) = FALSE ) then
		'' error recovery: skip the whole compound stmt
		hSkipCompound( FB_TK_ENUM )
		exit sub
	end if

	'' ENUM
	lexSkipToken( LEXCHECK_POST_SUFFIX )

	'' ID?
	select case lexGetClass( )
	case FB_TKCLASS_IDENTIFIER, FB_TKCLASS_QUIRKWD

		if( fbLangOptIsSet( FB_LANG_OPT_PERIODS ) ) then
			'' if inside a namespace, symbols can't contain periods (.)'s
			if( symbIsGlobalNamespc( ) = FALSE ) then
				if( lexGetPeriodPos( ) > 0 ) then
					errReport( FB_ERRMSG_CANTINCLUDEPERIODS )
				end if
			end if
		end if

		id = *lexGetText( )
		semantic_site = lexGetCurrentLocation( )
		has_site = TRUE
		lexSkipToken( LEXCHECK_POST_LANG_SUFFIX )

	case else
		id = *symbUniqueId( )
		attrib or= FB_SYMBATTRIB_ANONYMOUS
	end select

	'' [ALIAS "id"]
	dim as zstring ptr palias = cAliasAttribute()

	'' EXPLICIT?
	dim as integer isexplicit = FALSE
	if( lexGetToken( ) = FB_TK_EXPLICIT ) then
		lexSkipToken( LEXCHECK_POST_SUFFIX )
		isexplicit = TRUE
	end if

	''
	'' Normally, Enums are namespaces containing their constants, and a
	'' Using will automatically be done below to import the constants into
	'' the parent namespace unless the Enum was declared Explicit.
	''
	'' This way, an Enum's constants can be accessed via "constid" or
	'' "enumid.constid", and an Explicit Enum's constants can only be
	'' accessed via the latter.
	''
	'' Non-Explicit Enums inside Extern blocks have special behaviour
	'' though, they're not treated as separate namespaces. Instead, the
	'' constants are added to the parent namespace directly. Access to them
	'' via "enumid.constid" is disallowed (FB_ERRMSG_NONSCOPEDENUM).
	''

	dim as integer use_hashtb = (parser.mangling = FB_MANGLING_BASIC)
	use_hashtb or= isexplicit

	e = symbAddEnum( @id, palias, attrib, use_hashtb )
	if( e = NULL ) then
		errReportEx( FB_ERRMSG_DUPDEFINITION, id )
		'' error recovery: create a fake symbol
		e = symbAddEnum( symbUniqueLabel( ), NULL, FB_SYMBATTRIB_NONE, use_hashtb )
		if( e = NULL ) then
			'' Even the recovery symbol failed. Do not enter a missing namespace.
			hSkipCompound( FB_TK_ENUM )
			exit sub
		end if
	elseif( has_site ) then
		fbSemanticModelExportBinding(e, semantic_site, TRUE)
		fbSemanticModelTypeDeclarationSpelling(e, @id, "enum", semantic_site)
	end if

	'' Comment? SttSeparator
	cComment( )

	'' emit the current line in text form
	hEmitCurrLine( )

	if( cStmtSeparator( ) = FALSE ) then
		errReport( FB_ERRMSG_SYNTAXERROR )
		'' error recovery: skip until next line or stmt
		hSkipUntil( INVALID, TRUE )
	end if

	'' if in BASIC mangling mode, start a new scope
	if( use_hashtb ) then
		symbNestBegin( e, FALSE )
	end if

	'' EnumBody (enum elements don't inherit anonymous attribute)
	dim as longint semantic_construct = fbSemanticModelConstructBegin(FB_TK_ENUM)
	hEnumBody( *e, attrib and (not FB_SYMBATTRIB_ANONYMOUS) )
	fbSemanticModelEnumDeclaration(e, semantic_statement)

	'' close scope
	if( use_hashtb ) then
		symbNestEnd( FALSE )
	end if

	'' END ENUM
	if( lexGetToken( ) <> FB_TK_END ) then
		errReport( FB_ERRMSG_EXPECTEDENDENUM )
		'' error recovery: skip until next stmt
		hSkipStmt( )
	else
		lexSkipToken( LEXCHECK_POST_SUFFIX )

		if( lexGetToken( ) <> FB_TK_ENUM ) then
			errReport( FB_ERRMSG_EXPECTEDENDENUM )
			'' error recovery: skip until next stmt
			hSkipStmt( )
		else
			lexSkipToken( LEXCHECK_POST_SUFFIX )

			if( isexplicit = FALSE ) then
				'' if in BASIC mangling mode, do an implicit 'USING enum'
				if( use_hashtb ) then
					symbNamespaceImport( e )
				end if
			end if
		end if
	end if
	dim as LEX_LOCATION semantic_ending = lexGetLastLocation( )
	fbSemanticModelConstructEnd(semantic_construct, semantic_ending)
end sub

'' end of parser/declarations/parser-decl-enum.bas
