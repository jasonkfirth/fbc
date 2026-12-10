/'
    Project: Tiko Windows CE F5 qualification
    -----------------------------------------

    File: tiko-f5-console-smoke.bas

    Purpose:

        Provide the console program entered in the blank CE editor test.

    Responsibilities:

        - write a deterministic marker after F5 launches the program
        - print visible text for the CE Console Window check

    This file intentionally does NOT contain:

        - Tiko or compiler installation logic
        - the graphical F5 test case
'/

#lang "fb"

Const RESULT_PATH As String = _
    "\Storage Card\tiko-refresh-20261206\console-result.txt"

Dim As Integer resultFile = FreeFile
If Open(RESULT_PATH For Output As #resultFile) <> 0 Then End 91
Print #resultFile, "TIKO_WINCE_CONSOLE_F5_OK"
Close #resultFile

Print "Tiko console F5 program is running."
Sleep 30000
End 0

/' end of tiko-f5-console-smoke.bas '/
