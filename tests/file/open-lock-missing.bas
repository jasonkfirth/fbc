'' FreeBASIC compiler tests
'' File: file/open-lock-missing.bas
'' Recover a missing lock direction before the next function argument.
'' Only check parsing. No file is opened.
' TEST_MODE : COMPILE_ONLY_FAIL

dim result as integer = open( "unused", for binary, lock, as #1 )

'' end of file/open-lock-missing.bas
