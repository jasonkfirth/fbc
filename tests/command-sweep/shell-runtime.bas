/'
    Project: FreeBASIC runtime tests
    -------------------------------

    File: shell-runtime.bas

    Purpose:

        Exercise command-backed SHELL with the executable, quoting, waiting,
        and status patterns used by Tiko F5 builds.

    Responsibilities:

        - relaunch the fbctests executable through SHELL
        - preserve quoted executable and marker paths plus a spaced argument
        - verify that SHELL waits for the child to publish its result
        - check failure status on targets that expose child exit codes
        - adapt the child command to each target's native command syntax

    The shared suite runs on platforms that relaunch programs through their
    SHELL runtime. RISC OS uses Wimp_StartTask and OS_CLI for Tiko's F5 path;
    tests/riscos/shell.bas checks that native command sequence separately.

    This file intentionally does NOT contain:

        - shell built-ins such as directory changes or output redirection
        - GUI or console-window assertions
        - target-specific SHELL implementations or GUI assertions
'/

#include once "file.bi"
#include once "fbcunit.bi"

/'
    RISC OS has a different F5 launch contract from the portable SHELL route
    tested below. Its Obey, Run, redirection, and TaskWindow sequence is tested
    in riscos/shell.bas so the native route stays part of fbctests.
'/

#if not defined( __FB_JS__ ) and not defined( __FB_WII__ ) and _
    not defined( __FB_XBOX__ ) and not defined( __FB_IOS__ ) and _
    not defined( __FB_NUTTX__ ) and not defined( __FB_RISCOS__ )

SUITE( fbc_tests.command_sweep.shell_runtime )

Private Function quote_shell_argument( _
	ByRef argument As Const String _
) As String

	#if defined( __FB_AMIGA__ ) or defined( __FB_AROS__ ) or _
	    defined( __FB_DOS__ ) or defined( __FB_RISCOS__ ) or _
	    defined( __FB_WIN32__ ) or defined( __FB_WINCE__ )
	If InStr( argument, Chr( 34 ) ) <> 0 Then Return ""
	Return Chr( 34 ) & argument & Chr( 34 )
	#else
	Dim As String quoted_argument = Chr( 39 )
	For char_position As Integer = 1 To Len( argument )
		If Mid( argument, char_position, 1 ) = Chr( 39 ) Then
			quoted_argument &= Chr( 39 ) & Chr( 92 ) & Chr( 39 ) & Chr( 39 )
		Else
			quoted_argument &= Mid( argument, char_position, 1 )
		End If
	Next char_position
	Return quoted_argument & Chr( 39 )
	#endif

End Function


Private Function shell_child_command( _
	ByRef marker_path As Const String, ByRef child_mode As Const String _
) As String

	Const CHILD_SWITCH = "--fbc-shell-child"
	Dim As String executable_path = Command( 0 )
	Dim As String quoted_executable = quote_shell_argument( executable_path )
	Dim As String quoted_switch = quote_shell_argument( CHILD_SWITCH )
	Dim As String quoted_marker = quote_shell_argument( marker_path )
	Dim As String quoted_spaced_argument = quote_shell_argument( "two words" )
	#if defined( __FB_AMIGA__ )
	'' Execute runs a command file synchronously, which lets this test verify
	'' child completion instead of only verifying that Run started a process.
	Dim As String child_script = "C:FBSHELL.CMD"
	Dim As Integer script_file = FreeFile()
	If quoted_executable = "" OrElse quoted_switch = "" OrElse _
	   quoted_marker = "" OrElse quoted_spaced_argument = "" Then Return ""
	If Open( child_script For Output As #script_file ) <> 0 Then Return ""
	Print #script_file, quoted_executable & " " & quoted_switch & " " & _
		quoted_marker & " " & quoted_spaced_argument & " " & child_mode
	Close #script_file
	Return "C:Execute " & child_script
	#endif

	If executable_path = "" OrElse quoted_executable = "" OrElse _
	   quoted_switch = "" OrElse quoted_marker = "" OrElse _
	   quoted_spaced_argument = "" Then Return ""

	Dim As String command_line = quoted_executable & " " & quoted_switch & " " & quoted_marker & _
		" " & quoted_spaced_argument & " " & child_mode
	#if defined( __FB_WIN32__ ) and not defined( __FB_WINCE__ )
	'' The desktop runtime calls system(). With multiple quoted arguments,
	'' cmd /c removes the outer pair before parsing the executable and arguments.
	command_line = Chr( 34 ) & command_line & Chr( 34 )
	#endif
	Return command_line

End Function


Private Function shell_child_marker_path() As String

#if defined( __FB_WINCE__ )
	'' CERF's shared storage is writable and remains rooted even when a child
	'' process does not inherit the fbctests runner's current directory.
	Return "\Storage Card\fbc SHELL child marker.tmp"
#elseif defined( __FB_DOS__ )
	'' Use an 8.3 name on DOS filesystems without long-name support.
	Return "FBSHELL.TMP"
#elseif defined( __FB_AMIGA__ )
	'' Exercise quoted paths with spaces through AmigaDOS Execute.
	Return "C:FBSHELL marker.tmp"
#else
	Return "fbc SHELL child marker.tmp"
#endif

End Function


Private Sub remove_shell_child_marker( ByRef marker_path As Const String )

	If Dir( marker_path ) <> "" Then Kill marker_path
End Sub

Private Sub remove_shell_child_script()
#if defined( __FB_AMIGA__ )
	If Dir( "C:FBSHELL.CMD" ) <> "" Then Kill "C:FBSHELL.CMD"
#endif
End Sub


Private Sub check_shell_child_marker( _
	ByRef marker_path As Const String, ByRef expected_mode As Const String _
)

	Dim As Integer marker_file = FreeFile()
	Dim As String marker_text

	If Open( marker_path For Input As #marker_file ) <> 0 Then
		CU_ASSERT_TRUE( false )
		Exit Sub
	End If

	Line Input #marker_file, marker_text
	Close #marker_file
	CU_ASSERT_EQUAL( marker_text, "SHELL_CHILD_COMPLETED:" & expected_mode )

End Sub


TEST( shell_waits_and_preserves_quoted_arguments )
	Dim As String marker_path = shell_child_marker_path()
	Dim As String shell_command = shell_child_command( marker_path, "success" )
	Dim As Integer shell_result

	#if defined( __FB_WINCE__ )
	CU_ASSERT( InStr( Command( 0 ), " " ) <> 0 )
	#endif
	CU_ASSERT( shell_command <> "" )
	If shell_command = "" Then Exit Sub

	remove_shell_child_marker( marker_path )
	shell_result = Shell( shell_command )
	CU_ASSERT_EQUAL( shell_result, 0 )
	CU_ASSERT( Dir( marker_path ) <> "" )
	If Dir( marker_path ) <> "" Then _
		check_shell_child_marker( marker_path, "success" )
	remove_shell_child_marker( marker_path )
	remove_shell_child_script()
END_TEST


TEST( shell_reports_nonzero_child_status )
	Dim As String marker_path = shell_child_marker_path()
	Dim As String shell_command = shell_child_command( marker_path, "failure" )
	Dim As Integer shell_result

	CU_ASSERT( shell_command <> "" )
	If shell_command = "" Then Exit Sub

	remove_shell_child_marker( marker_path )
	shell_result = Shell( shell_command )
#if defined( __FB_WINCE__ )
	'' Some CE ShellExecuteEx handles signal completion without exposing the
	'' child exit code. When it is exposed, preserve the child's 23 status.
	CU_ASSERT( shell_result = 0 OrElse shell_result = 23 )
#else
	CU_ASSERT( shell_result <> 0 )
#endif
	CU_ASSERT( Dir( marker_path ) <> "" )
	If Dir( marker_path ) <> "" Then _
		check_shell_child_marker( marker_path, "failure" )
	remove_shell_child_marker( marker_path )
	remove_shell_child_script()
END_TEST


#if defined( __FB_WINCE__ )
TEST( shell_reports_a_missing_executable )
	Dim As String missing_executable = _
		"\Storage Card\fbc SHELL missing executable.exe"
	Dim As String shell_command = quote_shell_argument( missing_executable )

	CU_ASSERT_EQUAL( Shell( shell_command ), -1 )
END_TEST
#endif

END_SUITE

#endif

/' end of shell-runtime.bas '/
