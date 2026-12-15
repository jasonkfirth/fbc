'' Project: FreeBASIC compiler - BASIC parser coordination
'' -----------------------------------------
''
'' File: parser/parser-toplevel.bas
''
'' Purpose:
''
''     Initialize recursive descent parsing and consume a complete source module.
''
'' Responsibilities:
''
''     - coordinate recursive descent parsing and symbol resolution
''     - share parser state and error recovery with grammar modules
''
'' This file intentionally does NOT contain:
''
''     - token buffer storage or emitted instruction text
''

'' top-level parser
''
'' a deterministic, top-down, linear directional (LL(2)), recursive descent parser
''
'' chng: sep/2004 written [v1ctor]


#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "parser/parser.bi"
#include once "ast/ast.bi"
#include once "preprocessor/pp.bi"

declare sub parserCompoundStmtInit ( )

declare sub parserCompoundStmtEnd ( )

declare sub parserCompoundStmtSetCtx ( )

declare sub parserProcCallInit ( )

declare sub parserProcCallEnd ( )

declare sub parserLetInit( )

declare sub parserLetEnd( )

'' globals
	dim shared as PARSERCTX parser

'':::::
'' A nested parse saves and restores individual options. Restoring
'' the whole mask would discard changes to unrelated parser state.
sub parserSetOption( byval flag as FB_PARSEROPT, byval enabled as integer )
	if( enabled ) then
		parser.options or= flag
	else
		parser.options and= not flag
	end if
end sub

sub parserSetCtx( )

	parser.stage = 0 '' start in preprocessor stage
	parser.scope = FB_MAINSCOPE

	parser.currproc = NULL
	parser.currblock = NULL

	parser.nspcrec = 0
	parser.nsprefix = NULL

	parser.mangling = FB_MANGLING_BASIC

	parser.stmt.cnt = 0
	parser.stmt.call_parsed = FALSE
	parser.stmt.id = 0

	parser.prntcnt = 0
	parser.options = FB_PARSEROPT_CHKARRAY
	parser.ctxsym    = NULL
	parser.ctx_dtype = FB_DATATYPE_INVALID

	parserCompoundStmtSetCtx( )

end sub

'':::::
sub parserInit( )

	parserCompoundStmtInit( )

	parserProcCallInit( )

	parserLetInit( )

	parserAsmInit( )

end sub

'':::::
sub parserEnd( )

	parserAsmEnd( )

	parserLetEnd( )

	parserProcCallEnd( )

	parserCompoundStmtEnd( )

end sub

private sub hEmitCurrentLineText( )
	dim as ASTNODE ptr n = any

	'' Notes:
	''  - The text is only available after the lexer parsed through it,
	''    so this must be done after parsing it
	''  - And yet, the text (in form of a LIT node) should be inserted
	''    above the code generated for it, so we need to use astAddAfter()
	''  - No assumptions about the current procedure should be made, as it
	''    can change when parsing the line/statement

	'' Find the last DBG( AST_OP_DBG_LINEINI ) node
	'' in the current proc and insert behind it
	n = astGetProcTailNode( )
	while( n )
		if( n->class = AST_NODECLASS_DBG ) then
			if( n->dbg.op = AST_OP_DBG_LINEINI ) then
				astAddAfter( astNewLIT( lexCurrLineGet( ) ), n )
				exit while
			end if
		end if
		n = n->prev
	wend

	lexCurrLineReset( )
end sub

'' Program = (Label? Statement? Comment?)* EOF?
sub cProgram()
	dim as integer startlevel = pp.level

	#macro maybeExitParser()
		if( fbShouldContinue() = FALSE ) then
			exit sub
		end if
	#endmacro

	#macro maybeRestartParser()
		if( fbShouldRestart() orelse (fbShouldContinue() = FALSE) ) then
			exit sub
		end if
	#endmacro

	'' For each line...
	do
		'' parse the empty lines and comments and process directives, but
		'' don't write to the ASM output.  Clear the output buffer for
		'' the current line instead of calling hEmitCurrentLineText( )
		'' parser.stmt.cnt still needs to increment on FB_TK_EOL or else
		'' the scope indexes and error reporting gets messed.
		'' note: lexGetToken() = FB_TK_EOL must be called first because if
		'' cComment() is true and we reset the loop, we should be looking
		'' for the FB_TK_EOL immediately after.  If next token is FB_TK_EOF
		'' then we should fall through to emit a debug node for the last
		'' line in the file.

		if( lexGetToken( ) = FB_TK_EOL ) then
			'' must reset the output here because lexSkipToken() will load
			'' the next token in to the buffer, and we don't want to lose
			'' it if it is a statement
			lexCurrLineReset( )
			lexSkipToken( )
			'' need to check for exit here because directives may have been
			'' invoked or errors occur in ppCheck() calls in lexSkipToken()
			maybeExitParser()

			'' must increment statement count after EOL's
			parser.stmt.cnt += 1
			continue do
		end if

		'' assuming that cComment() won't generate any executable
		'' statements in the current file scope.  if #include is
		'' invoked, then should be handled by new include scope
		if( cComment() ) then
			maybeExitParser()
			continue do
		end if

		maybeRestartParser()

		'' if it wasn't an empty line, comment, or directive then
		'' we should expect a statement next requiring debug nodes
		'' i.e. even on first entry to CProgram(), if execution makes
		'' it to this point then next statement is expected to be something
		'' executable.  And if the parser or fbc needed to be restarted,
		'' it would have happened already in maybeExitParser() above

		'' set parser executable code stage
		parser.stage = 1

		'' line begin
		astAdd( astNewDBG( AST_OP_DBG_LINEINI, lexLineNum( ), env.inf.incfile ) )

		'' Label?
		cLabel( )

		'' Statement?
		cStatement( )

		'' Comment?
		cComment( )

		maybeExitParser()

		'' Emit the current line in text form, for debugging purposes
		if( env.clopt.debuginfo ) then
			if( env.includerec = 0 ) then
				hEmitCurrentLineText( )
			end if
		end if

		select case (lexGetToken())
		case FB_TK_EOL
			lexSkipToken( )

		case FB_TK_EOF
			exit select

		case else
			errReport( FB_ERRMSG_EXPECTEDEOL )
			'' error recovery: skip until EOL
			hSkipUntil( FB_TK_EOL, TRUE )
		end select

		maybeExitParser()

		'' line end
		astAdd( astNewDBG( AST_OP_DBG_LINEEND ) )

		'' A new statement starts behind EOL
		'' (and EOF too, for implicitly generated code)
		parser.stmt.cnt += 1  '' end-of-statement seen
	loop while (lexGetToken() <> FB_TK_EOF)

	if (pp.level <> startlevel) then '' inside #IF block?
		errReport( FB_ERRMSG_EXPECTEDPPENDIF )
	end if

	lexSkipToken( )

	'' only check compound stmts if not parsing an include file
	if (env.includerec = 0) then
		cCompStmtCheck()
	end if
end sub

'' end of parser/parser-toplevel.bas
