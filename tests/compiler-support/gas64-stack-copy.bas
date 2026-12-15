'' FreeBASIC GAS64 Win64 calling convention
'' File: gas64-stack-copy.bas
'' Check the address and contents of by-value records in registers and on
'' the outgoing stack. The callee must have its own aligned copy.
'' No assumptions about the specific register names in the final assembly.

'' Win64 requires indirect argument copies on a 16-byte boundary.
const STACK_MASK = 16 - 1

type T12
	x(0 to 2) as long
end type

type T24
	x(0 to 2) as longint
end type

function probe( byval a as T12, byval b as T24, byval c as T12, _
                byval d as T24, byval e as T12, byval f as T24 ) as integer
	if( a.x(0) <> 10 or b.x(1) <> 21 or c.x(2) <> 32 ) then return 1
	if( d.x(0) <> 40 or e.x(1) <> 51 or f.x(2) <> 62 ) then return 2
	if( (cuint(@a) or cuint(@b) or cuint(@c) or _
	     cuint(@d) or cuint(@e) or cuint(@f)) and STACK_MASK ) then return 3
	a.x(0) = 0
	f.x(2) = 0
	return 0
end function

dim as T12 a, c, e
dim as T24 b, d, f
a.x(0) = 10
b.x(1) = 21
c.x(2) = 32
d.x(0) = 40
e.x(1) = 51
f.x(2) = 62
var result = probe( a, b, c, d, e, f )
if( result <> 0 ) then end result
if( (a.x(0) <> 10) or (f.x(2) <> 62) ) then end 4
print "GAS64_STACK_COPY_PASS"

'' end of gas64-stack-copy.bas
