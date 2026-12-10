'' FreeBASIC RISC OS fbctest
'' --------------------------
''
'' File: riscos/shell.bas
''
'' Purpose:
''
''     Check the native RISC OS command sequence used by Tiko's F5 build and
''     run paths, alongside the shared SHELL runtime tests for other targets.
''
'' Responsibilities:
''
''     - verify quoted Obey paths and CLI redirection
''     - launch a TaskWindow or a direct Obey task through Wimp_StartTask
''     - verify child arguments, completion, output, and Sys$ReturnCode
''
'' This file intentionally does NOT contain:
''
''     - emulator setup or desktop startup
''     - shell behavior for other operating systems
''

#include once "file.bi"
#include "fbcunit.bi"

Declare Function riscosify_std CDecl Alias "__riscosify_std" ( _
	ByVal path As ZString Ptr, ByVal create_directory As Long, _
	ByVal native_path As ZString Ptr, ByVal capacity As UInteger, _
	ByVal file_type As Any Ptr _
) As ZString Ptr

Type riscos_swi_registers
	r(0 To 9) As Integer
End Type

Declare Function riscos_kernel_swi CDecl Alias "_kernel_swi" ( _
	ByVal swi_number As Integer, _
	ByVal input_registers As riscos_swi_registers Ptr, _
	ByVal output_registers As riscos_swi_registers Ptr _
) As Any Ptr

Declare Sub riscos_stop_ticker CDecl Alias "__pthread_stop_ticker" ()
Declare Sub riscos_start_ticker CDecl Alias "__pthread_start_ticker" ()

Private Function native_cli_path( ByRef path As Const String ) As String
	Dim As ZString * 4096 native_path
	If riscosify_std( Cast( ZString Ptr, StrPtr( path ) ), 0, @native_path, _
		SizeOf( native_path ), 0 ) = 0 Then Return ""
	Return native_path
End Function

Private Function quote_cli_argument( ByRef argument As Const String ) As String
	If argument = "" OrElse InStr( argument, Chr( 34 ) ) <> 0 Then Return ""
	Return Chr( 34 ) & argument & Chr( 34 )
End Function

Private Sub remove_if_present( ByRef path As Const String )
	If FileExists( path ) <> 0 Then Kill path
End Sub

Private Sub check_wimp_start_child( _
	ByRef child_mode As Const String, ByVal expected_status As Integer, _
	ByVal show_taskwindow As Integer _
)
	'' Wimp_StartTask is SWI &400DE. Keep the wait bounded to twenty seconds.
	Const task_window_swi = &h000400de
	Const wait_attempts = 400
	Const wait_milliseconds = 50
	Const marker_path = "fbctests shell child marker"
	Dim As String script_path = "fbctests shell task " & child_mode
	Dim As String status_path = "fbctests shell task status " & child_mode
	Dim As String log_path = "fbctests shell task log " & child_mode
	Dim As String native_directory = native_cli_path( CurDir )
	Dim As String native_script_path = native_cli_path( script_path )
	Dim As String native_status_path = native_cli_path( status_path )
	Dim As String native_log_path = native_cli_path( log_path )
	Dim As String native_marker_path = native_cli_path( marker_path )
	Dim As String native_executable_path = native_cli_path( Command( 0 ) )
	Dim As String quoted_directory = quote_cli_argument( native_directory )
	Dim As String quoted_script_path = quote_cli_argument( native_script_path )
	Dim As String quoted_status_path = quote_cli_argument( native_status_path )
	Dim As String quoted_log_path = quote_cli_argument( native_log_path )
	Dim As String quoted_marker_path = quote_cli_argument( native_marker_path )
	Dim As String quoted_executable_path = quote_cli_argument( native_executable_path )
	Dim As String quoted_spaced_argument = quote_cli_argument( "two words" )
	Dim As String quoted_task_title = quote_cli_argument( "Tiko F5" )
	Dim As String command_script
	Dim As String task_command
	Dim As String marker_text
	Dim As String status_text
	Dim As String log_text
	Dim As Integer file_number
	Dim As Integer status
	Dim As Integer attempt
	Dim As riscos_swi_registers input_registers
	Dim As riscos_swi_registers output_registers
	Dim As Any Ptr swi_error

	CU_ASSERT( quoted_directory <> "" )
	CU_ASSERT( quoted_script_path <> "" )
	CU_ASSERT( quoted_status_path <> "" )
	CU_ASSERT( quoted_log_path <> "" )
	CU_ASSERT( quoted_marker_path <> "" )
	CU_ASSERT( quoted_executable_path <> "" )
	CU_ASSERT( quoted_spaced_argument <> "" )
	If show_taskwindow <> 0 Then CU_ASSERT( quoted_task_title <> "" )
	If quoted_directory = "" OrElse quoted_script_path = "" OrElse _
	   quoted_status_path = "" OrElse quoted_log_path = "" OrElse _
	   quoted_marker_path = "" OrElse quoted_executable_path = "" OrElse _
	   quoted_spaced_argument = "" OrElse _
	   (show_taskwindow <> 0 AndAlso quoted_task_title = "") Then Exit Sub

	remove_if_present( script_path )
	remove_if_present( status_path )
	remove_if_present( log_path )
	remove_if_present( marker_path )

	command_script = "Set Sys$RCLimit 2147483647" & Chr( 10 )
	If show_taskwindow = 0 Then
		'' A GUI-launched console child still needs a usable application slot.
		command_script &= "WimpSlot -min 16M" & Chr( 10 )
	End If
	command_script &= _
		"Dir " & quoted_directory & Chr( 10 ) & _
		"Run " & quoted_executable_path & " --fbc-shell-child " & _
			quoted_marker_path & " " & quoted_spaced_argument & " " & _
			child_mode & " { > " & quoted_log_path & " }" & Chr( 10 ) & _
		"Echo <Sys$ReturnCode> { > " & quoted_status_path & " }" & Chr( 10 )

	file_number = FreeFile
	status = Open( script_path For Output As #file_number )
	CU_ASSERT_EQUAL( status, 0 )
	If status <> 0 Then Goto cleanup
	Print #file_number, command_script;
	status = Close( #file_number )
	CU_ASSERT_EQUAL( status, 0 )
	If status <> 0 Then Goto cleanup

	If show_taskwindow <> 0 Then
		'' Match Tiko's visible console options. -quit lets this test close its
		'' temporary window once the child has written the result files. The
		'' 32768K slot is the same 32 MiB allocation used by Tiko's F5 TaskWindow.
		task_command = "*TaskWindow " & _
			quote_cli_argument( "Obey " & native_script_path ) & _
			" -wimpslot 32768K -name " & quoted_task_title & _
			" -ctrl -display -quit"
	Else
		'' Tiko's graphical F5 route starts the Obey task directly, without a
		'' TaskWindow. UnixLib converts spaces in native paths to hard spaces.
		task_command = "*Obey " & native_script_path
	End If
	For attempt = 0 To 9
		input_registers.r( attempt ) = 0
		output_registers.r( attempt ) = 0
	Next attempt
	input_registers.r( 0 ) = Cast( Integer, StrPtr( task_command ) )
	'' Wimp_StartTask can replace the caller's application slot. Suspend the
	'' UnixLib pthread ticker around the SWI just as Tiko does in its launcher.
	riscos_stop_ticker()
	swi_error = riscos_kernel_swi( task_window_swi, @input_registers, _
		@output_registers )
	riscos_start_ticker()
	CU_ASSERT( swi_error = 0 )
	If swi_error <> 0 Then Goto cleanup

	For attempt = 1 To wait_attempts
		If FileExists( marker_path ) <> 0 AndAlso _
		   FileExists( status_path ) <> 0 AndAlso _
		   FileExists( log_path ) <> 0 Then Exit For
		Sleep wait_milliseconds
	Next attempt

	CU_ASSERT( attempt <= wait_attempts )
	If FileExists( marker_path ) <> 0 Then
		file_number = FreeFile
		status = Open( marker_path For Input As #file_number )
		CU_ASSERT_EQUAL( status, 0 )
		If status = 0 Then
			Line Input #file_number, marker_text
			CU_ASSERT_EQUAL( Close( #file_number ), 0 )
			CU_ASSERT_EQUAL( marker_text, "SHELL_CHILD_COMPLETED:" & child_mode )
		End If
	End If
	If FileExists( status_path ) <> 0 Then
		file_number = FreeFile
		status = Open( status_path For Input As #file_number )
		CU_ASSERT_EQUAL( status, 0 )
		If status = 0 Then
			Line Input #file_number, status_text
			CU_ASSERT_EQUAL( Close( #file_number ), 0 )
			CU_ASSERT_EQUAL( Val( Trim( status_text ) ), expected_status )
		End If
	End If
	If FileExists( log_path ) <> 0 Then
		file_number = FreeFile
		status = Open( log_path For Binary Access Read As #file_number )
		CU_ASSERT_EQUAL( status, 0 )
		If status = 0 Then
			log_text = Input$( Lof( file_number ), file_number )
			CU_ASSERT_EQUAL( Close( #file_number ), 0 )
			CU_ASSERT( InStr( log_text, "SHELL_CHILD_OUTPUT:" & child_mode ) <> 0 )
		End If
	Else
		CU_ASSERT_TRUE( false )
	End If

cleanup:
	remove_if_present( script_path )
	remove_if_present( status_path )
	remove_if_present( log_path )
	remove_if_present( marker_path )
End Sub

SUITE( fbc_tests.riscos.shell_ )
	TEST( quoted_obey_command )
		const script_path = "fbctests shell obey"
		const output_path = "fbctests shell output"
		const output_marker = "FBCTESTS_RISCOS_SHELL_PASS"
		dim as string native_script_path = native_cli_path( script_path )
		dim as string native_output_path = native_cli_path( output_path )
		dim as string quoted_script_path = quote_cli_argument( native_script_path )
		dim as string quoted_output_path = quote_cli_argument( native_output_path )
		dim as integer file_number = freefile
		dim as integer status
		dim as string actual

		'' UnixLib suffix directories map BASIC-relative names to native paths.
		'' The CLI needs those converted and quoted paths for Obey and redirection.
		CU_ASSERT( quoted_script_path <> "" )
		CU_ASSERT( quoted_output_path <> "" )
		if quoted_script_path = "" or quoted_output_path = "" then exit sub
		if fileexists( script_path ) then
			CU_ASSERT_EQUAL( kill( script_path ), 0 )
		end if
		if fileexists( output_path ) then
			CU_ASSERT_EQUAL( kill( output_path ), 0 )
		end if

		status = open( script_path for output as #file_number )
		CU_ASSERT_EQUAL( status, 0 )
		if status <> 0 then exit sub

		print #file_number, "Echo " & output_marker & _
			" { > " & quoted_output_path & " }"
		CU_ASSERT_EQUAL( close( #file_number ), 0 )

		status = shell( "Obey " & quoted_script_path )
		CU_ASSERT_EQUAL( status, 0 )
		CU_ASSERT( fileexists( output_path ) <> 0 )

		if fileexists( output_path ) then
			file_number = freefile
			status = open( output_path for input as #file_number )
			CU_ASSERT_EQUAL( status, 0 )
			if status = 0 then
				line input #file_number, actual
				CU_ASSERT_EQUAL( Trim( actual ), output_marker )
				CU_ASSERT_EQUAL( close( #file_number ), 0 )
			end if
			CU_ASSERT_EQUAL( kill( output_path ), 0 )
		end if

		CU_ASSERT_EQUAL( kill( script_path ), 0 )
	END_TEST

	TEST( taskwindow_obey_runs_quoted_child_and_captures_status )
		'' This is Tiko's visible TaskWindow, Obey, Run, redirection, and
		'' return-code sequence for console programs.
		check_wimp_start_child( "success", 0, -1 )
		check_wimp_start_child( "failure", 23, -1 )
	END_TEST

	TEST( wimp_obey_runs_quoted_child_without_taskwindow )
		'' This is Tiko's graphical F5 route. It starts Obey directly, gives
		'' the application slot room, and does not request a TaskWindow.
		check_wimp_start_child( "success", 0, 0 )
		check_wimp_start_child( "failure", 23, 0 )
	END_TEST
END_SUITE

'' end of riscos/shell.bas
