'' Project: FreeBASIC compiler - compiler invocation and external tool pipeline
'' -----------------------------------------
''
'' File: driver/objinfo.bas
''
'' Purpose:
''
''     Read and write FreeBASIC compile-time metadata in object files and
''     archives.
''
'' Responsibilities:
''
''     - own invocation state, input files, and output naming
''     - coordinate compilation, metadata, tool execution, and linking
''
'' This file intentionally does NOT contain:
''
''     - BASIC grammar or AST node implementation
''

''
'' FB compile time information section (.fbctinf) reader
''
'' Ownership: This module owns its object/archive data buffers.  hLoadFile()
'' allocates them and hResetBuffers() releases them after each input object.
''
'' Old format (supported for backwards compatibility with FB <= 0.24):
''
''    The first byte of the .fbctinf section is the version number &h10.
''
''    Multiple data sections can be following behind it:
''
''    Each section starts with 1 byte holding one of the FB_INFOSEC_* values,
''    describing the content of the section.
''        FB_INFOSEC_LIB = library names, from -l or #inclib
''        FB_INFOSEC_PTH = library search paths, from -p or #libpath
''        FB_INFOSEC_CMD = -lang mode and/or -mt setting
''
''    The strings for FB_INFOSEC_LIB and FB_INFOSEC_PTH are stored like this:
''        1 byte = string length without null terminator
''        followed by <raw string with null terminator>
''
''    In FB_INFOSEC_CMD, there can be
''        -lang:
''            1 byte = 5 = len( "-lang" )
''            "-lang" with null terminator
''            "qb"|"deprecated"|"fblite"|"fb" with null terminator
''            (strings encoded much like described above, but no length byte
''             in front of the dialect name)
''        -mt:
''            1 byte = 3 = len( "-mt" )
''            "-mt" with null terminator
''            (string encoded like described above)
''
''    Each of these 3 sections is terminated with a 0 byte.
''
''    Finally, there's 1 byte holding FB_INFOSEC_EOL (= 0).
''
''
'' New format:
''
'' The .fbctinf section's content is a string similar to the fbc command line,
'' except the strings (options/arguments) are each null-terminated on their own,
'' instead of being separated with spaces and only having a null at the end.
'' This prevents us from having to worry about escaping any special chars.
''
'' For example:
''    -l\0mylib\0-p\0mylibpath\0-mt\0-lang\0qb\0
''
'' The following "entries" can be encoded:
''   -l     followed by a library name
''   -p     followed by a library search path
''   -mt    this can be included or left out (boolean)
''   -gfx   ditto (corresponds to -fbgfx cmdline arg)
''   -lang  followed by the -lang mode (fb/fblite/qb/...) used for this object
''
'' Technically it's ok for all entries to appear multiple times,
'' although it only makes sense for -l and -p.
''
''
'' The FB backends can add that section containing the data to the output
'' files they generate. There is no unified writer interface at the moment,
'' since it's different for each backend, that's why it's best to keep the
'' format simple.
''
''
'' The fbc frontend uses the reading interface to extract the objinfo data
'' from the .fbctinf sections of object files it's going to link together.
''
'' objinfoReadObj():
''    reads in an .o file,
''    then calls hLoadFbctinfFromObj().
''
'' objinfoReadLibfile():
''    reads in a lib*.a archive file,
''    looks for the fbctinf object file added to static libraries by fbc -lib,
''    and if found, calls hLoadFbctinfFromObj().
''    Note that Darwin has two different types of static libraries, both with
''    extension .a: normal 'ar' archives, and 'lipo' fat/universal binaries.
''    fbc creates ar archives, and it seems to generally be the default.
''    We support reading 'ar' archives and the concatenated Hunk units written
''    by the classic Amiga SDK's archiver.
''
'' objinfoReadLib():
''    searches a libfile for the given libname in the given libpaths,
''    then calls objinfoReadLibfile().
''
'' hLoadFbctinfFromObj():
''    reads the currently loaded object file,
''    using either the COFF (Win32, DOS), ELF32/64 (Linux, *BSD),
''    Mach-O (Darwin), or Hunk (classic AmigaOS) format.
''    ELF32 (linux-arm) or ELF64 (linux-aarch64)
''    looks for the .fbctinf section,
''    and if found, parses its content, and tells the frontend about the
''    found libraries etc. by using the callbacks.
''

#include once "driver/objinfo.bi"
#include once "driver/objinfo-hunk.bi"
#include once "core/fb.bi"
#include once "support/hlp.bi"

'#define DEBUG_OBJINFO

#ifdef DEBUG_OBJINFO
	#define INFO( s ) print ("objinfo: " + (s))
#else
	#define INFO( s )
#endif

type DATABUFFER
	p       as ubyte ptr
	size    as integer
end type

type DATABUFFERVIEW
	p       as const ubyte ptr
	size    as integer
end type

'' Module state: ardata owns the archive allocation. objdata owns a standalone
'' object allocation or borrows a span from ardata. objinfoReadEnd() frees the owner.
dim shared as DATABUFFER ardata, objdata

'' Metadata is a read-only view into objdata until objinfoReadEnd().
dim shared as DATABUFFERVIEW fbctinf

enum
	FB_INFOSEC_EOL = 0
	FB_INFOSEC_LIB
	FB_INFOSEC_PTH
	FB_INFOSEC_CMD
end enum

type OBJINFOPARSERCTX
	i           as integer
	filename    as string
	is_old      as integer  '' old .fbctinf format?
	old_section as integer  '' FB_INFOSEC_* or -1
end type

'' Module state: object readers update this parser context for one input object.
dim shared as OBJINFOPARSERCTX parser

''''''''''''''''''''''''''''''''''''''''''''''''''''''''''''''''''''''''''''''''
'' archive/object reading code

'' Module state: canonical section name used by all object-format readers.
dim shared as zstring * 9 fbctinfname = ".fbctinf"

'' File offsets and lengths can be wider than a host pointer. Check the
'' offset first so neither the end position nor the remaining size wraps.
private function hFitsObject( byval offset as ulongint, byval count as ulongint ) as integer
	if( objdata.size <= 0 ) then return FALSE
	if( offset > culngint( objdata.size ) ) then return FALSE
	return count <= culngint( objdata.size ) - offset
end function

'' ELF main headers
const EI_NIDENT = 16
const EI_CLASS = 4
const EI_DATA = 5
const EI_OSABI = 7
const ELFCLASS32 = 1
const ELFCLASS64 = 2
const ELFDATA2LSB = 1
const ELFDATA2MSB = 2
const ELF_OSABI_FREEBSD = 9
const ELF_OSABI_SYSV = 0
type ELF32_H field = 1
	e_ident(0 to EI_NIDENT-1)  as ubyte
	e_type            as ushort
	e_machine         as ushort
	e_version         as ulong
	e_entry           as ulong
	e_phoff           as ulong
	e_shoff           as ulong
	e_flags           as ulong
	e_ehsize          as ushort
	e_phentsize       as ushort
	e_phnum           as ushort
	e_shentsize       as ushort
	e_shnum           as ushort
	e_shstrndx        as ushort
end type
type ELF64_H field = 1
	e_ident(0 to EI_NIDENT-1)  as ubyte
	e_type            as ushort
	e_machine         as ushort
	e_version         as ulong
	e_entry           as ulongint
	e_phoff           as ulongint
	e_shoff           as ulongint
	e_flags           as ulong
	e_ehsize          as ushort
	e_phentsize       as ushort
	e_phnum           as ushort
	e_shentsize       as ushort
	e_shnum           as ushort
	e_shstrndx        as ushort
end type

dim shared as ubyte elfmagic(0 to EI_NIDENT-1) = _
{ _
	&h7f, _     '' '.'
	&h45, _     '' 'E'
	&h4c, _     '' 'L'
	&h46, _     '' 'F'
	&h00, _     '' 1 (32bit) or 2 (64bit)
	&h01, _     '' 1 (little endian) or 2 (big endian)
	&h01, _     '' 1 - the one and only version of ELF
	&h00, _     '' target ABI
	&h00, _     '' ABI version
	&h00, _     '' unused 0
	&h00, _     '' object file type
	&h00  _     '' target machine
}

const ET_REL = 1
const ELF_OSABI_GNU = 3
const EM_386 = 3
const EM_M68K = 4
const EM_MIPS = 8
const EM_X86_64 = &h3e
const EM_ARM32 = &h28
const EM_AARCH64 = &hb7
const EM_PPC = &h14
const EM_PPC64 = &h15
const EM_S390 = &h16
const EM_RISCV = &hf3
const EM_LOONGARCH = &h102

'' ELF section headers
const SHT_STRTAB = 3
const SHT_NOBITS = 8
type ELF32_SH field = 1
	sh_name         as ulong
	sh_type         as ulong
	sh_flags        as ulong
	sh_addr         as ulong
	sh_offset       as ulong
	sh_size         as ulong
	sh_link         as ulong
	sh_info         as ulong
	sh_addralign    as ulong
	sh_entsize      as ulong
end type
type ELF64_SH field = 1
	sh_name         as ulong
	sh_type         as ulong
	sh_flags        as ulongint
	sh_addr         as ulongint
	sh_offset       as ulongint
	sh_size         as ulongint
	sh_link         as ulong
	sh_info         as ulong
	sh_addralign    as ulongint
	sh_entsize      as ulongint
end type

'' Template for ELF32/64 loading code, which can be shared at the source level
'' with almost no differences. Only the typenames need to be re-#defined, to
'' make this code use either the 32bit or 64bit ELF headers (which have
'' different field offsets and sizes), and there are a few constant values that
'' are different too.

#macro ELFLOADINGCODE(ELF_H, ELF_SH, ELF_CLASS)

'' ELF_H        - elf main header (ELF32_H or ELF64_H)
'' ELF_SH       - typename of the section header type (ELF32_SH or ELF64_SH)
'' ELF_CLASS  - 1 for 32 bit, 2 for 64-bit

'' The caller validates the complete section table before indexing it.
private function hCheck##ELF_SH( byref sh as const ELF_SH ) as integer
	return hFitsObject( sh.sh_offset, sh.sh_size )
end function

private sub hLoadFbctinfFrom##ELF_H( byval ELF_MACHINE as integer )
	fbctinf.p = NULL
	fbctinf.size = 0

	if( (objdata.p = NULL) orelse (objdata.size < sizeof( ELF_H )) ) then
		INFO( "elf: no room for main header" )
		exit sub
	end if

	dim byref h as const ELF_H = *cptr( const ELF_H ptr, objdata.p )
	'' set 32 or 64 bits
	elfmagic(EI_CLASS) = ELF_CLASS

	'' set little endian or big endian
	if( fbIsHostBigEndian( ) ) then
		elfmagic(EI_DATA) = ELFDATA2MSB '' big endian
	else
		elfmagic(EI_DATA) = ELFDATA2LSB '' little endian
	end if

	'' set the target system expected
	if( fbGetOption( FB_COMPOPT_TARGET ) = FB_COMPTARGET_FREEBSD ) then
		elfmagic(EI_OSABI) = ELF_OSABI_FREEBSD  '' FreeBSD
	else
		elfmagic(EI_OSABI) = ELF_OSABI_SYSV     '' System V
	end if

	'' check that magic given is the magic needed
	for i as integer = 0 to ubound( elfmagic )
		'' LLVM's Linux object writer marks e_ident[EI_OSABI] as GNU (3).
		'' Both GNU and System V objects are valid inputs for a Linux link.
		if( (i = EI_OSABI) andalso (fbGetOption( FB_COMPOPT_TARGET ) = FB_COMPTARGET_LINUX) andalso _
		    (h.e_ident(i) = ELF_OSABI_GNU) ) then
			continue for
		end if
		if( h.e_ident(i) <> elfmagic(i) ) then
			INFO( "elf: magic mismatch" )
			exit sub
		end if
	next

	'' matching header size?
	if( h.e_ehsize <> sizeof( ELF_H ) ) then
		INFO( "elf: header size mismatch" )
		exit sub
	end if

	'' relocatable .o?
	if( h.e_type <> ET_REL ) then
		INFO( "elf: not a relocatable .o" )
		exit sub
	end if

	'' x86/x86_64/arm/aarch64?
	if( h.e_machine <> ELF_MACHINE ) then
		INFO( "elf: machine mismatch" )
		exit sub
	end if

	'' section header tb entry size
	if( h.e_shentsize <> sizeof( ELF_SH ) ) then
		INFO( "elf: invalid e_shentsize" )
		exit sub
	end if

	'' index of .shstrtab's section header
	'' Index zero means the object has no section name table.
	if( (h.e_shstrndx = 0) orelse (h.e_shstrndx >= h.e_shnum) ) then
		INFO( "elf: invalid e_shstrndx" )
		exit sub
	end if

	'' e_shnum is a ushort. Widen it before multiplying on 32-bit hosts.
	if( hFitsObject( h.e_shoff, culngint( h.e_shnum ) * sizeof( ELF_SH ) ) = FALSE ) then
		INFO( "elf: invalid section header table" )
		exit sub
	end if

	dim as ELF_SH ptr sections = cptr( ELF_SH ptr, objdata.p + cint( h.e_shoff ) )
	dim byref nametb as ELF_SH = sections[h.e_shstrndx]
	if( (nametb.sh_type <> SHT_STRTAB) orelse (hCheck##ELF_SH( nametb ) = FALSE) ) then
		INFO( "elf: can't read string table" )
		exit sub
	end if

	'' sh_name is relative to .shstrtab. Require the complete name and its
	'' terminator inside that section before comparing any bytes.
	dim as integer namesize = cint( nametb.sh_size )
	if( namesize < sizeof( fbctinfname ) ) then exit sub
	dim as ubyte ptr names = objdata.p + cint( nametb.sh_offset )
	for i as integer = 1 to h.e_shnum - 1
		dim byref sh as ELF_SH = sections[i]
		'' SHT_NOBITS occupies no space in the object file.
		if( sh.sh_type = SHT_NOBITS ) then continue for
		if( sh.sh_name > cuint( namesize - sizeof( fbctinfname ) ) ) then continue for
		for j as integer = 0 to sizeof( fbctinfname ) - 1
			if( names[cint( sh.sh_name ) + j] <> fbctinfname[j] ) then continue for, for
		next
		if( hCheck##ELF_SH( sh ) ) then
			fbctinf.p = objdata.p + cint( sh.sh_offset )
			fbctinf.size = cint( sh.sh_size )
			exit for
		end if
	next
end sub

#endmacro

ELFLOADINGCODE( ELF32_H, ELF32_SH, ELFCLASS32 )
ELFLOADINGCODE( ELF64_H, ELF64_SH, ELFCLASS64 )

'' COFF main header
const IMAGE_FILE_MACHINE_I386 = &h014C
const IMAGE_FILE_MACHINE_AMD64 = &h8664
const IMAGE_FILE_MACHINE_ARM64 = &hAA64
const COFF_SECTION_NAME_LENGTH = 8

type COFF_H field = 1
	magic       as ushort  '' magic number (type of target machine)
	seccount    as ushort  '' number of sections/entries in section tb
			           '' (which follows behind the headers)
	timestamp   as ulong   '' creation time (time_t)
	symtboffset as ulong   '' file offset of symbol table
	symcount    as ulong   '' entries in the symtb
	optheadsize as ushort  '' size of optional headers; 0 in obj file
	flags       as ushort
end type

'' COFF section header
type COFF_SH field = 1
	name(0 to COFF_SECTION_NAME_LENGTH-1) as ubyte  '' section name
	paddr       as ulong  '' physical address
	vaddr       as ulong  '' virtual address
	size        as ulong  '' section size
	dataoffset  as ulong  '' offset to section data
	reloffset   as ulong  '' offset to relocation data
	lnoffset    as ulong  '' offset to line number data
	relcount    as ushort '' number of relocation entries
	lncount     as ushort '' number of line number entries
	flags       as ulong
end type

private sub hLoadFbctinfFromCOFF( byval magic as ushort )
	dim as COFF_H ptr h = cptr( COFF_H ptr, objdata.p )

	fbctinf.p = NULL
	fbctinf.size = 0

	if( (h = NULL) orelse (objdata.size < sizeof( COFF_H )) ) then
		INFO( "coff: no room for main header" )
		exit sub
	end if

	'' COFF magic
	if( h->magic <> magic ) then
		INFO( "coff: magic mismatch" )
		exit sub
	end if

	'' Should be 0 for relocatable obj file
	if( h->optheadsize <> 0 ) then
		INFO( "coff: optheadsize field <> 0" )
		exit sub
	end if

	'' Enough room for whole section header table?
	if( hFitsObject( sizeof( COFF_H ), culngint( h->seccount ) * sizeof( COFF_SH ) ) = FALSE ) then
		INFO( "coff: no room for section header table" )
		exit sub
	end if

	dim as COFF_SH ptr shbase = cptr( COFF_SH ptr, objdata.p + sizeof( COFF_H ) )

	for i as integer = 0 to (h->seccount - 1)
		dim byref sh as COFF_SH = shbase[i]

		#ifdef DEBUG_OBJINFO
			dim temp as zstring * (COFF_SECTION_NAME_LENGTH + 1)
			for j as integer = 0 to COFF_SECTION_NAME_LENGTH - 1
				temp[j] = sh.name(j)
			next
			INFO( "coff: seeing section '" + temp + "'" )
		#endif

		'' The section name can hold 8 chars. Unused chars should be
		'' padded with nulls. If it takes up all 8 chars, there's no
		'' null padding at the end. Since ".fbctinf" takes up all 8
		'' chars we can simply compare each char 1 by 1.
		for j as integer = 0 to COFF_SECTION_NAME_LENGTH - 1
			if( sh.name(j) <> fbctinfname[j] ) then
				continue for, for
			end if
		next

		if( hFitsObject( sh.dataoffset, sh.size ) = FALSE ) then
			INFO( "coff: invalid section header data offset" )
			exit sub
		end if

		fbctinf.p = objdata.p + cint( sh.dataoffset )
		fbctinf.size = cint( sh.size )
		exit for
	next
end sub


'' Mach-O implementation

'' All of these structures are defined in /usr/include/mach-o/loader.h

'' mach_header and mach_header_64 are identical aside from addition of
'' a reserved member at the end, and different magic constant.
type MACH_H
	magic       as ulong
	cputype     as ulong  ' cpu_type_t
	cpusubtype  as ulong  ' cpu_subtype_t
	filetype    as ulong
	ncmds       as ulong
	sizeofcmds  as ulong
	flags       as ulong
end type

'' Mach-O load command header
type LOAD_COMMAND_H
	cmd as ulong
	cmdsize as ulong
end type

'' cpu_type_t constants
const MACH_CPU_ARCH_ABI64 = &h01000000
const MACH_CPU_TYPE_X86 = 7
const MACH_CPU_TYPE_X86_64 = (MACH_CPU_TYPE_X86 or MACH_CPU_ARCH_ABI64)
const MACH_CPU_TYPE_ARM = 12
const MACH_CPU_TYPE_ARM64 = (MACH_CPU_TYPE_ARM or MACH_CPU_ARCH_ABI64)
const MACH_CPU_TYPE_POWERPC = 18
const MACH_CPU_TYPE_POWERPC64 = (MACH_CPU_TYPE_POWERPC or MACH_CPU_ARCH_ABI64)

const MH_MAGIC_32 = &hfeedface
const MH_MAGIC_64 = &hfeedfacf

const MH_OBJECT = 1  ' MH_OBJECT

const LC_SEGMENT = &h1
const LC_SEGMENT_64 = &h19

const MACH_NAME_LENGTH = 16

#macro DEFINE_SEGMENT_COMMAND(NAME, SIZE_TYPE)
type NAME
	cmd         as ulong
	cmdsize     as ulong
	segname(0 to MACH_NAME_LENGTH-1) as ubyte
	vmaddr      as SIZE_TYPE
	vmsize      as SIZE_TYPE
	fileoff     as SIZE_TYPE
	filesize    as SIZE_TYPE
	maxprot     as ulong  'vm_prot_t
	initprot    as ulong  'vm_prot_t
	nsects      as ulong
	flags       as ulong
end type
#endmacro

DEFINE_SEGMENT_COMMAND(SEGMENT_COMMAND_32, ulong)    'struct segment_command
DEFINE_SEGMENT_COMMAND(SEGMENT_COMMAND_64, ulongint) 'struct segment_command_64

#macro DEFINE_SECTION(NAME, SIZE_TYPE, RESERVED3)
'' Defined in /usr/include/mach-o/loader.h
type NAME
	sectname     as zstring * MACH_NAME_LENGTH
	segname      as zstring * MACH_NAME_LENGTH
	addr         as SIZE_TYPE
	size         as SIZE_TYPE
	offset       as ulong
	align        as ulong
	reloff       as ulong
	nreloc       as ulong
	flags        as ulong
	reserved1    as ulong
	reserved2    as ulong
	RESERVED3
end type
#endmacro

DEFINE_SECTION(SECTION_32, ulong, )                   'struct section
DEFINE_SECTION(SECTION_64, ulongint, reserved3 as ulong) 'struct section_64


#macro MACHO_SECTION_CODE(BITS)

'' Iterate over the sections of a segment load command. Returns non-zero on error.
private function hProcessMachOSegment##BITS( byref loadcmd as LOAD_COMMAND_H ) as integer
	if( loadcmd.cmdsize < sizeof( SEGMENT_COMMAND_##BITS ) ) then
		INFO( "mach-o: incomplete segment command" )
		return TRUE
	end if

	'' Section headers immediately follow the segment. They belong to this
	'' command and cannot extend into the next one, even within the same file.
	dim byref segment as SEGMENT_COMMAND_##BITS = *cptr( SEGMENT_COMMAND_##BITS ptr, @loadcmd )
	dim as integer remaining = cint( loadcmd.cmdsize ) - sizeof( SEGMENT_COMMAND_##BITS )
	if( segment.nsects > cuint( remaining \ sizeof( SECTION_##BITS ) ) ) then
		INFO( "mach-o: section headers exceed segment command" )
		return TRUE
	end if

	dim as SECTION_##BITS ptr sections = cptr( SECTION_##BITS ptr, @segment + 1 )
	for i as integer = 0 to cint( segment.nsects ) - 1
		dim byref sect as SECTION_##BITS = sections[i]
		if( sect.sectname = FB_INFOSEC_NAME ) then
			if( hFitsObject( sect.offset, sect.size ) = FALSE ) then
				INFO( "mach-o: fbctinf section data past end of file" )
				return TRUE
			end if

			fbctinf.p = objdata.p + cint( sect.offset )
			fbctinf.size = cint( sect.size )
			exit for
		end if
	next
	return FALSE
end function

#endmacro

MACHO_SECTION_CODE(32)
MACHO_SECTION_CODE(64)

private sub hLoadFbctinfFromMachO( )
	fbctinf.p = NULL
	fbctinf.size = 0

	if( (objdata.p = NULL) orelse (objdata.size < sizeof( MACH_H )) ) then
		INFO( "mach-o: no room for header" )
		exit sub
	end if

	dim byref header as MACH_H = *cptr( MACH_H ptr, objdata.p )

	'' Check magic
	if( (header.magic <> MH_MAGIC_32) andalso (header.magic <> MH_MAGIC_64) ) then
		INFO( "mach-o: magic constant mismatch" )
		exit sub
	end if

	'' Check cpu type matches
	select case( fbGetCpuFamily( ) )
	case FB_CPUFAMILY_X86
		if( header.cputype <> MACH_CPU_TYPE_X86 ) then
			INFO( "mach-o: CPU type is not x86" )
			exit sub
		end if
	case FB_CPUFAMILY_X86_64
		if( header.cputype <> MACH_CPU_TYPE_X86_64 ) then
			INFO( "mach-o: CPU type is not x86_64" )
			exit sub
		end if
	case FB_CPUFAMILY_ARM
		if( header.cputype <> MACH_CPU_TYPE_ARM ) then
			INFO( "mach-o: CPU type is not 32bit ARM" )
			exit sub
		end if
	case FB_CPUFAMILY_AARCH64
		if( header.cputype <> MACH_CPU_TYPE_ARM64 ) then
			INFO( "mach-o: CPU type is not ARM64" )
			exit sub
		end if
	end select

	'' Check file type
	if( header.filetype <> MH_OBJECT ) then
		INFO( "mach-o: Not an object file" )
		exit sub
	end if

	'' The 64-bit header ends with one reserved 32-bit word.
	dim as integer posn = sizeof( MACH_H )
	if( header.magic = MH_MAGIC_64 ) then posn += sizeof( ulong )
	if( hFitsObject( culngint( posn ), header.sizeofcmds ) = FALSE ) then exit sub
	dim as integer remaining = cint( header.sizeofcmds )
	if( header.ncmds > cuint( remaining \ sizeof( LOAD_COMMAND_H ) ) ) then exit sub

	for i as integer = 1 to cint( header.ncmds )
		if( remaining < sizeof( LOAD_COMMAND_H ) ) then exit sub
		dim byref loadcmd as LOAD_COMMAND_H = *cptr( LOAD_COMMAND_H ptr, objdata.p + posn )
		if( (loadcmd.cmdsize < sizeof( LOAD_COMMAND_H )) orelse _
		    (loadcmd.cmdsize > cuint( remaining )) ) then
			INFO( "mach-o: invalid load command size" )
			exit sub
		end if

		INFO( "mach-o: load command " & loadcmd.cmd )
		select case loadcmd.cmd
		case LC_SEGMENT
			if( hProcessMachOSegment32( loadcmd ) ) then exit sub
		case LC_SEGMENT_64
			if( hProcessMachOSegment64( loadcmd ) ) then exit sub
		end select

		posn += cint( loadcmd.cmdsize )
		remaining -= cint( loadcmd.cmdsize )
	next
end sub


'' .a archive entry header
const AR_NAME_FIELD_LENGTH = 16
const AR_TIME_FIELD_LENGTH = 12
const AR_ID_FIELD_LENGTH = 6
const AR_MODE_FIELD_LENGTH = 8
const AR_SIZE_FIELD_LENGTH = 10
const AR_MAGIC_BYTE_COUNT = 8

type AR_H field = 1
	'' (all values right-padded with ASCII spaces)
	name       as string * AR_NAME_FIELD_LENGTH
	modifytime as string * AR_TIME_FIELD_LENGTH '' decimal
	ownerid    as string * AR_ID_FIELD_LENGTH   '' decimal
	groupid    as string * AR_ID_FIELD_LENGTH   '' decimal
	mode       as string * AR_MODE_FIELD_LENGTH '' octal
	size       as string * AR_SIZE_FIELD_LENGTH '' decimal
	magic(0 to 1)       as ubyte '' &h60 &h0A
end type

dim shared as ubyte armagic(0 to AR_MAGIC_BYTE_COUNT-1) = _
{ _
	asc( "!" ), asc( "<" ), asc( "a" ), asc( "r" ), _
	asc( "c" ), asc( "h") , asc( ">" ), asc( !"\n" ) _
}

private function hIsArchive( ) as integer
	if( (ardata.p = NULL) orelse (ardata.size < AR_MAGIC_BYTE_COUNT) ) then return FALSE
	for i as integer = 0 to AR_MAGIC_BYTE_COUNT - 1
		if( ardata.p[i] <> armagic(i) ) then return FALSE
	next
	return TRUE
end function

private function hArMemberSize( byref h as const AR_H ) as longint
	'' Every ar member header ends with a backtick and a line feed.
	const as integer END_MARK = asc( "`" ), LINE_FEED = asc( !"\n" )
	if( (h.magic(0) <> END_MARK) orelse (h.magic(1) <> LINE_FEED) ) then return -1

	'' The ten-byte decimal size excludes the header and alignment byte.
	'' All ten digits fit in a LONGINT even on a 32-bit host. Only spaces
	'' may follow the digits, since a bad size misplaces the next header.
	const as integer PAD_CHAR = asc( " " ), ZERO_CHAR = asc( "0" ), NINE_CHAR = asc( "9" )
	const DECIMAL_BASE = 10
	dim as longint memberbytes = 0
	dim as integer j = 0
	while( j < AR_SIZE_FIELD_LENGTH )
		dim as integer ch = h.size[j]
		if( ch = PAD_CHAR ) then exit while
		if( (ch < ZERO_CHAR) orelse (ch > NINE_CHAR) ) then return -1
		memberbytes = memberbytes * DECIMAL_BASE + (ch - ZERO_CHAR)
		j += 1
	wend
	if( j = 0 ) then return -1
	while( j < AR_SIZE_FIELD_LENGTH )
		if( h.size[j] <> PAD_CHAR ) then return -1
		j += 1
	wend
	return memberbytes
end function

private sub hLoadObjFromAr( )
	objdata.p = NULL
	objdata.size = 0

	dim as integer i = AR_MAGIC_BYTE_COUNT
	do
		if( ardata.size - i < sizeof( AR_H ) ) then exit sub
		dim byref h as AR_H = *cptr( AR_H ptr, ardata.p + i )
		i += sizeof( AR_H )

		dim as longint memberbytes = hArMemberSize( h )
		if( (memberbytes < 0) orelse (memberbytes > ardata.size - i) ) then exit sub
		dim as integer filesize = cint( memberbytes )
		dim as string filename = rtrim( h.name )
		INFO( "ar: found " + filename + ", " + str( filesize ) + " bytes" )

		select case( filename )
		case "__fb_ct.inf", "__fb_ct.inf/"
			if( filesize > 0 ) then
				objdata.p = ardata.p + i
				objdata.size = filesize
			end if
			exit do

		case "/", "//", "__.SYMDEF"
			'' Special long filename support/symbol table entries
			'' These will typically appear before any real entries,
			'' so we need to skip them.
			'' ("__fb_ct.inf" is short enough, so we don't need to
			'' worry about supporting long filenames)
			exit select

		case else
			exit do
		end select

		'' Skip over file data
		i += filesize
		if( i = ardata.size ) then exit sub

		'' Archive headers are 2-byte aligned
		i += i and 1
	loop
end sub

private sub hLoadFile _
	( _
		byref filename as string, _
		byref buf as DATABUFFER _
	)

	buf.p = NULL
	buf.size = 0

	dim as long f = freefile( )
	if( open( filename, for binary, access read, as #f ) <> 0 ) then
		INFO( "file not found: " + filename )
		exit sub
	end if

	'' LOF is 64-bit. Both xallocate and the parser use signed host sizes.
	dim as longint filesize = lof( f )
	#if sizeof( integer ) < sizeof( longint )
		const MAX_BUFFER_SIZE = cint( (not cuint( 0 )) shr 1 )
		if( filesize > MAX_BUFFER_SIZE ) then
			close #f
			exit sub
		end if
	#endif
	if( filesize > 0 ) then
		dim as integer size = cint( filesize )
		dim as ubyte ptr p = xallocate( size )
		dim as uinteger bytesread = 0
		if( (get( #f, , *p, size, bytesread ) = 0) andalso (bytesread = cuint( size )) ) then
			buf.p = p
			buf.size = size
		else
			deallocate( p )
		end if
	end if

	close #f
end sub

private sub hLoadFbctinfFromObj( )
	if( fbGetOption( FB_COMPOPT_TARGET ) = FB_COMPTARGET_AMIGA ) then
		objinfoLoadHunk(objdata.p, objdata.size, fbctinf.p, fbctinf.size)
	elseif( fbTargetSupportsCOFF( ) ) then
		select case( fbGetCpuFamily( ) )
		case FB_CPUFAMILY_X86_64
			INFO( "reading x86-64 COFF: " + parser.filename )
			hLoadFbctinfFromCOFF( IMAGE_FILE_MACHINE_AMD64 )
		case FB_CPUFAMILY_X86
			INFO( "reading i386 COFF: " + parser.filename )
			hLoadFbctinfFromCOFF( IMAGE_FILE_MACHINE_I386 )
		case FB_CPUFAMILY_AARCH64
			INFO( "reading aarch64 COFF: " + parser.filename )
			hLoadFbctinfFromCOFF( IMAGE_FILE_MACHINE_ARM64 )
		end select
	elseif( fbTargetSupportsELF( ) ) then
		select case( fbGetCpuFamily( ) )
		case FB_CPUFAMILY_X86_64
			INFO( "reading x86-64 ELF: " + parser.filename )
			hLoadFbctinfFromELF64_H( EM_X86_64 )
		case FB_CPUFAMILY_X86
			INFO( "reading i386 ELF: " + parser.filename )
			hLoadFbctinfFromELF32_H( EM_386 )
		case FB_CPUFAMILY_AARCH64
			INFO( "reading aarch64 ELF: " + parser.filename )
			hLoadFbctinfFromELF64_H( EM_AARCH64 )
		case FB_CPUFAMILY_ARM
			INFO( "reading arm32 ELF: " + parser.filename )
			hLoadFbctinfFromELF32_H( EM_ARM32 )
		case FB_CPUFAMILY_PPC64, FB_CPUFAMILY_PPC64LE
			INFO( "reading powerpc64 ELF: " + parser.filename )
			hLoadFbctinfFromELF64_H( EM_PPC64 )
		case FB_CPUFAMILY_PPC
			INFO( "reading powerpc32 ELF: " + parser.filename )
			hLoadFbctinfFromELF32_H( EM_PPC )
		case FB_CPUFAMILY_RISCV32
			INFO( "reading riscv32 ELF: " + parser.filename )
			hLoadFbctinfFromELF32_H( EM_RISCV )
		case FB_CPUFAMILY_RISCV64
			INFO( "reading riscv64 ELF: " + parser.filename )
			hLoadFbctinfFromELF64_H( EM_RISCV )
		case FB_CPUFAMILY_S390X
			INFO( "reading s390x ELF: " + parser.filename )
			hLoadFbctinfFromELF64_H( EM_S390 )
		case FB_CPUFAMILY_LOONGARCH64
			INFO( "reading loongarch64 ELF: " + parser.filename )
			hLoadFbctinfFromELF64_H( EM_LOONGARCH )
		case FB_CPUFAMILY_M68K
			INFO( "reading m68k ELF: " + parser.filename )
			hLoadFbctinfFromELF32_H( EM_M68K )
		case FB_CPUFAMILY_MIPS32, FB_CPUFAMILY_MIPS32EL
			INFO( "reading mips32 ELF: " + parser.filename )
			hLoadFbctinfFromELF32_H( EM_MIPS )
		case FB_CPUFAMILY_MIPS64, FB_CPUFAMILY_MIPS64EL
			INFO( "reading mips64 ELF: " + parser.filename )
			hLoadFbctinfFromELF64_H( EM_MIPS )
		end select
	elseif( fbTargetSupportsMachO( ) ) then
		INFO( "reading Mach-O: " + parser.filename )
		hLoadFbctinfFromMachO( )
	end if

	if( fbctinf.size = 0 ) then
		INFO( "no .fbctinf found" )
		exit sub
	end if

	INFO( "found .fbctinf (" + str( fbctinf.size ) + " bytes)" )

	'' Check whether it's the old or new format
	const OLD_INFO_MARKER = &h10
	if( fbctinf.p[0] = OLD_INFO_MARKER ) then
		INFO( ".fbctinf is using the old format" )
		parser.is_old = TRUE
		parser.i = 1  '' Skip the header byte
	else
		parser.is_old = FALSE
	end if
end sub

''''''''''''''''''''''''''''''''''''''''''''''''''''''''''''''''''''''''''''''''
'' objinfo parsing interface

type ENTRYINFO
	text       as const zstring ptr
	has_param  as integer
end type

dim shared as ENTRYINFO entries(0 to (OBJINFO__COUNT - 1)) = _
{ _
	( @"-l"   , TRUE  ), _
	( @"-p"   , TRUE  ), _
	( @"-mt"  , FALSE ), _
	( @"-gfx" , FALSE ), _
	( @"-sfx" , FALSE ), _
	( @"-lang", TRUE  ), _
	( @"-gfx3", FALSE )  _
}

private sub hResetBuffers( )
	ardata.p = NULL
	ardata.size = 0
	objdata.p = NULL
	objdata.size = 0
	fbctinf.p = NULL
	fbctinf.size = 0
end sub

private sub objinfoInit( byref filename as string )
	hResetBuffers( )
	parser.i = 0
	parser.filename = filename
	parser.is_old = FALSE
	parser.old_section = -1
end sub

sub objinfoReadObj( byref objfile as string )
	objinfoInit( objfile )

	hLoadFile( objfile, objdata )
	if( objdata.size = 0 ) then
		exit sub
	end if

	hLoadFbctinfFromObj( )
end sub

sub objinfoReadLibfile( byref libfile as string )
	objinfoInit( libfile )

	hLoadFile( libfile, ardata )
	if( ardata.size = 0 ) then
		exit sub
	end if

	if( hIsArchive( ) ) then
		hLoadObjFromAr( )
	elseif( fbGetOption( FB_COMPOPT_TARGET ) = FB_COMPTARGET_AMIGA ) then
		'' The native librarian concatenates Hunk units with FBC metadata
		'' first. Let objinfoLoadHunk validate the big-endian unit header.
		objdata = ardata
	end if
	if( objdata.size = 0 ) then
		exit sub
	end if

	hLoadFbctinfFromObj( )
end sub

sub objinfoReadLib( byref libname as string, byval libpaths as TLIST ptr )
	static as string libfile, filename
	dim as TSTRSETITEM ptr path = any

	'' only search for static libraries (import are named .dll.a and dynamic .so)
	filename =  "lib" + libname + ".a"

	'' try finding it at the lib paths
	path = listGetHead( libpaths )
	while( path )
		libfile = path->s + FB_HOST_PATHDIV + filename
		if( hFileExists( libfile ) ) then
			exit while
		end if

		path = listGetNext( path )
	wend

	'' not found?
	if( path = NULL ) then
		INFO( "could not find library: " + libname )
		exit sub
	end if

	objinfoReadLibfile( libfile )
end sub

private function hGetNextString( byref dat as string ) as integer
	dim as integer begin = parser.i
	'' Only hand a terminated string to the runtime. A truncated argument
	'' must not publish an empty dependency to the linker.
	while( parser.i < fbctinf.size )
		parser.i += 1
		if( fbctinf.p[parser.i-1] = 0 ) then
			dat = *cptr( const zstring ptr, fbctinf.p + begin )
			return TRUE
		end if
	wend
	dat = ""
	return FALSE
end function

function objinfoReadNext( byref dat as string ) as integer
	if( fbctinf.size <= 0 ) then
		return -1
	end if

	if( parser.is_old ) then
		while( parser.i < fbctinf.size )
			'' Not inside any section currently?
			if( parser.old_section < 0 ) then
				'' Read next section id byte
				parser.old_section = fbctinf.p[parser.i]
				parser.i += 1

				'' Validate the section id, and also stop on EOL
				if( (parser.old_section <= FB_INFOSEC_EOL) orelse _
				    (parser.old_section >  FB_INFOSEC_CMD) ) then
					parser.old_section = -1
					parser.i = fbctinf.size
					return -1
				end if
			end if

			'' Read next entry

			'' Entry string length byte, or 0 section end byte
			if( parser.i >= fbctinf.size ) then
				return -1
			end if
			parser.i += 1

			'' If it was a 0 byte, continue on to the next section
			if( fbctinf.p[parser.i-1] = 0 ) then
				parser.old_section = -1
				continue while
			end if

			'' Otherwise it's an entry. Parse the null-terminated
			'' string following behind the length byte, if any.
			if( hGetNextString( dat ) = FALSE ) then return -1

			select case( parser.old_section )
			case FB_INFOSEC_LIB
				INFO( "lib: " + dat )
				return OBJINFO_LIB
			case FB_INFOSEC_PTH
				INFO( "libpath: " + dat )
				return OBJINFO_LIBPATH
			case FB_INFOSEC_CMD
				select case( dat )
				case "-lang"
					'' Read another string, the dialect id
					if( hGetNextString( dat ) = FALSE ) then return -1
					if( len( dat ) > 0 ) then
						INFO( "-lang " + dat )
						return OBJINFO_LANG
					end if
				case "-mt"
					INFO( "-mt" )
					return OBJINFO_MT
				end select
			end select
		wend
	else
		'' Parse the objinfo data (multiple null-terminated strings)
		if( hGetNextString( dat ) = FALSE ) then return -1

		for i as integer = 0 to (OBJINFO__COUNT - 1)
			if( dat = *entries(i).text ) then
				INFO( dat )
				if( entries(i).has_param ) then
					if( hGetNextString( dat ) = FALSE ) then return -1
					INFO( "argument: " + dat )
				end if
				return i
			end if
		next
	end if

	return -1
end function

function objinfoGetFilename( ) as zstring ptr
	function = strptr( parser.filename )
end function

sub objinfoReadEnd( )
	if( ardata.p ) then
		'' Archive buffer was allocated, the others point into it
		deallocate( ardata.p )
	elseif( objdata.p ) then
		'' Object buffer was allocated, fbctinf points into it,
		'' archive buffer is unused
		deallocate( objdata.p )
	end if

	hResetBuffers( )
end sub

function objinfoEncode( byval entry as integer ) as const zstring ptr
	function = entries(entry).text
end function

'' end of driver/objinfo.bas
