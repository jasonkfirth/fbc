'' Project: FreeBASIC compiler - macro replacement observations
'' File: tooling/semantic-macro-replacement-impl.bi
'' Private implementation include for semantic-macros.bas.
'' Purpose: Preserve effective native token classes and formal identities.
'' Responsibilities: Bounded definition snapshots and copied lexer ownership.
'' This file intentionally does NOT contain: lint policy, expansion or callbacks.

#ifndef __FB_SEMANTIC_MACRO_REPLACEMENT_IMPL_BI__
#define __FB_SEMANTIC_MACRO_REPLACEMENT_IMPL_BI__

'' Bound the text and token stream independently. Even a short sequence
'' of formal references may expand past the text limit after substitution.
const REPLACEMENT_MAX_BYTES = 16384
const REPLACEMENT_MAX_TOKENS = 1024
const REPLACEMENT_MAX_PARAMETERS = 256
const REPLACEMENT_PREFIX_RETRIES = 32

private function hReplacementWide( byval source as wstring ptr, byref value as string ) as integer

	const ASCII_MAX = &h7F
	if( source = NULL ) then return TRUE
	dim as integer length = len(*source)
	if( length > REPLACEMENT_MAX_BYTES - len(value) ) then return FALSE

	'' Copy only after checking the whole piece. A lossy conversion can
	'' change token boundaries, and a partial piece has no valid spelling.
	dim as string piece = space(length)
	if( len(piece) <> length ) then return FALSE
	for position as integer = 1 to length
		dim as uinteger codeunit = asc(*source, position)
		if( codeunit > ASCII_MAX ) then return FALSE
		piece[position - 1] = cubyte(codeunit)
	next
	value += piece
	return TRUE

end function

private function hReplacementKind( byref token as FBTOKEN ) as string

	select case token.id
	case CHAR_LPRNT: return "open"
	case CHAR_RPRNT: return "close"
	case CHAR_LBRACKET: return "index-open"
	case CHAR_RBRACKET: return "index-close"
	case CHAR_COMMA: return "comma"
	case FB_TK_STMTSEP, CHAR_SEMICOLON: return "separator"
	case CHAR_DOT, FB_TK_FIELDDEREF: return "member"
	case CHAR_PLUS, CHAR_MINUS: return "sign"
	case CHAR_TIMES, CHAR_SLASH, CHAR_RSLASH, CHAR_CART, CHAR_AMP, _
		FB_TK_MOD, FB_TK_SHL, FB_TK_SHR, FB_TK_AND, FB_TK_OR, FB_TK_XOR, FB_TK_EQV, FB_TK_IMP, _
		FB_TK_ANDALSO, FB_TK_ORELSE: return "arithmetic"
	case FB_TK_EQ, FB_TK_NE, FB_TK_LT, FB_TK_GT, FB_TK_LE, FB_TK_GE, FB_TK_IS: return "comparison"
	case FB_TK_NOT: return "unary"
	case FB_TK_CAST, FB_TK_CPTR, FB_TK_TYPEOF: return "call"
	end select
	select case token.class
	case FB_TKCLASS_NUMLITERAL: return "number"
	case FB_TKCLASS_STRLITERAL: return "string"
	case FB_TKCLASS_IDENTIFIER: return "identifier"
	case FB_TKCLASS_QUIRKWD: return "call"
	case FB_TKCLASS_KEYWORD: return "keyword"
	end select
	return "other"

end function

private function hReplacementText _
	( byref sym as FBSYMBOL, byval token_macro as integer, _
	  byref raw_text as string, byref expected_parameters as integer ) as integer

	if( (sym.def.params < 0) orelse (sym.def.params > REPLACEMENT_MAX_PARAMETERS) ) then return FALSE
	if( sym.def.dprocz <> NULL ) then return FALSE
	if( sym.def.flags and FB_DEFINE_FLAGS_VARIADIC ) then return FALSE
	if( token_macro ) then
		if( sym.def.mprocw <> NULL ) then return FALSE
		dim as FB_DEFTOK ptr piece = sym.def.tokhead
		while( piece <> NULL )
			if( piece->semantic_paste_before ) then return FALSE
			select case piece->type
			case FB_DEFTOK_TYPE_PARAM
				if( (piece->paramnum < 0) orelse (piece->paramnum >= sym.def.params) ) then return FALSE
				if( expected_parameters >= REPLACEMENT_MAX_TOKENS ) then return FALSE
				expected_parameters += 1
			case FB_DEFTOK_TYPE_TEX
				if( piece->text <> NULL ) then
					if( len(*piece->text) > REPLACEMENT_MAX_BYTES - len(raw_text) ) then return FALSE
					raw_text += *piece->text
				end if
			case FB_DEFTOK_TYPE_TEXW
				if( hReplacementWide(piece->textw, raw_text) = FALSE ) then return FALSE
			case else
				return FALSE
			end select
			piece = piece->next
		wend
	elseif( sym.typ = FB_DATATYPE_CHAR ) then
		if( sym.def.text <> NULL ) then
			if( len(*sym.def.text) > REPLACEMENT_MAX_BYTES ) then return FALSE
			raw_text = *sym.def.text
		end if
	elseif( sym.typ = FB_DATATYPE_WCHAR ) then
		return hReplacementWide(sym.def.textw, raw_text)
	else
		return FALSE
	end if
	return TRUE

end function

private sub hMacroReplacementInputs( byref sym as FBSYMBOL, byval definition as longint, byval symbolid as longint )

	if( fbSemanticModelFullEnabled() = FALSE ) then exit sub
	dim as string status = "unsupported"
	dim as string body, raw_text, records
	dim as integer count, expected_parameters, seen_parameters
	dim as integer token_macro = (sym.typ and FB_DATATYPE_INVALID) <> 0
	dim as integer eligible = hReplacementText(sym, token_macro, raw_text, expected_parameters)
	if( eligible ) then
		'' No text piece may impersonate a substituted formal parameter.
		dim as string prefix = "__FBC_REPLACEMENT_FORMAL_"
		dim as string upper_text = ucase(raw_text)
		for attempt as integer = 0 to REPLACEMENT_PREFIX_RETRIES
			if( instr(upper_text, prefix) = 0 ) then exit for
			prefix += "_"
			if( attempt = REPLACEMENT_PREFIX_RETRIES ) then eligible = FALSE
		next
		if( token_macro ) then
			dim as FB_DEFTOK ptr piece = sym.def.tokhead
			while( eligible and (piece <> NULL) )
				select case piece->type
				case FB_DEFTOK_TYPE_PARAM
					body += prefix + ltrim(str(piece->paramnum)) + "__"
				case FB_DEFTOK_TYPE_TEX
					if( piece->text <> NULL ) then body += *piece->text
				case FB_DEFTOK_TYPE_TEXW
					eligible = hReplacementWide(piece->textw, body)
				case else
					eligible = FALSE
				end select
				if( len(body) > REPLACEMENT_MAX_BYTES ) then eligible = FALSE
				piece = piece->next
			wend
		else
			body = raw_text
		end if
		'' Multiple statements and explicit continuation fragments have no single
		'' replacement-expression contract. Keep the unsupported witness instead.
		body = trim(body, any chr(CHAR_CR, CHAR_LF, CHAR_SPACE, CHAR_TAB))
		if( instr(body, chr(CHAR_LF)) or instr(body, chr(CHAR_CR)) ) then eligible = FALSE
		if( eligible ) then
			dim as string buffer_text = body + chr(CHAR_LF)
			dim as LEX_PROBE_CTX probe
			lexProbeBegin(probe)
			with *lex.ctx
				.currchar = cuint(INVALID): .lahdchar1 = cuint(INVALID): .lahdchar2 = cuint(INVALID)
				.k = 0: .reclevel += 1: .macrodepth = 0
				.semantic_macro_depth = 0: .semantic_eval_origin = 0
				.deflen = len(buffer_text)
				if( env.inf.format = FBFILE_FORMAT_ASCII ) then
					DZstrAssign(.deftext, buffer_text): .defptr = .deftext.data
				else
					DWstrAssignA(.deftextw, buffer_text): .defptrw = .deftextw.data
				end if
			end with
			'' Native lookup retains operator/keyword classification, but NODEFINE
			'' forbids recursive expansion and every preprocessor callback.
			dim as integer flags = LEXCHECK_NODEFINE or LEXCHECK_NOLINECONT or LEXCHECK_NOMULTILINECOMMENT
			for ordinal as integer = 0 to REPLACEMENT_MAX_TOKENS
				dim as FBTOKEN token
				lexNextToken(@token, flags)
				'' A comment fragment must not make a probe read through the saved
				'' parent's file looking for a closing delimiter. Ordinary trailing
				'' comments terminate this one-line replacement without tokenizing it.
				if( (token.id = CHAR_SLASH) andalso (lexCurrentChar() = CHAR_APOST) ) then exit for
				if( (token.id = FB_TK_EOL) or (token.id = FB_TK_COMMENT) or (token.id = FB_TK_REM) ) then
					if( seen_parameters = expected_parameters ) then status = "complete"
					exit for
				end if
				if( (ordinal = REPLACEMENT_MAX_TOKENS) or (token.id = FB_TK_EOF) ) then exit for
				dim as integer formal, dtype
				if( token.class = FB_TKCLASS_IDENTIFIER ) then
					for parameter as integer = 0 to sym.def.params - 1
						if( ucase(token.text) = prefix + ltrim(str(parameter)) + "__" ) then
							formal = parameter + 1: seen_parameters += 1: exit for
						end if
					next
				end if
				if( token.class = FB_TKCLASS_NUMLITERAL ) then dtype = token.dtype
				records += TABCHAR + hReplacementKind(token) + TABCHAR + fbSemanticModelNumber(formal) + _
					TABCHAR + fbSemanticModelTypeNumber(culng(dtype))
				count += 1
			next
			lexProbeEnd(probe)
		end if
	end if
	if( status <> "complete" ) then count = 0: records = ""
	dim as string payload = "1" + TABCHAR + status + TABCHAR + fbSemanticModelNumber(count) + _
		TABCHAR + fbSemanticModelNumber(sym.def.params) + records
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + fbSemanticModelNumber(symbolid) + _
		TABCHAR + "macro-replacement-tokens:" + fbSemanticModelNumber(definition) + TABCHAR + fbSemanticModelEscape(payload))

end sub

sub fbSemanticModelMacroReplacementCounts( )
	if( fbSemanticModelFullEnabled() = FALSE ) then exit sub
	fbSemanticModelAppendDetail("K" + TABCHAR + "symbol" + TABCHAR + _
		fbSemanticModelNumber(fbSemanticModelSymbolId(@symbGetGlobalNamespc())) + TABCHAR + _
		"macro-replacement-count:" + fbSemanticModelNumber(fbSemanticModelModuleIdentity()) + TABCHAR + _
		fbSemanticModelNumber(semantic_macro_count))
end sub

#endif
'' end of tooling/semantic-macro-replacement-impl.bi
