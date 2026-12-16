'' Project: FreeBASIC compiler - LLVM inline assembly
'' -----------------------------------------
''
'' File: backend/llvm/ir-llvm-asm.bi
'' Private implementation include for ir-llvm.bas.
''
'' Purpose:
''
''     Emit one LLVM asm call for a consecutive sequence of target instructions.
''
'' Responsibilities:
''
''     - translate resolved BASIC symbols to LLVM constraint operands
''     - preserve memory access and physical register clobber contracts
''     - normalize Intel operand qualifiers and escape LLVM strings
''
'' This file intentionally does NOT contain:
''
''     - assembly parsing, BASIC control flow, or external tool invocation
''

#ifndef __FB_IR_LLVM_ASM_BI__
#define __FB_IR_LLVM_ASM_BI__

type LLVMASM
	text        as DZSTRING
	operands    as DZSTRING
	constraints as DZSTRING
end type

private sub hAsmText( byref buffer as DZSTRING, byref text as string )
	'' Only source tokens need quoting. LLVM substitutes $0, $1 etc. in the
	'' template, so the dollar in an AT&T immediate such as $42 must be $$.
	for i as integer = 0 to len( text ) - 1
		var ch = text[i]
		select case( ch )
		case CHAR_DOLAR
			DZstrConcatAssign( buffer, "$$" )
		case CHAR_LF, CHAR_CR, CHAR_QUOTE, CHAR_RSLASH
			DZstrConcatAssign( buffer, $"\" + hex( ch, LLVM_ESCAPE_DIGITS ) )
		case else
			DZstrConcatAssignC( buffer, ch )
		end select
	next
end sub

private sub hAsmClobbers( byref constraints as DZSTRING )
	'' BASIC asm has no explicit clobber list. Assume general registers and
	'' vector registers may change. The user must restore stack/frame pointers.
	const ARM64_PLATFORM_REG = 18, ARM64_FRAME_REG = 29, ARM64_VECTOR_REGS = 32
	const X86_BASE_REGS = 8, X86_64_REGS = 16, MMX_REGS = 8
	DZstrConcatAssign( constraints, "~{cc},~{memory}" )
	select case( fbGetCpuFamily() )
	case FB_CPUFAMILY_AARCH64
		'' X18 is platform-reserved on Windows and Darwin. X29 holds the
		'' frame pointer. X30 (LR) can be overwritten by a call.
		for i as integer = 0 to ARM64_FRAME_REG - 1
			if( (i = ARM64_PLATFORM_REG) andalso _
			    ((env.clopt.target = FB_COMPTARGET_WIN32) orelse _
			     (env.clopt.target = FB_COMPTARGET_DARWIN)) ) then continue for
			DZstrConcatAssign( constraints, ",~{x" & i & "}" )
		next
		DZstrConcatAssign( constraints, ",~{lr}" )
		for i as integer = 0 to ARM64_VECTOR_REGS - 1
			DZstrConcatAssign( constraints, ",~{v" & i & "}" )
		next

	case FB_CPUFAMILY_X86, FB_CPUFAMILY_X86_64
		var regs = X86_BASE_REGS
		if( fbGetCpuFamily() = FB_CPUFAMILY_X86_64 ) then
			regs = X86_64_REGS
			DZstrConcatAssign( constraints, ",~{rax},~{rbx},~{rcx},~{rdx},~{rsi},~{rdi}" )
			for i as integer = X86_BASE_REGS to regs - 1
				DZstrConcatAssign( constraints, ",~{r" & i & "}" )
			next
		else
			DZstrConcatAssign( constraints, ",~{eax},~{ebx},~{ecx},~{edx},~{esi},~{edi}" )
		end if
		for i as integer = 0 to regs - 1
			DZstrConcatAssign( constraints, ",~{xmm" & i & "}" )
		next
		for i as integer = 0 to MMX_REGS - 1
			DZstrConcatAssign( constraints, ",~{mm" & i & "}" )
		next
	end select
end sub

private sub hAsmOperand( byref code as LLVMASM, byref sym as FBSYMBOL, byval index as integer )
	if( index > 0 ) then DZstrConcatAssign( code.operands, ", " )
	if( symbIsProc( @sym ) ) then
		DZstrConcatAssign( code.text, "${" & index & ":c}" )
		var ptrtype = hEmitType( typeAddrOf( FB_DATATYPE_FUNCTION ), @sym )
		DZstrConcatAssign( code.operands, ptrtype + " " + hEmitProcName( @sym ) )
		DZstrConcatAssign( code.constraints, "i," )
	else
		'' Passing an address in a general register can overwrite RAX before
		'' a user instruction stores it. Let LLVM select the memory address
		'' directly. elementtype is required with opaque pointers.
		DZstrConcatAssign( code.text, "$" & index )
		var dtype = hEmitSymType( @sym )
		DZstrConcatAssign( code.operands, dtype + "* elementtype(" + dtype + ") " + hEmitVarName( @sym ) )
		DZstrConcatAssign( code.constraints, "*m," )
	end if
end sub

private function hAsmBracketedVariable( byval operand as ASTASMTOK ptr ) as integer
	'' LLVM supplies brackets for a memory operand. Only strip them from
	'' [symbol], never from a procedure reference or an address expression.
	if( operand = NULL ) then return FALSE
	if( (operand->type <> AST_ASMTOK_SYMB) orelse (operand->sym = NULL) ) then return FALSE
	if( symbIsProc( operand->sym ) ) then return FALSE
	var closing = operand->next
	if( closing = NULL ) then return FALSE
	if( (closing->type <> AST_ASMTOK_TEXT) orelse (closing->text = NULL) ) then return FALSE
	return *closing->text = "]"
end function

private function hBuildAsmLine( byref code as LLVMASM, byval n as ASTASMTOK ptr ) as integer
	dim as integer operandcount = 0, lea = FALSE, linestart = TRUE
	while( n <> NULL )
		select case( n->type )
		case AST_ASMTOK_TEXT
			if( n->text = NULL ) then return FALSE
			var text = *n->text
			var keyword = lcase( text )
			if( text = NEWLINE ) then
				linestart = TRUE
				lea = FALSE
			elseif( linestart andalso (len(trim(text)) > 0) ) then
				lea = (keyword = "lea")
				linestart = FALSE
			end if
			select case( keyword )
			case "ptr", "offset", "byte", "word", "dword", "qword", _
			     "tbyte", "fword", "xmmword", "ymmword", "zmmword"
				text = keyword
			case "["
				if( hAsmBracketedVariable( n->next ) ) then
					n = n->next
					hAsmOperand( code, *n->sym, operandcount )
					operandcount += 1
					n = n->next->next
					continue while
				end if
			end select
			'' LEA already selects an address. LLVM rejects redundant OFFSET.
			if( (lea = FALSE) or (text <> "offset") ) then hAsmText( code.text, text )

		case AST_ASMTOK_SYMB
			if( n->sym = NULL ) then return FALSE
			hAsmOperand( code, *n->sym, operandcount )
			operandcount += 1

		case else
			return FALSE
		end select
		n = n->next
	wend
	hAsmClobbers( code.constraints )
	return TRUE
end function

private sub _emitAsmLine( byval asmtokenhead as ASTASMTOK ptr )
	dim as LLVMASM code
	if( hBuildAsmLine( code, asmtokenhead ) ) then
		dim as string dialect, operands, text
		if( ((fbGetCpuFamily() = FB_CPUFAMILY_X86) or _
		     (fbGetCpuFamily() = FB_CPUFAMILY_X86_64)) and _
		    (env.clopt.asmsyntax = FB_ASMSYNTAX_INTEL) ) then
			dialect = " inteldialect"
		end if
		if( code.text.data <> NULL ) then text = *code.text.data
		if( code.operands.data <> NULL ) then operands = *code.operands.data
		hWriteLine( "call void asm sideeffect alignstack" + dialect + " """ + text + """, """ + _
			*code.constraints.data + """( " + operands + " )" )
	else
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
	end if
	DZstrAllocate( code.text, 0 )
	DZstrAllocate( code.operands, 0 )
	DZstrAllocate( code.constraints, 0 )
end sub

#endif

'' end of backend/llvm/ir-llvm-asm.bi
