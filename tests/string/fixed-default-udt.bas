'' Project: FreeBASIC compiler regression tests
'' File: string/fixed-default-udt.bas
'' Purpose: Verify default initialization of fixed strings in composed UDTs.
'' Responsibilities: Check the reported layouts, fixed array fields and zeroed integers.
'' This file intentionally does NOT test explicit string initializers.
'' TEST_MODE : COMPILE_AND_RUN_OK

#lang "fb"

type UDT0
	s0 as string * 1
end type

type UDT1
	i1 as integer
	s1 as string * 1
end type

type UDT2
	u0 as UDT0
end type

type UDT3
	s3 as string * 1
	u0 as UDT0
end type

type UDT4
	i4 as integer
	u0 as UDT0
end type

type UDT5
	i5 as integer
	s5 as string * 1
	u0 as UDT0
end type

type UDT6
	u1 as UDT1
end type

type UDT7
	s7 as string * 1
	u1 as UDT1
end type

type UDT8
	i8 as integer
	u1 as UDT1
end type

type UDT9
	i9 as integer
	s9 as string * 1
	u1 as UDT1
end type

type TextRecord
	text as string * 3
	nested as UDT2
end type

type ArrayHolder
	beforeValue as integer
	entries(1 to 2) as TextRecord
	afterValue as integer
	declare constructor()
end type

constructor ArrayHolder()
end constructor

'' Collect every mismatch so the log identifies all affected fields.
dim shared failed as integer

sub checkValue( byref fieldName as const string, byval actual as integer, byval expected as integer )
	if( actual <> expected ) then
		print fieldName & ": expected"; expected; ", got"; actual
		failed = TRUE
	end if
end sub

#define CHECK_VALUE( expr, expected ) checkValue( #expr, expr, expected )
const SPACE_BYTE = asc( " " )

dim as UDT0 u0
dim as UDT1 u1
dim as UDT2 u2
dim as UDT3 u3
dim as UDT4 u4
dim as UDT5 u5
dim as UDT6 u6
dim as UDT7 u7
dim as UDT8 u8
dim as UDT9 u9

'' Inspect the raw bytes before any assignment can hide a missing fill.
CHECK_VALUE( u0.s0[0], SPACE_BYTE )
CHECK_VALUE( u1.i1, 0 )
CHECK_VALUE( u1.s1[0], SPACE_BYTE )
CHECK_VALUE( u2.u0.s0[0], SPACE_BYTE )
CHECK_VALUE( u3.s3[0], SPACE_BYTE )
CHECK_VALUE( u3.u0.s0[0], SPACE_BYTE )
CHECK_VALUE( u4.i4, 0 )
CHECK_VALUE( u4.u0.s0[0], SPACE_BYTE )
CHECK_VALUE( u5.i5, 0 )
CHECK_VALUE( u5.s5[0], SPACE_BYTE )
CHECK_VALUE( u5.u0.s0[0], SPACE_BYTE )
CHECK_VALUE( u6.u1.i1, 0 )
CHECK_VALUE( u6.u1.s1[0], SPACE_BYTE )
CHECK_VALUE( u7.s7[0], SPACE_BYTE )
CHECK_VALUE( u7.u1.i1, 0 )
CHECK_VALUE( u7.u1.s1[0], SPACE_BYTE )
CHECK_VALUE( u8.i8, 0 )
CHECK_VALUE( u8.u1.i1, 0 )
CHECK_VALUE( u8.u1.s1[0], SPACE_BYTE )
CHECK_VALUE( u9.i9, 0 )
CHECK_VALUE( u9.s9[0], SPACE_BYTE )
CHECK_VALUE( u9.u1.i1, 0 )
CHECK_VALUE( u9.u1.s1[0], SPACE_BYTE )

'' A constructor must fill every array element and leave adjacent integers zero.
dim holder as ArrayHolder
CHECK_VALUE( holder.beforeValue, 0 )
for entryIndex as integer = lbound( holder.entries ) to ubound( holder.entries )
	for byteIndex as integer = 0 to len( holder.entries(entryIndex).text ) - 1
		CHECK_VALUE( holder.entries(entryIndex).text[byteIndex], SPACE_BYTE )
	next
	CHECK_VALUE( holder.entries(entryIndex).nested.u0.s0[0], SPACE_BYTE )
next
CHECK_VALUE( holder.afterValue, 0 )

if( failed ) then end 1

'' end of string/fixed-default-udt.bas
