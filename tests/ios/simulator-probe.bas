/'
    Project: FreeBASIC iOS Simulator qualification
    File: simulator-probe.bas
    Purpose: Exercise FreeBASIC's generated C and its C calling convention.
    Responsibilities: Export a scalar function that can run before libfb is
        available for the iOS Simulator target.
    The UIKit entry point and runtime tests belong to other modules.
'/

#lang "fb"

Extern "C"
    Public Function fbc_ios_simulator_probe Alias "fbc_ios_simulator_probe"( _
        ByVal leftValue As Long, ByVal rightValue As Long _
    ) As Long
        Return leftValue * rightValue + 1
    End Function
End Extern

' end of simulator-probe.bas
