'' Project: FreeBASIC compiler - typed syntax tree nodes
'' -----------------------------------------
''
'' File: ast/nodes/ast-node-scope.bas
''
'' Purpose:
''
''     Build and lower AST scope and break nodes.
''
'' Responsibilities:
''
''     - check operand types and build the node family described below
''     - lower nodes through the common IR and runtime call interfaces
''
'' This file intentionally does NOT contain:
''
''     - token scanning or physical register allocation
''

'' AST scope and break nodes
'' scope: l = NULL; r = NULL
'' break: l = branch (used as reference, not loaded)
''
'' chng: mar/2006 written [v1ctor]


#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "lexer/lex.bi"
#include once "parser/parser.bi"
#include once "ast/ast.bi"
#include once "backend/ir.bi"
#include once "runtime/rtl.bi"
#include once "tooling/semantic-blocks.bi"
#include once "tooling/semantic-lifetimes.bi"

declare function irhlcErrorNeedsCleanupBoundary(byval body as ASTNODE ptr) as integer
declare sub irhlcErrorRegisterRecoveryBoundary(byval proc as FBSYMBOL ptr, _
	byval label as FBSYMBOL ptr, byval branch as ASTNODE ptr, byval target as FBSYMBOL ptr)

declare sub fbSemanticModelAttachPendingScopeExitSource(byval branch as ASTNODE ptr)
declare function fbSemanticModelEnabled( ) as integer
declare sub fbSemanticModelExportSymbolDetails(byval sym as FBSYMBOL ptr, byval variables_live as integer = FALSE)
declare sub fbSemanticModelExportSymbols(byval head as FBSYMBOL ptr)
declare sub fbSemanticModelExportScopeExitDestructor _
	( _
		byval owner as FBSYMBOL ptr, _
		byval target as FBSYMBOL ptr, _
		byval source_dependency as integer, _
		byval start_line as integer, _
		byval start_column as integer, _
		byval end_line as integer, _
		byval end_column as integer _
	)

declare function hCheckBranch _
	( _
		byval proc as ASTNODE ptr, _
		byval n as ASTNODE ptr _
	) as integer

declare sub hDelLocals _
	( _
		byref n as ASTNODE, _
		byval check_backward as integer _
	)

function astScopeBegin( ) as ASTNODE ptr
	dim as ASTNODE ptr n = any
	dim as FBSYMBOL ptr s = any

	'' Each statement that opens a scope must obey the same nesting
	'' limit, including the implicit scopes used for temporaries.
	if( parser.scope >= FB_MAXSCOPEDEPTH ) then
		errReport( FB_ERRMSG_RECLEVELTOODEEP )
		return NULL
	end if

	n = astNewNode( AST_NODECLASS_SCOPEBEGIN, FB_DATATYPE_INVALID )

	'' Assuming the astAdd() adds the SCOPEBEGIN without reallocating it
	'' or similar, because it's still referenced afterwards!
	'' astAdd() could theoretically LINK it with other statements though,
	'' that's why we can't use "n = astAdd( n )".
	astAdd( n )

	s = symbAddScope( n )
	if( fbSemanticModelEnabled( ) ) then s->scp.dbg.iniline = lexLineNum( )

	'' change to scope's symbol tb
	n->sym = s
	n->block.parent = ast.currblock
	n->block.inistmt = parser.stmt.cnt

	'' must update the stmt count or any internal label
	'' allocated/emitted previously will lie in the same stmt
	parser.stmt.cnt += 1

	''
	parser.scope += 1u
	parser.currblock = s
	ast.currblock = n

	symbSetCurrentSymTb( @s->scp.symtb )

	''
	irScopeBegin( s )

	''
	astAdd( astNewDBG( AST_OP_DBG_SCOPEINI, cint( s ) ) )

	return n
end function

private sub hAddToBreakList _
	( _
		byref list as AST_BREAKLIST, _
		byref node as ASTNODE _
	)

	if( list.tail <> NULL ) then
		list.tail->next = @node
	else
		list.head = @node
	end if

	node.prev = list.tail
	node.next = NULL
	list.tail = @node

end sub

sub astScopeBreak( byval target as FBSYMBOL ptr )
	dim as ASTNODE ptr n = any

	n = astNewNode( AST_NODECLASS_SCOPE_BREAK, FB_DATATYPE_INVALID, NULL )

	n->sym = target
	n->break.parent = ast.currblock
	n->break.scope = cint( parser.scope )
	n->break.linenum = lexLineNum( )
	n->break.stmtnum = parser.stmt.cnt
	n->break.semantic_cleanup_count = 0
	n->break.semantic_dependency = -1
	n->break.semantic_start_line = 0
	n->break.semantic_start_column = 0
	n->break.semantic_end_line = 0
	n->break.semantic_end_column = 0
	fbSemanticModelAttachPendingScopeExitSource(n)

	'' the branch node is added, not the break itself, any
	'' destructor will be added before this node when
	'' processing the proc's branch list
	'' Same concerns apply as for the astAdd() of SCOPEBEGIN above
	n->l = astNewBRANCH( AST_OP_JMP, target )
	n->break.semantic_identity = fbSemanticModelScopeExit(n)
	n->l->op.semantic_scope_exit = n->break.semantic_identity
	astAdd( n->l )

	hAddToBreakList( ast.proc.curr->block.breaklist, *n )
end sub

sub astScopeEnd( byval n as ASTNODE ptr )
	dim as FBSYMBOL ptr s = any

	'' A rejected scope has no symbol table to unwind.
	if( n = NULL ) then exit sub
	assert( n->class = AST_NODECLASS_SCOPEBEGIN )

	s = n->sym
	if( fbSemanticModelEnabled( ) ) then s->scp.dbg.endline = lexLineNum( )

	'' must update the stmt count or any internal label
	'' allocated/emitted previously will lie in the same stmt
	parser.stmt.cnt += 1

	n->block.endstmt = parser.stmt.cnt
	fbSemanticModelScopeBlock(n)

	astScopeDestroyVars(symbGetScopeSymbTb(s).tail, s)

	'' remove symbols from hash table
	symbDelScopeTb( s )

	irScopeEnd( s )

	'' back to preview symbol tb
	symbSetCurrentSymTb( s->symtb )

	ast.currblock = n->block.parent
	parser.currblock = ast.currblock->sym
	parser.scope -= 1u

	astAdd( astNewDBG( AST_OP_DBG_SCOPEEND, cint( s ) ) )

	n = astNewNode( AST_NODECLASS_SCOPEEND, FB_DATATYPE_INVALID )

	'' Same concerns apply as for the astAdd() of SCOPEBEGIN above
	astAdd( n )

	n->sym = s
end sub

function astScopeUpdBreakList( byval proc as ASTNODE ptr ) as integer
	dim as ASTNODE ptr n = any

	if( (proc = NULL) orelse (proc->sym = NULL) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return FALSE
	end if
	dim as integer recovery_edges = FALSE
	if( env.clopt.backend = FB_BACKEND_GCC or env.clopt.backend = FB_BACKEND_CLANG ) then
		recovery_edges = irhlcErrorNeedsCleanupBoundary(proc->l)
	end if

	'' for each break in this proc..
	n = proc->block.breaklist.head
	do while( n <> NULL )

		'' Detached branches can survive error recovery. Neither the cleanup
		'' walk nor a recovery boundary can be built without these links.
		if( (n->break.parent = NULL) orelse (n->sym = NULL) orelse (n->l = NULL) ) then
			errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
			return FALSE
		end if

		if( recovery_edges ) then
			'' Both explicit exits and ordinary GOTOs can destroy source locals.
			'' A selected callback returns before those destructors execute.
			var boundary = symbAddLabel(NULL)
			astAddAfter(astNewLABEL(boundary), astGetPrev(n->l))
			irhlcErrorRegisterRecoveryBoundary(proc->sym, boundary, n->l, n->sym)
		end if

		'' EXIT SUB | FUNCTION?
		if( n->sym = proc->block.exitlabel ) then
			'' special case due the non implicit scope block, that
			'' can't be created for procs because the implicit
			'' main() function
			'' The following local destructors must run after abandoned callees.
			if( proc->sym->proc.ext->stats and FB_PROCSTATS_NATIVEERROROWNER ) then
				astAddAfter( rtlErrorNativeOwnerCleanup(), astGetPrev(n->l) )
			end if
			hDelLocals( *n, FALSE )

		else
			if( hCheckBranch( proc, n ) = FALSE ) then
				return FALSE
			end if
		end if

		fbSemanticModelScopeExitEnd(n)

		'' next
		n = n->next
	loop

	return TRUE
end function

'':::::
private sub hBranchError _
	( _
		byval errnum as integer, _
		byref n as ASTNODE, _
		byval s as FBSYMBOL ptr = NULL _
	)

	dim as integer showerror
	dim as string msg

	showerror = env.clopt.showerror
	env.clopt.showerror = FALSE

	if( symbGetName( n.sym ) <> NULL ) then
		msg = "to label: " + *symbGetName( n.sym )
		if( s <> NULL ) then
			msg += ", "
		end if
	end if

	if( s <> NULL ) then
		msg += "local "
		if( typeIsDynamicString( symbGetType( s ) ) ) then
			msg += "string: "
		elseif( symbGetArrayDimensions( s ) <> 0 ) then
			msg += "array: "
		else
			msg += "object: "
		end if

		msg += *symbGetName( s )
	end if

	errReportEx( errnum, msg, n.break.linenum )

	env.clopt.showerror = showerror
end sub

'':::::
private sub hBranchWarning _
	( _
		byval errnum as integer, _
		byref n as ASTNODE, _
		byval s as FBSYMBOL ptr = NULL _
	)

	dim as integer showerror
	dim as string msg

	showerror = env.clopt.showerror
	env.clopt.showerror = FALSE

	if( symbGetName( n.sym ) <> NULL ) then
		msg = "to label: " + *symbGetName( n.sym )
		if( s <> NULL ) then
			msg += ", "
		end if
	end if

	if( s <> NULL ) then
		msg += "variable: "
		msg += *symbGetName( s )
	end if

	errReportWarnEx( errnum, msg, n.break.linenum )

	env.clopt.showerror = showerror

end sub

'':::::
private function hFindCommonParent _
	( _
		byval branch_parent as ASTNODE ptr, _
		byval label_parent_sym as FBSYMBOL ptr _
	) as FBSYMBOL ptr

	if( (branch_parent = NULL) orelse (label_parent_sym = NULL) ) then return NULL
	dim as ASTNODE ptr label_parent = label_parent_sym->scp.backnode
	if( label_parent = NULL ) then return NULL

	dim as integer branch_scope = symbGetScope( branch_parent->sym )
	dim as integer label_scope = symbGetScope( label_parent_sym )

	'' First bring both blocks to the same depth, then walk in step.
	'' Recovery can leave a scope detached.  Let hCheckBranch report it
	'' instead of treating a missing ancestor as the enclosing procedure.
	do while( branch_scope > label_scope )
		branch_parent = branch_parent->block.parent
		if( branch_parent = NULL ) then return NULL
		branch_scope = symbGetScope( branch_parent->sym )
	loop
	do while( label_scope > branch_scope )
		label_parent = label_parent->block.parent
		if( label_parent = NULL ) then return NULL
		label_scope = symbGetScope( label_parent->sym )
	loop
	do until( branch_parent = label_parent )
		branch_parent = branch_parent->block.parent
		label_parent = label_parent->block.parent
		if( (branch_parent = NULL) orelse (label_parent = NULL) ) then return NULL
	loop

	return branch_parent->sym

end function

private sub hCheckCrossing _
	( _
		byref n as ASTNODE, _
		byval blk as FBSYMBOL ptr, _
		byval top_stmt as integer, _
		byval bot_stmt as integer _
	)

	dim as FBSYMBOL ptr s = any
	dim as integer stmt = any

	'' search for:
	''      goto label
	''      redim array(...) as type | dim obj as object() | dim str as string
	''      label:

	if( blk = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	if( symbIsScope( blk ) ) then
		s = symbGetScopeSymbtb( blk ).head
	else
		s = symbGetProcSymbtb( blk ).head
	end if

	do while( s <> NULL )
		if( symbIsVar( s ) ) then
			stmt = symbGetVarStmt( s )
			if( stmt > top_stmt ) then
				if( stmt < bot_stmt ) then
					if( symbGetVarHasCtor( s ) ) then
						hBranchError( FB_ERRMSG_BRANCHCROSSINGDYNDATADEF, n, s )

					else
						'' not static, shared or temp?
						if( (s->attrib and (FB_SYMBATTRIB_STATIC or _
						                    FB_SYMBATTRIB_SHARED or _
						                    FB_SYMBATTRIB_TEMP)) = 0 ) then
							'' must be cleaned?
							if( symbGetDontInit( s ) = FALSE ) then
								hBranchWarning( FB_WARNINGMSG_BRANCHCROSSINGLOCALVAR, n, s )
							end if
						end if
					end if
				end if
			end if
		end if

		s = s->next
	loop
end sub

private sub hCheckScopeLocals _
	( _
		byref n as ASTNODE, _
		byval top_parent as FBSYMBOL ptr = NULL _
	)

	dim as FBSYMBOL ptr label = any, blk = any
	dim as integer label_stmt = any, branch_stmt = any

	if( top_parent = NULL ) then
		top_parent = n.break.parent->sym
	end if

	branch_stmt = n.break.stmtnum

	label = n.sym
	label_stmt = symbGetLabelStmt( label )

	blk = symbGetLabelParent( label )
	do
		'' check for any var allocated between the block's
		'' beginning and the branch
		hCheckCrossing( n, blk, 0, label_stmt )

		if( symbGetSymbtb( blk ) = NULL ) then
			exit do
		end if

		blk = symbGetParent( blk )
		if( blk = NULL ) then exit do

		'' same parent?
		if( blk = top_parent ) then
			'' forward?
			if( label_stmt > branch_stmt ) then
				hCheckCrossing( n, blk, branch_stmt, label_stmt )
			end if
			exit do
		end if
	loop
end sub

'':::::
private sub hDestroyBlockLocals _
	( _
		byval blk as FBSYMBOL ptr, _
		byval top_stmt as integer, _
		byval bot_stmt as integer, _
		byval base_expr as ASTNODE ptr, _	'' the node before the branch, not itself!
		byval branch as ASTNODE ptr _		'' source token for this cleanup edge
	)

	dim as FBSYMBOL ptr s = any
	dim as FBSYMBOL ptr dtor = any
	dim as ASTNODE ptr expr = any
	dim as integer stmt = any

	'' for each now (in reverse order)
	if( blk = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if

	if( symbIsScope( blk ) ) then
		s = symbGetScopeSymbTb( blk ).tail
	else
		s = symbGetProcSymbTb( blk ).tail
	end if

	do while( s <> NULL )
		if( symbIsVar( s ) ) then
			stmt = symbGetVarStmt( s )
			if( stmt > top_stmt ) then
				if( stmt < bot_stmt ) then
					'' has a dtor?
					if( symbGetVarHasDtor( s ) ) then
						'' call it..
						expr = astBuildVarDtorCall( s, TRUE )
						if( expr <> NULL ) then
							if( (branch <> NULL) andalso _
								(branch->break.semantic_dependency >= 0) ) then
								dim as FBSYMBOL ptr subtype = symbGetSubtype(s)
								if( (subtype <> NULL) andalso symbIsStruct(subtype) ) then
									dtor = symbGetCompDtor1(subtype)
									if( dtor <> NULL ) then
										fbSemanticModelExportScopeExitDestructor( _
											s, dtor, branch->break.semantic_dependency, _
											branch->break.semantic_start_line, _
											branch->break.semantic_start_column, _
											branch->break.semantic_end_line, _
											branch->break.semantic_end_column )
									end if
								end if
							end if
							base_expr = astAddAfter( expr, base_expr )
							'' Tag the root returned after astUpdate, which can replace
							'' or eliminate the original destruction expression.
							fbSemanticModelExitCleanup(branch, s, blk, base_expr)
						end if
					end if
				end if
			end if
		end if

		s = s->prev
	loop

end sub

'':::::
private sub hDelBackwardLocals _
	( _
		byref n as ASTNODE _
	)

	'' free any dyn var allocated between the block's
	'' beginning and the branch
	hDestroyBlockLocals( n.break.parent->sym, _
	                     symbGetLabelStmt( n.sym ), _
	                     n.break.stmtnum, _
	                     astGetPrev( n.l ), _
	                     @n )

end sub


#define hisInside( blk, lbl_stmt ) _
	( (lbl_stmt) >= (blk)->block.inistmt andalso (lbl_stmt) < (blk)->block.endstmt)


'':::::
private sub hDelLocals _
	( _
		byref n as ASTNODE, _
		byval check_backward as integer _
	)

	dim as integer label_stmt = any, branch_stmt = any
	dim as ASTNODE ptr blk = any

	label_stmt = symbGetLabelStmt( n.sym )
	branch_stmt = n.break.stmtnum

	'' for each parent (starting from the branch ones)
	blk = n.break.parent
	do
		'' destroy any var created between the beginning of
		'' the block and the branch
		hDestroyBlockLocals( blk->sym, _
		                     0, _
		                     branch_stmt, _
		                     astGetPrev( n.l ), _
		                     @n ) '' prev node will change

		blk = blk->block.parent
		if( blk = NULL ) then
			exit do
		end if

		'' target label found?
		if( hIsInside( blk, label_stmt ) ) then
			if( check_backward ) then
				'' if backward, free any dyn var allocated
				'' between the target label and the branch
				if( label_stmt <= branch_stmt ) then
					hDestroyBlockLocals( blk->sym, _
					                     label_stmt, _
					                     branch_stmt, _
					                     astGetPrev( n.l ), _
					                     @n )
				end if
			end if

			exit do
		end if
	loop

end sub

'':::::
private function hIsTargetOutside _
	( _
		byval proc as FBSYMBOL ptr, _
		byval label as FBSYMBOL ptr _
	) as integer

	'' A detached label has no enclosing procedure to branch to.
	if( (proc = NULL) orelse (label = NULL) ) then return TRUE
	if( symbGetSymbtb( label ) = NULL ) then return TRUE

	if( (proc->stats and (FB_SYMBSTATS_MAINPROC or _
						  FB_SYMBSTATS_MODLEVELPROC)) <> 0 ) then

		return symbGetParent( label ) <> @symbGetGlobalNamespc( )
	end if
	return symbGetParent( label ) <> proc

end function

'':::::
private function hCheckBranch _
	( _
		byval proc as ASTNODE ptr, _
		byval n as ASTNODE ptr _
	) as integer

	dim as ASTNODE ptr branch_parent = any
	dim as FBSYMBOL ptr label = any, label_parent = any
	dim as integer branch_scope = any, label_scope = any
	dim as integer branch_stmt = any, label_stmt = any, isparent = any

	if( (proc = NULL) orelse (n = NULL) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return FALSE
	end if
	label = n->sym

	if( label = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return FALSE
	end if
	if( (symbGetLabelIsDeclared( label ) = FALSE) orelse hIsTargetOutside( proc->sym, label ) ) then
		hBranchError( FB_ERRMSG_BRANCHTARGETOUTSIDECURRPROC, *n )
		return FALSE
	end if

	''
	label_scope = symbGetScope( label )
	label_parent = symbGetLabelParent( label )
	label_stmt = symbGetLabelStmt( label )

	branch_scope = n->break.scope
	branch_parent = n->break.parent
	branch_stmt = n->break.stmtnum
	if( (branch_parent = NULL) orelse (label_parent = NULL) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return FALSE
	end if

	'' inside parent?
	if( hIsInside( branch_parent, label_stmt ) ) then
		'' jumping to a child block?
		if( label_scope > branch_scope ) then
			'' any locals?
			hCheckScopeLocals( *n )

			'' backward?
			if( label_stmt <= branch_stmt ) then
				hDelBackwardLocals( *n )
			end if

		'' same level..
		else
			'' backward?
			if( label_stmt <= branch_stmt ) then
				hDelBackwardLocals( *n )

			'' forward..
			else
				'' crossing any declaration?
				hCheckCrossing( *n, label_parent, branch_stmt, label_stmt )
			end if
		end if

		return TRUE
	end if

	'' outside..

	'' jumping to a scope block?
	if( symbIsScope( label_parent ) ) then
		if( label_parent->scp.backnode = NULL ) then
			errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
			return FALSE
		end if
		isparent = (label_parent->scp.backnode->block.inistmt <= _
		           branch_parent->block.inistmt) and _
		           (label_parent->scp.backnode->block.endstmt >= _
		           branch_parent->block.endstmt)

		'' not a parent block?
		if( isparent = FALSE ) then
			'' any locals?
			var common_parent = hFindCommonParent( branch_parent, label_parent )
			if( common_parent = NULL ) then
				errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
				return FALSE
			end if
			hCheckScopeLocals( *n, common_parent )
		end if

	'' proc level..
	else
		isparent = TRUE
	end if

	if( isparent ) then
		'' forward?
		if( label_stmt > branch_stmt ) then
			'' crossing any declaration?
				hCheckCrossing( *n, label_parent, branch_stmt, label_stmt )
		end if
	end if

	'' jumping out, free any dyn var already allocated
	'' until the target block if reached
	hDelLocals( *n, TRUE )

	return TRUE

end function

sub astScopeDestroyVars( byval symtbtail as FBSYMBOL ptr, byval owner as FBSYMBOL ptr )
	dim as FBSYMBOL ptr s = any
	dim as longint semantic_group = fbSemanticModelLexicalCleanupBegin(owner)
	dim as integer semantic_ordinal = 0

	'' For each symbol declared inside the block (in reverse order)
	s = symtbtail
	while( s )
		'' variable?
		if( symbIsVar( s ) ) then
			'' has a dtor?
			if( symbGetVarHasDtor( s ) ) then
				dim as ASTNODE ptr action = astAdd( astBuildVarDtorCall( s, TRUE ) )
				semantic_ordinal += 1
				fbSemanticModelLexicalCleanup(semantic_group, semantic_ordinal, s, action)
			end if
		end if
		s = s->prev
	wend
	fbSemanticModelLexicalCleanupEnd(semantic_group, semantic_ordinal)
end sub

sub astScopeAllocLocals( byval symtbhead as FBSYMBOL ptr )
	dim as FBSYMBOL ptr s = any

	'' Emit/allocate variables local to a procedure or scope block
	assert( ast.doemit )

	s = symtbhead
	select case env.clopt.backend
	case FB_BACKEND_GCC, FB_BACKEND_CLANG
		''
		'' C backend: Most locals (including statics) are emitted from
		'' astLoadDECL(), assuming they have DECL nodes, so they will
		'' start shadowing variables from parent scopes not earlier
		'' than they should.
		''
		'' Parameters don't have to be allocated explicitly, because
		'' they are allocated implicitly in C simply by being declared.
		''
		'' Behind the scenes, statics with dtors are actually emitted
		'' during irProcAllocStaticVars() because they're special:
		'' They're emitted as globals so the dtor wrappers can see them.
		''
		'' The only cases of locals that don't have DECL nodes seem to
		'' be temp vars. Since their names are unique, there's no
		'' problem with var shadowing and we can emit them all at the
		'' top of the scope from here.
		''
		while( s )
			'' temp var?
			if( symbIsVar( s ) and symbIsTemp( s ) ) then
				assert( (symbIsShared( s ) = FALSE) and (symbIsParamVar( s ) = FALSE) )
				'' Fake a DECL to emit the variable declaration
				irEmitDECL( s )
			end if
			s = s->next
		wend
	case else
		''
		'' ASM/LLVM backends: All locals except statics or shared vars
		'' are allocated from here (i.e. the backend reserves the stack
		'' space for them). Parameters are allocated from here too.
		''
		'' statics are handled by irProcAllocStaticVars() later.
		''
		while( s )
			'' non-shared/static variable?
			if( symbIsVar( s ) and ((symbGetAttrib( s ) and (FB_SYMBATTRIB_SHARED or FB_SYMBATTRIB_STATIC)) = 0) ) then
				'' Procedure parameter?
				if( symbIsParamVar( s ) ) then
					irProcAllocArg( parser.currproc, s )
				else
					irProcAllocLocal( parser.currproc, s )
				end if
			end if
			s = s->next
		wend
	end select
end sub

function astLoadSCOPEBEGIN( byref n as ASTNODE ) as IRVREG ptr
	dim as FBSYMBOL ptr s = any

	s = n.sym

	s->scp.emit.baseofs = symbGetProcLocalOfs( parser.currproc )

	if( ast.doemit ) then
		irEmitSCOPEBEGIN( s )
		astScopeAllocLocals( symbGetScopeSymbTbHead( s ) )
	end if

	function = NULL
end function

function astLoadSCOPEEND( byref n as ASTNODE ) as IRVREG ptr
	dim as FBSYMBOL ptr s = any

	s = n.sym

	if( ast.doemit ) then
		irEmitSCOPEEND( s )
	end if

	symbSetProcLocalOfs( parser.currproc, s->scp.emit.baseofs )

	function = NULL
end function

''''''''''''''''''''''''''''''''''''''''''''''''''''''''''''''''''''''''''''''''
'' Temporary scopes used by TYPEINIs to capture any temp symbols, so that they
'' can be duplicated into other scope contexts
'' (needed for field/parameter/global var initializer expressions)

function astTempScopeBegin _
	( _
		byref lastscp as FBSYMBOL ptr, _
		byval backnode as ASTNODE ptr _
	) as FBSYMBOL ptr

	dim as FBSYMBOL ptr scp = any

	scp = symbAddScope( backnode )

	lastscp = parser.currblock

	parser.scope += 1u
	parser.currblock = scp

	symbSetCurrentSymTb( @scp->scp.symtb )

	function = scp
end function

sub astTempScopeEnd _
	( _
		byval scp as FBSYMBOL ptr, _
		byval lastscp as FBSYMBOL ptr _
	)

	dim as FBSYMBOL ptr sym = any

	'' Initializer expressions can already reference these temporary symbols.
	'' The scope is unlinked below and will not appear in the final inventory.
	'' Preserve its metadata while its ownership and contents are still live.
	fbSemanticModelExportSymbolDetails(scp)
	fbSemanticModelExportSymbols(symbGetScopeSymbTbHead(scp))

	'' remove symbols from hash table
	symbDelScopeTb( scp )

	'' back to previous symbol tb
	symbSetCurrentSymTb( scp->symtb )

	symbFreeSymbol_UnlinkOnly( scp )

	parser.currblock = lastscp
	parser.scope -= 1u

	'' Unregister any temp var dtor calls
	'' (astTempScopeClone() will re-add them in the new context)
	sym = symbGetScopeSymbTbHead( scp )
	while( sym )
		if( symbIsVar( sym ) ) then
			astDtorListDel( sym )
		end if
		sym = sym->next
	wend

end sub

sub astTempScopeClone _
	( _
		byval scp as FBSYMBOL ptr, _
		byval clonetree as ASTNODE ptr _
	)

	dim as FBSYMBOL ptr sym = any, clonesym = any

	'' Duplicate any symbols from the temp scope into the current context
	sym = symbGetScopeSymbTbHead( scp )
	while( sym )
		clonesym = symbCloneSymbol( sym )

		'' Update the corresponding expression tree
		astReplaceSymbolOnTree( clonetree, sym, clonesym )

		'' Re-register temp var dtors in the current context
		if( symbIsVar( clonesym ) ) then
			clonesym->semantic_dtor_dependency = sym->semantic_dtor_dependency
			clonesym->semantic_dtor_start_line = sym->semantic_dtor_start_line
			clonesym->semantic_dtor_start_column = sym->semantic_dtor_start_column
			clonesym->semantic_dtor_end_line = sym->semantic_dtor_end_line
			clonesym->semantic_dtor_end_column = sym->semantic_dtor_end_column
			astDtorListAdd( clonesym )
		end if

		sym = sym->next
	wend

end sub

sub astTempScopeDelete( byval scp as FBSYMBOL ptr )
	dim as FBSYMBOL ptr sym = any, nxt = any

	sym = symbGetScopeSymbTbHead( scp )
	while( sym )
		nxt = sym->next
		symbFreeSymbol_RemOnly( sym )
		sym = nxt
	wend

	symbFreeSymbol_RemOnly( scp )
end sub

'' end of ast/nodes/ast-node-scope.bas
