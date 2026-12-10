/'
    Project: FreeBASIC Windows CE tests
    ---------------------------------

    File: console-host-probe.bas

    Purpose:

        Check whether the current Windows CE image contains a command-window
        host and whether that host can display a batch program's output.

    Responsibilities:

        - locate the optional Windows CE Console Window component
        - launch a small batch file through ShellExecuteEx
        - leave a result marker in CERF's shared storage for the host runner

    This file intentionally does NOT contain:

        - FreeBASIC compiler invocation
        - the Tiko editor or gfxlib2 window driver
        - assumptions that every Windows CE image has cmd.exe
'/ 

#lang "fb"
#cmdline "-s gui"

#include once "win/shellapi.bi"

Const WINCE_CONSOLE_PATH As String = _
    Chr(92) & "Windows" & Chr(92) & "cmd.exe"
Const WINCE_PROBE_SCRIPT As String = _
    Chr(92) & "Storage Card" & Chr(92) & "tiko-console-probe.bat"
Const WINCE_PROBE_RESULT As String = _
    Chr(92) & "Storage Card" & Chr(92) & "tiko-console-probe.txt"
Const WINCE_TIKO_OUTPUT_DIRECTORY As String = _
    Chr(92) & "Storage Card" & Chr(92) & _
    "tiko-refresh-20261206" & Chr(92) & "Tiko"

Dim As Integer fileNumber = FreeFile
Dim As Integer shellResult
Dim As Integer resultFile
Dim As String resultText
Dim As String commandText
Dim As WString * 260 commandPath
Dim As WString * 260 workingDirectory
Dim As WString * 4096 commandParameters
Dim As SHELLEXECUTEINFOW shellInfo

resultText = "CMD_MISSING"
fileNumber = FreeFile
If Open(WINCE_CONSOLE_PATH For Binary Access Read As #fileNumber) = 0 Then
    Close #fileNumber

    resultFile = FreeFile
    If Open(WINCE_PROBE_SCRIPT For Output As #resultFile) = 0 Then
        Print #resultFile, "@echo off"
        Print #resultFile, "echo Starting the Tiko console smoke program"
        Print #resultFile, Chr(34) & WINCE_TIKO_OUTPUT_DIRECTORY & _
            Chr(92) & "untitled_tiko.exe" & Chr(34)
        Close #resultFile

        commandPath = WINCE_CONSOLE_PATH
        workingDirectory = Chr(92) & "Storage Card"
        commandText = "/k " & Chr(34) & WINCE_PROBE_SCRIPT & Chr(34)
        commandParameters = commandText
        With shellInfo
            .cbSize = Len(SHELLEXECUTEINFOW)
            .fMask = 0
            .hwnd = 0
            .lpVerb = 0
            .lpFile = @commandPath
            .lpParameters = @commandParameters
            .lpDirectory = @workingDirectory
            .nShow = SW_SHOWNORMAL
            .hInstApp = 0
        End With

        shellResult = ShellExecuteEx(@shellInfo)
        If shellResult <> 0 Then
            resultText = "CMD_STARTED"
        Else
            resultText = "CMD_START_FAILED"
        End If
        Sleep 5000
    Else
        resultText = "SHARE_WRITE_FAILED"
    End If
End If

resultFile = FreeFile
If Open(WINCE_PROBE_RESULT For Output As #resultFile) = 0 Then
    Print #resultFile, resultText
    Close #resultFile
End If

End

/' end of console-host-probe.bas '/
