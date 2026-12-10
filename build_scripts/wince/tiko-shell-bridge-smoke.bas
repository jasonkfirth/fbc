' FreeBASIC Windows CE bridge launch smoke
#lang "fb"

Dim As String compilerPath = _
    Chr(92) & "Storage Card" & Chr(92) & _
    "tiko-refresh-20261206" & Chr(92) & _
    "Tiko" & Chr(92) & "tools" & Chr(92) & "tiko-fbc-bridge.exe"
Dim As String commandText = Chr(34) & compilerPath & Chr(34) & _
    " -version"
Dim As Integer shellResult = Shell(commandText)
Dim As Integer resultFile = FreeFile
Dim As String resultText = "SHELL_RESULT=" & LTrim(Str(shellResult))

If Open( _
    Chr(92) & "Storage Card" & Chr(92) & _
    "tiko-refresh-20261206" & Chr(92) & "shell-bridge-result.txt" _
    For Output As #resultFile _
) = 0 Then
    Print #resultFile, resultText
    Close #resultFile
End If

End 0

' end of tiko-shell-bridge-smoke.bas
