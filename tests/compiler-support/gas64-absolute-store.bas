'' Project: FreeBASIC compiler - GAS64 memory operands
'' File: gas64-absolute-store.bas
'' Exercise folded destinations with no index register, both with and
'' without a signed displacement. Inspect the assembly only. None of
'' these absolute addresses are backed by objects that we can write.

sub store_absolute( byval value as integer )
	*cptr( integer ptr, 0 ) = value
	*cptr( integer ptr, &h12345678 ) = value
	*cptr( integer ptr, &h1234567812345678ULL ) = value
	*cptr( integer ptr, &h1234567812345678ULL ) = &h4545454545454545LL
end sub

type two_words
	first as longint
	second as longint
end type

type one_long
	value as long
end type

sub copy_absolute( )
	'' Small decimals can also be substrings of register names.
	*cptr( one_long ptr, 1 ) = *cptr( one_long ptr, 8 )
	*cptr( two_words ptr, &h1111222233334444ULL ) = *cptr( two_words ptr, &h1234432112344321ULL )
end sub

'' end of gas64-absolute-store.bas
