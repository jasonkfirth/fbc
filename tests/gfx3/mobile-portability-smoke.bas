/'
    Project: FreeBASIC mobile regression tests
    File: mobile-portability-smoke.bas
    Purpose: Run the same BASIC source under the Android and iOS launchers.
    Responsibilities: Check the public mobile capability, window, input and
        writable app-directory contracts on an active graphics mode.
    The fixture does not synthesize touch or require a connected controller.
'/

#include once "fbgfx.bi"

dim widthValue as integer, heightValue as integer, dpiValue as integer, rotationValue as integer
dim touchValue as integer, deviceValue as integer
dim keyboardVisible as integer, keyboardAvailable as integer
dim keyboardTop as integer, keyboardHeight as integer
dim reportFile as integer = freefile

' The report lives beside application assets on both mobile platforms.
open exepath & "/mobile-portability.log" for output as #reportFile
if err <> 0 then end 2
if screenres(320, 480, 32, 1, 0) <> 0 then
    print #reportFile, "FAIL graphics mode"
    close #reportFile
    end 3
end if

screencontrol FB.GET_DEVICE_CLASS, deviceValue
screencontrol FB.GET_TOUCH_CAPABILITY, touchValue
screencontrol FB.GET_WINDOW_METRICS, widthValue, heightValue, dpiValue, rotationValue
screencontrol FB.GET_SOFT_KEYBOARD, keyboardVisible, keyboardAvailable, keyboardTop, keyboardHeight
print #reportFile, "Device "; deviceValue; " touch "; touchValue
print #reportFile, "Window "; widthValue; " by "; heightValue; " dpi "; dpiValue; " rotation "; rotationValue
print #reportFile, "Keyboard "; keyboardVisible; " available "; keyboardAvailable; " top "; keyboardTop; " height "; keyboardHeight
print #reportFile, "Touches "; gettouchcount()
dim buttons as integer, dpad as integer
dim as single lx, ly, rx, ry, lt, rt
dim xpadStatus as integer = getxpad(0, buttons, lx, ly, rx, ry, lt, rt, dpad)
print #reportFile, "Gamepad "; xpadStatus
if deviceValue <> FB.GFX_DEVICE_CLASS_HANDHELD or (touchValue <> -1 and touchValue <> -2) or _
    widthValue <= 0 or heightValue <= 0 or dpiValue <= 0 or _
    rotationValue < 0 or rotationValue > 270 or rotationValue mod 90 <> 0 or _
    keyboardAvailable = 0 or xpadStatus < FB.XPAD_STATUS_MISSING or _
    xpadStatus > FB.XPAD_STATUS_DISCONNECTED then
    print #reportFile, "FAIL mobile values"
    close #reportFile
    end 4
end if
if xpadStatus = FB.XPAD_STATUS_CONNECTED andalso _
    (lx < -1 or lx > 1 or ly < -1 or ly > 1 or rx < -1 or rx > 1 or ry < -1 or ry > 1 or _
     lt < 0 or lt > 1 or rt < 0 or rt > 1) then
    print #reportFile, "FAIL gamepad range"
    close #reportFile
    end 5
end if

dim keyboardRequest as integer = -1
screencontrol FB.SET_SOFT_KEYBOARD, keyboardRequest
for sample as integer = 1 to 60
    sleep 16, 1
    screencontrol FB.POLL_EVENTS
next
screencontrol FB.GET_SOFT_KEYBOARD, keyboardVisible, keyboardAvailable, keyboardTop, keyboardHeight
print #reportFile, "After show "; keyboardVisible; " top "; keyboardTop; " height "; keyboardHeight
keyboardRequest = 0
screencontrol FB.SET_SOFT_KEYBOARD, keyboardRequest
for sample as integer = 1 to 60
    sleep 16, 1
    screencontrol FB.POLL_EVENTS
next
screencontrol FB.GET_SOFT_KEYBOARD, keyboardVisible, keyboardAvailable, keyboardTop, keyboardHeight
print #reportFile, "After hide "; keyboardVisible; " top "; keyboardTop; " height "; keyboardHeight
if keyboardVisible = -1 then
    print #reportFile, "FAIL keyboard still visible"
    close #reportFile
    end 6
end if
dim contactsExpected as integer = valint(environ("FB_MOBILE_EXPECT_TOUCH"))
if contactsExpected = 1 or contactsExpected = 2 then
    dim readyFile as integer = freefile
    open exepath & "/mobile-touch-ready" for output as #readyFile
    print #readyFile, "ready"
    close #readyFile
    dim touched as integer
    dim peakContacts as integer
    for sample as integer = 1 to 300
        dim contacts as integer = gettouchcount()
        if contacts > peakContacts then peakContacts = contacts
        if contacts >= contactsExpected then
            dim as integer tx(0 to 1), ty(0 to 1), contactId(0 to 1)
            touched = -1
            for contact as integer = 0 to contactsExpected - 1
                if gettouch(contact, tx(contact), ty(contact), contactId(contact)) <> 0 orelse _
                    contactId(contact) < 0 orelse tx(contact) < 0 orelse tx(contact) >= 320 orelse _
                    ty(contact) < 0 orelse ty(contact) >= 480 orelse _
                    gettouchhit(tx(contact), ty(contact), tx(contact), ty(contact)) = 0 then touched = 0
            next
            if contactsExpected = 2 andalso _
                (contactId(0) = contactId(1) orelse (tx(0) = tx(1) andalso ty(0) = ty(1))) then touched = 0
            if touched then
                for contact as integer = 0 to contactsExpected - 1
                    print #reportFile, "Touch at "; tx(contact); ","; ty(contact); " id "; contactId(contact)
                next
                exit for
            end if
        end if
        sleep 16, 1
        screencontrol FB.POLL_EVENTS
    next
    if touched = 0 then
        print #reportFile, "FAIL touch contact, peak count "; peakContacts
        close #reportFile
        end 7
    end if
    print #reportFile, "Observed simultaneous touch contacts "; contactsExpected
end if
print #reportFile, "PASS mobile portability"
close #reportFile
screen 0

' end of mobile-portability-smoke.bas
