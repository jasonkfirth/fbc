'' Project: FreeBASIC compiler - BASIC intrinsic syntax
'' -----------------------------------------
''
'' File: parser/intrinsics/parser-quirk-file.bas
''
'' Purpose:
''
''     Parse quirk file statements and functions (PRINT, WRITE, OPEN, ...)
''     parsing.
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

'' quirk file statements and functions (PRINT, WRITE, OPEN, ...) parsing
''
'' chng: sep/2004 written [v1ctor]

#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "parser/parser.bi"
#include once "tooling/semantic-constructs.bi"
#include once "tooling/semantic-hooks.bi"
#include once "tooling/semantic-diagnostics.bi"
#include once "runtime/rtl.bi"
#include once "ast/ast.bi"
#include once "tooling/semantic-recovery.bi"

'' The caller owns the file number. Each printed item takes a clone,
'' including the implicit newline and the end of a USING sequence.
private function hPrintItems( byval filexpr as ASTNODE ptr, byval islprint as integer ) as integer
	dim as ASTNODE ptr filexprcopy, expr
	dim as integer expressions, issemicolon, iscomma, istab, isspc

	function = FALSE
	dim as integer hasformat = FALSE

	'' (Expression?|SPC(Expression)|TAB(Expression) ';'|"," )*
	expressions = 0
	do

		'' (USING Expression{str} ';')?
		if( hMatch( FB_TK_USING, LEXCHECK_POST_SUFFIX ) ) then

			if( hasformat ) then
				errReport( FB_ERRMSG_EXPECTEDEOL )
				filexprcopy = astCloneTree( filexpr )
				if( rtlPrintUsingEnd( filexprcopy, _
					islprint ) = FALSE ) then
					exit function
				end if
			end if

			dim as ASTNODE ptr usingexpr
			hMatchExpressionEx( usingexpr, FB_DATATYPE_STRING )

			if( hMatch( CHAR_SEMICOLON ) = FALSE ) then
				errReport( FB_ERRMSG_EXPECTEDSEMICOLON )
			end if

			if( rtlPrintUsingInit( usingexpr, islprint ) = FALSE ) then exit function
			'' The runtime call now owns the format expression.
			hasformat = TRUE
		end if

		'' (Expression?|SPC(Expression)|TAB(Expression)
		isspc = hMatch( FB_TK_SPC, LEXCHECK_POST_LANG_SUFFIX )
		istab = FALSE
		if( isspc = FALSE ) then istab = hMatch( FB_TK_TAB, LEXCHECK_POST_LANG_SUFFIX )
		if( isspc or istab ) then
			hMatchLPRNT( )
			hMatchExpressionEx( expr, FB_DATATYPE_INTEGER )
			hMatchRPRNT( )
		else
			expr = cExpression( )
		end if

		iscomma = FALSE
		issemicolon = FALSE
		if( hMatch( CHAR_COMMA ) ) then
			if( hasformat ) then
				'' QB automatically converted them to semi-colons in the editor.
				errReport( FB_ERRMSG_EXPECTEDSEMICOLON )
			end if
			iscomma = TRUE
		elseif( hMatch( CHAR_SEMICOLON ) ) then
			issemicolon = TRUE
		end if

		if( (isspc or istab) and (issemicolon = FALSE) ) then
			'' only semicolons are supported after SPC()/TAB() (QB editor autocorrected them)
			errReport( FB_ERRMSG_EXPECTEDSEMICOLON )
		end if

		'' handle PRINT w/o expressions
		if( (iscomma = FALSE) andalso _
			(issemicolon = FALSE) andalso _
			(expr = NULL) ) then
			exit do
		end if

		if( isspc or istab ) then
			filexprcopy = astCloneTree( filexpr )
			if( rtlPrintSPCTab( filexprcopy, _
				expr, _
				istab, _
				islprint ) = FALSE ) then
				exit function
			end if
		else
			if( hasformat = FALSE ) then
				filexprcopy = astCloneTree( filexpr )
				if( rtlPrint( filexprcopy, _
					iscomma, _
					issemicolon, _
					expr, _
					islprint ) = FALSE ) then
					errReport( FB_ERRMSG_INVALIDDATATYPES )
				end if

			else
				filexprcopy = astCloneTree( filexpr )
				if( rtlPrintUsing( filexprcopy, _
					expr, _
					iscomma, _
					issemicolon, _
					islprint ) = FALSE ) then
					errReport( FB_ERRMSG_INVALIDDATATYPES )
				end if
			end if
		end if

		expressions += 1
	loop while( iscomma or issemicolon )

	if( hasformat = FALSE ) then
		if( expressions = 0 ) then
			filexprcopy = astCloneTree( filexpr )
			if( rtlPrint( filexprcopy, _
				FALSE, _
				FALSE, _
				NULL, _
				islprint ) = FALSE ) then
				exit function
			end if
		end if
	else
		filexprcopy = astCloneTree( filexpr )
		if( rtlPrintUsingEnd( filexprcopy, _
			islprint ) = FALSE ) then
			exit function
		end if
	end if

	function = TRUE
end function

'':::::
'' PrintStmt      =   (PRINT|'?') ('#' Expression ',')? (USING Expression{str} ';')? (Expression? ';'|"," )*
''
function cPrintStmt  _
	( _
		byval tk as FB_TOKEN _
	) as integer

	dim as ASTNODE ptr filexpr
	dim as integer islprint
	function = FALSE

	'' (PRINT|'?')
	select case tk
	case FB_TK_PRINT, CHAR_QUESTION
		islprint = FALSE

	case FB_TK_LPRINT
		if( fbLangOptIsSet( FB_LANG_OPT_OPTION ) = FALSE ) then
			errReportNotAllowed( FB_LANG_OPT_OPTION )
		else
			islprint = TRUE
		end if

	case else
		exit function
	end select

	lexSkipToken( LEXCHECK_POST_SUFFIX )

	if( islprint ) then
		filexpr = astNewCONSTi( -1 )
	else
		'' ('#' Expression)?
		if( hMatch( CHAR_SHARP ) ) then
			filexpr = hFileNumberExpression( )
			hMatchCOMMA( )
		else
			filexpr = astNewCONSTi( 0 )
		end if
	end if

	'' side-effect?
	'' (vars may also cause side-effects if modified by printed expressions)
	if( astIsCONST( filexpr ) = FALSE ) then
		astAdd( astRemSideFx( filexpr ) )
	end if

	function = hPrintItems( filexpr, islprint )
	astDelTree( filexpr )
end function

'':::::
'' WriteStmt      =   WRITE ('#' Expression)? (Expression? "," )*
''
function cWriteStmt() as integer
	dim as ASTNODE ptr filexpr, filexprcopy, expr
	dim as integer expressions, iscomma

	function = FALSE

	'' WRITE
	lexSkipToken( LEXCHECK_POST_SUFFIX )

	'' ('#' Expression)?
	if( hMatch( CHAR_SHARP ) ) then
		filexpr = hFileNumberExpression( )

		hMatchCOMMA( )

	else
		filexpr = astNewCONSTi( 0 )
	end if

	'' side-effect?
	'' (vars may also cause side-effects if modified by printed expressions)
	if( astIsCONST( filexpr ) = FALSE ) then
		astAdd( astRemSideFx( filexpr ) )
	end if

	'' (Expression? "," )*
	expressions = 0
	do
		expr = cExpression( )
		if( expr = NULL ) then
			expr = NULL
		end if

		iscomma = FALSE
		if( hMatch( CHAR_COMMA ) ) then
			iscomma = TRUE
		end if

		filexprcopy = astCloneTree( filexpr )

		'' handle WRITE w/o expressions
		if( (iscomma = FALSE) andalso (expr = NULL) ) then
			if( expressions = 0 ) then
				rtlWrite( filexprcopy, FALSE, NULL )
			end if

			exit do
		end if

		if( rtlWrite( filexprcopy, iscomma, expr ) = FALSE ) then
			errReport( FB_ERRMSG_INVALIDDATATYPES )
		end if

		expressions += 1
	loop while( iscomma )

	''
	astDelTree( filexpr )

	function = TRUE
end function

'':::::
'' LineInputStmt      =   LINE INPUT ';'? ('#' Expression| Expression{str}?) (','|';')? Variable? .
''
function cLineInputStmt _
	( _
		_
	) as integer

	dim as ASTNODE ptr filestrexpr = NULL, dstexpr = NULL, maxlenexpr = NULL
	dim as integer isfile = FALSE, addnewline = FALSE, issep = FALSE, addquestion = FALSE
	dim as integer semantic_result = FALSE

	'' INPUT
	if( lexGetLookAhead( 1 ) <> FB_TK_INPUT ) then
		return FALSE
	end if

	'' LINE
	lexSkipToken( LEXCHECK_POST_SUFFIX )

	'' INPUT
	lexSkipToken( LEXCHECK_POST_SUFFIX )

	'' ';'?
	addnewline = (hMatch( CHAR_SEMICOLON ) = FALSE)

	'' '#'?
	if( hMatch( CHAR_SHARP ) ) then
		isfile = TRUE
		'' Expression
		filestrexpr = hFileNumberExpression( )

	else
		'' could be a prompt or variable, we don't know until we get the next delimiter
		dstexpr = cExpression( )

	end if

	'' ','|';'?
	if( hMatch( CHAR_COMMA ) = FALSE ) then
		if( hMatch( CHAR_SEMICOLON ) = FALSE ) then

			'' only show an error if we didn't get a dstexpr, which means we may not
			'' expect a delimiter here if we read in a variable below
			if( dstexpr = NULL ) then
				'' fbc allows both comma and semicolon following the file number
				'' but should probably only be comma
				if( isfile ) then
					errReport( FB_ERRMSG_EXPECTEDCOMMA )
				else
					errReport( FB_ERRMSG_EXPECTEDCOMMAORSEMICOLON )
				end if
			end if
		else
			addquestion = TRUE
			issep = TRUE
		end if
	else
		issep = TRUE
	end if

	'' if we got a separator and dstexpr, then it must be a prompt
	if( issep = TRUE ) then
		if( dstexpr ) then
			assert( isfile = FALSE )
			filestrexpr = dstexpr
			dstexpr = NULL
		end if
	end if

	'' Variable? - but only if we don't have it yet
	if( dstexpr = NULL ) then
		dstexpr = cVarOrDeref( )
		if( dstexpr = NULL ) then
			errReport( FB_ERRMSG_EXPECTEDIDENTIFIER )
			hSkipStmt( )
			return TRUE
		end if
	end if

	'' dest can't be a top-level const
	if( typeIsConst( astGetFullType( dstexpr ) ) ) then
		errReport( FB_ERRMSG_CONSTANTCANTBECHANGED )
	elseif( astGetStrLitSymbol( dstexpr ) ) then
		errReport( FB_ERRMSG_EXPECTEDIDENTIFIER, TRUE )
	end if

	'' string variable length unknown? allow specifying a max length
	if( rtlCalcStrLen( dstexpr, astGetDataType( dstexpr ) ) = 0 ) then
		'' ',' max_chars
		if( hMatch( CHAR_COMMA ) ) then
			maxlenexpr = cExpression( )
			if( maxlenexpr = NULL ) then
				errReport( FB_ERRMSG_EXPECTEDEXPRESSION )
				'' error recovery: none rtlFileLineInput[Wstr] will handle it
			end if
		else
			if( (astGetDataType(dstexpr) = FB_DATATYPE_CHAR) or (astGetDataType(dstexpr) = FB_DATATYPE_WCHAR) ) then
				fbSemanticDiagnosticsContext("line-input-unknown-buffer-capacity")
			end if
			errReport( FB_ERRMSG_EXPECTEDCOMMA )
			fbSemanticDiagnosticsContext("")
		end if
	end if

	'' Input destinations are known from this grammar, not inferred from
	'' the effects of arbitrary BYREF calls made by the application.
	fbSemanticModelSetAccess( dstexpr, "write" )
	select case astGetDataType( dstexpr )
	case FB_DATATYPE_STRING, FB_DATATYPE_USTRING, FB_DATATYPE_FIXSTR, FB_DATATYPE_CHAR
		semantic_result = rtlFileLineInput( isfile, filestrexpr, dstexpr, maxlenexpr, addquestion, addnewline )

	case FB_DATATYPE_WCHAR
		semantic_result = rtlFileLineInputWstr( isfile, filestrexpr, dstexpr, maxlenexpr, addquestion, addnewline )

	'' not a string?
	case else
		astDelTree( dstexpr )
		errReport( FB_ERRMSG_INVALIDDATATYPES )
		return TRUE
	end select
	if( semantic_result ) then fbSemanticModelStatementOperation("line-input")
	return semantic_result

end function

'':::::
'' InputStmt      =   INPUT ';'? (('#' Expression| STRING_LIT) (','|';'))? Variable (',' Variable)*
''
function cInputStmt _
	( _
		_
	) as integer

	dim as ASTNODE ptr filestrexpr = NULL, dstexpr = NULL
	dim as integer islast = FALSE, isfile = FALSE, addnewline = FALSE, addquestion = FALSE
	dim as integer has_wstring = FALSE

	'' INPUT
	lexSkipToken( LEXCHECK_POST_SUFFIX )

	'' ';'?
	addnewline = (hMatch( CHAR_SEMICOLON ) = FALSE)

	'' '#'?
	if( hMatch( CHAR_SHARP ) ) then
		isfile = TRUE
		'' Expression
		filestrexpr = hFileNumberExpression( )

	else
		'' STRING_LIT?
		if( lexGetClass( ) = FB_TKCLASS_STRLITERAL ) then
			filestrexpr = astNewVAR( symbAllocStrConst( *lexGetText( ), lexGetTextLen( ) ) )
			lexSkipToken( )
		else
			filestrexpr = NULL
			addquestion = TRUE
		end if
	end if

	'' ','|';'?
	if( (isfile) or (filestrexpr <> NULL) ) then
		if( hMatch( CHAR_COMMA ) = FALSE ) then
			if( hMatch( CHAR_SEMICOLON ) = FALSE ) then
				'' fbc allows both comma and semicolon following the file number
				'' but should probably only be comma
				if( isfile ) then
					errReport( FB_ERRMSG_EXPECTEDCOMMA )
				else
					errReport( FB_ERRMSG_EXPECTEDCOMMAORSEMICOLON )
				end if
			else
				addquestion = TRUE
			end if
		end if
	end if

	'' File-number expressions are evaluated before the destination list.
	'' A console prompt is a literal, so its call can be inserted after
	'' parsing has determined whether any destination needs wide input.
	var insertion_point = astGetProc( )->r
	if( isfile ) then
		if( rtlFileInput( TRUE, filestrexpr, addquestion, addnewline ) = FALSE ) then _
			return FALSE
	end if

	'' Variable (',' Variable)*
	do
		dstexpr = cVarOrDeref( )
		if( dstexpr = NULL ) then
			errReport( FB_ERRMSG_EXPECTEDIDENTIFIER )
			dstexpr = NULL
			hSkipUntil( CHAR_COMMA )
		end if

		if( dstexpr <> NULL ) then
			'' dest can't be a top-level const
			if( typeIsConst( astGetFullType( dstexpr ) ) ) then
				errReport( FB_ERRMSG_CONSTANTCANTBECHANGED )
			elseif( astGetStrLitSymbol( dstexpr ) ) then
				errReport( FB_ERRMSG_EXPECTEDIDENTIFIER, TRUE )
			end if
		end if

		if( hMatch( CHAR_COMMA ) ) then
			islast = FALSE
		else
			islast = TRUE
		end if

		if( dstexpr <> NULL ) then
			if( astGetDataType( dstexpr ) = FB_DATATYPE_WCHAR ) then has_wstring = TRUE
			fbSemanticModelSetAccess( dstexpr, "write" )
			if( rtlFileInputGet( dstexpr ) = FALSE ) then
				if( (isfile = FALSE) andalso (filestrexpr <> NULL) ) then astDelTree( filestrexpr )
				return FALSE
			end if
		end if

	loop until( islast )

	if( isfile = FALSE ) then
		return rtlFileInput( FALSE, filestrexpr, addquestion, addnewline, has_wstring, insertion_point )
	end if
	return TRUE

end function

'':::::
private function hFileClose _
	( _
		byval isfunc as integer _
	) as ASTNODE ptr

	dim as integer cnt
	dim as ASTNODE ptr filenum, proc

	function = NULL

	'' CLOSE
	lexSkipToken( LEXCHECK_POST_SUFFIX )

	if( isfunc ) then
		'' '('
		hMatchLPRNT( )
	end if

	cnt = 0
	do
		hMatch( CHAR_SHARP )

		filenum = cExpression( )
		'' A missing first file number means close all; later omissions are errors.
		if( filenum = NULL andalso cnt <> 0 ) then
			errReport( FB_ERRMSG_EXPECTEDFILENUMBEREXPRESSION )
			filenum = fbSemanticModelRecoveryNode( _
				astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
				"parser/intrinsics/parser-quirk-file.bas", __LINE__)
		end if

		proc = rtlFileClose( filenum, isfunc )
		if( proc = NULL ) then
			exit function
		end if

		if( isfunc ) then
			exit do
		end if

		cnt += 1

	loop while( hMatch( CHAR_COMMA ) )

	if( isfunc ) then
		'' ')'
		hMatchRPRNT( )
	end if

	function = proc

end function

'' Until rtlFileGet/Put takes over, the parser owns all three trees.
'' A statement ends at EOL. A function call must leave its closing
'' parenthesis for the expression parser.
private sub hDiscardTransfer _
	( _
		byval isfunc as integer, _
		byval fileexpr as ASTNODE ptr, _
		byval posexpr as ASTNODE ptr, _
		byval dataexpr as ASTNODE ptr _
	)
	astDelTree( fileexpr )
	astDelTree( posexpr )
	astDelTree( dataexpr )
	if( isfunc ) then
		hSkipUntil( CHAR_RPRNT )
	else
		hSkipStmt( )
	end if
end sub


'' A whole-array transfer copies its storage verbatim. Dynamic string
'' elements contain descriptors and cannot be transferred this way.
private function hTransferArrayAllowed( byval sym as FBSYMBOL ptr ) as boolean
	if( sym = NULL ) then return FALSE
	if( symbIsArray( sym ) = FALSE ) then return FALSE
	return typeIsDynamicString( symbGetType( sym ) ) = FALSE
end function

'':::::
'' Put          = PUT '#' Expression ',' Expression? ',' Expression{str|int|float|array} (',' Expression)?
''
private function hFilePut _
	( _
		byval isfunc as integer _
	) as ASTNODE ptr

	dim as ASTNODE ptr fileexpr, posexpr, srcexpr, elmexpr
	dim as integer isarray

	'' '#'?
	if( lexGetToken( ) = CHAR_SHARP ) then
		lexSkipToken( )
	end if

	fileexpr = hFileNumberExpression( )

	'' ',' offset
	hMatchCOMMA( )

	posexpr = cExpression( )

	'' ',' source
	hMatchCOMMA( )

	srcexpr = hMatchExpr( FB_DATATYPE_INTEGER )
	if( srcexpr = NULL ) then
		astDelTree( fileexpr )
		astDelTree( posexpr )
		return NULL
	end if

	'' don't allow literal values, due the way "byref as
	'' any" args work (ie, the VB-way: literals are passed by value)
	if( astIsCONST( srcexpr ) or astIsOFFSET( srcexpr ) ) then
		errReport( FB_ERRMSG_EXPECTEDIDENTIFIER, TRUE )
		hDiscardTransfer( isfunc, fileexpr, posexpr, srcexpr )
		return fbSemanticModelRecoveryNode( _
			astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
			"parser/intrinsics/parser-quirk-file.bas", __LINE__)
	end if

	isarray = astIsNIDXARRAY( srcexpr )
	if( isarray ) then
		if( hTransferArrayAllowed( astGetSymbol( srcexpr ) ) = FALSE ) then
			errReport( FB_ERRMSG_INVALIDDATATYPES, TRUE )
			hDiscardTransfer( isfunc, fileexpr, posexpr, srcexpr )
			return fbSemanticModelRecoveryNode( _
				astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
				"parser/intrinsics/parser-quirk-file.bas", __LINE__)
		end if
	end if

	'' (',' elements)?
	if( hMatch( CHAR_COMMA ) ) then
		if( isarray ) then
			errReport( FB_ERRMSG_ELEMENTSMUSTBEEMPTY )
			'' error recovery: skip elements
			elmexpr = cExpression( )
			if( elmexpr <> NULL ) then
				astDelTree( elmexpr )
				elmexpr = NULL
			end if
		else
			'' don't allow elements if source is string type
			select case astGetDataType( srcexpr )
			case FB_DATATYPE_STRING, FB_DATATYPE_USTRING, FB_DATATYPE_FIXSTR
				errReport( FB_ERRMSG_ELEMENTSMUSTBEEMPTY )
				'' error recovery: skip elements
				elmexpr = cExpression( )
				if( elmexpr <> NULL ) then
					astDelTree( elmexpr )
					elmexpr = NULL
				end if
			case else
				elmexpr = cExpression( )
				if( elmexpr = NULL ) then
					errReport( FB_ERRMSG_EXPECTEDEXPRESSION )
				end if
			end select
		end if

		'' elems has to be an integer or able to be converted
		if( elmexpr ) then
			if( typeIsPtr( astGetDatatype( elmexpr ) ) ) then
				errReportWarn( FB_WARNINGMSG_PASSINGPTRTOSCALAR )
			end if
			if( astGetDatatype( elmexpr ) <> FB_DATATYPE_INTEGER ) then
				elmexpr = astNewCONV( FB_DATATYPE_INTEGER, NULL, elmexpr )
				if( elmexpr = NULL ) then
					errReport( FB_ERRMSG_SYNTAXERROR, TRUE )
				end if
			end if
		end if
	else
		elmexpr = NULL
	end if

	if( isarray = FALSE ) then
		return rtlFilePut( fileexpr, posexpr, srcexpr, elmexpr, isfunc )
	else
		return rtlFilePutArray( fileexpr, posexpr, srcexpr, isfunc )
	end if

end function

'':::::
'' Get          = GET '#' Expression ',' Expression? ',' Variable{str|int|float|array}
''                (',' Expression)? (',' variable)?
''
private function hFileGet _
	( _
		byval isfunc as integer _
	) as ASTNODE ptr

	dim as ASTNODE ptr fileexpr, posexpr, dstexpr, elmexpr, iobexpr
	dim as integer isarray

	'' '#'?
	if( lexGetToken( ) = CHAR_SHARP ) then
		lexSkipToken( )
	end if

	fileexpr = hFileNumberExpression( )

	'' ',' offset
	hMatchCOMMA( )

	posexpr = cExpression( )

	'' ',' destine
	hMatchCOMMA( )

	dstexpr = cVarOrDeref( )
	'' String literals look like VAR nodes but GET must write to caller storage.
	if( (dstexpr = NULL) orelse (astGetStrLitSymbol( dstexpr ) <> NULL) ) then
		errReport( FB_ERRMSG_EXPECTEDIDENTIFIER )
		hDiscardTransfer( isfunc, fileexpr, posexpr, dstexpr )
		return fbSemanticModelRecoveryNode( _
			astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
			"parser/intrinsics/parser-quirk-file.bas", __LINE__)
	end if

	isarray = astIsNIDXARRAY( dstexpr )
	if( isarray ) then
		if( hTransferArrayAllowed( astGetSymbol( dstexpr ) ) = FALSE ) then
			errReport( FB_ERRMSG_INVALIDDATATYPES, TRUE )
			hDiscardTransfer( isfunc, fileexpr, posexpr, dstexpr )
			return fbSemanticModelRecoveryNode( _
				astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
				"parser/intrinsics/parser-quirk-file.bas", __LINE__)
		end if
	end if

	'' (',' elements)?
	if( hMatch( CHAR_COMMA ) ) then
		elmexpr = cExpression( )
		if( isarray ) then
			'' elems must be NULL
			if( elmexpr <> NULL ) then
				errReport( FB_ERRMSG_ELEMENTSMUSTBEEMPTY )
				astDelTree( elmexpr )
				elmexpr = NULL
			end if
		else
			if( elmexpr ) then
				'' don't allow elements if destine is string type
				select case astGetDataType( dstexpr )
				case FB_DATATYPE_STRING, FB_DATATYPE_USTRING, FB_DATATYPE_FIXSTR
					errReport( FB_ERRMSG_ELEMENTSMUSTBEEMPTY )
					'' error recovery: skip elements
					astDelTree( elmexpr )
					elmexpr = NULL
				case else
					'' elems has to be an integer or able to be converted
					if( typeIsPtr( astGetDatatype( elmexpr ) ) ) then
						errReportWarn( FB_WARNINGMSG_PASSINGPTRTOSCALAR )
					end if
					if( astGetDatatype( elmexpr ) <> FB_DATATYPE_INTEGER ) then
						elmexpr = astNewCONV( FB_DATATYPE_INTEGER, NULL, elmexpr )
						if( elmexpr = NULL ) then
							errReport( FB_ERRMSG_SYNTAXERROR, TRUE )
						end if
					end if
				end select
			end if
		end if
	else
		elmexpr = NULL
	end if

	'' (',' iobytes)?
	if( hMatch( CHAR_COMMA ) ) then
		iobexpr = cVarOrDeref( )
		if( iobexpr <> NULL ) then
			var s = astGetSymbol( iobexpr )
			if( s <> NULL ) then
				'' It's for a BYREF AS INTEGER parameter, so it
				'' must be an integer type of the same size to
				'' be allowed by astNewARG().
				'' (Note: normally astNewARG() would do these
				'' checks already, but this is a quirk RTL function,
				'' and astNewARG()'s error reports may be confusing
				'' if the RTL function parameters and the quirk syntax
				'' arguments don't match up)
				var dtype = symbGetType( s )
				if( (typeGetSize( dtype ) <> env.pointersize) orelse _
					(typeGetClass( dtype ) <> FB_DATACLASS_INTEGER) orelse _
					typeIsPtr( dtype ) ) then
					errReport( FB_ERRMSG_INVALIDDATATYPES )
				end if
			end if
		else
			errReport( FB_ERRMSG_EXPECTEDIDENTIFIER )
		end if
	else
		iobexpr = NULL
	end if

	'' dest can't be a top-level const
	if( typeIsConst( astGetFullType( dstexpr ) ) ) then
		errReport( FB_ERRMSG_CONSTANTCANTBECHANGED )
	end if

	'' iobytes can't be a top-level const
	if( iobexpr ) then
		if( typeIsConst( astGetFullType( iobexpr ) ) ) then
			errReport( FB_ERRMSG_CONSTANTCANTBECHANGED )
		end if
	end if

	if( isarray = FALSE ) then
		'' GET may replace the destination and its explicit byte-count
		'' output. Element/offset expressions remain ordinary reads.
		fbSemanticModelSetAccess( dstexpr, "write" )
		fbSemanticModelSetAccess( iobexpr, "write" )
		return rtlFileGet( fileexpr, posexpr, dstexpr, elmexpr, iobexpr, isfunc )
	else
		fbSemanticModelSetAccess( iobexpr, "write" )
		return rtlFileGetArray( fileexpr, posexpr, dstexpr, iobexpr, isfunc )
	end if

end function

'':::::
'' FileOpen     =   OPEN Expression{str}
''                       (FOR Expression)? (ENCODING Expression)?
''                       (ACCESS Expression)?
''                       (SHARED|LOCK (READ|WRITE|READ WRITE))?
''                       AS '#'? Expression
''                       (LEN '=' Expression)?
''
''                  OPEN ("O"|"I"|"B"|"R"|"A")',' '#'? Expression{int}',' Expression{str} (',' Expression{int})?
''
private function hFileOpenShortForm _
	( _
		byval isfunc as integer, _
		byval fmode as ASTNODE ptr _
	) as ASTNODE ptr

	dim as ASTNODE ptr filenum, filename, faccess, flock, flen
	function = NULL

	hMatch( CHAR_SHARP )
	filenum = hFileNumberExpression( )

	hMatchCOMMA( )
	'' file name
	hMatchExpressionEx( filename, FB_DATATYPE_STRING )

	'' record length
	if( hMatch( CHAR_COMMA ) ) then
		if( lexGetToken( ) <> CHAR_COMMA ) then
			hMatchExpressionEx( flen, FB_DATATYPE_INTEGER )
		end if
		'' access mode
		if( hMatch( CHAR_COMMA ) ) then
			if( lexGetToken( ) <> CHAR_COMMA ) then
				hMatchExpressionEx( faccess, FB_DATATYPE_STRING )
			end if
			'' lock mode
			if( hMatch( CHAR_COMMA ) ) then
				hMatchExpressionEx( flock, FB_DATATYPE_STRING )
			end if
		end if
	end if

	if( flen = NULL ) then
		flen = astNewCONSTi( 0 )
	end if

	if( faccess = NULL ) then
		faccess = astNewCONSTstr( "" )
	end if

	if( flock = NULL ) then
		flock = astNewCONSTstr( "" )
	end if

	if( isfunc ) then
		'' ')'
		hMatchRPRNT( )
	end if

	function = rtlFileOpenShort( filename, fmode, faccess, flock, _
	                             filenum, flen, isfunc )

end function

private function hParseFileOpenMode( byref mode as FBFILEMODE ) as boolean

	mode = FB_FILE_MODE_RANDOM

	if( hMatch( FB_TK_FOR, LEXCHECK_POST_SUFFIX ) ) then
		if( hMatchIdOrKw( "INPUT", LEXCHECK_POST_SUFFIX ) ) then
			mode = FB_FILE_MODE_INPUT
		elseif( hMatchIdOrKw( "OUTPUT", LEXCHECK_POST_SUFFIX ) ) then
			mode = FB_FILE_MODE_OUTPUT
		elseif( hMatchIdOrKw( "BINARY", LEXCHECK_POST_SUFFIX ) ) then
			mode = FB_FILE_MODE_BINARY
		elseif( hMatchIdOrKw( "RANDOM", LEXCHECK_POST_SUFFIX ) ) then
			mode = FB_FILE_MODE_RANDOM
		elseif( hMatchIdOrKw( "APPEND", LEXCHECK_POST_SUFFIX ) ) then
			mode = FB_FILE_MODE_APPEND
		else
			return FALSE
		end if
	end if
	return TRUE
end function

private function hParseFileOpenEncoding _
	( _
		byval isfunc as boolean, _
		byval file_mode as FBFILEMODE _
	) as ASTNODE ptr

	dim as ASTNODE ptr fencoding = NULL

	if( fbLangIsSet( FB_LANG_QB ) ) then
		return NULL
	end if

	'' ENCODING is only allowed for text modes.
	select case file_mode
	case FB_FILE_MODE_INPUT to FB_FILE_MODE_APPEND
		if( hMatch( FB_TK_ENCODING, LEXCHECK_POST_SUFFIX ) ) then
			fencoding = hMatchExpr( FB_DATATYPE_STRING )
			if( fencoding = NULL ) then return NULL

			if( isfunc ) then
				hMatch( CHAR_COMMA )
			end if
		end if
	case else
		'' ENCODING is not valid for the remaining file modes.
		exit select
	end select

	return fencoding

end function

private sub hFileOpenMatchFuncComma( byval isfunc as integer )
	if( isfunc ) then
		hMatch( CHAR_COMMA )
	end if

end sub

'' lexGetText() strips quotes. A literal named "ERR" is a filename,
'' while the ERR keyword selects the standard error stream. QB handles
'' device names in the runtime and never consumes a device keyword here.
private function hFileOpenKind( ) as FBOPENKIND
	if( fbLangIsSet( FB_LANG_QB ) ) then return FB_FILE_TYPE_QB

	if( hMatchIdOrKw( "ERR", LEXCHECK_POST_SUFFIX ) ) then return FB_FILE_TYPE_ERR
	if( hMatchIdOrKw( "TCP", LEXCHECK_POST_SUFFIX ) ) then
		if( hMatchIdOrKw( "SERVER", LEXCHECK_POST_SUFFIX ) ) then return FB_FILE_TYPE_TCPSERVER
		return FB_FILE_TYPE_TCP
	end if

	'' The remaining device names may also be user-defined identifiers.
	if( lexGetSymChain( ) <> NULL ) then return FB_FILE_TYPE_FILE
	if( hMatchIdOrKw( "CONS", LEXCHECK_POST_SUFFIX ) ) then return FB_FILE_TYPE_CONS
	if( hMatchIdOrKw( "PIPE", LEXCHECK_POST_SUFFIX ) ) then return FB_FILE_TYPE_PIPE
	if( hMatchIdOrKw( "SCRN", LEXCHECK_POST_SUFFIX ) ) then return FB_FILE_TYPE_SCRN
	if( hMatchIdOrKw( "LPT", LEXCHECK_POST_SUFFIX ) ) then return FB_FILE_TYPE_LPT
	if( hMatchIdOrKw( "COM", LEXCHECK_POST_SUFFIX ) ) then return FB_FILE_TYPE_COM
	return FB_FILE_TYPE_FILE
end function

private function hFileOpen _
	( _
		byval isfunc as integer _
	) as ASTNODE ptr

	dim as ASTNODE ptr filenum, filename, fmode, faccess, flock, flen, fencoding
	dim as integer short_form
	dim as FBFILEMODE file_mode
	dim as FBFILEACCESS access_mode = FB_FILE_ACCESS_ANY
	dim as FBFILELOCK lock_mode = FB_FILE_LOCK_SHARED
	var open_kind = hFileOpenKind( )

	function = NULL
	short_form = FALSE
	if( isfunc ) then
		hMatchLPRNT( )
	end if

	select case as const open_kind
	case FB_FILE_TYPE_FILE, FB_FILE_TYPE_PIPE, FB_FILE_TYPE_LPT, _
		FB_FILE_TYPE_COM, FB_FILE_TYPE_TCP, FB_FILE_TYPE_TCPSERVER, _
		FB_FILE_TYPE_QB

		'' a filename is only valid for some file types

		hMatchExpressionEx( filename, FB_DATATYPE_STRING )

		if( isfunc ) then
			'' ','?
			hMatch( CHAR_COMMA )
		end if

		'' Only ordinary files accept OPEN mode, number, filename.
		if( (open_kind = FB_FILE_TYPE_FILE) orelse (open_kind = FB_FILE_TYPE_QB) ) then
			if( isfunc ) then
				select case lexGetToken( )
				case FB_TK_FOR, FB_TK_ACCESS, FB_TK_AS
					short_form = FALSE
				case else
					short_form = TRUE
				end select
			else
				short_form = hMatch( CHAR_COMMA )
			end if
		end if

	case else

		'' These devices have no file name.
		filename = astNewCONSTstr( "" )

	end select

	if( short_form ) then
		'' file mode ("I"|"O"|"A"|"B"|"R")
		fmode = filename
		function = hFileOpenShortForm( isfunc, fmode )
		exit function
	end if

	'' long form..

	'' (FOR (INPUT|OUTPUT|BINARY|RANDOM|APPEND))?
	if( hParseFileOpenMode( file_mode ) = FALSE ) then
		'' FOR commits us to long OPEN. Don't reinterpret a bad mode as
		'' the start of an assignment or a second expression.
		errReportEx( FB_ERRMSG_SYNTAXERROR, "expected INPUT, OUTPUT, BINARY, RANDOM or APPEND after FOR" )
		astDelTree( filename )
		if( isfunc ) then
			hSkipUntil( CHAR_RPRNT, TRUE )
			function = fbSemanticModelRecoveryNode( _
				astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
				"parser/intrinsics/parser-quirk-file.bas", __LINE__)
		else
			hSkipStmt( )
		end if
		exit function
	end if

	fmode = astNewCONSTi( file_mode )

	hFileOpenMatchFuncComma( isfunc )

	fencoding = hParseFileOpenEncoding( isfunc, file_mode )

	'' (ACCESS (READ|WRITE|READ WRITE))?
	if( hMatchIdOrKw( "ACCESS", LEXCHECK_POST_SUFFIX ) ) then
		if( hMatchIdOrKw( "WRITE", LEXCHECK_POST_SUFFIX ) ) then
			access_mode = FB_FILE_ACCESS_WRITE
		elseif( hMatchIdOrKw( "READ", LEXCHECK_POST_SUFFIX ) ) then
			if( hMatch( FB_TK_WRITE ) ) then
				access_mode = FB_FILE_ACCESS_READWRITE
			else
				access_mode = FB_FILE_ACCESS_READ
			end if
		else
			errReportEx( FB_ERRMSG_SYNTAXERROR, "expected READ or WRITE after ACCESS" )
		end if
	end if

	faccess = astNewCONSTi( access_mode )

	hFileOpenMatchFuncComma( isfunc )

	'' (SHARED|LOCK (READ|WRITE|READ WRITE))?
	if( (hMatch( FB_TK_SHARED, LEXCHECK_POST_SUFFIX ) = FALSE) andalso _
	    hMatchIdOrKw( "LOCK", LEXCHECK_POST_SUFFIX ) ) then
		if( hMatchIdOrKw( "WRITE", LEXCHECK_POST_SUFFIX ) ) then
			lock_mode = FB_FILE_LOCK_WRITE
		elseif( hMatchIdOrKw( "READ", LEXCHECK_POST_SUFFIX ) ) then
			if( hMatch( FB_TK_WRITE, LEXCHECK_POST_SUFFIX ) ) then
				lock_mode = FB_FILE_LOCK_READWRITE
			else
				lock_mode = FB_FILE_LOCK_READ
			end if
		else
			errReportEx( FB_ERRMSG_SYNTAXERROR, "expected READ or WRITE after LOCK" )
		end if
	end if

	flock = astNewCONSTi( lock_mode )

	hFileOpenMatchFuncComma( isfunc )

	'' AS '#'? Expression
	if( hMatch( FB_TK_AS, LEXCHECK_POST_SUFFIX ) = FALSE ) then
		errReport( FB_ERRMSG_EXPECTINGAS )
	end if

	hMatch( CHAR_SHARP )

	filenum = hFileNumberExpression( )

	hFileOpenMatchFuncComma( isfunc )

	'' (LEN '=' Expression)?
	if( hMatchIdOrKw( "LEN", LEXCHECK_POST_SUFFIX ) ) then
		if( cAssignToken( ) = FALSE ) then
			errReport( FB_ERRMSG_EXPECTEDEQ )
			flen = fbSemanticModelRecoveryNode( _
				astNewCONSTi( 0 ), "replacement-constant", __FUNCTION__, _
				"parser/intrinsics/parser-quirk-file.bas", __LINE__)
		else
			hMatchExpressionEx( flen, FB_DATATYPE_INTEGER )
		end if
	else
		flen = astNewCONSTi( 0 )
	end if

	if( isfunc ) then
		'' ')'
		hMatchRPRNT( )
	end if

	''
	function = rtlFileOpen( filename, fmode, faccess, flock, _
							filenum, flen, fencoding, isfunc, open_kind )

end function

'':::::
private function hFileRename _
	( _
		byval isfunc as integer _
	) as ASTNODE ptr

	dim as ASTNODE ptr filename_old, filename_new
	dim as integer matchprnt

	function = NULL

	'' '('
	if( isfunc ) then
		hMatchLPRNT( )
	else
		'' '('?
		matchprnt = hMatch( CHAR_LPRNT )
	end if

	hMatchExpressionEx( filename_old, FB_DATATYPE_STRING )

	if( isfunc ) then
		'' ','?
		hMatchCOMMA( )
	else
		if( hMatch( FB_TK_AS, LEXCHECK_POST_SUFFIX ) = FALSE ) then
			if( hMatch( CHAR_COMMA ) = FALSE ) then
				errReport( FB_ERRMSG_EXPECTINGAS )
			end if
		end if
	end if

	hMatchExpressionEx( filename_new, FB_DATATYPE_STRING )

	if( isfunc or matchprnt ) then
		'' ')'
		hMatchRPRNT( )
	end if

	''
	function = rtlFileRename( filename_new, filename_old, isfunc )

end function

'':::::
'' FileStmt       =    OPEN ...
''                |    CLOSE ...
''                |    SEEK ...
''                |    LOCK ...
''                |    ...
function cFileStmt _
	( _
		byval tk as FB_TOKEN _
	) as integer

	dim as ASTNODE ptr filenum, expr1, expr2
	dim as integer islock

	function = FALSE

	select case as const tk
	case FB_TK_OPEN
		lexSkipToken( LEXCHECK_POST_SUFFIX )

		if( hFileOpen( FALSE ) = NULL ) then exit function
		fbSemanticModelStatementOperation( "file-open" )


	'' CLOSE ('#'? Expression)*
	case FB_TK_CLOSE

		if( hFileClose( FALSE ) = NULL ) then exit function
		fbSemanticModelStatementOperation( "file-close" )

	'' SEEK '#'? Expression ',' Expression
	case FB_TK_SEEK
		lexSkipToken( LEXCHECK_POST_SUFFIX )
		hMatch( CHAR_SHARP )

		filenum = hFileNumberExpression( )

		hMatchCOMMA( )

		hMatchExpressionEx( expr1, FB_DATATYPE_INTEGER )

		if( rtlFileSeek( filenum, expr1 ) = FALSE ) then exit function
		fbSemanticModelStatementOperation( "file-seek" )

	'' PUT '#' Expression ',' Expression? ',' Expression{str|int|float|array}
	case FB_TK_PUT
		if( lexGetLookAhead(1) <> CHAR_SHARP ) then
			exit function
		end if

		lexSkipToken( LEXCHECK_POST_SUFFIX )

		if( hFilePut( FALSE ) = NULL ) then exit function
		fbSemanticModelStatementOperation( "file-put" )

	'' GET '#' Expression ',' Expression? ',' Variable{str|int|float|array}
	case FB_TK_GET
		if( lexGetLookAhead(1) <> CHAR_SHARP ) then
			exit function
		end if

		lexSkipToken( LEXCHECK_POST_SUFFIX )

		if( hFileGet( FALSE ) = NULL ) then exit function
		fbSemanticModelStatementOperation( "file-get" )

	'' (LOCK|UNLOCK) '#'? Expression, Expression (TO Expression)?
	case FB_TK_LOCK, FB_TK_UNLOCK
		islock = (tk = FB_TK_LOCK)

		lexSkipToken( LEXCHECK_POST_SUFFIX )

		hMatch( CHAR_SHARP )

		filenum = hFileNumberExpression( )

		hMatchCOMMA( )

		hMatchExpressionEx( expr1, FB_DATATYPE_INTEGER )

		if( hMatch( FB_TK_TO, LEXCHECK_POST_SUFFIX ) ) then
			hMatchExpressionEx( expr2, FB_DATATYPE_INTEGER )
		else
			expr2 = astNewCONSTi( 0 )
		end if

		if( rtlFileLock( islock, filenum, expr1, expr2 ) = FALSE ) then exit function
		fbSemanticModelStatementOperation( iif( islock, "file-lock", "file-unlock" ) )

	'' NAME oldfilespec$ AS newfilespec$
	case FB_TK_NAME
		lexSkipToken( LEXCHECK_POST_SUFFIX )

		if( hFileRename( FALSE ) = NULL ) then exit function
		fbSemanticModelStatementOperation( "file-rename" )

	case else
		exit function
	end select
	function = TRUE
end function

'':::::
'' FileFunct =   SEEK '(' Expression ')' |
''               INPUT '(' Expr, (',' '#'? Expr)? ')'.
''
function cFileFunct(byval tk as FB_TOKEN) as ASTNODE ptr
	dim as ASTNODE ptr filenum, expr

	'' SEEK '(' Expression ')'
	select case as const tk
	case FB_TK_SEEK
		lexSkipToken( LEXCHECK_POST_SUFFIX )
		hMatchLPRNT( )
		filenum = hMatchExpr( FB_DATATYPE_INTEGER )
		if( filenum = NULL ) then return NULL
		hMatchRPRNT( )
		return rtlFileTell( filenum )

	'' INPUT|WINPUT '(' Expr (',' '#'? Expr)? ')'
	case FB_TK_INPUT, FB_TK_WINPUT
		lexSkipToken( iif( tk = FB_TK_INPUT, LEXCHECK_POST_STRING_SUFFIX, LEXCHECK_POST_SUFFIX ) )
		hMatchLPRNT( )
		expr = hMatchExpr( FB_DATATYPE_INTEGER )
		if( expr = NULL ) then return NULL
		if( hMatch( CHAR_COMMA ) ) then
			hMatch( CHAR_SHARP )
			filenum = hFileNumberExpression( )
		else
			filenum = astNewCONSTi( 0 )
		end if
		hMatchRPRNT( )
		return rtlFileStrInput( expr, filenum, tk )

	'' OPEN '(' ... ')'
	case FB_TK_OPEN
		lexSkipToken( LEXCHECK_POST_SUFFIX )
		return hFileOpen( TRUE )

	'' CLOSE '(' '#'? Expr? ')'
	case FB_TK_CLOSE
		return hFileClose( TRUE )

	'' PUT '(' '#'? Expr, Expr?, Expr ')'
	case FB_TK_PUT
		lexSkipToken( LEXCHECK_POST_SUFFIX )
		hMatchLPRNT( )
		expr = hFilePut( TRUE )
		hMatchRPRNT( )
		return expr

	'' GET '(' '#'? Expr, Expr?, Expr ')'
	case FB_TK_GET
		lexSkipToken( LEXCHECK_POST_SUFFIX )
		hMatchLPRNT( )
		expr = hFileGet( TRUE )
		hMatchRPRNT( )
		return expr

	'' NAME '(' oldfilespec$ ',' newfilespec$ ')'
	case FB_TK_NAME
		lexSkipToken( LEXCHECK_POST_SUFFIX )
		return hFileRename( TRUE )

	case FB_TK_TCP
		lexSkipToken( LEXCHECK_POST_SUFFIX )
		if( hMatchIdOrKw( "ACCEPT", LEXCHECK_POST_SUFFIX ) = FALSE ) then
			return NULL
		end if
		hMatchLPRNT( )
		hMatch( CHAR_SHARP )
		filenum = hFileNumberExpression( )
		hMatchRPRNT( )
		return rtlTcpAccept( filenum )

	case else
		return NULL
	end select
end function

'' end of parser/intrinsics/parser-quirk-file.bas
