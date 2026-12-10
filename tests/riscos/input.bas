'' FreeBASIC RISC OS keyboard input tests
'' --------------------------------------
''
'' File: riscos/input.bas
''
'' Purpose:
''
''     Check the Wimp function-key codes that gfxlib2 maps into scan codes.
''
'' Responsibilities:
''
''     - verify unmodified and modified function-key code families
''     - reject codes outside the documented function-key ranges
''
'' This file intentionally does NOT contain:
''
''     - Wimp polling or input-focus implementation
''     - keyboard event injection or emulator setup
''

#include once "fbgfx.bi"
#include once "fbcunit.bi"

Declare Function riscos_function_key_scancode CDecl _
	Alias "fb_riscosGfxFunctionKeyScancode" ( _
	ByVal character As Integer _
) As Integer

SUITE( fbc_tests.riscos.input_ )
	TEST( wimp_function_key_codes_map_to_scan_codes )
		CU_ASSERT_EQUAL( riscos_function_key_scancode( &h81 ), FB.SC_F1 )
		CU_ASSERT_EQUAL( riscos_function_key_scancode( &h85 ), FB.SC_F5 )
		CU_ASSERT_EQUAL( riscos_function_key_scancode( &h89 ), FB.SC_F9 )
		CU_ASSERT_EQUAL( riscos_function_key_scancode( &h185 ), FB.SC_F5 )
		CU_ASSERT_EQUAL( riscos_function_key_scancode( &h1B9 ), FB.SC_F9 )
		CU_ASSERT_EQUAL( riscos_function_key_scancode( &h1CA ), FB.SC_F10 )
		CU_ASSERT_EQUAL( riscos_function_key_scancode( &h1CB ), FB.SC_F11 )
		CU_ASSERT_EQUAL( riscos_function_key_scancode( &h1FC ), FB.SC_F12 )
		CU_ASSERT_EQUAL( riscos_function_key_scancode( &h18A ), 0 )
		CU_ASSERT_EQUAL( riscos_function_key_scancode( &h100 ), 0 )
	END_TEST
END_SUITE

'' end of riscos/input.bas
