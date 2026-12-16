'' Project: FreeBASIC compiler - BASIC intrinsic syntax
'' -----------------------------------------
''
'' File: parser/intrinsics/parser-quirk-data.bas
''
'' Purpose:
''
''     Parse quirk storage statements (RESTORE, READ, DATA) parsing.
''
'' Responsibilities:
''
''     - parse the intrinsic statement or function family described below
''     - validate arguments before building AST and runtime calls
''
'' This file intentionally does NOT contain:
''
''     - the runtime implementation of those intrinsics
''

'' quirk storage statements (RESTORE, READ, DATA) parsing
''
'' chng: sep/2004 written [v1ctor]


#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "parser/parser.bi"
#include once "runtime/rtl.bi"
#include once "ast/ast.bi"
#include once "tooling/semantic-hooks.bi"
#include once "tooling/semantic-data.bi"
#include once "tooling/semantic-constructs.bi"

declare sub fbSemanticModelExportBinding _
	( _
		byval sym as FBSYMBOL ptr, _
		byref source as LEX_LOCATION, _
		byval is_declaration as integer _
	)

'':::::
''DataStmt        =   RESTORE LABEL?
''                |   READ Variable{int|flt|str} (',' Variable{int|flt|str})*
''                |   DATA literal|constant (',' literal|constant)*
''
function cDataStmt  _
	( _
		byval tk as FB_TOKEN _
	) as integer

	select case tk
	'' RESTORE LABEL?
	case FB_TK_RESTORE
		lexSkipToken( LEXCHECK_POST_SUFFIX )

		'' LABEL?
		dim as FBSYMBOL ptr sym = NULL
		select case lexGetClass( )
		case FB_TKCLASS_IDENTIFIER, FB_TKCLASS_QUIRKWD, FB_TKCLASS_NUMLITERAL
			dim as FBSYMCHAIN ptr chain_ = any
			dim as FBSYMBOL ptr base_parent = any
			dim as LEX_LOCATION semantic_site = lexGetCurrentLocation( )

			chain_ = cIdentifier( base_parent )

			sym = symbFindByClass( chain_, FB_SYMBCLASS_LABEL )
			if( sym = NULL ) then
				sym = symbAddLabel( lexGetText( ), _
									FB_SYMBOPT_MOVETOGLOB or FB_SYMBOPT_CREATEALIAS )
				if( sym = NULL ) then
					errReport( FB_ERRMSG_DUPDEFINITION )
					hSkipStmt( )
					return TRUE
				end if
			end if
			fbSemanticModelExportBinding(sym, semantic_site, FALSE)
			lexSkipToken( LEXCHECK_POST_SUFFIX )
		end select

		return rtlDataRestore( sym, NULL, TRUE, fbSemanticModelCurrentStatement( ) )

	'' READ Variable{int|flt|str} (',' Variable{int|flt|str})*
	case FB_TK_READ
		lexSkipToken( LEXCHECK_POST_SUFFIX )

		dim as ASTNODE ptr expr = NULL
		dim as integer semantic_ordinal = 0
		do
			dim as LEX_LOCATION semantic_first = lexGetCurrentLocation( )
			dim as longint semantic_nonphysical = lexGetNonphysicalTokenCount( )
			expr = cVarOrDeref( )
			if( expr = NULL ) then
				errReport( FB_ERRMSG_EXPECTEDIDENTIFIER )
				hSkipUntil( CHAR_COMMA )
			else
				'' READ's destination is a language-level write even though
				'' the runtime receives its address as a BYREF argument.
				fbSemanticModelSetAccess( expr, "write" )
				dim as LEX_LOCATION semantic_last = lexGetLastLocation( )
				dim as longint semantic_read = fbSemanticModelDataRead(expr, semantic_ordinal, _
					semantic_first, semantic_last, semantic_nonphysical, lexGetNonphysicalTokenCount( ))
				if( rtlDataRead( expr, semantic_read ) = FALSE ) then
					return FALSE
				end if
			end if
			semantic_ordinal += 1
		loop while( hMatch( CHAR_COMMA ) )

		return TRUE

	'' DATA literal|constant expr (',' literal|constant expr)*
	case FB_TK_DATA

		if( env.clopt.lang <> FB_LANG_QB ) then
			'' allowed?
			if( cCompStmtIsAllowed( FB_CMPSTMT_MASK_DATA ) = FALSE ) then
				hSkipStmt( )
				return FALSE
			end if

			'' not in module-level?
			if( parser.scope > FB_MAINSCOPE ) then
				if( fbIsModLevel( ) = FALSE ) then
					errReport( FB_ERRMSG_ILLEGALINSIDEASUB )
				else
					errReport( FB_ERRMSG_ILLEGALINSIDEASCOPE )
				end if
				hSkipStmt( )
				return FALSE
			end if

		else
			'' in QB, DATA can be declared inside compound stmts..
			if( fbIsModLevel( ) = FALSE ) then
				errReport( FB_ERRMSG_ILLEGALINSIDEASUB )
				hSkipStmt( )
				return FALSE
			end if
		end if

		dim as ASTNODE ptr tree = astDataStmtBegin( )
		dim as longint semantic_group = fbSemanticModelDataBegin( )

		dim as ASTNODE ptr expr = NULL

		if( env.clopt.lang <> FB_LANG_QB ) then
			'' DATA
			lexSkipToken( LEXCHECK_POST_SUFFIX )

			do
				dim as LEX_LOCATION semantic_first = lexGetCurrentLocation( )
				dim as longint semantic_nonphysical = lexGetNonphysicalTokenCount( )
				expr = hMatchExpr( FB_DATATYPE_INTEGER )
				if( expr = NULL ) then return FALSE

				'' not a constant?
				dim as integer isconst = astIsCONST( expr )
				if( isconst = FALSE ) then
					if( astIsOFFSET( expr ) ) then
						isconst = TRUE
					else
						'' not a literal string?
						select case astGetDataType( expr )
						case FB_DATATYPE_CHAR, FB_DATATYPE_WCHAR
							isconst = astGetStrLitSymbol( expr ) <> NULL
						end select
					end if
				end if

				if( isconst = FALSE ) then
					errReport( FB_ERRMSG_EXPECTEDCONST )
					astDelTree( expr )
				else
					dim as ASTNODE ptr item = astDataStmtStore( tree, expr )
					if( item = NULL ) then
						return FALSE
					end if
					dim as LEX_LOCATION semantic_last = lexGetLastLocation( )
					fbSemanticModelDataItem(semantic_group, tree->data.elmts - 1, item, FALSE, _
						semantic_first, semantic_last, semantic_nonphysical, lexGetNonphysicalTokenCount( ))
				end if
			loop while( hMatch( CHAR_COMMA ) )

		'' qb mode, read tokens as-is, no lookup, no expressions..
		else
			const LEX_FLAGS = LEXCHECK_NOWHITESPC or _
			                  LEXCHECK_NOSUFFIX or _
			                  LEXCHECK_NODEFINE or _
			                  LEXCHECK_NOQUOTES or _
			                  LEXCHECK_NOSYMBOL

			'' DATA
			lexSkipToken( LEX_FLAGS )

			dim as integer do_exit = FALSE
			dim as string text

			do
				'' read until a ',' or EOL is found
				dim as LEX_LOCATION semantic_first = lexGetCurrentLocation( )
				dim as LEX_LOCATION semantic_last = semantic_first
				semantic_last.end_line = semantic_first.start_line
				semantic_last.end_column = semantic_first.start_column
				dim as longint semantic_nonphysical = lexGetNonphysicalTokenCount( )
				dim as integer tokens = 0
				text = ""
				do
					select case as const lexGetToken( LEX_FLAGS )
					case CHAR_COMMA
						lexSkipToken( LEX_FLAGS )
						exit do

					case CHAR_SPACE, CHAR_TAB
						'' don't count white-spaces
						tokens -= 1

					case FB_TK_EOF, FB_TK_EOL, FB_TK_COMMENT, FB_TK_REM, FB_TK_STMTSEP
						do_exit = TRUE
						exit do
					end select

					text += *lexGetText( )
					semantic_last = lexGetCurrentLocation( )
					lexSkipToken( LEX_FLAGS )
					tokens += 1
				loop

				'' trim it (as it could be a literal number)
				text = trim( text )

				'' another quirk: remove the quotes if it's a single token
				if( tokens = 1 ) then
					if( len( text ) > 1 ) then
						if( text[0] = asc( """" ) ) then
							if( text[len( text )-1] = asc( """" ) ) then
								text = mid( text, 2, len( text ) - 2 )
							end if
						end if
					end if
				end if

				dim as ASTNODE ptr item = astDataStmtStore( tree, astNewCONSTstr( text ) )
				if( item = NULL ) then
					return FALSE
				end if
				if( tokens = 0 ) then
					semantic_last.end_line = semantic_first.start_line
					semantic_last.end_column = semantic_first.start_column
				end if
				fbSemanticModelDataItem(semantic_group, tree->data.elmts - 1, item, TRUE, _
					semantic_first, semantic_last, semantic_nonphysical, lexGetNonphysicalTokenCount( ))
			loop until( do_exit )
		end if

		astDataStmtEnd( tree, semantic_group )

		'' node is unused, the tree will become an initialized static array
		astDelNode( tree )

		return TRUE
	case else
		return FALSE
	end select

end function

'' end of parser/intrinsics/parser-quirk-data.bas
