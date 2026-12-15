' TEST_MODE : COMPILE_ONLY_FAIL
'' FreeBASIC file I/O - rtl-getf-literal-func.bas
'' Reject a string literal as the GET function destination.
'' This is a parser test and opens no files.

dim as integer result = get( #1, , "abc" )

'' end of rtl-getf-literal-func.bas
