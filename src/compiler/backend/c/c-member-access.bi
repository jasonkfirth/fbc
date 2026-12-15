'' Project: FreeBASIC compiler - typed C member access
'' File: backend/c/c-member-access.bi
'' Private implementation include for ir-hlc.bas.
'' Purpose: Recover declared C member paths from typed constant IR offsets.
'' Responsibilities: Match field representation, nested records and fixed array
''     elements without consuming the base expression on an unsuccessful search.
''     Preserve virtual-origin provenance when the declared field is descriptor DATA.
'' This file intentionally does NOT contain: raw-memory casts or symbol mutation.

private function hCMemberTypeMatches _
	( byval dtype as integer, byval subtype as FBSYMBOL ptr, _
	  byval wanted as integer, byval wantedsubtype as FBSYMBOL ptr, _
	  byval address_only as integer = FALSE, _
	  byval read_value as integer = FALSE, _
	  byval exact_type as integer = FALSE ) as integer

	if( exact_type ) then
		return (typeGetDtAndPtrOnly(dtype) = typeGetDtAndPtrOnly(wanted)) andalso _
		       (subtype = wantedsubtype) andalso _
		       (typeGetConstMask(typeUnsetIsConst(dtype)) = typeGetConstMask(typeUnsetIsConst(wanted)))
	end if

	if( (typeGetDtAndPtrOnly(dtype) = typeGetDtAndPtrOnly(wanted)) andalso _
	    (subtype = wantedsubtype) ) then return TRUE
	if( typeIsPtr(dtype) orelse typeIsPtr(wanted) ) then
		'' Optimization can carry pointer-field bytes in a native integer word.
		'' Only the byte-copy path may recover that field's address: this does
		'' not load a pointer through integer storage or convert its value.
		if( address_only andalso typeIsPtr(dtype) andalso typeIsPtr(wanted) = FALSE ) then
			if( typeGetClass(wanted) = FB_DATACLASS_INTEGER andalso _
			    typeGetSize(wanted) = env.pointersize ) then return TRUE
		end if
		'' A byte copy transfers the stored pointer word without a typed load
		'' or conversion. Its address can therefore retain the declared field
		'' even when the copy temporary uses another object-pointer type.
		if( address_only andalso typeIsPtr(dtype) andalso typeIsPtr(wanted) ) then return TRUE
		'' FBSTRING uses C char*, while BASIC byte text may use uint8*.
		if( typeGetPtrCnt(dtype) <> 1 or typeGetPtrCnt(wanted) <> 1 ) then return FALSE
		var actualbase = typeGetDtOnly(dtype)
		var wantedbase = typeGetDtOnly(wanted)
		if( read_value andalso wantedbase = FB_DATATYPE_VOID ) then
			'' C gives void* and character pointers the same representation.
			'' Load the declared slot before converting its value; this does not
			'' make pointer-to-pointer storage interchangeable (C11 6.2.5p28).
			if( subtype <> NULL orelse wantedsubtype <> NULL ) then return FALSE
			if( typeHasMangleDt(dtype) orelse typeHasMangleDt(wanted) ) then return FALSE
			if( typeIsConstAt(dtype, 1) andalso (typeIsConstAt(wanted, 1) = FALSE) ) then return FALSE
			select case actualbase
			case FB_DATATYPE_BYTE, FB_DATATYPE_UBYTE, FB_DATATYPE_CHAR
				return TRUE
			end select
		end if
		return ((actualbase = FB_DATATYPE_CHAR) orelse (actualbase = FB_DATATYPE_UBYTE)) andalso _
		       ((wantedbase = FB_DATATYPE_CHAR) orelse (wantedbase = FB_DATATYPE_UBYTE))
	end if
	'' Integer aliases can share representation. Floating/integer bit casts cannot.
	if( typeGetClass(dtype) <> FB_DATACLASS_INTEGER ) then return FALSE
	if( typeGetClass(wanted) <> FB_DATACLASS_INTEGER ) then return FALSE
	return typeGetSizeType(dtype) = typeGetSizeType(wanted)
end function

private function hFindCMemberPath _
	( byval dtype as integer, byval subtype as FBSYMBOL ptr, _
	  byval offset as longint, byval wanted as integer, _
	  byval wantedsubtype as FBSYMBOL ptr, byref path as string, _
	  byref actualdtype as integer, byref actualsubtype as FBSYMBOL ptr, _
	  byval depth as integer = 0, byval address_only as integer = FALSE, _
	  byval read_value as integer = FALSE, byval virtual_origin as integer ptr = NULL, _
	  byval exact_type as integer = FALSE ) as integer

	'' The type model rejects recursive by-value records. Keep an independent
	'' limit here so malformed internal metadata cannot recurse indefinitely.
	if( offset < 0 orelse depth >= C_ADDRESS_DEPTH ) then return FALSE
	if( offset = 0 andalso hCMemberTypeMatches(dtype, subtype, wanted, wantedsubtype, address_only, read_value, exact_type) ) then
		actualdtype = dtype
		actualsubtype = subtype
		return TRUE
	end if
	if( typeIsPtr(dtype) ) then return FALSE

	select case typeGetDtOnly(dtype)
	case FB_DATATYPE_STRING, FB_DATATYPE_USTRING
		'' The emitted FBSTRING contract is data, length, allocation size,
		'' each occupying one native pointer-sized slot on supported targets.
		if( offset >= env.pointersize * 3 ) then return FALSE
		if( offset mod env.pointersize <> 0 ) then return FALSE
		var slot = offset \ env.pointersize
		dim as integer memberdtype = FB_DATATYPE_INTEGER
		if( slot = 0 ) then memberdtype = typeAddrOf(FB_DATATYPE_CHAR)
		if( hCMemberTypeMatches(memberdtype, NULL, wanted, wantedsubtype, address_only, read_value, exact_type) = FALSE ) then return FALSE
		select case slot
		case 0: path += ".data"
		case 1: path += ".len"
		case 2: path += ".size"
		end select
		actualdtype = memberdtype
		actualsubtype = NULL
		return TRUE

	case FB_DATATYPE_STRUCT
		if( subtype = NULL ) then return FALSE
		'' Bitfield records are emitted as byte bodies, not named C fields.
		'' Keep packed records on the qualified byte-copy access path.
		if( symbGetUdtHasBitfield(subtype) ) then return FALSE
		if( symbGetUDTAlign(subtype) <> 0 andalso address_only = FALSE ) then return FALSE
		if( offset >= symbGetSizeOf(subtype) ) then return FALSE
		'' Overlapping members can have the same representation but different
		'' pointer qualifiers. Prefer the actual requested type before admitting
		'' the existing byte-copy views, which may use another member's address.
		if( exact_type = FALSE andalso symbGetUDTIsUnion(subtype) ) then
			if( hFindCMemberPath(dtype, subtype, offset, wanted, wantedsubtype, path, _
			    actualdtype, actualsubtype, depth, address_only, read_value, virtual_origin, TRUE) ) then return TRUE
		end if
		var fld = symbUdtGetFirstField(subtype)
		while( fld <> NULL )
			if( symbIsDynamic(fld) = FALSE ) then
				var localoffset = offset - symbGetOfs(fld)
				var extent = symbGetRealSize(fld)
				if( localoffset >= 0 andalso localoffset < extent ) then
					'' Match the type actually used in the emitted C record. Field
					'' declarations drop mangling modifiers and top-level const;
					'' using the full BASIC type here can instead spell a va_list
					'' array pointer where the C field holds a record pointer.
					var fielddtype = symbGetType(fld) or typeGetConstMask(symbGetFullType(fld))
					fielddtype = typeUnsetIsConst(fielddtype)
					var fieldsubtype = symbGetSubtype(fld)
					var elementsize = symbGetSizeOf(fld)
					var element = 0LL
					var tail = "." + hGetCFieldId(fld)
					if( symbGetArrayDimensions(fld) > 0 ) then
						if( elementsize <= 0 ) then return FALSE
						element = localoffset \ elementsize
						localoffset mod= elementsize
						var remaining = symbGetArrayElements(fld)
						for dimension as integer = 0 to symbGetArrayDimensions(fld) - 1
							var count = symbArrayUbound(fld, dimension) - symbArrayLbound(fld, dimension) + 1
							if( count <= 0 ) then return FALSE
							remaining \= count
							if( remaining <= 0 ) then return FALSE
							tail += "[" + str(element \ remaining) + "]"
							element mod= remaining
						next
					end if
					'' Raw fixed strings have an extra C array dimension. Keep
					'' their byte access path, while admitting ordinary text
					'' pointers by retaining the pointer level in this test.
					select case typeGetDtAndPtrOnly(fielddtype)
					case FB_DATATYPE_FIXSTR, FB_DATATYPE_CHAR, FB_DATATYPE_WCHAR
					case else
						dim as integer child_virtual_origin = FALSE
						if( hFindCMemberPath(fielddtype, fieldsubtype, localoffset, wanted, _
						    wantedsubtype, tail, actualdtype, actualsubtype, depth + 1, address_only, _
					    (read_value andalso (symbIsRef(fld) = FALSE)), @child_virtual_origin, exact_type) ) then
							path += tail
							if( virtual_origin <> NULL ) then
								*virtual_origin = child_virtual_origin or (symbIsDescriptor(subtype) andalso _
								    symbGetOfs(fld) = symb.fbarray_data andalso localoffset = 0 andalso typeIsPtr(fielddtype))
							end if
							return TRUE
						end if
					end select
				end if
			end if
			fld = symbUdtGetNextField(fld)
		wend
	end select
	return FALSE
end function

private function exprTryCMember _
	( byval base_expr as EXPRNODE ptr, byval offset as longint, _
	  byval wanted as integer, byval wantedsubtype as FBSYMBOL ptr, _
	  byval address_only as integer = FALSE, _
	  byval read_value as integer = FALSE, _
	  byval write_value as integer = FALSE ) as EXPRNODE ptr

	'' Low-level IR may have converted a declared record pointer to bytes.
	'' Recover its declared origin through pointer casts, but never through
	'' integer address arithmetic or an incompatible field representation.
	var origin = base_expr
	do
		if( origin = NULL ) then return NULL
		'' Value formation uses native address bits. A byte copy can still
		'' name a proved constant member slot without reading that slot
		'' through another pointer type. Recover only this generated shape.
		if( address_only andalso origin->class = EXPRCLASS_CAST andalso typeIsPtr(origin->dtype) ) then
			var native_address = origin->l
			if( native_address = NULL ) then return NULL
			if( native_address->class = EXPRCLASS_BOP andalso typeIsPtr(native_address->dtype) = FALSE andalso _
			    typeGetClass(native_address->dtype) = FB_DATACLASS_INTEGER andalso typeIsSigned(native_address->dtype) = FALSE andalso _
			    typeGetSize(native_address->dtype) = env.pointersize ) then
				var displacement = native_address->r
				if( displacement = NULL ) then return NULL
				if( displacement->class = EXPRCLASS_CAST andalso displacement->dtype = FB_DATATYPE_UINT ) then
					if( displacement->l = NULL ) then return NULL
					if( displacement->l->class = EXPRCLASS_IMM andalso _
					    typeGetClass(displacement->l->dtype) = FB_DATACLASS_INTEGER andalso _
					    typeIsPtr(displacement->l->dtype) = FALSE ) then displacement = displacement->l
				end if
				if( (native_address->op = AST_OP_ADD or native_address->op = AST_OP_SUB) andalso _
				    (native_address->l <> NULL) andalso _
				    native_address->l->class = EXPRCLASS_CAST andalso native_address->l->dtype = FB_DATATYPE_UINT andalso _
				    (native_address->l->l <> NULL) andalso _
				    hCByteOffsetPointer(native_address->l->l->dtype) andalso displacement->class = EXPRCLASS_IMM andalso _
				    typeGetClass(displacement->dtype) = FB_DATACLASS_INTEGER andalso typeIsPtr(displacement->dtype) = FALSE andalso _
				    displacement->val.i >= 0 ) then
					var delta = displacement->val.i
					if( env.pointersize = 4 andalso delta > C_INT32_MAX ) then return NULL
					if( native_address->op = AST_OP_SUB ) then delta = -delta
					if( delta > 0 ) then
						if( offset > C_INT64_MAX - delta ) then return NULL
					elseif( delta < 0 ) then
						if( offset < C_INT64_MIN - delta ) then return NULL
					end if
					offset += delta
					origin = native_address->l->l
					continue do
				end if
			end if
		end if
		select case origin->class
		case EXPRCLASS_CAST
			'' Pointer casts also encode the final access type, for example
			'' int64* around a record's byte address. Recover the declared
			'' origin and require the complete field representation to match.
			if( typeIsPtr(origin->dtype) = FALSE ) then exit do
			if( typeIsPtr(origin->l->dtype) = FALSE ) then
				'' Only the byte-pointer BOP shape can preserve a declared origin;
				'' an arbitrary integer-to-pointer cast cannot identify a field.
				if( origin->l->class <> EXPRCLASS_BOP ) then exit do
				if( typeIsPtr(origin->l->l->dtype) = FALSE ) then exit do
			end if
		case EXPRCLASS_BOP
			if( (origin->op <> AST_OP_ADD) and (origin->op <> AST_OP_SUB) ) then exit do
			if( origin->r->class <> EXPRCLASS_IMM ) then exit do
			if( typeGetClass(origin->r->dtype) <> FB_DATACLASS_INTEGER ) then exit do
			if( typeGetPtrCnt(origin->l->dtype) <> 1 ) then exit do
			select case typeGetDtOnly(origin->l->dtype)
			case FB_DATATYPE_BYTE, FB_DATATYPE_UBYTE, FB_DATATYPE_CHAR
			case else: exit do
			end select
			'' This addition was performed on bytes, so its constant is a
			'' displacement, not a count of record elements.
			var delta = origin->r->val.i
			if( origin->op = AST_OP_SUB ) then
				if( delta = C_INT64_MIN ) then return NULL
				delta = -delta
			end if
			if( delta > 0 ) then
				if( offset > C_INT64_MAX - delta ) then return NULL
			elseif( delta < 0 ) then
				if( offset < C_INT64_MIN - delta ) then return NULL
			end if
			offset += delta
		case else: exit do
		end select
		origin = origin->l
	loop
	var dtype = origin->dtype
	var subtype = origin->subtype
	var is_pointer = typeIsPtr(dtype)
	if( is_pointer ) then
		if( typeGetPtrCnt(dtype) <> 1 ) then return NULL
		dtype = typeDeref(dtype)
	end if
	select case typeGetDtOnly(dtype)
	case FB_DATATYPE_STRUCT, FB_DATATYPE_STRING, FB_DATATYPE_USTRING
	case else: return NULL
	end select
	'' A typed pointer is a view, not proof of the pointee's declared storage.
	'' Keep the new value conversion on actual object symbols; reference and
	'' imported symbols may also name indirect storage.
	var read_declared_value = read_value andalso (is_pointer = FALSE)
	if( origin->class <> EXPRCLASS_SYM ) then read_declared_value = FALSE
	if( read_declared_value ) then
		if( symbIsVar(origin->sym) = FALSE ) then
			read_declared_value = FALSE
		elseif( symbIsRef(origin->sym) or symbIsParamVarBydescOrByref(origin->sym) or symbIsImport(origin->sym) ) then
			read_declared_value = FALSE
		end if
	end if
	dim as string path
	dim as integer actualdtype
	dim as integer virtual_origin = FALSE
	dim as FBSYMBOL ptr actualsubtype
	if( hFindCMemberPath(dtype, subtype, offset, wanted, wantedsubtype, _
	    path, actualdtype, actualsubtype, 0, address_only, read_declared_value, @virtual_origin) = FALSE ) then return NULL
	if( len(path) = 0 andalso is_pointer = FALSE ) then return NULL
	if( is_pointer ) then
		if( len(hCAlignmentViewName(dtype, subtype)) = 0 ) then return NULL
	end if
	if( is_pointer andalso len(path) > 0 ) then path = "->" + mid(path, 2)
	var result = exprNew(EXPRCLASS_MEMBER, actualdtype, actualsubtype)
	'' Only reading DATA produces a virtual pointer value; its slot address
	'' and ordinary pointer fields retain their existing C address contract.
	result->virtual_origin = virtual_origin and (not address_only) and (not write_value)
	'' A const record view also qualifies its field lvalue. Preserve the type
	'' actually printed in C so a later mutable ABI argument cannot mistake
	'' this address for an already compatible, unqualified pointer.
	if( is_pointer andalso (write_value = FALSE) andalso typeIsConstAt(dtype, 0) ) then
		result->dtype = typeSetIsConst(result->dtype)
	end if
	result->text = ZstrDup(strptr(path))
	if( is_pointer ) then
		if( write_value ) then
			result->member_view = C_MEMBER_VIEW_WRITE
		elseif( read_value andalso subtype <> NULL andalso symbIsDescriptor(subtype) andalso _
		        typeIsPtr(actualdtype) = FALSE andalso typeGetDtOnly(actualdtype) = FB_DATATYPE_INTEGER andalso offset >= 0 ) then
			'' A generic descriptor can view a shorter fixed-rank descriptor.
			'' Read only the requested scalar bytes, not a larger C record.
			result->member_view = C_MEMBER_VIEW_DESCRIPTOR_READ
		else
			result->member_view = C_MEMBER_VIEW_VALUE
		end if
	end if
	'' Drop erased-type wrappers only after a complete path was proved.
	do while( base_expr <> origin )
		var next_expr = base_expr->l
		if( base_expr->r <> NULL ) then exprFreeTree(base_expr->r)
		exprFreeNode(base_expr)
		base_expr = next_expr
	loop
	result->l = origin
	'' Retain the byte displacement for the existing alignment analysis;
	'' this metadata child is not evaluated in the emitted C expression.
	result->r = exprNewIMMi(offset)
	return result
end function

'' end of backend/c/c-member-access.bi
