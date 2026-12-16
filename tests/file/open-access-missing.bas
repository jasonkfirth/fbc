'' FreeBASIC compiler tests
'' File: file/open-access-missing.bas
'' A written ACCESS clause must specify READ, WRITE or READ WRITE.
'' Only check parsing. No file is opened.
' TEST_MODE : COMPILE_ONLY_FAIL

open "unused" for binary access shared as #1

'' end of file/open-access-missing.bas
