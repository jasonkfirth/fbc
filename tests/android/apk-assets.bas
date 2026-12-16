'' Project: FreeBASIC Android APK tests
'' File: apk-assets.bas
'' Purpose: Check private file paths and packaged data before starting graphics.
'' Responsibilities: Verify relative reads and EXEPATH on a real NativeActivity.
'' Asset staging and device selection belong to the host test harness.

'' Use a separate package on a clean install. A previous extraction could
'' otherwise leave the fixture in place even if the current launch failed.
dim as string folder = curdir()
if folder = "" or folder = "/" then end 1
if folder <> exepath() then end 2
if folder <> environ("HOME") then end 3

dim as integer handle = freefile()
if open("data/123.txt" for binary access read as #handle) <> 0 then end 4
dim as string contents = space(10)
dim as integer status = get(#handle, , contents)
close #handle
if status <> 0 or contents <> "1234567890" then end 5
end 0

'' end of apk-assets.bas
