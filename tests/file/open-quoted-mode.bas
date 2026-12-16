'' FreeBASIC compiler tests
'' File: file/open-quoted-mode.bas
'' A quoted mode belongs to short OPEN syntax, never to a FOR clause.
'' Only check parsing. No file is opened.
' TEST_MODE : COMPILE_ONLY_FAIL

open "unused" for "input" as #1

'' end of file/open-quoted-mode.bas
