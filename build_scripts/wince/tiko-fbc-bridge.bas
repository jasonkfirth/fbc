/'
    Project: Tiko Windows CE MIPS host build bridge
    -------------------------------------------------

    File: tiko-fbc-bridge.bas

    Purpose:

        Submit one Tiko MIPS F5 compiler request through the shared Storage Card.

    Responsibilities:

        - read Tiko's compiler arguments and package root
        - write a request for the host-side FreeBASIC service
        - wait for the service result and return its exit code

    This file intentionally does NOT contain:

        - FreeBASIC compiler or linker logic
        - host-side path translation or process startup
        - emulator setup or Windows CE console handling
'/

#lang "fb"

#define UNICODE
#include once "win/winbase.bi"

' Match the host bridge's maximum request size.
Const BRIDGE_ARGUMENT_LIMIT As Integer = 32768
' A 100 ms poll across this count gives the host compiler a six-minute ceiling.
Const BRIDGE_WAIT_ATTEMPTS As Integer = 3600
' Windows CE path APIs include the trailing NUL in their 260-character buffer.
Const BRIDGE_MAX_PATH As Integer = 260
Const BRIDGE_MAX_PATH_TEXT As Integer = BRIDGE_MAX_PATH - 1

Private Function bridge_JoinPath( _
    ByRef root As Const String, ByRef filename As Const String _
) As String
    If root = "" OrElse filename = "" Then Return ""
    If Right(root, 1) = Chr(92) Then Return root & filename
    Return root & Chr(92) & filename
End Function

Private Function bridge_QuoteArgument(ByRef argumentText As Const String) As String
    If InStr(argumentText, Chr(34)) <> 0 OrElse _
       InStr(argumentText, Chr(0)) <> 0 Then Return ""
    If InStr(argumentText, " ") <> 0 OrElse _
       InStr(argumentText, Chr(9)) <> 0 Then
        Return Chr(34) & argumentText & Chr(34)
    End If
    Return argumentText
End Function

Private Sub bridge_WriteResult( _
    ByRef resultPath As Const String, ByRef resultText As Const String _
)
    Dim As Integer fileNumber = FreeFile
    If Open(resultPath For Output As #fileNumber) <> 0 Then Exit Sub
    Print #fileNumber, resultText
    Close #fileNumber
End Sub

Private Function bridge_WriteRequest( _
    ByRef requestPath As Const String, _
    ByRef requestArguments As Const String _
) As Integer
    Dim As WString * BRIDGE_MAX_PATH wideRequestPath = requestPath
    Dim As String requestText = _
        "args=" & requestArguments & Chr(13) & Chr(10)
    Dim As DWORD bytesWritten
    Dim As HANDLE requestHandle = CreateFileW( _
        StrPtr(wideRequestPath), GENERIC_WRITE, FILE_SHARE_READ, NULL, _
        CREATE_NEW, FILE_ATTRIBUTE_NORMAL, NULL _
    )

    If requestHandle = INVALID_HANDLE_VALUE Then Return 0
    If WriteFile( _
        requestHandle, StrPtr(requestText), Len(requestText), _
        @bytesWritten, NULL _
    ) = 0 OrElse bytesWritten <> Len(requestText) Then
        CloseHandle(requestHandle)
        If Dir(requestPath) <> "" Then Kill requestPath
        Return 0
    End If
    CloseHandle(requestHandle)
    Return -1
End Function

Private Function bridge_ReadExitCode( _
    ByRef responsePath As Const String, ByRef exitCode As Integer _
) As Integer
    Dim As Integer fileNumber = FreeFile
    Dim As String responseText
    If Open(responsePath For Input As #fileNumber) <> 0 Then Return 0
    Line Input #fileNumber, responseText
    Close #fileNumber
    responseText = Trim(responseText)
    If responseText = "" Then Return 0
    For position As Integer = 1 To Len(responseText)
        If Mid(responseText, position, 1) < "0" OrElse _
           Mid(responseText, position, 1) > "9" Then Return 0
    Next position
    exitCode = Val(responseText)
    If exitCode < 0 OrElse exitCode > 255 Then Return 0
    Return -1
End Function

Dim As String packageRoot
Dim As String requestPath, responsePath, resultPath
Dim As String requestArguments, argumentText, quotedArgument
Dim As Integer argumentIndex = 1
Dim As Integer responseCode

If Command(argumentIndex) <> "--tiko-root" Then End 1
argumentIndex += 1
packageRoot = Command(argumentIndex)
argumentIndex += 1

If packageRoot = "" OrElse Len(packageRoot) > BRIDGE_MAX_PATH_TEXT OrElse _
   LCase(Left(packageRoot, 14)) <> "\storage card\" Then End 2

requestPath = bridge_JoinPath(packageRoot, "fbc-bridge.request")
responsePath = bridge_JoinPath(packageRoot, "fbc-bridge.response")
resultPath = bridge_JoinPath(packageRoot, "fbc-bridge-result.txt")
If requestPath = "" OrElse responsePath = "" OrElse resultPath = "" Then End 2
If Len(requestPath) > BRIDGE_MAX_PATH_TEXT OrElse _
   Len(responsePath) > BRIDGE_MAX_PATH_TEXT OrElse _
   Len(resultPath) > BRIDGE_MAX_PATH_TEXT Then End 2

If Dir(requestPath) <> "" Then
    bridge_WriteResult(resultPath, "A previous FBC bridge request is still active.")
    End 4
End If
If Dir(responsePath) <> "" Then Kill responsePath

While Command(argumentIndex) <> ""
    argumentText = Command(argumentIndex)
    quotedArgument = bridge_QuoteArgument(argumentText)
    If quotedArgument = "" AndAlso argumentText <> "" Then
        bridge_WriteResult(resultPath, "FBC bridge arguments contain unsupported quotes.")
        End 3
    End If
    If requestArguments <> "" Then requestArguments &= " "
    requestArguments &= quotedArgument
    If Len(requestArguments) > BRIDGE_ARGUMENT_LIMIT Then
        bridge_WriteResult(resultPath, "FBC bridge arguments exceed the command limit.")
        End 3
    End If
    argumentIndex += 1
Wend

If requestArguments = "" Then
    bridge_WriteResult(resultPath, "FBC bridge request has no compiler arguments.")
    End 3
End If

If bridge_WriteRequest(requestPath, requestArguments) = 0 Then
    bridge_WriteResult(resultPath, "Could not write the FBC bridge request.")
    End 4
End If
bridge_WriteResult(resultPath, "waiting for host compiler")

For attempt As Integer = 1 To BRIDGE_WAIT_ATTEMPTS
    If Dir(responsePath) <> "" Then
        If bridge_ReadExitCode(responsePath, responseCode) <> 0 Then
            bridge_WriteResult( _
                resultPath, "HOST_COMPILER_STATUS=" & Str(responseCode) _
            )
            Kill responsePath
            Kill requestPath
            End responseCode
        End If
    End If
    Sleep 100
Next attempt

If Dir(requestPath) <> "" Then Kill requestPath
If Dir(responsePath) <> "" Then Kill responsePath
bridge_WriteResult(resultPath, "The host compiler did not answer before timeout.")
End 5

' end of tiko-fbc-bridge.bas
