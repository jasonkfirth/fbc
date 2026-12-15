'' Project: FreeBASIC compiler - compiler runtime call lowering
'' -----------------------------------------
''
'' File: runtime/rtl-macro.bas
''
'' Purpose:
''
''     Declare and lower intrinsic macros (RGB, BIT, ASSERT, ...).
''
'' Responsibilities:
''
''     - declare and select the runtime intrinsic family described below
''     - build typed AST calls and describe required argument conventions
''
'' This file intentionally does NOT contain:
''
''     - the runtime functions implemented under src/rtlib or graphics libraries
''

'' intrinsic macros (RGB, BIT, ASSERT, ...)
''
'' chng: oct/2004 written [v1ctor]


#include once "core/fb.bi"
#include once "core/fbint.bi"
#include once "ast/ast.bi"
#include once "runtime/rtl.bi"

'' Built-in macro tables contain text fragments and zero-based argument
'' indices. Keep them in their native types until the token list is built.
const MAX_MACRO_PARAMS = 4
const MAX_MACRO_TOKENS = 12
const MACRO_TOKEN_END = -1

type FB_RTL_MACROTOKEN
	type        as FB_DEFTOK_TYPE
	text        as const zstring ptr
	param       as integer
end type

type FB_RTL_MACRODEF
	name        as const zstring ptr
	options     as FB_RTL_OPT
	params      as integer
	paramTb(0 to MAX_MACRO_PARAMS-1) as const zstring ptr
	tokenTb(0 to MAX_MACRO_TOKENS-1) as FB_RTL_MACROTOKEN
end type

	dim shared as const FB_RTL_MACRODEF macrodata(0 to ...) = _
	{ _
		/' #define RGB(r,g,b) culng((cubyte(r) shl 16) or (cubyte(g) shl 8) or cubyte(b) or (&hFF000000ul)) '/ _
		( _
			@"RGB", FB_RTL_OPT_NONE, _
			3, _
			{ _
				@"R", @"G", @"B" _
			}, _
			{ _
				( FB_DEFTOK_TYPE_TEX, @"culng((culng(cubyte(" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 0 ), _
				( FB_DEFTOK_TYPE_TEX, @")) shl 16) or (culng(cubyte(" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 1 ), _
				( FB_DEFTOK_TYPE_TEX, @")) shl 8) or culng(cubyte(" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 2 ), _
				( FB_DEFTOK_TYPE_TEX, @")) or (&hFF000000ul))" ), _
				( MACRO_TOKEN_END ) _
			} _
		), _
		/' #define RGBA(r,g,b,a) culng((cubyte(r) shl 16) or (cubyte(g) shl 8) or cubyte(b) or (cubyte(a) shl 24)) '/ _
		( _
			@"RGBA", FB_RTL_OPT_NONE, _
			4, _
			{ _
				@"R", @"G", @"B", @"A" _
			}, _
			{ _
				( FB_DEFTOK_TYPE_TEX, @"culng((culng(cubyte(" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 0 ), _
				( FB_DEFTOK_TYPE_TEX, @")) shl 16) or (culng(cubyte(" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 1 ), _
				( FB_DEFTOK_TYPE_TEX, @")) shl 8) or culng(cubyte(" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 2 ), _
				( FB_DEFTOK_TYPE_TEX, @")) or (culng(cubyte(" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 3 ), _
				( FB_DEFTOK_TYPE_TEX, @")) shl 24))" ), _
				( MACRO_TOKEN_END ) _
			} _
		), _
		/' #define va_arg(a,t) peek( t, a ) '/ _
		( _
			@"VA_ARG", FB_RTL_OPT_NOGCC, _
			2, _
			{ _
				@"A", @"T" _
			}, _
			{ _
				( FB_DEFTOK_TYPE_TEX, @"peek(" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 1 ), _
				( FB_DEFTOK_TYPE_TEX, @"," ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 0 ), _
				( FB_DEFTOK_TYPE_TEX, @")" ), _
				( MACRO_TOKEN_END ) _
			} _
		), _
		/' #define va_next(a,t) (cptr(t ptr, cptr(byte ptr, a) + (sizeof(t)+sizeof(any ptr)-1 and -sizeof(any ptr)) ) ) '/ _
		( _
			@"VA_NEXT", FB_RTL_OPT_NOGCC, _
			2, _
			{ _
				@"A", @"T" _
			}, _
			{ _
				( FB_DEFTOK_TYPE_TEX, @"(cptr(" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 1 ), _
				( FB_DEFTOK_TYPE_TEX, @" ptr, cptr(byte ptr, " ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 0 ), _
				( FB_DEFTOK_TYPE_TEX, @") + (sizeof(" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 1 ), _
				( FB_DEFTOK_TYPE_TEX, @") + sizeof(any ptr)-1 and -sizeof(any ptr)) ) )" ), _
				( MACRO_TOKEN_END ) _
			} _
		), _
		/' #define ASSERT(e) if (e) = FALSE then fb_Assert(__FILE__, __LINE__, __FUNCTION__, #e) '/ _
		( _
			@"ASSERT", FB_RTL_OPT_ASSERTONLY, _
			1, _
			{ _
				@"E" _
			}, _
			{ _
				( FB_DEFTOK_TYPE_TEX, @"if (" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 0 ), _
				( FB_DEFTOK_TYPE_TEX, @") = 0 then fb_Assert(__FILE__, __LINE__, __FUNCTION__, " ), _
				( FB_DEFTOK_TYPE_PARAMSTR, NULL, 0 ), _
				( FB_DEFTOK_TYPE_TEX, @") end if" ), _
				( MACRO_TOKEN_END ) _
			} _
		), _
		/' #define ASSERTWARN(e) if (e) = FALSE then fb_AssertWarn(__FILE__, __LINE__, __FUNCTION__, #e) '/ _
		( _
			@"ASSERTWARN", FB_RTL_OPT_ASSERTONLY, _
			1, _
			{ _
				@"E" _
			}, _
			{ _
				( FB_DEFTOK_TYPE_TEX, @"if (" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 0 ), _
				( FB_DEFTOK_TYPE_TEX, @") = 0 then fb_AssertWarn(__FILE__, __LINE__, __FUNCTION__, " ), _
				( FB_DEFTOK_TYPE_PARAMSTR, NULL, 0 ), _
				( FB_DEFTOK_TYPE_TEX, @") end if" ), _
				( MACRO_TOKEN_END ) _
			} _
		), _
		/' #define OFFSETOF(type_,field_) cint( @cast( type_ ptr, 0 )->field_ ) '/ _
		( _
			@"OFFSETOF", FB_RTL_OPT_NONE, _
			2, _
			{ _
				@"T", @"F" _
			}, _
			{ _
				( FB_DEFTOK_TYPE_TEX, @"cint( @cast( " ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 0 ), _
				( FB_DEFTOK_TYPE_TEX, @" ptr, 0 )->" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 1 ), _
				( FB_DEFTOK_TYPE_TEX, @" )" ), _
				( MACRO_TOKEN_END ) _
			} _
		), _
		/' #define __FB_MIN_VERSION__(major, minor, patch_level)
		   ((__FB_VER_MAJOR__ > (major)) or ((__FB_VER_MAJOR__ = (major)) and _
		   ((__FB_VER_MINOR__ > (minor)) or (__FB_VER_MINOR__ = (minor) and _
		   __FB_VER_PATCH__ >= (patch_level))))) '/ _
		( _
			@"__FB_MIN_VERSION__", FB_RTL_OPT_NONE, _
			3, _
			{ _
				@"MAJOR", @"MINOR", @"PATCH_LEVEL" _
			}, _
			{ _
				( FB_DEFTOK_TYPE_TEX, @"((__FB_VER_MAJOR__ > (" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 0 ), _
				( FB_DEFTOK_TYPE_TEX, @")) or ((__FB_VER_MAJOR__ = (" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 0 ), _
				( FB_DEFTOK_TYPE_TEX, @")) and ((__FB_VER_MINOR__ > (" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 1 ), _
				( FB_DEFTOK_TYPE_TEX, @")) or (__FB_VER_MINOR__ = (" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 1 ), _
				( FB_DEFTOK_TYPE_TEX, @") and __FB_VER_PATCH__ >= (" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 2 ), _
				( FB_DEFTOK_TYPE_TEX, @")))))" ), _
				( MACRO_TOKEN_END ) _
			} _
		), _
		/' #define LOWORD(x) (cuint(x) and &h0000FFFF) '/ _
		( _
			@"LOWORD", FB_RTL_OPT_NONE, _
			1, _
			{ _
				@"X" _
			}, _
			{ _
				( FB_DEFTOK_TYPE_TEX, @"(cuint(" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 0 ), _
				( FB_DEFTOK_TYPE_TEX, @") and &h0000FFFF)" ), _
				( MACRO_TOKEN_END ) _
			} _
		), _
		/' #define HIWORD(x) (cuint(x) shr 16) '/ _
		( _
			@"HIWORD", FB_RTL_OPT_32BIT, _
			1, _
			{ _
				@"X" _
			}, _
			{ _
				( FB_DEFTOK_TYPE_TEX, @"(cuint(" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 0 ), _
				( FB_DEFTOK_TYPE_TEX, @") shr 16)" ), _
				( MACRO_TOKEN_END ) _
			} _
		), _
		/' #define HIWORD(x) ((cuint(x) and &hFFFF0000u) shr 16) '/ _
		( _
			@"HIWORD", FB_RTL_OPT_64BIT, _
			1, _
			{ _
				@"X" _
			}, _
			{ _
				( FB_DEFTOK_TYPE_TEX, @"((cuint(" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 0 ), _
				( FB_DEFTOK_TYPE_TEX, @") and &hFFFF0000u) shr 16)" ), _
				( MACRO_TOKEN_END ) _
			} _
		), _
		/' #define LOBYTE(x) (cuint(x) and &h000000FF) '/ _
		( _
			@"LOBYTE", FB_RTL_OPT_NONE, _
			1, _
			{ _
				@"X" _
			}, _
			{ _
				( FB_DEFTOK_TYPE_TEX, @"(cuint(" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 0 ), _
				( FB_DEFTOK_TYPE_TEX, @") and &h000000FF)" ), _
				( MACRO_TOKEN_END ) _
			} _
		), _
		/' #define HIBYTE(x) ((cuint(x) and &h0000FF00) shr 8) '/ _
		( _
			@"HIBYTE", FB_RTL_OPT_NONE, _
			1, _
			{ _
				@"X" _
			}, _
			{ _
				( FB_DEFTOK_TYPE_TEX, @"((cuint(" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 0 ), _
				( FB_DEFTOK_TYPE_TEX, @") and &h0000FF00) shr 8)" ), _
				( MACRO_TOKEN_END ) _
			} _
		), _
		/' #define BIT(x,y) (((x) and (cast(typeof(x), 1) shl (y))) <> 0) '/ _
		( _
			@"BIT", FB_RTL_OPT_NONE, _
			2, _
			{ _
				@"X", @"Y" _
			}, _
			{ _
				( FB_DEFTOK_TYPE_TEX, @"(((" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 0 ), _
				( FB_DEFTOK_TYPE_TEX, @") and (cast(typeof(" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 0 ), _
				( FB_DEFTOK_TYPE_TEX, @"), 1) shl (" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 1 ), _
				( FB_DEFTOK_TYPE_TEX, @"))) <> 0)" ), _
				( MACRO_TOKEN_END ) _
			} _
		), _
		/' #define BITSET(x,y) ((x) or (cast(typeof(x), 1) shl (y))) '/ _
		( _
			@"BITSET", FB_RTL_OPT_NONE, _
			2, _
			{ _
				@"X", @"Y" _
			}, _
			{ _
				( FB_DEFTOK_TYPE_TEX, @"((" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 0 ), _
				( FB_DEFTOK_TYPE_TEX, @") or (cast(typeof(" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 0 ), _
				( FB_DEFTOK_TYPE_TEX, @"), 1) shl (" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 1 ), _
				( FB_DEFTOK_TYPE_TEX, @")))" ), _
				( MACRO_TOKEN_END ) _
			} _
		), _
		/' #define BITRESET(x,y) ((x) and not (cast(typeof(x), 1) shl (y))) '/ _
		( _
			@"BITRESET", FB_RTL_OPT_NONE, _
			2, _
			{ _
				@"X", @"Y" _
			}, _
			{ _
				( FB_DEFTOK_TYPE_TEX, @"((" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 0 ), _
				( FB_DEFTOK_TYPE_TEX, @") and not (cast(typeof(" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 0 ), _
				( FB_DEFTOK_TYPE_TEX, @"), 1) shl (" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 1 ), _
				( FB_DEFTOK_TYPE_TEX, @")))" ), _
				( MACRO_TOKEN_END ) _
			} _
		) _
	}

'' QB dialect macro definitions

	'' These are the -lang qb versions of the built-in macros, using the
	'' '__' prefixes where necessary.
	dim shared as const FB_RTL_MACRODEF macrodataQB(0 to ...) = _
	{ _
		/' #define RGBA(r,g,b,a) culng((cubyte(r) shl 16) or (cubyte(g) shl 8) or cubyte(b) or (&HFF000000ul)) '/ _
		( _
			@"__RGB", FB_RTL_OPT_NONE, _
			3, _
			{ _
				@"R", @"G", @"B" _
			}, _
			{ _
				( FB_DEFTOK_TYPE_TEX, @"__culng((__culng(__cubyte(" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 0 ), _
				( FB_DEFTOK_TYPE_TEX, @")) __shl 16) or (__culng(__cubyte(" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 1 ), _
				( FB_DEFTOK_TYPE_TEX, @")) __shl 8) or __culng(__cubyte(" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 2 ), _
				( FB_DEFTOK_TYPE_TEX, @")) or &hFF000000ul)" ), _
				( MACRO_TOKEN_END ) _
			} _
		), _
		/' #define RGBA(r,g,b,a) culng((cubyte(r) shl 16) or (cubyte(g) shl 8) or cubyte(b) or (cubyte(a) shl 24)) '/ _
		( _
			@"__RGBA", FB_RTL_OPT_NONE, _
			4, _
			{ _
				@"R", @"G", @"B", @"A" _
			}, _
			{ _
				( FB_DEFTOK_TYPE_TEX, @"__culng((__culng(__cubyte(" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 0 ), _
				( FB_DEFTOK_TYPE_TEX, @")) __shl 16) or (__culng(__cubyte(" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 1 ), _
				( FB_DEFTOK_TYPE_TEX, @")) __shl 8) or __culng(__cubyte(" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 2 ), _
				( FB_DEFTOK_TYPE_TEX, @")) or (__culng(__cubyte(" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 3 ), _
				( FB_DEFTOK_TYPE_TEX, @")) __shl 24))" ), _
				( MACRO_TOKEN_END ) _
			} _
		), _
		/' #define va_arg(a,t) peek( t, a ) '/ _
		( _
			@"__VA_ARG", FB_RTL_OPT_NOGCC, _
			2, _
			{ _
				@"A", @"T" _
			}, _
			{ _
				( FB_DEFTOK_TYPE_TEX, @"peek(" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 1 ), _
				( FB_DEFTOK_TYPE_TEX, @"," ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 0 ), _
				( FB_DEFTOK_TYPE_TEX, @")" ), _
				( MACRO_TOKEN_END ) _
			} _
		), _
		/' #define va_next(a,t) (cptr(t ptr, cptr(byte ptr, a) + (sizeof(t)+sizeof(any ptr)-1 and -sizeof(any ptr)) ) ) '/ _
		( _
			@"__VA_NEXT", FB_RTL_OPT_NOGCC, _
			2, _
			{ _
				@"A", @"T" _
			}, _
			{ _
				( FB_DEFTOK_TYPE_TEX, @"(__cptr(" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 1 ), _
				( FB_DEFTOK_TYPE_TEX, @" __ptr, __cptr(__byte __ptr, " ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 0 ), _
				( FB_DEFTOK_TYPE_TEX, @") + (__sizeof(" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 1 ), _
				( FB_DEFTOK_TYPE_TEX, @") + __sizeof(any __ptr)-1 and -__sizeof(any __ptr)) ) )" ), _
				( MACRO_TOKEN_END ) _
			} _
		), _
		/' #define ASSERT(e) if (e) = FALSE then fb_Assert(__FILE__, __LINE__, __FUNCTION__, #e) '/ _
		( _
			@"__ASSERT", FB_RTL_OPT_ASSERTONLY, _
			1, _
			{ _
				@"E" _
			}, _
			{ _
				( FB_DEFTOK_TYPE_TEX, @"if (" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 0 ), _
				( FB_DEFTOK_TYPE_TEX, @") = 0 then fb_Assert(__FILE__, __LINE__, __FUNCTION__, " ), _
				( FB_DEFTOK_TYPE_PARAMSTR, NULL, 0 ), _
				( FB_DEFTOK_TYPE_TEX, @") end if" ), _
				( MACRO_TOKEN_END ) _
			} _
		), _
		/' #define ASSERTWARN(e) if (e) = FALSE then fb_AssertWarn(__FILE__, __LINE__, __FUNCTION__, #e) '/ _
		( _
			@"__ASSERTWARN", FB_RTL_OPT_ASSERTONLY, _
			1, _
			{ _
				@"E" _
			}, _
			{ _
				( FB_DEFTOK_TYPE_TEX, @"if (" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 0 ), _
				( FB_DEFTOK_TYPE_TEX, @") = 0 then fb_AssertWarn(__FILE__, __LINE__, __FUNCTION__, " ), _
				( FB_DEFTOK_TYPE_PARAMSTR, NULL, 0 ), _
				( FB_DEFTOK_TYPE_TEX, @") end if" ), _
				( MACRO_TOKEN_END ) _
			} _
		), _
		/' #define OFFSETOF(type_,field_) clng( @cast( type_ ptr, 0 )->field_ )
		   32bit -lang qb: not using cint() because that's 16 bit (offsets bigger
		   than that would be truncated, and it's incompatible to 32 bit pointers) '/ _
		( _
			@"__OFFSETOF", FB_RTL_OPT_32BIT, _
			2, _
			{ _
				@"T", @"F" _
			}, _
			{ _
				( FB_DEFTOK_TYPE_TEX, @"clng( @__cast( " ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 0 ), _
				( FB_DEFTOK_TYPE_TEX, @" __ptr, 0 )->" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 1 ), _
				( FB_DEFTOK_TYPE_TEX, @" )" ), _
				( MACRO_TOKEN_END ) _
			} _
		), _
		/' #define OFFSETOF(type_,field_) __clngint( @cast( type_ ptr, 0 )->field_ )
		   64bit -lang qb: not using cint() because that's 16 bit (offsets bigger
		   than that would be truncated, and it's incompatible to 64 bit pointers) '/ _
		( _
			@"__OFFSETOF", FB_RTL_OPT_64BIT, _
			2, _
			{ _
				@"T", @"F" _
			}, _
			{ _
				( FB_DEFTOK_TYPE_TEX, @"__clngint( @__cast( " ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 0 ), _
				( FB_DEFTOK_TYPE_TEX, @" __ptr, 0 )->" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 1 ), _
				( FB_DEFTOK_TYPE_TEX, @" )" ), _
				( MACRO_TOKEN_END ) _
			} _
		), _
		/' #define __FB_MIN_VERSION__(major, minor, patch_level)
		   ((__FB_VER_MAJOR__ > (major)) or ((__FB_VER_MAJOR__ = (major)) and _
		   ((__FB_VER_MINOR__ > (minor)) or (__FB_VER_MINOR__ = (minor) and _
		   __FB_VER_PATCH__ >= (patch_level))))) '/ _
		( _
			@"__FB_MIN_VERSION__", FB_RTL_OPT_NONE, _
			3, _
			{ _
				@"MAJOR", @"MINOR", @"PATCH_LEVEL" _
			}, _
			{ _
				( FB_DEFTOK_TYPE_TEX, @"((__FB_VER_MAJOR__ > (" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 0 ), _
				( FB_DEFTOK_TYPE_TEX, @")) or ((__FB_VER_MAJOR__ = (" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 0 ), _
				( FB_DEFTOK_TYPE_TEX, @")) and ((__FB_VER_MINOR__ > (" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 1 ), _
				( FB_DEFTOK_TYPE_TEX, @")) or (__FB_VER_MINOR__ = (" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 1 ), _
				( FB_DEFTOK_TYPE_TEX, @") and __FB_VER_PATCH__ >= (" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 2 ), _
				( FB_DEFTOK_TYPE_TEX, @")))))" ), _
				( MACRO_TOKEN_END ) _
			} _
		), _
		/' #define LOWORD(x) (cuint(x) and &h0000FFFF) '/ _
		( _
			@"__LOWORD", FB_RTL_OPT_NONE, _
			1, _
			{ _
				@"X" _
			}, _
			{ _
				( FB_DEFTOK_TYPE_TEX, @"(__cuint(" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 0 ), _
				( FB_DEFTOK_TYPE_TEX, @") and &h0000FFFF)" ), _
				( MACRO_TOKEN_END ) _
			} _
		), _
		/' #define HIWORD(x) (cuint(x) shr 16) '/ _
		( _
			@"__HIWORD", FB_RTL_OPT_NONE, _
			1, _
			{ _
				@"X" _
			}, _
			{ _
				( FB_DEFTOK_TYPE_TEX, @"(__cuint(" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 0 ), _
				( FB_DEFTOK_TYPE_TEX, @") __shr 16)" ), _
				( MACRO_TOKEN_END ) _
			} _
		), _
		/' #define LOBYTE(x) (cuint(x) and &h000000FF) '/ _
		( _
			@"__LOBYTE", FB_RTL_OPT_NONE, _
			1, _
			{ _
				@"X" _
			}, _
			{ _
				( FB_DEFTOK_TYPE_TEX, @"(__cuint(" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 0 ), _
				( FB_DEFTOK_TYPE_TEX, @") and &h000000FF)" ), _
				( MACRO_TOKEN_END ) _
			} _
		), _
		/' #define HIBYTE(x) ((cuint(x) and &h0000FF00) shr 8) '/ _
		( _
			@"__HIBYTE", FB_RTL_OPT_NONE, _
			1, _
			{ _
				@"X" _
			}, _
			{ _
				( FB_DEFTOK_TYPE_TEX, @"((__cuint(" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 0 ), _
				( FB_DEFTOK_TYPE_TEX, @") and &h0000FF00) __shr 8)" ), _
				( MACRO_TOKEN_END ) _
			} _
		), _
		/' #define BIT(x,y) (((x) and (cast(typeof(x), 1) shl (y))) <> 0) '/ _
		( _
			@"__BIT", FB_RTL_OPT_NONE, _
			2, _
			{ _
				@"X", @"Y" _
			}, _
			{ _
				( FB_DEFTOK_TYPE_TEX, @"(((" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 0 ), _
				( FB_DEFTOK_TYPE_TEX, @") and (__cast(__typeof(" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 0 ), _
				( FB_DEFTOK_TYPE_TEX, @"), 1) __shl (" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 1 ), _
				( FB_DEFTOK_TYPE_TEX, @"))) <> 0)" ), _
				( MACRO_TOKEN_END ) _
			} _
		), _
		/' #define BITSET(x,y) ((x) or (cast(typeof(x), 1) shl (y))) '/ _
		( _
			@"__BITSET", FB_RTL_OPT_NONE, _
			2, _
			{ _
				@"X", @"Y" _
			}, _
			{ _
				( FB_DEFTOK_TYPE_TEX, @"((" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 0 ), _
				( FB_DEFTOK_TYPE_TEX, @") or (__cast(__typeof(" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 0 ), _
				( FB_DEFTOK_TYPE_TEX, @"), 1) __shl (" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 1 ), _
				( FB_DEFTOK_TYPE_TEX, @")))" ), _
				( MACRO_TOKEN_END ) _
			} _
		), _
		/' #define BITRESET(x,y) ((x) and not (cast(typeof(x), 1) shl (y))) '/ _
		( _
			@"__BITRESET", FB_RTL_OPT_NONE, _
			2, _
			{ _
				@"X", @"Y" _
			}, _
			{ _
				( FB_DEFTOK_TYPE_TEX, @"((" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 0 ), _
				( FB_DEFTOK_TYPE_TEX, @") and not (__cast(__typeof(" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 0 ), _
				( FB_DEFTOK_TYPE_TEX, @"), 1) __shl (" ), _
				( FB_DEFTOK_TYPE_PARAM, NULL, 1 ), _
				( FB_DEFTOK_TYPE_TEX, @")))" ), _
				( MACRO_TOKEN_END ) _
			} _
		) _
	}

'' Macro symbol construction

'' Check the complete definition before publishing any symbols. In
'' particular, a missing terminator must not consume the next macro.
private function hTokenCount( byref macdef as const FB_RTL_MACRODEF ) as integer
	if( macdef.name = NULL ) then return INVALID
	if( (macdef.params < 0) orelse (macdef.params > MAX_MACRO_PARAMS) ) then return INVALID
	for i as integer = 0 to macdef.params - 1
		if( macdef.paramTb(i) = NULL ) then return INVALID
	next
	for i as integer = 0 to ubound( macdef.tokenTb )
		with macdef.tokenTb(i)
			select case .type
			case MACRO_TOKEN_END
				return i
			case FB_DEFTOK_TYPE_PARAM, FB_DEFTOK_TYPE_PARAMSTR
				if( (.param < 0) orelse (.param >= macdef.params) ) then return INVALID
			case FB_DEFTOK_TYPE_TEX
				if( .text = NULL ) then return INVALID
			case else
				return INVALID
			end select
		end with
	next
	return INVALID
end function

private sub hAddMacro( byref macdef as const FB_RTL_MACRODEF )
	dim as integer ntokens = hTokenCount( macdef )
	if( ntokens = INVALID ) then
		errReportEx( FB_ERRMSG_INTERNAL, __FUNCTION__ )
		exit sub
	end if
	dim as integer addbody = TRUE
	var flags = FB_DEFINE_FLAGS_NONE

	if( macdef.params > 0 ) then flags or= FB_DEFINE_FLAGS_NEEDPARENS
	dim as FB_DEFPARAM ptr paramhead, lastparam
	for i as integer = 0 to macdef.params - 1
		lastparam = symbAddDefineParam( lastparam, macdef.paramTb(i) )
		if( paramhead = NULL ) then
			paramhead = lastparam
		end if
	next

	'' Only add the assert[warn]() macros in debug builds
	if( (macdef.options and FB_RTL_OPT_ASSERTONLY) <> 0 ) then
		if( env.clopt.assertions = FALSE ) then
			addbody = FALSE
		end if
	end if

	'' Preserve the macro's name for the diagnostic on C and LLVM.
	if( (macdef.options and FB_RTL_OPT_NOGCC) <> 0 ) then
		select case env.clopt.backend
		case FB_BACKEND_GCC, FB_BACKEND_CLANG, FB_BACKEND_LLVM
			addbody = FALSE
			flags or= FB_DEFINE_FLAGS_NOGCC
		end select
	end if

	dim as FB_DEFTOK ptr tokhead

	if( addbody ) then
		dim as FB_DEFTOK ptr tok

		for i as integer = 0 to ntokens - 1
			with macdef.tokenTb(i)
				tok = symbAddDefineTok( tok, .type )
				if( tokhead = NULL ) then tokhead = tok

				if( .type = FB_DEFTOK_TYPE_TEX ) then
					ZstrAssign( @symbGetDefTokText( tok ), .text )
				else
					symbGetDefTokParamNum( tok ) = .param
				end if
			end with
		next
	end if

	symbAddDefineMacro( macdef.name, tokhead, macdef.params, paramhead, flags )
end sub

private sub hAddMacros( definitions() as const FB_RTL_MACRODEF )
	for i as integer = lbound( definitions ) to ubound( definitions )
		with definitions(i)
			if( .options and FB_RTL_OPT_32BIT ) then
				if( fbIs64bit( ) ) then continue for
			elseif( .options and FB_RTL_OPT_64BIT ) then
				if( fbIs64bit( ) = FALSE ) then continue for
			end if
		end with
		hAddMacro( definitions(i) )
	next
end sub

'' Module lifecycle

sub rtlMacroModInit( )
	if( fbLangIsSet( FB_LANG_QB ) ) then
		hAddMacros( macrodataQB() )
	else
		hAddMacros( macrodata() )
	end if
end sub

sub rtlMacroModEnd( )
	'' macros will be deleted when symbEnd is called
end sub

'' end of runtime/rtl-macro.bas
