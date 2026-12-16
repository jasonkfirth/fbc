'' Project: FreeBASIC compiler driver
'' -----------------------------------------
''
'' File: driver/fbc-compile.bas
''
'' Purpose:
''
''     Compile source modules and prepare objects and archives.
''
'' Responsibilities:
''
''     - coordinate parser restarts and source metadata
''     - run stage-two compilers and assemblers
''     - compile resources, archive objects, and emit archive metadata
''
'' This file intentionally does NOT contain:
''
''     - command-line parsing or executable linker policy
''
'' Resource ownership:
''     Intermediate paths are registered with the driver cleanup set unless a
''     keep option preserves them. Output objects and archives remain owned by
''     the invocation and are not removed as temporary files.
''

#include once "driver/fbc-private.bi"

'' -------------------------------------------------------------------------
'' Source compilation and parser restarts
'' -------------------------------------------------------------------------

private function hCompileStage2DirectlyToObj( ) as integer
	if( fbcPlatformCompilesDirectlyToObject( ) ) then
		return TRUE
	end if

	select case( fbGetOption( FB_COMPOPT_TARGET ) )
	case FB_COMPTARGET_JS, FB_COMPTARGET_XBOX
		return TRUE
	case FB_COMPTARGET_WIN32
		var backend = fbGetOption( FB_COMPOPT_BACKEND )
		select case fbGetCpuFamily( )
		case FB_CPUFAMILY_X86_64
			'' Normally let the producer encode Windows unwind directives.
			'' For -rr and -RR emit assembly and, if needed, have Clang's
			'' integrated assembler read it instead of passing it to GNU as.
			if( fbc.emitfinalasmonly orelse fbc.keepfinalasm ) then return FALSE
			return (backend = FB_BACKEND_CLANG) orelse (backend = FB_BACKEND_LLVM)

		case FB_CPUFAMILY_X86
			'' Clang's Intel syntax can contain symbol-immediate pushes
			'' its assembler rejects. Preserve explicit assembly requests.
			return (backend = FB_BACKEND_CLANG) andalso _
			       (fbGetOption( FB_COMPOPT_ASMSYNTAX ) = FB_ASMSYNTAX_INTEL) andalso _
			       (fbc.emitfinalasmonly = FALSE) andalso (fbc.keepfinalasm = FALSE)

		case FB_CPUFAMILY_AARCH64
			'' Let the Windows ARM64 C toolchain produce COFF directly.
			return (backend = FB_BACKEND_CLANG) orelse (backend = FB_BACKEND_GCC)
		end select
	end select
	return FALSE
end function

'' Keep temporary names in the output directory selected by -o. DOS and
'' Amiga have short components, so use an invocation-specific hash there.
private function hIntermediateStem( byref objfile as string, byval keepfile as integer ) as string
	if( keepfile ) then return hStripExt( objfile )
#ifndef __FB_DOS__
	if( fbGetOption( FB_COMPOPT_TARGET ) <> FB_COMPTARGET_AMIGA ) then
		return hStripExt( objfile ) + fbcDriverGetTempFileTag( )
	end if
#endif
	return fbcDriverGetShortTempFileStem( objfile, "module" )
end function

private function hFinalAsmName( byref objfile as string ) as string
	return hIntermediateStem( objfile, fbc.keepfinalasm or fbc.emitfinalasmonly ) + ".asm"
end function

private function hCompilerOutputName( byref objfile as string ) as string
	var keepfile = fbc.keepasm or fbc.emitasmonly
	select case fbGetOption( FB_COMPOPT_BACKEND )
	case FB_BACKEND_GCC, FB_BACKEND_CLANG
		return hIntermediateStem( objfile, keepfile ) + ".c"
	case FB_BACKEND_LLVM
		return hIntermediateStem( objfile, keepfile ) + ".ll"
	end select

	'' The assembler backends have just one intermediate. Both -R and -RR
	'' refer to it, as do the corresponding stop-after-stage options.
	keepfile or= fbc.keepfinalasm or fbc.emitfinalasmonly
	if( hCompileStage2DirectlyToObj( ) ) then
		return hIntermediateStem( objfile, keepfile ) + ".o"
	end if
	return hIntermediateStem( objfile, keepfile ) + ".asm"
end function

private sub hCompileBas _
	( _
		byref module as FBCIOFILE, _
		byval is_main as integer, _
		byval is_fbctinf as integer, _
		byval module_count as integer _
	)

	dim as integer prevlang = any, prevouttype = any
	dim as string asmfile, pponlyfile

	if( module.objfile = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		fbcEnd( 1 )
	end if
	asmfile = hCompilerOutputName( *module.objfile )
	'' A #cmdline directive can change -R after the first parse.  Keep the
	'' name selected before that restart so stage two consumes the file that
	'' the parser actually emitted.
	module.asmfile = asmfile

	'' -pp?
	if( fbGetOption( FB_COMPOPT_PPONLY ) ) then
		'' Re-use the full -o path/filename for the -pp output file,
		'' since no .o will be generated anyways (if -o was given)
		pponlyfile = *module.objfile
		if( module.is_custom_objfile = FALSE ) then
			'' Otherwise, use a default file name
			pponlyfile = hStripExt( pponlyfile ) + ".pp.bas"
		end if
	end if

	if( fbc.verbose ) then
		print "compiling: ", module.srcfile; " -o "; asmfile;
		if( fbGetOption( FB_COMPOPT_PPONLY ) ) then
			print " -pp " + pponlyfile;
		end if
		if( is_main ) then
			print " (main module)";
		elseif( is_fbctinf ) then
			print " (FB compile-time info)";
		end if
		print
	end if

	'' Restarting with a new lang option?
	'' We need to initialize with the restart lang
	if( fbGetOption( FB_COMPOPT_RESTART_LANG ) <> FB_LANG_INVALID ) then
		fbSetOption( FB_COMPOPT_LANG, fbGetOption( FB_COMPOPT_RESTART_LANG ) )
	end if

	'' preserve orginal values that might have to restored
	'' (e.g. -lang mode could be overwritten while parsing due to #lang,
	'' but that shouldn't affect other modules)
	prevlang = fbGetOption( FB_COMPOPT_LANG )
	prevouttype = fbGetOption( FB_COMPOPT_OUTTYPE )

	if( is_fbctinf ) then
		'' Switch to -c mode temporarily to get the compiler to write objinfo
		fbSetOption( FB_COMPOPT_OUTTYPE, FB_OUTTYPE_OBJECT )
	end if

	do
		'' Clean up stage 1 output (FB backend's output, *.asm/*.c/*.ll),
		'' unless -R was given, and additionally in case of -gen gas, unless -RR
		'' was given (because for -gen gas, the FB backend's .asm output is also
		'' the final .asm which -RR is supposed to preserve).
		if( (not fbc.keepasm) and _
			(((fbGetOption( FB_COMPOPT_BACKEND ) <> FB_BACKEND_GAS) and (fbGetOption( FB_COMPOPT_BACKEND ) <> FB_BACKEND_GAS64) ) or _
			(not fbc.keepfinalasm)) ) then
			fbcAddTemp( asmfile )

		'' first module? handle side effects of #cmdline
		elseif( module_count = 1 ) then
			'' Keep the asm file.  If the keep option was in a #cmdline then
			'' the temporary file probably was already added to the fbc.temps
			'' list on the first pass in to the parser (unless real command
			'' line also had an option to keep the asm file).

			if( fbRestartGetCount() > 0 ) then
				fbcRemoveTemp( asmfile )
			end if
		end if

		'' init the parser (note: initializes env)
		fbInit( is_main, fbc.entry, module_count )

		if( is_fbctinf ) then
			'' Let the compiler know about all libs collected so far,
			'' so the fbctinf module represents all the other modules
			'' compiled/included in this fbc invocation.
			fbSetLibs( @fbc.finallibs, @fbc.finallibpaths )
		else
			'' Add only the libs and paths passed on the command line,
			'' so this module will only include objinfo for those libs
			'' and the ones found while parsing it, but not unrelated
			'' libs from other modules.
			fbSetLibs( @fbc.libs, @fbc.libpaths )
		end if

		fbcDriverSemanticModule(@module, is_main, is_fbctinf, module_count)
		fbCompile( module.srcfile, asmfile, pponlyfile, is_main )

		'' If there were any errors during parsing, just exit without
		'' doing anything else.
		if( errGetCount( ) > 0 ) then
			fbSemanticDiagnosticsFinishModule("rejected", errGetCount( ))
			fbSemanticModelFinishRecoveryModule( )
			fbcEnd( 1 )
		end if

		'' Don't restart unless asked for
		if( fbShouldRestart( ) = FALSE ) then
			fbSemanticDiagnosticsFinishModule("accepted", 0)
			fbSemanticModelFinishModule( TRUE )
			exit do
		end if

		fbSemanticDiagnosticsFinishModule("restarted", 0)
		fbSemanticModelFinishModule( FALSE )

		'' Close the request to restart the parser
		fbRestartEndRequest( FB_RESTART_PARSER )

		'' Shutdown the parser before restarting
		fbEnd( )

		'' Still have restart set?  It must be a request to restart fbc
		if( fbShouldRestart( ) ) then
			'' Restore original #lang? only if we didn't set a new lang to restart with
			if( fbGetOption( FB_COMPOPT_RESTART_LANG ) = FB_LANG_INVALID ) then
				fbSetOption( FB_COMPOPT_LANG, prevlang )
			end if
			exit sub
		end if
	loop

	'' (unnecessary for the empty fbctinf module, it won't add anything new)
	if( is_fbctinf = FALSE ) then
		'' Update the list of libs and paths with the ones found when parsing
		fbGetLibs( @fbc.finallibs, @fbc.finallibpaths )
	end if

	'' irEnd() clears backend options. Keep this module's native stack contract
	'' before another source module or a parser restart reuses the IR context.
	module.c_asm_no_red_zone = fbCAsmNeedsNoRedZone( )

	'' Shutdown the parser
	fbEnd( )

	'' Restore original options
	if( is_fbctinf ) then
		fbSetOption( FB_COMPOPT_OUTTYPE, prevouttype )
	end if
	fbSetOption( FB_COMPOPT_LANG, prevlang )
end sub

sub fbcDriverCompileModules( )
	dim as integer ismain = any, checkmain = any
	dim as string mainfile
	dim as FBCIOFILE ptr module = any

	ismain = FALSE

	select case fbGetOption( FB_COMPOPT_OUTTYPE )
	case FB_OUTTYPE_EXECUTABLE, FB_OUTTYPE_DYNAMICLIB
		checkmain = TRUE
	case else
		'' When building an object or a library (-c/-r, -lib), nothing
		'' is compiled with ismain = TRUE until -m was given for it.
		'' This makes sense because -c is usually used to compile
		'' single modules of which only a very specific one is the
		'' main one (nobody would want -c to include main() everywhere),
		'' and because -lib is for making libraries which generally
		'' don't include a main module for programs to use.
		checkmain = fbc.mainset
	end select

	if( checkmain ) then
		'' Note: This causes the path given with -m to be ignored in
		'' the ismain check below. This is good because -m is easier
		'' to use that way (e.g. fbc ../../main.bas -m main), and bad
		'' because then modules with the same name but in different
		'' directories will both be seen as the main one.
		mainfile = hStripPath( fbc.mainname )
	end if

	module = listGetHead( @fbc.modules )

	if( module = NULL ) then
		'' No input .bas files to compile - make sure to add the libs
		'' from the command line to the final lists anyways.
		strsetCopy( @fbc.finallibs, @fbc.libs )
		strsetCopy( @fbc.finallibpaths, @fbc.libpaths )
		exit sub
	end if

	'' We have input .bas files to compile - hCompileBas() will take care of
	'' copying the command line libs into the final lists:
	'' 1. into the compiler
	''    (fbc.libs -> fbSetLibs() -> compiler)
	'' 2. compiler collects additional #inclibs etc...
	'' 3. and copy back into final lists
	''    (compiler -> fbGetLibs() -> fbc.finallibs)

	dim as integer module_count = 0
	do
		if( checkmain ) then
			ismain = (mainfile = hStripPath( hStripExt( module->srcfile ) ))
			'' Note: checking continues for all modules, because
			'' "the" main module could be passed multiple times,
			'' and it makes sense to always treat it the same,
			'' so that <fbc 1.bas 1.bas -c> generates the same 1.o
			'' twice and <fbc 1.bas 1.bas> causes a duplicated
			'' definition of main().
			/'checkmain = not ismain'/
		end if

		module_count += 1
		hCompileBas( *module, ismain, FALSE, module_count )

		if( fbShouldRestart( ) ) then
			exit sub
		end if

		module = listGetNext( module )
	loop while( module )
end sub

'' -------------------------------------------------------------------------
'' Icon resource generation
'' -------------------------------------------------------------------------

private function hParseXpm _
	( _
		byref icon as FBCIOFILE, _
		byref code as string _
	) as integer

	code += !"\ndim shared as zstring ptr "
	code += "fb_program_icon_data"
	code += !"(0 to ...) = _\n{ _\n"

	var f = freefile( )
	if( open( icon.srcfile, for input, as #f ) ) then
		errReportEx( FB_ERRMSG_FILEACCESSERROR, icon.srcfile, -1 )
		return FALSE
	end if

	dim as string ln

	'' Check for the header line
	line input #f, ln
	if( ucase( ln ) <> "/* XPM */" ) then
		'' Invalid XPM header
		close #f
		errReportEx( FB_ERRMSG_INVALIDXPMFILE, icon.srcfile, -1 )
		return FALSE
	end if

	'' Check for lines containing strings (color and pixel lines)
	'' Other lines (declaration line, empty lines, C comments, ...) aren't
	'' explicitly handled, but should automatically be ignored, as long as
	'' they don't contain strings.
	dim as integer saw_rows = FALSE
	dim as DZSTRING rows
	DZstrZero( rows )
	while( eof( f ) = FALSE )
		line input #f, ln

		'' XPM rows are C strings. Ignore declarations and comments with
		'' no quoted row, without deriving a length from a missing quote.
		var firstquote = instr( ln, QUOTE )
		if( firstquote = 0 ) then continue while
		var lastquote = instr( firstquote + 1, ln, QUOTE )
		if( lastquote = 0 ) then continue while
		if( saw_rows ) then DZstrConcatAssign( rows, !", _\n" )
		DZstrConcatAssign( rows, !"\t@" + mid( ln, firstquote, lastquote - firstquote + 1 ) )
		saw_rows = TRUE
	wend

	close #f

	if( saw_rows = FALSE ) then
		'' No image data found
		DZstrAllocate( rows, 0 )
		errReportEx( FB_ERRMSG_INVALIDXPMFILE, icon.srcfile, -1 )
		return FALSE
	end if

	code += *rows.data
	DZstrAllocate( rows, 0 )

	'' Line break after the last entry
	code += !" _ \n"

	code += !"}\n\n"

	'' Symbol for the gfxlib
	code += !"extern as zstring ptr ptr fb_program_icon alias ""fb_program_icon""\n"
	code += "dim shared as zstring ptr ptr fb_program_icon = " & _
					!"@fb_program_icon_data(0)\n"

	return TRUE
end function

'' Turns the .xpm icon resource into a .bas file,
'' then compiles that using the normal FB compilation process.
function fbcDriverCompileXpm( ) as integer
	dim as string basfile, code

	if( len( fbc.xpm.srcfile ) = 0 ) then
		return TRUE
	end if

	if( fbc.xpm.objfile = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return FALSE
	end if
	fbcDriverSemanticResource( fbc.xpm.srcfile )
	basfile = fbc.xpm.srcfile
	'' Set *.bas name based on input file name or -o <file>:
	if( len( *fbc.xpm.objfile ) > 0 ) then
		basfile = hStripExt( *fbc.xpm.objfile )
	end if

	'' foo.xpm -> foo.xpm.bas to avoid collision with foo.bas
	basfile &= ".bas"

	if( fbc.verbose ) then
		print "parsing xpm: ", fbc.xpm.srcfile & " -o " & basfile
	end if

	if( hParseXpm( fbc.xpm, code ) = FALSE ) then
		return FALSE
	end if

	if( fbcDriverWriteTemp( basfile, code ) = FALSE ) then return FALSE
	fbc.xpm.srcfile = basfile

	hCompileBas( fbc.xpm, FALSE, FALSE, -1 )
	return TRUE
end function

'' -------------------------------------------------------------------------
'' External C and LLVM compilation
'' -------------------------------------------------------------------------

private sub hAddCArchitecture( byref ln as string )
	if( fbcPlatformAddCCompilerCpuOptions( ln ) ) then exit sub
	if( fbGetOption( FB_COMPOPT_TARGET ) = FB_COMPTARGET_JS ) then exit sub

	'' GCC doesn't recognize the -march option and PowerPC combination
	'' and recommends the -mcpu option be used for PowerPC.
	select case fbGetCpuFamily( )
	case FB_CPUFAMILY_PPC, FB_CPUFAMILY_PPC64, FB_CPUFAMILY_PPC64LE
		if( fbc.cputype_is_native ) then
			ln += "-mcpu=native "
		else
			ln += "-mcpu=" + *fbGetGccArch( ) + " "
		end if
	case FB_CPUFAMILY_RISCV32, FB_CPUFAMILY_RISCV64
		'' GCC does not accept -march=native for RISC-V. Its configured
		'' default already matches the native RISC-V target.
		if( fbc.cputype_is_native = FALSE ) then
			ln += "-march=" + *fbGetGccArch( ) + " "
		end if
	case FB_CPUFAMILY_M68K
		'' The m68k family describes the reusable ABI, not a processor
		'' baseline. Platform replacements select a baseline when their
		'' SDK requires one; otherwise GCC's configured default is used.
		if( fbc.cputype_is_native ) then
			ln += "-march=native "
		end if
	case else
		if( fbc.cputype_is_native ) then
			ln += "-march=native "
		else
			ln += "-march=" + *fbGetGccArch( ) + " "
		end if
	end select

	select case fbGetCpuFamily( )
	case FB_CPUFAMILY_RISCV32
		ln += "-mabi=ilp32 "
	case FB_CPUFAMILY_MIPS32, FB_CPUFAMILY_MIPS32EL
		ln += "-mabi=32 "
	case FB_CPUFAMILY_MIPS64, FB_CPUFAMILY_MIPS64EL
		ln += "-mabi=64 "
	end select
end sub

private sub hAddCOutputOptions( byref ln as string, byval directtoobj as integer )
	if( directtoobj = FALSE ) then

		if( fbGetOption( FB_COMPOPT_BACKEND ) = FB_BACKEND_CLANG ) then
			if( ((fbGetCpuFamily() = FB_CPUFAMILY_X86) or _
			     (fbGetCpuFamily() = FB_CPUFAMILY_X86_64)) and _
			    (fbGetOption(FB_COMPOPT_ASMSYNTAX) = FB_ASMSYNTAX_INTEL) ) then
				'' Clang's raw inline-asm output restores AT&T syntax even
				'' inside an Intel assembly file. Parse the instructions so
				'' its assembly printer keeps one dialect throughout. GNU as
				'' does not need Clang's address-significance directive.
				ln += "-fno-addrsig "
			else
				'' Other targets retain the external assembler's syntax and
				'' avoid Clang-only assembly directives.
				ln += "-fno-integrated-as "
			end if
		end if

		'' generate assembly
		ln += "-S "

		'' don't use any standard libraries or includes
		ln += "-nostdlib -nostdinc "

		'' enable all warnings
		ln += "-Wall "

	else
		'' Some target/backend combinations require the C compiler to use
		'' its integrated assembler. Compile generated C directly to object
		'' code and skip hAssembleModule() for them.
		ln += "-c -nostdlib -nostdinc -Wall "
	end if
end sub

private sub hAddCCompilerOptions _
	( _
		byref ln as string, _
		byref module as FBCIOFILE, _
		byval directtoobj as integer _
	)
	dim as integer isLegacyAmigaGcc = FALSE
	#if defined( __FB_AMIGA__ )
		'' GCC-Pack 1.0 ships GCC 2.95.3, which predates the newer FP,
		'' signed-overflow, and unwind switches used by current GCC releases.
		isLegacyAmigaGcc = (fbGetOption( FB_COMPOPT_TARGET ) = FB_COMPTARGET_AMIGA)
	#endif
	if( module.c_asm_no_red_zone ) then
		'' Inline ASM may PUSH or CALL, including opaque and asm-goto
		'' forms. Native temporaries must stay above the current RSP.
		ln += "-mno-red-zone "
	end if

	if( fbGetOption( FB_COMPOPT_BACKEND ) = FB_BACKEND_CLANG ) then
		ln += fbcDriverGetClangTargetOption( )
	end if

	hAddCArchitecture( ln )

	if( (fbGetOption( FB_COMPOPT_TARGET ) = FB_COMPTARGET_ANDROID) and _
	    (fbGetOption( FB_COMPOPT_CPUTYPE ) = FB_CPUTYPE_ARMV7A) ) then
		'' The following options enforce the androideabi-v7a ABI
		'' From https://developer.android.com/ndk/guides/standalone_toolchain.html
		ln += "-mfloat-abi=softfp -mfpu=vfpv3-d16 "
	end if

	fbcDarwinPlatformAddCCompilerOptions( ln )

	if( fbGetOption( FB_COMPOPT_PIC ) ) then
		ln += "-fPIC "
	end if

	hAddCOutputOptions( ln, directtoobj )

	'' Keep C compiler diagnostics available to -Wall and user-supplied -Wc options.

	'' helps finding ir-hlc bugs
	ln += "-Werror-implicit-function-declaration "

	ln += "-O" + str( fbGetOption( FB_COMPOPT_OPTIMIZELEVEL ) ) + " "

	'' Do not let gcc make assumptions about pointers; FB isn't strict about it.
	ln += "-fno-strict-aliasing "

	'' Ignore .ident directives on win32 targets to prevent identification strings
	'' from accumulating in the final binary (each .ident string from every object
	'' module is added to the final binary even when strings are identical).
	select case as const( fbGetOption( FB_COMPOPT_TARGET ) )
	case FB_COMPTARGET_WIN32
		ln += "-fno-ident "
	end select

	if( isLegacyAmigaGcc = FALSE ) then
		'' The rtlib sets its own rounding mode, don't let the C compiler
		'' make assumptions that ignore it. Clang warns that it cannot honor
		'' this option for 32-bit ARM and LoongArch64 targets.
		if( fbGetOption( FB_COMPOPT_TARGET ) <> FB_COMPTARGET_JS andalso _
		    fbGetOption( FB_COMPOPT_TARGET ) <> FB_COMPTARGET_ANDROID ) then
			if( fbGetOption( FB_COMPOPT_BACKEND ) <> FB_BACKEND_CLANG orelse _
			    (fbGetCpuFamily( ) <> FB_CPUFAMILY_ARM andalso _
			     fbGetCpuFamily( ) <> FB_CPUFAMILY_LOONGARCH64) ) then
				ln += "-frounding-math "
			end if
		end if

		ln += "-fno-math-errno "
		ln += "-fwrapv "
	end if

	'' Note: we shouldn't use some options like e.g. -ffast-math, because
	'' they cause incompatibilities with the ASM backend. For example:
	''    dim as double d = INF
	''    print d - d
	'' prints -NaN (IND) under the ASM backend because the FPU does the
	'' subtraction, however with the C backend with, gcc -ffast-math
	'' optimizes out the subtraction (even under -O0) and inserts 0 instead.

	'' Avoid gcc exception handling bloat.
	ln += "-fno-exceptions "

	if( isLegacyAmigaGcc = FALSE ) then
		ln += "-fno-asynchronous-unwind-tables "

		'' Newer GCC can enable unwind tables on x64 or when requested.
		'' GCC-Pack's older compiler keeps its default instead.
		if( fbIs64Bit( ) or _
		    (fbGetOption( FB_COMPOPT_UNWINDINFO ) = TRUE) ) then
			ln += "-funwind-tables "
		else
			ln += "-fno-unwind-tables "
		end if
	end if

	'' Keep pointer compatibility diagnostics enabled. Call lowering must
	'' preserve declared qualifiers and runtime ABI types; these diagnostics
	'' catch regressions in the generated C.

	if( fbGetOption( FB_COMPOPT_DEBUGINFO ) ) then
		ln += "-g "
	end if

	if( fbGetOption( FB_COMPOPT_PROFILE ) = FB_PROFILE_OPT_GMON ) then
		ln += "-pg "
	end if

	if( fbGetOption( FB_COMPOPT_FPUTYPE ) = FB_FPUTYPE_SSE ) then
		if( fbGetOption( FB_COMPOPT_TARGET ) = FB_COMPTARGET_ANDROID ) then
			'' Guaranteed to be present
			ln += "-mfpmath=sse -mssse3 "
		else
			ln += "-mfpmath=sse -msse2 "
		end if
	elseif( fbGetOption( FB_COMPOPT_FPUTYPE ) = FB_FPUTYPE_NEON ) then
		'' NEON is not IEEE 754-compliant (except in armv8+), so
		'' gcc will not use it without this.
		ln += "-mfpu=neon -funsafe-math-optimizations "
	end if

	select case( fbGetCpuFamily( ) )
	case FB_CPUFAMILY_X86, FB_CPUFAMILY_X86_64
		'' A host-runnable Clang may default to the other x86 word size.
		'' Select the assembly mode just as the GNU assembler path does.
		if( fbGetCpuFamily( ) = FB_CPUFAMILY_X86 ) then
			ln += "-m32 "
		else
			ln += "-m64 "
		end if
		if( fbGetOption( FB_COMPOPT_ASMSYNTAX ) = FB_ASMSYNTAX_INTEL ) then
			ln += "-masm=intel "
		end if
	end select
end sub

private sub hAddLlvmOptions( byref ln as string, byval directtoobj as integer )
	dim as string llvmtargettriple

	if( (directtoobj <> FALSE) and _
	    (fbGetOption( FB_COMPOPT_TARGET ) = FB_COMPTARGET_WIN32) ) then
		'' Have llc write the COFF object so GNU as does not need to
		'' understand LLVM's Windows unwind directives.
		ln += "-filetype=obj "
	end if
	if( (directtoobj = FALSE) andalso fbGetOption( FB_COMPOPT_DEBUGINFO ) ) then
		'' GNU as expects a single .file path with DWARF 4. LLVM
		'' otherwise splits even an absolute DIFile path into two operands.
		ln += "--dwarf-directory=false "
	end if

	select case( fbGetCpuFamily( ) )
	case FB_CPUFAMILY_X86
		ln += "-march=x86 "
		if( fbGetOption( FB_COMPOPT_TARGET ) = FB_COMPTARGET_WIN32 ) then
			'' LLVM IR has no target triple, so tell llc which Windows
			'' object format to use instead of the host's ELF format.
			ln += "-mtriple=i686-w64-windows-gnu "
		end if
	case FB_CPUFAMILY_X86_64
		ln += "-march=x86-64 "
		if( fbGetOption( FB_COMPOPT_TARGET ) = FB_COMPTARGET_WIN32 ) then
			ln += "-mtriple=x86_64-w64-windows-gnu "
		end if
	case FB_CPUFAMILY_ARM
		if( fbcLinuxPlatformGetArmLlvmTargetTriple( llvmtargettriple ) ) then
			ln += "-mtriple=" + llvmtargettriple + " "
		else
			ln += "-march=arm "
		end if
	case FB_CPUFAMILY_AARCH64
		'' llc selects a target backend here, unlike GCC's instruction
		'' baseline option. Its 64-bit ARM backend is named aarch64.
		ln += "-march=aarch64 "
	case FB_CPUFAMILY_PPC
		ln += "-mcpu=powerpc "
	case FB_CPUFAMILY_PPC64
		ln += "-mcpu=powerpc64 "
	case FB_CPUFAMILY_PPC64LE
		ln += "-mcpu=powerpc64le "
	end select

	if( fbGetOption( FB_COMPOPT_PIC ) ) then
		ln += "-relocation-model=pic "
	end if

	ln += "-O" + str( fbGetOption( FB_COMPOPT_OPTIMIZELEVEL ) ) + " "

	select case( fbGetCpuFamily( ) )
	case FB_CPUFAMILY_X86, FB_CPUFAMILY_X86_64
		if( fbGetOption( FB_COMPOPT_ASMSYNTAX ) = FB_ASMSYNTAX_INTEL ) then
			ln += "--x86-asm-syntax=intel "
		end if
	end select
end sub

private function hCompileStage2Module( byref module as FBCIOFILE ) as integer
	dim as string ln, asmfile
	dim as integer directtoobj = hCompileStage2DirectlyToObj( )

	if( directtoobj ) then
		asmfile = *module.objfile
	else
		asmfile = hFinalAsmName( *module.objfile )
	end if

	'' Clean up stage 2 output (the final .asm for -gen gcc/llvm) unless
	'' -RR was given.
	if( (not fbc.keepfinalasm) and _
		((directtoobj = FALSE) or _
		(not fbc.keepobj)) ) then
		fbcAddTemp( asmfile )
	end if

	dim as FBCTOOL tool
	dim as string action
	select case fbGetOption( FB_COMPOPT_BACKEND )
	case FB_BACKEND_GCC, FB_BACKEND_CLANG
		action = "compiling C"
		if( fbGetOption( FB_COMPOPT_BACKEND ) = FB_BACKEND_CLANG ) then
			tool = FBCTOOL_CLANG
		elseif( fbGetOption( FB_COMPOPT_TARGET ) = FB_COMPTARGET_JS ) then
			tool = FBCTOOL_EMCC
		else
			tool = FBCTOOL_GCC
		end if
		hAddCCompilerOptions( ln, module, directtoobj )
	case FB_BACKEND_LLVM
		action = "compiling LLVM IR"
		tool = FBCTOOL_LLC
		hAddLlvmOptions( ln, directtoobj )
	case else
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return FALSE
	end select

	'' hCompileBas() records the stage-one name before parsing.  Reusing it is
	'' required when a source-level #cmdline changes temporary-file retention.
	ln += """" + module.asmfile + """ "
	ln += "-o """ + asmfile + """"
	ln += fbc.extopt.gcc

	return fbcRunBin( action, tool, ln )
end function

sub fbcDriverCompileStage2Modules( )
	dim as FBCIOFILE ptr module = listGetHead( @fbc.modules )
	while( module )
		if( hCompileStage2Module( *module ) = FALSE ) then
			fbcEnd( 1 )
		end if
		module = listGetNext( module )
	wend
	'' The icon is a generated BASIC module. Finish its C or LLVM stage
	'' before the driver's -rr stop, just like the user's source files.
	if( len( fbc.xpm.srcfile ) > 0 ) then
		if( hCompileStage2Module( fbc.xpm ) = FALSE ) then fbcEnd( 1 )
	end if
end sub

'' -------------------------------------------------------------------------
'' Assembly and resource compilation
'' -------------------------------------------------------------------------

private function hAssembleModule( byref module as FBCIOFILE ) as integer
	dim as string ln

	dim as FBCTOOL assembler = FBCTOOL_NONE

	if( hCompileStage2DirectlyToObj( ) ) then
		return TRUE
	end if

#ifdef ENABLE_STANDALONE
	if( assembler = FBCTOOL_NONE ) then
		if( fbGetOption( FB_COMPOPT_BACKEND ) = FB_BACKEND_CLANG ) then
			assembler = FBCTOOL_CLANG
		end if
	end if
#endif

	'' LLVM's Windows assembly can contain unwind directives or unique ctor
	'' sections unavailable in GNU as. Use the producer's integrated assembler.
	if( ((fbGetOption( FB_COMPOPT_BACKEND ) = FB_BACKEND_CLANG) or _
	     (fbGetOption( FB_COMPOPT_BACKEND ) = FB_BACKEND_LLVM)) and _
	    (fbGetOption( FB_COMPOPT_TARGET ) = FB_COMPTARGET_WIN32) ) then
		assembler = FBCTOOL_CLANG
	end if

	if( assembler = FBCTOOL_NONE ) then
		select case fbGetOption( FB_COMPOPT_TARGET )
		case FB_COMPTARGET_ANDROID
			'' Current NDK toolchains are clang/LLVM based and do not provide
			'' the old GNU as driver expected by the generic Unix path.
			assembler = FBCTOOL_CLANG
		case FB_COMPTARGET_JS
			'' We will skip assemble stage, since it is
			'' already performed by Emscripten
			'' to re-enable assembly, change to FBCTOOL_EMAS
			assembler = FBCTOOL_NONE
		case else
			'' Some targets require the compiler driver to apply its assembler
			'' specs and platform architecture options.
			if( fbcPlatformUsesCompilerDriverAssembler( ) ) then
				assembler = FBCTOOL_GCC
			else
				assembler = FBCTOOL_AS
			end if
		end select
	end if

	'' Still no assembler selected? Then we are skipping the assembly
	'' and letting the ccompiler generate the object file directly
	if( assembler = FBCTOOL_NONE ) then
		return TRUE
	end if

	select case assembler
	case FBCTOOL_CLANG
		ln += fbcDriverGetClangTargetOption( )
		ln += "-x assembler -c "
		select case( fbGetCpuFamily( ) )
		case FB_CPUFAMILY_X86, FB_CPUFAMILY_X86_64
			if( fbGetOption( FB_COMPOPT_ASMSYNTAX ) = FB_ASMSYNTAX_INTEL ) then
				ln += "-masm=intel "
			end if
		end select
	case FBCTOOL_GCC
		'' The compiler uses an .asm suffix for all stage-two assembly.  GCC
		'' does not infer GNU assembly input from that suffix, so name it.
		ln += "-x assembler -c "
		fbcPlatformAddAssemblerOptions( ln )
	case else
		select case( fbGetCpuFamily( ) )
		case FB_CPUFAMILY_X86
			if (fbGetOption( FB_COMPOPT_TARGET ) = FB_COMPTARGET_DARWIN) then
				ln += "-arch i386 "
			else
				ln += "--32 "
			endif
		case FB_CPUFAMILY_X86_64
			if (fbGetOption( FB_COMPOPT_TARGET ) = FB_COMPTARGET_DARWIN) then
				ln += "-arch x86_64 "
			else
				ln += "--64 "
			endif
		end select

		if( fbGetOption( FB_COMPOPT_DEBUGINFO ) = FALSE ) then
			if (fbGetOption( FB_COMPOPT_TARGET ) <> FB_COMPTARGET_DARWIN) then
				if( fbGetOption( FB_COMPOPT_TARGET ) <> FB_COMPTARGET_JS ) then
					ln += "--strip-local-absolute "
				end if
			endif
		end if
	end select

	fbcDarwinPlatformAddAssemblerOptions( ln )

	'' GAS consumes the first-stage assembly directly.  Reuse the name chosen
	'' before parsing, because invocation-private object names already contain
	'' the temporary tag and recomputing a stage-two name would append it again.
	'' Other backends create a second-stage assembly file which is the input to
	'' the assembler, so they must retain the traditional stage-two lookup.
	if( (fbGetOption( FB_COMPOPT_BACKEND ) = FB_BACKEND_GAS) or _
		(fbGetOption( FB_COMPOPT_BACKEND ) = FB_BACKEND_GAS64) ) then
		ln += """" + module.asmfile + """ "
	else
		ln += """" + hFinalAsmName( *module.objfile ) + """ "
	end if
	ln += "-o """ + *module.objfile + """"
	ln += fbc.extopt.gas

	if( fbcRunBin( "assembling", assembler, ln ) = FALSE ) then
		return FALSE
	end if

	'' Clean up the .o if -C wasn't given
	if( fbc.keepobj = FALSE ) then
		fbcAddTemp( *module.objfile )
	end if

	return TRUE
end function

sub fbcDriverAssembleModules( )
	dim as FBCIOFILE ptr module = listGetHead( @fbc.modules )
	while( module )
		if( hAssembleModule( *module ) = FALSE ) then
			fbcEnd( 1 )
		end if
		module = listGetNext( module )
	wend
end sub

private function hAssembleRc( byref rc as FBCIOFILE ) as integer
	if( rc.objfile = NULL ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		return FALSE
	end if
	'' Only a successfully installed object belongs to this invocation.
	'' A failed resource compiler can leave its output absent or incomplete.
	dim as FBCSTAGEDFILE staged
	if( fbcDriverStageOutput( staged, *rc.objfile ) = FALSE ) then return FALSE
	dim as integer produced = FALSE
#ifdef ENABLE_GORC
	'' GoRC requires the .obj extension, even when the requested file
	'' ends in .o. Only its private output name needs to change.
	if( hGetFileExt( staged.filename ) <> "obj" ) then staged.filename += ".obj"
	dim as string ln = "/ni /nw /o "
	if( fbGetCpuFamily( ) = FB_CPUFAMILY_X86_64 ) then
		ln += "/machine X64 "
	end if
	ln += "/fo " + QUOTE + staged.filename + QUOTE + " " + QUOTE + rc.srcfile + QUOTE

	'' The driver runs one tool at a time. Restore INCLUDE even if GoRC
	'' fails, including the case where the caller had no INCLUDE setting.
	dim as string oldinclude = environ( "INCLUDE" )
	var headers = fbc.incpath + FB_HOST_PATHDIV + "win" + FB_HOST_PATHDIV + "rc"
	if( setenviron( "INCLUDE=" + headers ) = 0 ) then
		produced = fbcRunBin( "compiling rc", FBCTOOL_GORC, ln )
		if( setenviron( "INCLUDE=" + oldinclude ) <> 0 ) then
			errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
			produced = FALSE
		end if
	else
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
	end if
#else
	'' windres uses GCC to preprocess the .rc in the original directory.
	dim as string ln = "--output-format=coff --include-dir=. "
	ln += QUOTE + rc.srcfile + QUOTE + " " + QUOTE + staged.filename + QUOTE
	produced = fbcRunBin( "compiling rc", FBCTOOL_WINDRES, ln )
#endif
	if( fbcDriverFinishOutput( staged, produced ) = FALSE ) then return FALSE
	if( fbc.keepobj = FALSE ) then fbcAddTemp( *rc.objfile )
	return TRUE
end function

sub fbcDriverAssembleRcs( )
	'' Compile .rc/.res files
	dim as FBCIOFILE ptr rc = listGetHead( @fbc.rcs )
	while( rc )
		if( hAssembleRc( *rc ) = FALSE ) then
			fbcEnd( 1 )
		end if
		rc = listGetNext( rc )
	wend
end sub

sub fbcDriverAssembleXpm( )
	if( len( fbc.xpm.srcfile ) > 0 ) then
		if( hAssembleModule( fbc.xpm ) = FALSE ) then
			fbcEnd( 1 )
		end if
	end if
end sub

'' -------------------------------------------------------------------------
'' Archives and compiler metadata
'' -------------------------------------------------------------------------

private function hGetFbctinfAnchorName( ) as string
	'' FNV-1a over the bytes of the output name. Truncate each product
	'' to 32 bits so host word size cannot change a Darwin archive symbol.
	const FNV_OFFSET = 2166136261ull
	const FNV_PRIME = 16777619ull
	const FNV_MASK = &hFFFFFFFFull
	const HASH_DIGITS = sizeof( ulong ) * 2
	dim as ulongint hash = FNV_OFFSET

	for i as integer = 1 to len( fbc.outname )
		hash xor= asc( fbc.outname, i )
		hash *= FNV_PRIME
		hash and= FNV_MASK
	next

	return "__fb_ctinf_anchor_" + lcase( hex( hash, HASH_DIGITS ) )
end function

private function hCompileFbctinf( byref archiveobjfile as string ) as integer
	dim as FBCIOFILE fbctinf
	dim as string objfile, code

	'' Compile an empty .bas into the fbctinf object file
	'' (it will contain only objinfo)
	if( (fbc.keepasm = FALSE) and (fbc.keepfinalasm = FALSE) ) then
		if( fbcDriverCreateFbctinfDirectory( ) = FALSE ) then
			return FALSE
		end if
		fbctinf.srcfile = fbc.fbctinfdir + FB_HOST_PATHDIV + FB_INFOSEC_BASNAME
		objfile = fbc.fbctinfdir + FB_HOST_PATHDIV + FB_INFOSEC_OBJNAME
	else
		'' Preserve the historical names when the user requested intermediates.
		fbctinf.srcfile = FB_INFOSEC_BASNAME
		objfile = FB_INFOSEC_OBJNAME
	end if
	fbctinf.objfile = @objfile

	if( fbc.verbose ) then
		print "creating: ", fbctinf.srcfile
	end if

	if( fbGetOption( FB_COMPOPT_TARGET ) = FB_COMPTARGET_DARWIN ) then
		''
		'' Apple ar/ranlib warns about archive members with no symbols.
		'' The objinfo member is intentionally metadata-only, so add a
		'' unique, unreferenced symbol to keep Darwin archives quiet.
		''
		code = "sub " + hGetFbctinfAnchorName( ) + "()" + NEWLINE + "end sub" + NEWLINE
	end if
	if( fbcDriverWriteTemp( fbctinf.srcfile, code ) = FALSE ) then return FALSE

	archiveobjfile = objfile
	hCompileBas( fbctinf, FALSE, TRUE, -1 )
	'' A direct-to-object backend skips the assembler. Its compile status
	'' is the only indication that the metadata object was produced.
	var backend = fbGetOption( FB_COMPOPT_BACKEND )
	if( (backend <> FB_BACKEND_GAS) andalso (backend <> FB_BACKEND_GAS64) ) then
		if( hCompileStage2Module( fbctinf ) = FALSE ) then return FALSE
	end if
	return hAssembleModule( fbctinf )
end function

function fbcDriverArchiveFiles( ) as integer
	fbcDriverSetOutName( )

	dim as string ln

	if( fbGetOption( FB_COMPOPT_OBJINFO ) and _
		(fbGetOption( FB_COMPOPT_TARGET ) <> FB_COMPTARGET_JS) and _
		((not fbIsCrossComp( )) or (fbGetOption( FB_COMPOPT_TARGET ) = FB_COMPTARGET_AMIGA)) ) then
		dim as string archiveobjfile
		dim as integer compiled = hCompileFbctinf( archiveobjfile )
		if( len( archiveobjfile ) > 0 ) then
			'' Also remove a partial object left by a failed assembler.
			fbcAddTemp( archiveobjfile )
		end if
		if( compiled = FALSE ) then return FALSE

		'' The objinfo reader expects the metadata member first.
		ln += QUOTE + archiveobjfile + QUOTE + " "
	end if

	dim as FBCSTAGEDFILE staged
	if( fbcDriverStageOutput( staged, fbc.outname ) = FALSE ) then return FALSE
	ln = "-rsc " + QUOTE + staged.filename + QUOTE + " " + ln

	dim as DZSTRING objects
	DZstrZero( objects )
	dim as string ptr objfile = listGetHead( @fbc.objlist )
	while( objfile )
		DZstrConcatAssign( objects, """" + *objfile + """ " )
		objfile = listGetNext( objfile )
	wend
	if( objects.data <> NULL ) then
		ln += *objects.data
	end if
	DZstrAllocate( objects, 0 )

	var ar = FBCTOOL_AR
	if( fbGetOption( FB_COMPOPT_TARGET ) = FB_COMPTARGET_JS ) then
		ar = FBCTOOL_EMAR
	end if

'' See comment in fbcDriverLinkFiles about command line lengths
#if defined( __FB_WIN32__ ) or defined( __FB_DOS__ )
	dim as integer toolnamelen = len( fbctoolTB( ar ).name ) + len( ".exe" )
	if( (fbGetOption( FB_COMPOPT_TARGET ) = FB_COMPTARGET_DOS) orelse _
	    fbcDriverExceedsCommandLimit( toolnamelen, ln ) ) then
		if( fbcDriverPutLdArgsIntoFile( ln ) = FALSE ) then
			return fbcDriverFinishOutput( staged, FALSE )
		end if
	end if
#endif

	'' ar can write several members before reporting a bad input. Publish
	'' only the complete archive, keeping any previous library on failure.
	return fbcDriverFinishOutput( staged, fbcRunBin( "archiving", ar, ln ) )
end function

'' end of driver/fbc-compile.bas
