/'
    Project: FreeBASIC Windows CE gfxlib2 tests
    -------------------------------------------

    File: gfx-resize-smoke.bas

    Purpose:

        Verify that a resizable GFX window reports and adopts its actual
        Windows CE client size after a native window-size change.

    Responsibilities:

        - create a resizable gfxlib2 window
        - verify the native sizing style and window handle
        - resize through MoveWindow and pump the driver's message queue
        - write the initial and final client metrics to CERF shared storage

    This file intentionally does NOT contain:

        - Windows CE emulator startup
        - Tiko or omaGUI code
        - desktop Windows DPI or console APIs
'/ 

#lang "fb"

#include once "fbgfx.bi"
#include once "win/winuser.bi"

Const TEST_WIDTH As Integer = 320
Const TEST_HEIGHT As Integer = 240
Const TEST_RESULT_PATH As String = _
    Chr(92) & "Storage Card" & Chr(92) & "gfx-resize-result.txt"

Dim As Integer initialWidth
Dim As Integer initialHeight
Dim As Integer finalWidth
Dim As Integer finalHeight
Dim As Integer dpiValue
Dim As Integer rotationValue
Dim As Integer nativeHandle
Dim As Integer mouseX
Dim As Integer mouseY
Dim As Integer mouseZ
Dim As Integer mouseButtons
Dim As Integer mouseClip
Dim As Integer fileNumber
Dim As Integer resultCode
Dim As Long windowStyle
Dim As RECT windowRectangle
Dim As HWND windowHandle
Dim As String resultText

resultCode = 0
If ScreenRes(TEST_WIDTH, TEST_HEIGHT, 32, 1, FB.GFX_RESIZABLE) <> 0 Then
    resultCode = 1
    resultText = "SCREENRES_FAILED"
    GoTo WRITE_RESULT
End If

ScreenControl FB.GET_WINDOW_HANDLE, nativeHandle
If nativeHandle = 0 Then
    resultCode = 2
    resultText = "WINDOW_HANDLE_MISSING"
    GoTo WRITE_RESULT
End If
windowHandle = CPtr(HWND, nativeHandle)

ScreenControl FB.GET_WINDOW_METRICS, _
    initialWidth, initialHeight, dpiValue, rotationValue
If initialWidth <= 0 OrElse initialHeight <= 0 Then
    resultCode = 3
    resultText = "INITIAL_METRICS_INVALID"
    GoTo WRITE_RESULT
End If

windowStyle = GetWindowLongW(windowHandle, GWL_STYLE)
If (windowStyle And WS_THICKFRAME) = 0 Then
    resultCode = 4
    resultText = "WINDOW_STYLE_NOT_RESIZABLE"
    GoTo WRITE_RESULT
End If
If GetWindowRect(windowHandle, @windowRectangle) = 0 Then
    resultCode = 5
    resultText = "WINDOW_RECT_FAILED"
    GoTo WRITE_RESULT
End If

If MoveWindow(windowHandle, windowRectangle.left, windowRectangle.top, _
    windowRectangle.right - windowRectangle.left + 64, _
    windowRectangle.bottom - windowRectangle.top + 48, TRUE) = 0 Then
    resultCode = 6
    resultText = "MOVE_WINDOW_FAILED"
    GoTo WRITE_RESULT
End If

For resizePoll As Integer = 1 To 5
    GetMouse mouseX, mouseY, mouseZ, mouseButtons, mouseClip
    PSet (resizePoll, resizePoll), RGB(255, 255, 0)
    Sleep 50
Next resizePoll

ScreenControl FB.GET_WINDOW_METRICS, _
    finalWidth, finalHeight, dpiValue, rotationValue
If finalWidth <= initialWidth OrElse finalHeight <= initialHeight Then
    resultCode = 7
    resultText = "WINDOW_METRICS_DID_NOT_GROW"
Else
    resultText = "GFX_RESIZE_PASS " & _
        LTrim(Str(initialWidth)) & "x" & LTrim(Str(initialHeight)) & " -> " & _
        LTrim(Str(finalWidth)) & "x" & LTrim(Str(finalHeight))
End If

WRITE_RESULT:
fileNumber = FreeFile
If Open(TEST_RESULT_PATH For Output As #fileNumber) = 0 Then
    Print #fileNumber, resultText
    Close #fileNumber
End If
Screen 0
End resultCode

/' end of gfx-resize-smoke.bas '/
