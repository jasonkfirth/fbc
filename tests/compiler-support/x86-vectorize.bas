'' FreeBASIC x86 vectorizer
'' File: x86-vectorize.bas
'' Exercise packed operations and control flow boundaries in emitted GAS.
'' The backend test checks instructions without running a Win32 executable.

sub mixed( byval o as single ptr, byval a as single ptr, byval b as single ptr )
	o[0] = a[0] + b[0]
	o[1] = a[1] - b[1]
end sub

sub pair( byval o as single ptr, byval a as single ptr, byval b as single ptr )
	o[0] = a[0] + b[0]
	o[1] = a[1] + b[1]
end sub

sub four( byval o as single ptr, byval a as single ptr, byval b as single ptr )
	o[0] = a[0] + b[0]
	o[1] = a[1] + b[1]
	o[2] = a[2] + b[2]
	o[3] = a[3] + b[3]
end sub

sub crossing( byval o as single ptr, byval a as single ptr, byval b as single ptr, byval skip as integer )
	if skip then goto second
	o[0] = a[0] + b[0]
second:
	o[1] = a[1] + b[1]
end sub

sub doubles( byval o as double ptr, byval a as double ptr, byval b as double ptr )
	o[0] = a[0] + b[0]
	o[1] = a[1] + b[1]
end sub

'' Multiplying positive inputs by these two constants must produce
'' different zero sign bits. Broadcasting either constant loses one.
sub zero_sign_s( byval o as single ptr, byval a as single ptr )
	o[0] = a[0] * 0.0!
	o[1] = a[1] * -0.0!
end sub

sub zero_sign_d( byval o as double ptr, byval a as double ptr )
	o[0] = a[0] * -0.0
	o[1] = a[1] * 0.0
end sub

sub same_sign( byval o as single ptr, byval a as single ptr )
	o[0] = a[0] * -0.0!
	o[1] = a[1] * -0.0!
end sub

'' end of x86-vectorize.bas
