/'
    Project: Tiko Windows CE F5 qualification
    -----------------------------------------

    File: tiko-f5-gfxlib-smoke.bas

    Purpose:

        Provide the gfxlib2 program entered in the blank CE editor test.

    Responsibilities:

        - exercise the CE gfxlib2 window and drawing calls
        - write a deterministic marker after F5 launches the program

    This file intentionally does NOT contain:

        - Tiko or compiler installation logic
        - the console F5 test case
'/

#lang "fb"

Const RESULT_PATH As String = _
    "\Storage Card\tiko-refresh-20261206\gui-result.txt"

ScreenRes 640, 480, 32
If ScreenPtr = 0 Then End 92

ScreenLock
Cls
Line (20, 20)-(460, 300), RGB(255, 210, 0), B
Draw String (36, 40), "Tiko gfxlib F5 program"
ScreenUnlock
ScreenSync

Dim As Integer resultFile = FreeFile
If Open(RESULT_PATH For Output As #resultFile) <> 0 Then End 93
Print #resultFile, "TIKO_WINCE_GFX_F5_OK"
Close #resultFile

Sleep 30000
End 0

/' end of tiko-f5-gfxlib-smoke.bas '/
