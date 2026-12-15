' TEST_MODE : COMPILE_ONLY_FAIL
'' FreeBASIC file I/O - rtl-getf-literal.bas
'' Reject a string literal as the GET statement destination.
'' This is a parser test and opens no files.

get #1, , "abc"

'' end of rtl-getf-literal.bas
