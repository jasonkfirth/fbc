/'
    Project: FreeBASIC AmigaOS qualification tools
    ---------------------------------------------

    File: amiga-resizable-smoke.bas

    Purpose:

        Verify that gfxlib2 reports Intuition window size changes to an
        application after the Amiga window's size gadget is used.

    Responsibilities:

        - open an 800x600 resizable gfxlib2 window
        - poll the public window metrics while drawing the current size
        - write the observed dimensions when the window is resized

    This file intentionally does NOT contain:

        - Tiko UI code
        - compiler invocation or package setup
        - host-side emulator automation
'/ 

#include once "fbgfx.bi"

Const INITIAL_WIDTH As Integer = 800
Const INITIAL_HEIGHT As Integer = 600
Dim As Integer drawableWidth, drawableHeight, dpi, rotation
Dim As Integer initialWidth, initialHeight
Dim As Integer fileNumber
Dim As Integer screenResult

fileNumber = FreeFile
If Open("Tiko:amiga-resize-started.ok" For Output As #fileNumber) = 0 Then
    Print #fileNumber, "AMIGA_RESIZE_SMOKE_STARTED"
    Close #fileNumber
End If

screenResult = ScreenRes( _
    INITIAL_WIDTH, INITIAL_HEIGHT, 32, 1, FB.GFX_RESIZABLE _
)
If screenResult <> 0 Then
    fileNumber = FreeFile
    If Open("Tiko:amiga-resize-error.ok" For Output As #fileNumber) = 0 Then
        Print #fileNumber, screenResult
        Close #fileNumber
    End If
    End 20
End If

WindowTitle "Amiga gfxlib resize qualification"
Do
    ScreenControl FB.POLL_EVENTS
    ScreenControl FB.GET_WINDOW_METRICS, _
        drawableWidth, drawableHeight, dpi, rotation
    If initialWidth = 0 AndAlso drawableWidth >= 2 AndAlso _
       drawableHeight >= 2 Then
        initialWidth = drawableWidth
        initialHeight = drawableHeight
    End If
    Cls
    Print "Resize the Intuition window with its lower-right size gadget."
    Print "Current drawable size: "; drawableWidth; " x "; drawableHeight
    Line (10, 45)-(drawableWidth - 10, drawableHeight - 10), _
        RGB(255, 255, 0), B

    If initialWidth > 0 AndAlso _
       (drawableWidth <> initialWidth OrElse _
        drawableHeight <> initialHeight) Then
        fileNumber = FreeFile
        If Open("Tiko:amiga-resize.ok" For Output As #fileNumber) = 0 Then
            Print #fileNumber, drawableWidth; "x"; drawableHeight
            Close #fileNumber
        End If
        Exit Do
    End If
    Sleep 50
Loop

Sleep 30000
Screen 0
/' end of amiga-resizable-smoke.bas '/
