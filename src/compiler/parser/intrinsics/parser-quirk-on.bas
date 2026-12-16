'' Project: FreeBASIC compiler - BASIC intrinsic syntax
'' -----------------------------------------
''
'' File: parser/intrinsics/parser-quirk-on.bas
''
'' Purpose:
''
''     Parse quirk conditional statements (ON ... GOTO|GOSUB) parsing.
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

'' quirk conditional statements (ON ... GOTO|GOSUB) parsing
''
'' chng: sep/2004 written [v1ctor]


#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "parser/parser.bi"
#include once "tooling/semantic-constructs.bi"
#include once "tooling/semantic-diagnostics.bi"
#include once "runtime/rtl.bi"
#include once "ast/ast.bi"
#include once "tooling/semantic-recovery.bi"

declare sub fbSemanticModelExportBinding _
	( _
		byval sym as FBSYMBOL ptr, _
		byref source as LEX_LOCATION, _
		byval is_declaration as integer _
	)

private function cGOTBStmt _
	( _
		byval expr as ASTNODE ptr, _
		byval isgoto as integer _
	) as integer

	dim as integer labelcount = 0, overflow = FALSE
	dim as FBSYMBOL ptr sym = any, exitlabel = any
	dim as ulongint values(0 to FB_MAXGOTBITEMS-1) = any
	dim as FBSYMBOL ptr labels(0 to FB_MAXGOTBITEMS-1) = any
	dim as FBSYMCHAIN ptr chain_ = any
	dim as FBSYMBOL ptr base_parent = any
	dim as LEX_LOCATION semantic_site

	''    ON expr GOTO label1, label2, etc.
	'' works similar to a
	''    SELECT CASE AS CONST expr
	''    CASE 1
	''    CASE 2
	''    etc.
	'' it also uses a jump table, however the values are "preset",
	'' in contrast to SELECT where they're given via CASE statements.
	'' expr = 1   ->   label1
	'' expr = 2   ->   label2
	'' etc.
	'' This means: minval = 1, maxval = labelcount.

	'' convert to uinteger if needed
	if( astGetDataType( expr ) <> FB_DATATYPE_UINT ) then
		expr = astNewCONV( FB_DATATYPE_UINT, NULL, expr )
		if( expr = NULL ) then
			errReport( FB_ERRMSG_TYPEMISMATCH, TRUE )
			hSkipStmt( )
			return FALSE
		end if
	end if

	'' GOTO|GOSUB
	lexSkipToken( LEXCHECK_POST_SUFFIX )

	'' store expression into a temp var
	sym = symbAddTempVar( FB_DATATYPE_UINT )
	astAdd( astNewASSIGN( astNewVAR( sym ), expr, AST_OPOPT_ISINI ) )

	'' read labels
	do
		dim as FBSYMBOL ptr target = NULL
		select case lexGetClass( )
		case FB_TKCLASS_NUMLITERAL, FB_TKCLASS_IDENTIFIER
			semantic_site = lexGetCurrentLocation( )
			chain_ = cIdentifier( base_parent )

			if( labelcount < FB_MAXGOTBITEMS ) then
				target = symbFindByClass( chain_, FB_SYMBCLASS_LABEL )
				if( target = NULL ) then
					target = symbAddLabel( lexGetText( ), FB_SYMBOPT_CREATEALIAS )
				end if
				fbSemanticModelExportBinding( target, semantic_site, FALSE )
				if( isgoto = FALSE ) then astGosubMarkTarget( target )
			elseif( overflow = FALSE ) then
				'' Keep parsing excess targets for recovery. Report only once.
				errReport( FB_ERRMSG_TOOMANYLABELS )
				overflow = TRUE
			end if
			lexSkipToken( LEXCHECK_POST_SUFFIX )

		case else
			errReport( FB_ERRMSG_EXPECTEDIDENTIFIER )
			if( labelcount < FB_MAXGOTBITEMS ) then
				target = symbAddLabel( symbUniqueLabel( ), FB_SYMBOPT_NONE )
			end if
		end select

		'' The count includes the last occupied slot. Only the table
		'' index and the biased span are zero-based.
		if( labelcount < FB_MAXGOTBITEMS ) then
			labels(labelcount) = target
			values(labelcount) = culngint( labelcount )
			labelcount += 1
		end if
	loop while( hMatch( CHAR_COMMA ) )

	exitlabel = symbAddLabel( NULL )
	if( isgoto = FALSE ) then
		'' A selector outside the one-based table range continues normally.
		'' Check it before saving a GOSUB address/context. Otherwise the table's
		'' default edge would leave an unmatched return frame on either backend.
		astAdd( astNewBOP( AST_OP_LT, astNewVAR(sym), astNewCONSTi(1, FB_DATATYPE_UINT), exitlabel ) )
		astAdd( astNewBOP( AST_OP_GT, astNewVAR(sym), astNewCONSTi(labelcount, FB_DATATYPE_UINT), exitlabel ) )
	end if

	'' The DO loop always records at least one entry, even during recovery.
	expr = astBuildJMPTB( sym, @values(0), @labels(0), labelcount, exitlabel, 1, culngint( labelcount - 1 ) )

	if( isgoto ) then
		astAdd( expr )
		fbSemanticModelStatementOperation("on-goto")
	else
		astGosubAddJumpPtr( parser.currproc, expr, exitlabel )
		fbSemanticModelStatementOperation("on-gosub")
	end if

	'' emit exit label
	astAdd( astNewLABEL( exitlabel ) )

	return TRUE
end function

'':::::
''OnStmt        =   ON LOCAL? (Keyword | Expression) (GOTO|GOSUB) Label .
''
function cOnStmt _
	( _
		_
	) as integer

	dim as ASTNODE ptr expr = any
	dim as integer isgoto = any, islocal = any, isrestore = any
	dim as FBSYMBOL ptr label = any
	dim as FBSYMCHAIN ptr chain_ = any
	dim as FBSYMBOL ptr base_parent = any
	dim as LEX_LOCATION semantic_site

	'' ON
	dim as LEX_LOCATION semantic_open = lexGetCurrentLocation( )
	lexSkipToken( LEXCHECK_POST_SUFFIX )

	'' LOCAL?
	if( hMatch( FB_TK_LOCAL, LEXCHECK_POST_SUFFIX ) ) then
		if( fbIsModLevel( ) ) then
			if( lexGetToken( ) = FB_TK_ERROR andalso lexGetLookAhead( 1 ) = FB_TK_RESUME andalso lexGetLookAhead( 2 ) = FB_TK_NEXT ) then
				fbSemanticDiagnosticsAt("error-resume-next-syntax", semantic_open)
			end if
			errReport( FB_ERRMSG_SYNTAXERROR, TRUE )
			fbSemanticDiagnosticsContext("")
			return FALSE
		end if
		islocal = TRUE
	else
		islocal = FALSE
	end if

	'' ERROR | Expression
	expr = NULL
	if( lexGetToken( ) = FB_TK_ERROR ) then
		lexSkipToken( LEXCHECK_POST_SUFFIX )
	else
		expr = hMatchExpr( FB_DATATYPE_INTEGER )
		if( expr = NULL ) then return FALSE
	end if

	'' GOTO|GOSUB
	select case lexGetToken( )
	case FB_TK_GOTO
		isgoto = TRUE

	case FB_TK_GOSUB
		'' can't do GOSUB with ON ERROR
		if( expr = NULL ) then
			errReport( FB_ERRMSG_SYNTAXERROR )
			'' error recovery: fake an expr
			expr = fbSemanticModelRecoveryNode( _
				astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
				"parser/intrinsics/parser-quirk-on.bas", __LINE__)
		end if

		if( fbLangOptIsSet( FB_LANG_OPT_GOSUB ) = FALSE ) then
			errReportNotAllowed( FB_LANG_OPT_GOSUB )
			hSkipStmt( )
			return TRUE
		end if

		'' gosub allowed by OPTION GOSUB?
		if( env.opt.gosub = FALSE ) then
			'' GOSUB is allowed, but hasn't been enabled with OPTION GOSUB
			errReport( FB_ERRMSG_SYNTAXERROR )
			hSkipStmt( )
			return TRUE
		end if

		isgoto = FALSE

	case else
		'' FreeBASIC accepts ON ERROR GOTO, not Visual Basic's ON ERROR
		'' RESUME NEXT. Retain the parser-selected failure context while the
		'' original diagnostic and recovery behavior remain unchanged.
		if( expr = NULL andalso lexGetToken( ) = FB_TK_RESUME andalso lexGetLookAhead( 1 ) = FB_TK_NEXT ) then
			fbSemanticDiagnosticsAt("error-resume-next-syntax", semantic_open)
		end if
		errReport( FB_ERRMSG_SYNTAXERROR )
		fbSemanticDiagnosticsContext("")
		'' error recovery: skip stmt
		hSkipStmt( )
		return TRUE
	end select

	'' on error?
	if( expr = NULL ) then
		'' GOTO|GOSUB
		lexSkipToken( LEXCHECK_POST_SUFFIX )

		isrestore = FALSE
		'' ON ERROR GOTO 0?
		if( lexGetClass( ) = FB_TKCLASS_NUMLITERAL ) then
			if( *lexGetText( ) = "0" ) then
				lexSkipToken( )
				isrestore = TRUE
			end if
		end if

		if( isrestore = FALSE ) then
			'' Label
			semantic_site = lexGetCurrentLocation( )
			chain_ = cIdentifier( base_parent )

			label = symbFindByClass( chain_, FB_SYMBCLASS_LABEL )
			if( label = NULL ) then
				label = symbAddLabel( lexGetText( ), FB_SYMBOPT_CREATEALIAS )
			end if

			fbSemanticModelExportBinding(label, semantic_site, FALSE)
			lexSkipToken( LEXCHECK_POST_SUFFIX )

			expr = astNewADDROF( astNewVAR( label ) )
			rtlErrorSetHandler( expr, (islocal = TRUE) )
			fbSemanticModelStatementOperation("on-error-set")
		else
			rtlErrorSetHandler( astNewCONSTi( NULL, FB_DATATYPE_UINT ), (islocal = TRUE) )
			fbSemanticModelStatementOperation("on-error-clear")
		end if

		return TRUE
	else
		return cGOTBStmt( expr, isgoto )
	end if

end function

'' end of parser/intrinsics/parser-quirk-on.bas
