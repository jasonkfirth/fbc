'' Project: FreeBASIC compiler - compiler driver target policy
'' -----------------------------------------
''
'' File: driver/platforms/linux/fbc-platform.bi
''
'' Purpose:
''
''     Provide linux target toolchain, library, and executable policy.
''
'' Responsibilities:
''
''     - implement toolchain and library rules for the selected target
''     - keep target hook behavior outside argument parsing
''
'' This file intentionally does NOT contain:
''
''     - host constant folding, BASIC grammar, or backend instruction emission
''

''
'' FreeBASIC compiler driver
'' -------------------------
''
'' File: linux/fbc-platform.bi
''
'' Purpose:
''
''     Keep Linux target driver behavior out of fbc.bas.
''
'' Responsibilities:
''
''     - add Linux gfx and sound dependencies present in the target sysroot
''     - choose ncurses or tinfo for the runtime library dependency
''     - add Linux default system libraries
''     - select explicit FPU baselines for 32-bit ARM floating-point targets
''
'' This file intentionally does NOT contain:
''
''     - generic linker command construction
''     - command-line option parsing
''     - generic CPU or code generation rules
''

#ifndef __FBC_LINUX_PLATFORM_BI__
#define __FBC_LINUX_PLATFORM_BI__

private function fbcLinuxPlatformIsSelected( ) as integer
	function = (fbGetOption( FB_COMPOPT_TARGET ) = FB_COMPTARGET_LINUX)
end function

private function fbcLinuxPlatformAddCCompilerCpuOptions _
	( _
		byref ccline as string _
	) as integer

	if( fbcLinuxPlatformIsSelected( ) = FALSE ) then
		return FALSE
	end if

	'' Preserve -arch native for local tuning instead of replacing it with the
	'' reusable package baseline selected when this compiler was built.
	if( fbc.cputype_is_native ) then
		return FALSE
	end if

	select case as const fbGetOption( FB_COMPOPT_CPUTYPE )
	case FB_CPUTYPE_ARMV6_FP
		'' ARMv6 hard-float systems such as the original Raspberry Pi provide
		'' VFPv2.  Recent GCC versions no longer infer that FPU from -march.
		ccline += "-march=armv6 -mfpu=vfp "
		return TRUE

	case FB_CPUTYPE_ARMV7A_FP
		'' Debian's armhf baseline is ARMv7-A with the 16-register VFPv3
		'' profile.  Naming it explicitly keeps GCC's hard-float ABI valid.
		ccline += "-march=armv7-a -mfpu=vfpv3-d16 "
		return TRUE
	end select

	function = FALSE
end function

function fbcLinuxPlatformArmUsesHardFloatAbi( ) as integer
#ifndef ENABLE_STANDALONE
	'' GNU ARM triplets encode the floating-point ABI in the OS suffix:
	'' gnueabihf is hard-float, while plain gnueabi is soft-float.
	if( instr( lcase( fbc.target ), "gnueabihf" ) > 0 ) then
		return TRUE
	elseif( instr( lcase( fbc.target ), "gnueabi" ) > 0 ) then
		return FALSE
	end if
#endif

	select case as const FB_DEFAULT_CPUTYPE_ARM
	case FB_CPUTYPE_ARMV6_FP, FB_CPUTYPE_ARMV7A_FP
		return TRUE
	case else
		return FALSE
	end select
end function

function fbcLinuxPlatformGetArmLlvmTargetTriple _
	( _
		byref targettriple as string _
	) as integer
	dim as string arch

	if( (fbcLinuxPlatformIsSelected( ) = FALSE) or _
	    (fbGetCpuFamily( ) <> FB_CPUFAMILY_ARM) ) then
		return FALSE
	end if

	select case as const fbGetOption( FB_COMPOPT_CPUTYPE )
	case FB_CPUTYPE_ARMV4
		arch = "arm"
	case FB_CPUTYPE_ARMV5TE
		arch = "armv5te"
	case FB_CPUTYPE_ARMV6, FB_CPUTYPE_ARMV6_FP
		arch = "armv6"
	case FB_CPUTYPE_ARMV7A, FB_CPUTYPE_ARMV7A_FP
		arch = "armv7"
	case else
		return FALSE
	end select

	'' The IR does not carry a target triple, so llc needs the Linux ARM ABI here.
	targettriple = arch + "-unknown-linux-"
	if( fbcLinuxPlatformArmUsesHardFloatAbi( ) ) then
		targettriple += "gnueabihf"
	else
		targettriple += "gnueabi"
	end if

	return TRUE
end function

private function fbcLinuxPlatformHasLibrary( byval libname as const zstring ptr ) as integer
	dim as string filename, found

	filename = "lib" + *libname + ".a"
	found = fbcFindLibFile( strptr( filename ) )
	if( len( found ) > 0 ) then
		return TRUE
	end if

	filename = "lib" + *libname + ".so"
	found = fbcFindLibFile( strptr( filename ) )
	function = (len( found ) > 0)
end function

private sub fbcLinuxPlatformAddLibraryIfPresent( byval libname as const zstring ptr )
	if( fbcLinuxPlatformHasLibrary( libname ) ) then
		fbcAddDefLib( libname )
	end if
end sub

private sub fbcLinuxPlatformAddDefaultLibPaths( )
	if( fbcLinuxPlatformIsSelected( ) = FALSE ) then
		exit sub
	end if
end sub

private sub fbcLinuxPlatformAddGfxLibs( )
	if( fbcLinuxPlatformIsSelected( ) = FALSE ) then
		exit sub
	end if

	'' glibc versions before 2.34 provide shm_open through librt.  The native
	'' Wayland framebuffer backend uses it for compositor-shared pixel buffers.
	fbcLinuxPlatformAddLibraryIfPresent( "rt" )

	'' Cross sysroots are commonly framebuffer-only.  Query the target compiler
	'' instead of making a host-side X11 installation part of the target ABI.
	if( fbcLinuxPlatformHasLibrary( "X11" ) ) then
		fbcAddDefLibPath( "/usr/X11R6/lib" )
		fbcLinuxPlatformAddLibraryIfPresent( "X11" )
		fbcLinuxPlatformAddLibraryIfPresent( "Xext" )
		fbcLinuxPlatformAddLibraryIfPresent( "Xpm" )
		fbcLinuxPlatformAddLibraryIfPresent( "Xrandr" )
		fbcLinuxPlatformAddLibraryIfPresent( "Xrender" )
	end if
end sub

private sub fbcLinuxPlatformAddSfxLibs( )
	if( fbcLinuxPlatformIsSelected( ) = FALSE ) then
		exit sub
	end if

	'' A headless cross package still provides the mixer and null driver.  Add
	'' native transports only when their target development libraries exist.
	fbcLinuxPlatformAddLibraryIfPresent( "asound" )
	fbcLinuxPlatformAddLibraryIfPresent( "pulse-simple" )
	fbcLinuxPlatformAddLibraryIfPresent( "pulse" )
end sub

private sub fbcLinuxPlatformAddDefaultLibs( )
	if( fbcLinuxPlatformIsSelected( ) = FALSE ) then
		exit sub
	end if

	''
	'' Notes:
	''
	'' When linking statically, -lpthread apparently should be
	'' linked before -lc. Otherwise there can be errors due to
	'' -lpthread/-lc containing overlapping symbols (but the pthread
	'' ones should be used). This is confirmed by minimal testing,
	'' searching the web and 'gcc -pthread' behavior.
	''
	'' libncurses and libtinfo: FB's rtlib depends on the libtinfo
	'' part of ncurses, which sometimes is included in libncurses
	'' and sometimes separate (depending on how ncurses was built).

	'' Prefer libtinfo over libncurses
	if( (len( fbcFindLibFile( "libtinfo.a"  ) ) > 0) or _
		(len( fbcFindLibFile( "libtinfo.so" ) ) > 0) ) then
		fbcAddDefLib( "tinfo" )
	else
		fbcAddDefLib( "ncurses" )
	end if

	fbcAddDefLib( "m" )
	fbcAddDefLib( "dl" )
	fbcAddDefLib( "pthread" )
	if( (fbGetCpuFamily( ) = FB_CPUFAMILY_ARM) and (fbIs64bit( ) = FALSE) ) then
		'' ARMv5 cannot implement 64-bit atomics inline; gfxlib3 uses libatomic.
		fbcAddDefLib( "atomic" )
	end if
	fbcAddDefLib( "gcc" )

	'' Link libgcc_eh if it exists (it depends on the gcc build)
	if( (len( fbcFindLibFile( "libgcc_eh.a"  ) ) > 0) or _
		(len( fbcFindLibFile( "libgcc_eh.so" ) ) > 0) ) then
		fbcAddDefLib( "gcc_eh" )
	end if

	fbcAddDefLib( "c" )
end sub

private sub fbcLinuxPlatformAddLinkerFrameworks( byref ldcline as string )
	if( fbcLinuxPlatformIsSelected( ) = FALSE ) then
		exit sub
	end if
end sub

#endif

'' end of driver/platforms/linux/fbc-platform.bi
