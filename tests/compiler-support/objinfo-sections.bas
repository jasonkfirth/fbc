'' Project: FreeBASIC compiler object metadata tests
'' File: objinfo-sections.bas
'' Purpose: Run the production metadata reader on the objects built by the fixture.
'' Responsibilities: Supply the target and report every recognized library name.
'' The test does not invoke a linker or require a cross compiler.

#include "driver/objinfo.bas"

'' Use the real object reader with just the target queries it needs.
function fbGetCpuFamily( ) as integer
	if( right( command( 1 ), 2 ) = "32" ) then return FB_CPUFAMILY_X86
	return FB_CPUFAMILY_X86_64
end function

function fbGetOption( byval opt as integer ) as integer
	return FB_COMPTARGET_LINUX
end function

function fbIsHostBigEndian( ) as integer
	return FALSE
end function

function fbTargetSupportsCOFF( ) as integer
	return left( command( 1 ), 4 ) = "coff"
end function

function fbTargetSupportsELF( ) as integer
	return left( command( 1 ), 3 ) = "elf"
end function

function fbTargetSupportsMachO( ) as integer
	return left( command( 1 ), 4 ) = "mach"
end function

function xallocate( byval size as integer ) as any ptr
	dim as any ptr p = allocate( size )
	if( p = NULL ) then end 1
	return p
end function

'' None of the selected formats require a Hunk reader or a library path search.
function objinfoLoadHunk( byval buffer as const ubyte ptr, byval byte_count as integer, _
                         byref section_data as const ubyte ptr, byref section_size as integer ) as integer
	return 0
end function

function hFileExists( byval filename as zstring ptr ) as integer
	return 0
end function

function listGetHead( byval list as TLIST ptr ) as any ptr
	return 0
end function

function listGetNext( byval node as any ptr ) as any ptr
	return 0
end function

dim as string path = command( 2 )
dim as string value
if( right( path, 2 ) = ".a" ) then
	objinfoReadLibfile( path )
else
	objinfoReadObj( path )
end if

do
	select case objinfoReadNext( value )
	case OBJINFO_LIB
		print value
	case -1
		exit do
	case else
		end 1
	end select
loop
objinfoReadEnd( )

'' end of objinfo-sections.bas
