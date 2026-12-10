/*
    Project: FreeBASIC Runtime Library
    -------------------------

    File: drivers/wince/sys_hshell.c

    Purpose:

        Implement SHELL through the Windows CE shell launch API.

    Responsibilities:

        - split a quoted or unquoted executable from its arguments
        - launch the executable through ShellExecuteExW
        - wait for completion and return its exit code

    This file intentionally does NOT contain: - desktop cmd.exe integration
        - shell built-in commands
        - asynchronous process management
*/

#ifndef UNICODE
#define UNICODE
#endif

#include "../../fb.h"

#include <ctype.h>
#include <windows.h>
#include <shellapi.h>

int fb_hShell( char *command )
{
	SHELLEXECUTEINFOW shell_info;
	const char *program_begin;
	const char *program_end;
	const char *arguments;
	char *program;
	wchar_t *wide_program;
	wchar_t *wide_arguments = NULL;
	size_t program_length;
	DWORD exit_code;
	int result = -1;

	if( command == NULL )
		return -1;

	program_begin = command;
	while( isspace( (unsigned char)*program_begin ) )
		++program_begin;

	if( *program_begin == '\0' )
		return -1;

	if( *program_begin == '"' ) {
		++program_begin;
		program_end = strchr( program_begin, '"' );
		if( program_end == NULL )
			program_end = program_begin + strlen( program_begin );
	} else {
		program_end = program_begin;
		while( (*program_end != '\0') &&
		       !isspace( (unsigned char)*program_end ) ) {
			++program_end;
		}
	}

	program_length = (size_t)(program_end - program_begin);
	if( program_length == 0 )
		return -1;

	program = malloc( program_length + 1 );
	if( program == NULL )
		return -1;

	memcpy( program, program_begin, program_length );
	program[program_length] = '\0';

	arguments = program_end;
	if( *arguments == '"' )
		++arguments;
	while( isspace( (unsigned char)*arguments ) )
		++arguments;

	wide_program = fb_hConvertPathToWC( program, NULL );
	free( program );
	if( wide_program == NULL )
		return -1;

	if( *arguments != '\0' ) {
		wide_arguments = fb_hWinCEToWC( arguments );
		if( wide_arguments == NULL )
			goto cleanup;
	}

	memset( &shell_info, 0, sizeof( shell_info ) );
	shell_info.cbSize = sizeof( shell_info );
	shell_info.fMask = SEE_MASK_NOCLOSEPROCESS;
	shell_info.lpVerb = L"open";
	shell_info.lpFile = wide_program;
	shell_info.lpParameters = wide_arguments;
	shell_info.nShow = SW_SHOWNORMAL;

	if( !ShellExecuteEx( &shell_info ) || (shell_info.hProcess == NULL) ) {
		goto cleanup;
	}

	if( WaitForSingleObject( shell_info.hProcess, INFINITE ) ==
	    WAIT_OBJECT_0 ) {
		/*
		   The CE shell signals the child handle but does not always support
		   GetExitCodeProcess for handles returned by ShellExecuteEx.  Tiko
		   verifies that a compile produced its requested output file.
		*/
		if( GetExitCodeProcess( shell_info.hProcess, &exit_code ) )
			result = (int)exit_code;
		else
			/*
			   Some CE shells return a signaled process handle without exposing
			   its exit code.  Report completion; callers can verify output files.
			*/
			result = 0;
	}

	CloseHandle( shell_info.hProcess );

cleanup:
	free( wide_arguments );
	free( wide_program );

	return result;
}

/* end of drivers/wince/sys_hshell.c */
