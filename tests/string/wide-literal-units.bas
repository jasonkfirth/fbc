'' FreeBASIC compiler tests
'' File: string/wide-literal-units.bas
'' Fold LEN and ASC using the WCHAR units emitted for each target.
'' No runtime conversion or host locale is involved.
' TEST_MODE : COMPILE_ONLY_OK

'' A supplementary character occupies two UTF-16 units but only one
'' UTF-32 unit. Explicit surrogate escapes always remain separate.
#if sizeof(wstring) = 4
	#assert len( wstr(!"\U0001F600X") ) = 2
	#assert asc( wstr(!"\U0001F600X") ) = &h1F600
	#assert asc( wstr(!"\U0001F600X"), 2 ) = asc("X")
	#assert asc( wstr(!"\U0001F600X"), 3 ) = 0
	#assert asc( wstr(!"\UFFFFFFFFX") ) = &hFFFFFFFFul
#elseif sizeof(wstring) = 2
	#assert len( wstr(!"\U0001F600X") ) = 3
	#assert asc( wstr(!"\U0001F600X") ) = &hD83D
	#assert asc( wstr(!"\U0001F600X"), 2 ) = &hDE00
	#assert asc( wstr(!"\U0001F600X"), 3 ) = asc("X")
	#assert asc( wstr(!"\UFFFFFFFFX") ) = &hFFFF
#else
	'' DOS stores the low byte. The first code unit becomes zero.
	#assert len( wstr(!"\u0100X") ) = 0
	#assert asc( wstr(!"\u0100X") ) = 0
	#assert asc( wstr(!"\u0100X"), 2 ) = asc("X")
#endif

#if sizeof(wstring) > 1
	#assert len( wstr(!"\uD83D\uDE00X") ) = 3
	#assert asc( wstr(!"\uD83D\uDE00X") ) = &hD83D
	#assert asc( wstr(!"\uD83D\uDE00X"), 2 ) = &hDE00
	#assert asc( wstr(!"\uD83D\uDE00X"), 3 ) = asc("X")
#endif

'' LEN observes the terminator. ASC can index the rest of a literal.
#assert len( wstr(!"A\u0000B") ) = 1
#assert asc( wstr(!"A\u0000B"), 2 ) = 0
#assert asc( wstr(!"A\u0000B"), 3 ) = asc("B")
#assert asc( wstr(!"A\u0000B"), 4 ) = 0

'' end of string/wide-literal-units.bas
