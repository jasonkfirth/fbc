/'
    Project: FreeBASIC test suite
    ----------------------------

    File: shell-child-mode.bi

    Purpose:

        Provide a controlled child-process mode for the fbctests SHELL
        regression.  The fbc-tests executable can relaunch itself with this
        mode instead of depending on an external command or utility.

    Responsibilities:

        - validate the marker path and quoted test arguments
        - delay before writing a completion marker so the parent can verify
          that SHELL waits for its child
        - return the requested child exit status

    This file intentionally does NOT contain:

        - the parent SHELL invocation or its platform-specific expectations
        - an interactive shell or external test program
'/

Function fbctests_shell_child_mode() As Integer

	Const SHELL_CHILD_SWITCH = "--fbc-shell-child"
	Const SHELL_CHILD_SUCCESS = "success"
	Const SHELL_CHILD_FAILURE = "failure"

	If Command(1) <> SHELL_CHILD_SWITCH Then Return 0
	If Command(2) = "" Then End 91
	If Command(3) <> "two words" Then End 92
	If Command(4) <> SHELL_CHILD_SUCCESS AndAlso _
	   Command(4) <> SHELL_CHILD_FAILURE Then End 94

	#if defined( __FB_RISCOS__ )
	'' Tiko redirects a native Run child into its build log.
	Print "SHELL_CHILD_OUTPUT:" & Command( 4 )
	#endif

	'' The parent checks for the marker immediately after SHELL returns.
	'' Keeping the delay before the write catches launchers that return while
	'' the child process is still running.
	Sleep 250

	Dim As Integer marker_file = FreeFile()
	If Open(Command(2) For Output As #marker_file) <> 0 Then End 95
	Print #marker_file, "SHELL_CHILD_COMPLETED:" & Command( 4 )
	Close #marker_file

	If Command(4) = SHELL_CHILD_FAILURE Then End 23
	End 0

End Function


/' end of shell-child-mode.bi '/
