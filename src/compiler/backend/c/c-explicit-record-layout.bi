/'
Project: FreeBASIC C backend record layout
File: backend/c/c-explicit-record-layout.bi
Private implementation include for ir-hlc.bas.
Purpose: Emit regular and explicitly padded C records in the same field order.
Responsibilities: Walk promoted anonymous members and preserve sizes and offsets.
This file intentionally does NOT change BASIC layout, initialization or ownership.
'/

'' Promoted fields retain their parent links after the symbol tables
'' have moved. A field outside the current anonymous member ends its body.
'' The caller at the outermost level must consume every field.
private function hCImmediateRecordMember _
	( _
		byref owner as FBSYMBOL, _
		byref fld as FBSYMBOL, _
		byref mixedpacking as integer = FALSE _
	) as FBSYMBOL ptr
	dim as FBSYMBOL ptr member = @fld, slow = @fld
	dim as integer advance = FALSE
	while( member->parent <> @owner )
		member = member->parent
		if( member = NULL ) then return NULL
		if( symbIsStruct( member ) = FALSE ) then return NULL
		if( symbGetUDTAlign( member ) <> symbGetUDTAlign( @owner ) ) then mixedpacking = TRUE
		'' Check for a cycle without imposing a limit on valid nesting.
		if( advance ) then slow = slow->parent
		if( member = slow ) then return NULL
		advance = not advance
	wend
	return member
end function

private function hCExplicitRecordLayout( byref udt as FBSYMBOL ) as integer
	if( symbGetUdtHasBitfield( @udt ) ) then return FALSE
	var packing = symbGetUDTAlign( @udt )
	var managed = FALSE
	var fld = symbUdtGetFirstField( @udt )
	while( fld <> NULL )
		if( hFieldNeedsRuntimeAlignment( *fld ) ) then managed = TRUE
		if( fld->parent <> @udt ) then
			'' The outer FIELD=N cannot describe a child with different packing.
			var mixedpacking = FALSE
			if( hCImmediateRecordMember( udt, *fld, mixedpacking ) = NULL ) then
				errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
				return FALSE
			end if
			if( mixedpacking ) then return TRUE
		end if
		fld = symbUdtGetNextField( fld )
	wend
	return managed andalso (packing > 0) andalso _
	       (packing < typeCalcNaturalAlign( FB_DATATYPE_STRUCT, @udt ))
end function

private sub hEmitExplicitRecordEnd( byval alignment as integer, byval naturalcalignment as integer )
	var attributes = "aligned(" + str( alignment ) + ")"
	'' A packed anonymous child can have lower C alignment than its BASIC
	'' natural alignment. Only decrease alignment when an emitted member
	'' actually requires it; aligned(N) alone also rounds the final size.
	if( env.clopt.target = FB_COMPTARGET_RISCOS orelse naturalcalignment > alignment ) then
		attributes = "packed, " + attributes
	end if
	hWriteLine( "} __attribute__((" + attributes + "));", TRUE )
end sub

private function hCEmittedFieldAlignment( byref fld as FBSYMBOL ) as integer
	var dtype = symbGetType( @fld )
	var subtype = symbGetSubtype( @fld )
	if( (typeGetDtAndPtrOnly( dtype ) = FB_DATATYPE_STRUCT) andalso (subtype = NULL) ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return 1
	end if
	var alignment = typeCalcNaturalAlign( dtype, subtype )
	if( typeGetDtAndPtrOnly( dtype ) = FB_DATATYPE_STRUCT ) then
		alignment = hCRecordAlignment( subtype )
		if( symbGetUdtHasBitfield( subtype ) andalso _
		    env.clopt.target <> FB_COMPTARGET_RISCOS andalso _
		    env.clopt.target <> FB_COMPTARGET_XBOX ) then
			'' Bitfield records use a byte-array C body.
			alignment = 1
		end if
	end if
	if( fld.var_.align > 0 ) then alignment = fld.var_.align
	return alignment
end function

private function hCEmittedRecordAlignment _
	( byref owner as FBSYMBOL, byval fld as FBSYMBOL ptr ) as integer
	'' Anonymous tables have been flattened. Their emitted types receive
	'' their own native alignment; ordinary fields retain their C type's
	'' alignment. Determine whether this container actually needs packing
	'' before deciding which of its gaps C can supply implicitly.
	var alignment = 1
	var previouschild = cptr( FBSYMBOL ptr, NULL )
	while( fld <> NULL )
		var member = hCImmediateRecordMember( owner, *fld )
		if( member = NULL ) then exit while
		if( symbIsDynamic( fld ) = FALSE ) then
			var memberalignment = 1
			if( member = fld ) then
				memberalignment = hCEmittedFieldAlignment( *fld )
			elseif( member <> previouschild ) then
				memberalignment = hCRecordAlignment( member )
				previouschild = member
			end if
			if( memberalignment > alignment ) then alignment = memberalignment
		end if
		fld = symbUdtGetNextField( fld )
	wend
	return alignment
end function

'' Each top-level record owns one cursor into its flattened list.
'' A recursive call consumes just the leaves belonging to its child.
type CRECORDLAYOUT
	root           as FBSYMBOL ptr
	fld            as FBSYMBOL ptr
	explicitlayout as integer
	paddingid      as integer
end type

private function hEmitCRecordBody _
	( byref layout as CRECORDLAYOUT, byref owner as FBSYMBOL, byval baseoffset as longint ) as integer
	dim as longint fieldend = 0
	dim as integer naturalcalignment = 1, packedbody = FALSE
	if( layout.explicitlayout ) then
		naturalcalignment = hCEmittedRecordAlignment( owner, layout.fld )
		packedbody = (env.clopt.target = FB_COMPTARGET_RISCOS) orelse _
		             (naturalcalignment > hCRecordAlignment( @owner ))
	end if

	while( layout.fld <> NULL )
		var fld = layout.fld
		var member = hCImmediateRecordMember( owner, *fld )
		if( member = NULL ) then exit while
		'' The real descriptor has its own field. Omit the array placeholder.
		if( symbIsDynamic( fld ) ) then
			layout.fld = symbUdtGetNextField( fld )
			continue while
		end if

		dim as integer memberalignment = 1
		if( layout.explicitlayout ) then
			'' Leaf offsets are absolute. Anonymous children start with a
			'' leaf at local offset zero and own their trailing padding.
			dim as longint extent = any
			if( member = fld ) then
				memberalignment = hCEmittedFieldAlignment( *fld )
				extent = symbGetRealSize( fld )
			else
				memberalignment = hCRecordAlignment( member )
				extent = symbGetSizeOf( member )
			end if
			if( symbGetOfs( fld ) < baseoffset ) then exit while
			var offset = symbGetOfs( fld ) - baseoffset
			if( (extent < 0) orelse (offset > owner.lgt) orelse (extent > owner.lgt - offset) ) then exit while
			if( symbGetUDTIsUnion( @owner ) = FALSE ) then
				var gap = offset - fieldend
				var calignment = iif( packedbody, 1, memberalignment )
				'' Compare padding lengths so rounding a large absolute
				'' offset to the next power-of-two boundary cannot wrap.
				var implicitgap = (-fieldend) and (clngint( calignment ) - 1)
				if( gap < implicitgap ) then exit while
				if( gap > implicitgap ) then
					'' Named pads are needed only when C cannot supply the gap.
					'' Anonymous member names share their parent's namespace.
					var identifier = "fb_c_descriptor_pad_" + str( fieldend )
					if( @owner <> layout.root ) then
						layout.paddingid += 1
						identifier += "_anon_" + str( layout.paddingid )
					end if
					hWriteLine( "uint8 " + identifier + "[" + str( gap ) + "];", TRUE )
				end if
			end if
			var memberend = offset + extent
			if( memberend > fieldend ) then fieldend = memberend
		end if

		if( member = fld ) then
			hEmitCRecordField( fld, symbGetUDTAlign( @owner ), layout.explicitlayout )
			layout.fld = symbUdtGetNextField( fld )
		else
			if( symbGetUDTIsUnion( member ) ) then
				hWriteLine( "union {", TRUE )
			else
				hWriteLine( "struct {", TRUE )
			end if
			sectionIndent( )
			var childcalignment = hEmitCRecordBody( layout, *member, symbGetOfs( fld ) )
			sectionUnindent( )
			if( layout.explicitlayout ) then
				hEmitExplicitRecordEnd( memberalignment, childcalignment )
			else
				hWriteLine( "};", TRUE )
			end if
			'' A broken parent chain or extent must not retry the same child.
			if( layout.fld = fld ) then exit while
		end if
	wend
	return naturalcalignment
end function

'' end of backend/c/c-explicit-record-layout.bi
