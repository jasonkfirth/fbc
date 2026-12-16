'' Project: FreeBASIC compiler - normalized semantic types
'' File: tooling/semantic-types.bas
'' Purpose: Expose compiler-selected types without requiring private bit masks.
'' Responsibilities: Preserve nominal identity, qualifiers, indirection, and width.
'' This file intentionally does NOT contain: structural type equivalence or layout guesses.

#include once "tooling/semantic-private.bi"

function fbSemanticModelKnownStorageBytes( byval expr as ASTNODE ptr ) as longint
	if( expr = NULL ) then return 0
	if( typeGetDtAndPtrOnly(expr->dtype) <> FB_DATATYPE_FIXSTR ) then return 0
	select case expr->class
	case AST_NODECLASS_VAR, AST_NODECLASS_IDX, AST_NODECLASS_FIELD
		if( expr->sym = NULL ) then return 0
		if( (expr->sym->class <> FB_SYMBCLASS_VAR) and (expr->sym->class <> FB_SYMBCLASS_FIELD) ) then return 0
		if( typeGetDtAndPtrOnly(expr->sym->typ) <> FB_DATATYPE_FIXSTR ) then return 0
		'' Fixed-string width belongs to the selected variable or field. It is
		'' not recoverable from the primitive datatype entry or its spelling.
		return expr->sym->lgt
	case else
		return 0
	end select
end function

function fbSemanticModelTypeFact _
	( byref domain as const string, byval identity as longint, byval dtype as integer, _
	  byval subtype as FBSYMBOL ptr, byval storage_bytes as longint, byref role as const string ) as string
	if( fbSemanticModelFullEnabled( ) = FALSE ) then return ""
	if( (identity = 0) orelse (dtype = FB_DATATYPE_INVALID) ) then return ""
	dim as integer base_dtype = typeGetDtOnly(dtype)
	dim as integer pointers = typeGetPtrCnt(dtype)
	if( (base_dtype < 0) orelse (base_dtype >= FB_DATATYPES) ) then
		fbSemanticModelFailAt("semantic-types.bas:17")
		return ""
	end if
	dim as string type_name = *symbGetDatatypeInfo(base_dtype).name
	dim as string qualifiers
	if( base_dtype = FB_DATATYPE_FIXSTR ) then type_name = "fixed-string"
	'' Position zero describes the current value; each additional position
	'' follows one dereference. Distinct nominal IDs remain distinct types.
	for position as integer = 0 to pointers
		qualifiers += iif(typeIsConstAt(dtype, position), "1", "0")
	next
	dim as string modifier
	if( typeHasMangleDt(dtype) ) then
		dim as integer mangle = typeGetMangleDt(dtype)
		if( (mangle >= 0) andalso (mangle < FB_DATATYPES) ) then modifier = *symbGetDatatypeInfo(mangle).name
	end if
	dim as string size
	if( pointers > 0 ) then
		size = fbSemanticModelNumber(env.pointersize)
	elseif( base_dtype = FB_DATATYPE_STRUCT ) then
		if( subtype <> NULL ) then
			if( symbIsStruct(subtype) andalso (subtype->udt.retdtype <> FB_DATATYPE_INVALID) ) then size = fbSemanticModelNumber(symbCalcLen(dtype, subtype))
		end if
	elseif( base_dtype = FB_DATATYPE_FIXSTR ) then
		if( storage_bytes > 0 ) then size = fbSemanticModelNumber(storage_bytes)
	elseif( symbGetDatatypeInfo(base_dtype).size > 0 ) then
		size = fbSemanticModelNumber(symbGetDatatypeInfo(base_dtype).size)
	end if
	return "NT" + TABCHAR + domain + TABCHAR + fbSemanticModelNumber(identity) + TABCHAR + role + _
		TABCHAR + type_name + TABCHAR + fbSemanticModelNumber(fbSemanticModelSymbolId(subtype)) + _
		TABCHAR + fbSemanticModelNumber(pointers) + TABCHAR + fbSemanticModelNumber(abs(typeIsRef(dtype) <> FALSE)) + _
		TABCHAR + qualifiers + TABCHAR + size + TABCHAR + modifier
end function

sub fbSemanticModelExportType _
	( byref domain as const string, byval identity as longint, byval dtype as integer, _
	  byval subtype as FBSYMBOL ptr, byval storage_bytes as longint, byref role as const string )
	dim as string fact = fbSemanticModelTypeFact(domain, identity, dtype, subtype, storage_bytes, role)
	if( len(fact) > 0 ) then fbSemanticModelAppendDetail(fact)
end sub

'' end of tooling/semantic-types.bas
