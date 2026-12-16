'' FreeBASIC compiler tests
'' File: file/open-quoted-names.bas
'' Keep filenames separate from device keywords in OPEN statements.
'' Only check parsing. No file is opened.
' TEST_MODE : COMPILE_ONLY_OK

open "PIPE" for output as #1
open "TCP" for input as #2
open !"COM" for binary access read lock write as #3
open "LPT" for random shared as #4

'' A declared identifier can also provide the filename.
dim as string pipe = "ERR"
open pipe for output as #5

'' end of file/open-quoted-names.bas
