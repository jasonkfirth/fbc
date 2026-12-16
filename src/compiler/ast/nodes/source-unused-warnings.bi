/'
	Project: FreeBASIC source diagnostics
	File: ast/nodes/source-unused-warnings.bi
	Private implementation include for ast-node-proc.bas.
	Module state ownership: Each procedure frame owns its variable records until reporting or reset.
	Purpose: Report named source values which have no surviving read or escape.
	Responsibilities: Own declaration locations until procedure completion, inspect
	reads independently of the selected backend, and exclude compiler temporaries.
	This file intentionally does NOT remove stores or change procedure signatures.
'/

#include once "support/allocate.bi"
#include once "support/strings/dstr.bi"

type SOURCEWARNINGVAR
	sym as FBSYMBOL ptr
	filename as string
	linenum as integer
	read_value as integer
	next_var as SOURCEWARNINGVAR ptr
end type

type SOURCEWARNINGPROC
	proc as FBSYMBOL ptr
	index as THASH
	vars as SOURCEWARNINGVAR ptr
	previous as SOURCEWARNINGPROC ptr
	opaque as integer
end type

'' Parsing can temporarily enter a generated procedure. Each frame owns its
'' location strings, hash keys and records; symbols are borrowed only until END.
dim shared source_warning_proc as SOURCEWARNINGPROC ptr

private sub hSourceWarningsBegin(byval proc as FBSYMBOL ptr)
	var frame = cptr(SOURCEWARNINGPROC ptr, xcallocate(len(SOURCEWARNINGPROC)))
	frame->proc = proc
	frame->previous = source_warning_proc
	source_warning_proc = frame
end sub

private function hSourceWarningVar(byref frame as SOURCEWARNINGPROC, byval sym as FBSYMBOL ptr) as SOURCEWARNINGVAR ptr
	if( sym = NULL orelse frame.index.list = NULL ) then return NULL
	var key = str(culngint(cuint(sym)))
	return hashLookup(@frame.index, strptr(key))
end function

sub astWarnDeclareVariable(byval sym as FBSYMBOL ptr)
	var frame = source_warning_proc
	if( frame = NULL orelse frame->proc = NULL ) then exit sub
	if( symbGetIsImplicit(frame->proc) andalso _
	    symbGetIsMainProc(frame->proc) = FALSE ) then exit sub
	if( env.clopt.warninglevel <> FB_WARNINGMSGS_LOWEST_LEVEL ) then exit sub
	if( sym = NULL orelse symbIsVar(sym) = FALSE ) then exit sub
	if( symbIsTemp(sym) or symbGetIsTemporary(sym) or symbGetIsImplicit(sym) ) then exit sub
	if( symbIsLocal(sym) = FALSE and symbIsParamVar(sym) = FALSE ) then exit sub
	if( (sym->attrib and (FB_SYMBATTRIB_SHARED or FB_SYMBATTRIB_COMMON or _
	    FB_SYMBATTRIB_PUBLIC or FB_SYMBATTRIB_EXTERN or FB_SYMBATTRIB_FUNCRESULT or _
	    FB_SYMBATTRIB_DESCRIPTOR)) <> 0 ) then exit sub
	if( symbGetName(sym) = NULL ) then exit sub
	if( hSourceWarningVar(*frame, sym) <> NULL ) then exit sub
	'' Owned objects and strings can be observed by implicit lifetime code.
	'' Parameters of any type are safe to inspect: their declaration is explicit.
	if( symbIsParamVar(sym) = FALSE ) then
		if( symbGetArrayDimensions(sym) <> 0 orelse symbIsRef(sym) ) then exit sub
		if( symbHasCtor(sym) or symbHasDtor(sym) ) then exit sub
		var dtypeclass = typeGetClass(symbGetFullType(sym))
		if( (dtypeclass <> FB_DATACLASS_INTEGER) andalso (dtypeclass <> FB_DATACLASS_FPOINT) ) then exit sub
		select case as const symbGetType(sym)
		case FB_DATATYPE_CHAR, FB_DATATYPE_WCHAR, FB_DATATYPE_XMMWORD
			exit sub
		end select
	end if
	'' Allocate the per-procedure index only for tracked variables.
	const INITIAL_VARIABLE_BUCKETS = 64
	if( frame->index.list = NULL ) then hashInit(@frame->index, INITIAL_VARIABLE_BUCKETS, TRUE)
	var entry = cptr(SOURCEWARNINGVAR ptr, xcallocate(len(SOURCEWARNINGVAR)))
	entry->sym = sym
	entry->filename = env.inf.name
	entry->linenum = lexLineNum()
	entry->read_value = FALSE
	entry->next_var = frame->vars
	frame->vars = entry
	var key = str(culngint(cuint(sym)))
	hashAdd(@frame->index, ZstrDup(strptr(key)), entry, hashHash(strptr(key)))
end sub

private sub hSourceWarningsRead(byref frame as SOURCEWARNINGPROC, byval n as ASTNODE ptr)
	if( n = NULL ) then exit sub
	select case as const n->class
	case AST_NODECLASS_ASM
		'' Assembly can access locals through textual offsets or saved addresses.
		frame.opaque = TRUE
		return
	case AST_NODECLASS_DECL
		'' Default initialization does not read the declared variable.
		return
	case AST_NODECLASS_ASSIGN
		if( n->l <> NULL andalso n->l->class = AST_NODECLASS_VAR ) then
			var sym = n->l->sym
			'' BYREF bindings designate caller storage; an output-only use is
			'' still a use of the parameter, unlike an unread BYVAL assignment.
			if( sym <> NULL andalso symbIsParamVarBydescOrByref(sym) ) then
				var entry = hSourceWarningVar(frame, sym)
				if( entry <> NULL ) then entry->read_value = TRUE
			end if
		else
			'' An indirect store evaluates the destination address.
			hSourceWarningsRead(frame, n->l)
		end if
		hSourceWarningsRead(frame, n->r)
	case AST_NODECLASS_VAR
		var entry = hSourceWarningVar(frame, n->sym)
		if( entry <> NULL ) then entry->read_value = TRUE
	case else
		'' Taking an address or passing BYREF is conservatively an observation.
		hSourceWarningsRead(frame, n->l)
		hSourceWarningsRead(frame, n->r)
	end select
end sub

private sub hPopSourceWarnings()
	'' Recovery can outlive the borrowed symbol table. Teardown releases
	'' only the frame's strings, hash keys and variable records.
	var frame = source_warning_proc
	if( frame = NULL ) then exit sub
	source_warning_proc = frame->previous
	var entry = frame->vars
	while( entry <> NULL )
		var next_var = entry->next_var
		entry->filename = ""
		deallocate(entry)
		entry = next_var
	wend
	if( frame->index.list <> NULL ) then hashEnd(@frame->index)
	deallocate(frame)
end sub

private sub hSourceWarningsClear()
	while( source_warning_proc <> NULL )
		hPopSourceWarnings()
	wend
end sub

private sub hSourceWarningsEnd(byref body as ASTNODE)
	var frame = source_warning_proc
	if( frame = NULL orelse frame->proc <> body.sym ) then
		'' Never inspect the variables of another procedure. Once the
		'' stack is out of sync, discard pending reports before recovery.
		hSourceWarningsClear()
		if( errGetCount() = 0 ) then errReportEx(FB_ERRMSG_INTERNAL, __FUNCTION__)
		exit sub
	end if

	if( frame->vars <> NULL andalso errGetCount() = 0 ) then
		var statement = body.l
		while( statement <> NULL andalso frame->opaque = FALSE )
			hSourceWarningsRead(*frame, statement)
			statement = statement->next
		wend

		if( frame->opaque = FALSE ) then
			var entry = frame->vars
			while( entry <> NULL )
				if( entry->read_value = FALSE ) then
					var warning = FB_WARNINGMSG_UNUSEDVARIABLE
					if( symbIsParamVar(entry->sym) ) then warning = FB_WARNINGMSG_UNUSEDPARAMETER
					errReportWarnAt(warning, symbGetName(entry->sym), strptr(entry->filename), entry->linenum)
				end if
				entry = entry->next_var
			wend
		end if
	end if
	hPopSourceWarnings()
end sub

'' end of ast/nodes/source-unused-warnings.bi
