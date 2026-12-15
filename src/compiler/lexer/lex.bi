'' Project: FreeBASIC compiler - BASIC lexical scanner
'' -----------------------------------------
''
'' File: lexer/lex.bi
''
'' Purpose:
''
''     Define tokens, scanner contexts, locations, and lexer entry points.
''
'' Responsibilities:
''
''     - decode source text and provide bounded tokens with source locations
''     - coordinate character lookahead and macro input contexts
''
'' This file intentionally does NOT contain:
''
''     - declaration grammar or AST lowering
''

''
'' lex protos
''

#include once "support/strings/dstr.bi"

enum LEXCHECK

	LEXCHECK_EVERYTHING     = &h0000

	'' don't check for line continuation characters, OR
	'' don't show warnings if a warning was already given
	LEXCHECK_NOLINECONT     = &h0001

	'' don't replace define/macro text
	LEXCHECK_NODEFINE       = &h0002

	'' return CHAR_SPACE, CHAR_TAB... (usually skipped when lexing)
	LEXCHECK_NOWHITESPC     = &h0004

	'' don't interpret $, #, &, etc as a suffix on a token (for #include, $include, &h1, more?)
	LEXCHECK_NOSUFFIX       = &h0008

	'' retain quotes in any literal string's token (otherwise, hReadString removes quotes so lexGetText can cleanly return the string's content)
	LEXCHECK_NOQUOTES       = &h0010

	'' don't associate the token with a symbol chain (dim shared as integer foo: #define bar(foo)
	LEXCHECK_NOSYMBOL       = &h0020

	'' return CHAR_DOT (usually incorporated into whatever symbol when lexing)
	LEXCHECK_NOPERIOD       = &h0040

	'' used to handle the 'periods in symbol name' garbage
	LEXCHECK_EATPERIOD      = &h0080

	'' use the special symbol 'namespace' for pre-processing, to prevent polluting the global ns
	LEXCHECK_KWDNAMESPC     = &h0100

	'' ignore multi-line comment markers in code (don't allow them in single-line comments)
	LEXCHECK_NOMULTILINECOMMENT = &h0200

	'' don't interpret f, u, l as type-specifier suffixes on numeric literals (used in asm blocks)
	LEXCHECK_NOLETTERSUFFIX = &h0400

	LEXCHECK_POST_SUFFIX        = &h0800  '' no suffix in any lang dialect
	LEXCHECK_POST_LANG_SUFFIX   = &h1000  '' suffix allowed only if lang dialect allows it
	LEXCHECK_POST_STRING_SUFFIX = &h2000  '' '$' suffix OK in any dialect
	LEXCHECK_POST_MASK          = &h3800  '' mask out context specfic bits
end enum

'' Physical source range for a token. Macro-expanded tokens remain marked
'' non-physical because their parser-visible text does not map to one range.
type LEX_LOCATION
	source_file		as zstring * FB_MAXPATHLEN+1
	start_line		as integer
	start_column	as integer
	end_line		as integer
	end_column		as integer
	is_physical		as integer
	macro_identity	as longint                 '' actual expansion supplying this token, or zero
	macro_start_unit as longint                '' offset in that replacement, before consuming the token
	macro_unit_valid as integer                '' replacement offset is available, independent of physical coordinates
	source_context  as longint                 '' opened source occurrence, independent of #line
	raw_start_line  as integer
	raw_start_column as integer
	raw_end_line    as integer
	raw_end_column  as integer
	raw_valid       as integer                 '' original input, not replacement or EVAL text
end type

'' ULL is the longest alphabetic suffix. Keep the original spelling
'' independent of the shorter normalized buffer used to parse the value.
const FB_MAXNUMSUFFIX = len("ULL")
const FB_MAXNUMSPELLING = 1024

'' Count omitted digits as well as the stored prefix. The macro reader
'' can reconstruct a single number from two adjacent physical tokens.
const FB_MAXNUMUNITS = 1048576

type FBTOKEN
	id              as integer
	class           as integer
	dtype           as integer
	source          as LEX_LOCATION

	'' used by literal strings too
	union
		text        as zstring * FB_MAXLITLEN+1
		textw       as wstring * FB_MAXLITLEN+1
	end union

	len             as integer                  '' length
	sym_chain       as FBSYMCHAIN ptr           '' symbol found, if any
	semantic_lookup as longint                  '' actual lookup attempt supplying this token; zero if unobserved

	union
		prdpos      as integer                  '' period '.' pos in symbol names
		hasesc      as integer                  '' any '\' in literals
		hassuffix   as integer                  '' numeric literal has suffix
	end union
	suffixchar      as integer
	'' Exact alphabetic numeric suffix, separate from canonical value text.
	'' Observation only: punctuation suffixes retain their existing handling.
	numeric_suffix  as zstring * FB_MAXNUMSUFFIX+1
	'' Full-model observations are independent of the 64-unit numeric buffer.
	'' Fixed storage keeps lookahead copies safe and bounds each token's cost.
	numeric_original as zstring * FB_MAXNUMSPELLING+1
	numeric_original_length as integer
	numeric_original_digits as integer
	numeric_original_dot as integer
	numeric_original_exponent as integer
	numeric_original_leading_zeros as integer
	'' Module-lifetime observation handle; copied tokens never own allocations.
	numeric_payload as integer
	numeric_macro_units as integer
	'' Observation only: the string reader discarded units after its limit.
	literal_truncated as integer

	after_space     as integer

	next            as FBTOKEN ptr
end type

const FB_LEX_MAXK   = 3

const LEX_MAXBUFFCHARS = 8192
const LEX_MAXMACROSTACK = 64

enum LEX_TKCTX_CONTEXT
	LEX_TKCTX_CONTEXT_INIT = 0                  '' initializing, first time only
	LEX_TKCTX_CONTEXT_INCLUDE = 1               '' include file
	LEX_TKCTX_CONTEXT_EVAL = 2                  '' preprocessor evaluation
end enum

type LEX_TKCTX
	tokenTB(0 to FB_LEX_MAXK) as FBTOKEN
	k               as integer                  '' look ahead cnt (1..MAXK)

	head            as FBTOKEN ptr
	tail            as FBTOKEN ptr

	currchar        as uinteger                 '' current char
	lahdchar1       as uinteger                 '' look ahead first char
	lahdchar2       as uinteger                 '' look ahead second char

	linenum         as integer                  '' logical line after #line remapping
	physical_linenum as integer                 '' physical line within the current file
	raw_linenum     as integer                 '' advances on consumed input, including lookahead
	raw_after_cr    as integer                 '' CRLF is one physical line break
	column          as integer
	utf8_continuations_left as integer
	utf8_sequence_first as integer
	lasttk_id       as integer
	last_source     as LEX_LOCATION
	nonphysical_token_count as longint

	reclevel        as integer                  '' PP recursion
	currmacro       as FBSYMBOL ptr             '' used to check macro recursion
	macrodepth      as integer
	macrostack(0 to LEX_MAXMACROSTACK-1) as FBSYMBOL ptr
	macroresume(0 to LEX_MAXMACROSTACK-1) as integer
	'' Observation frames follow actual replacement lengths, independently of
	'' the recursion stack (argument scanning may consume an older remainder).
	semantic_macro_depth as integer
	semantic_macro_ids(0 to LEX_MAXMACROSTACK-1) as longint
	semantic_macro_resume(0 to LEX_MAXMACROSTACK-1) as integer
	semantic_eval_origin as longint
	semantic_probe as integer
	semantic_last_macro_token as integer

	kwdns           as FBSYMBOL ptr             '' used by the PP
	kind            as LEX_TKCTX_CONTEXT        '' the kind of lexer context

	'' last #define's text
	deflen          as integer

	union
		type
			defptr              as zstring ptr
			deftext             as DZSTRING
		end type

		type
			defptrw             as wstring ptr
			deftextw            as DWSTRING
		end type
	end union

	'' input buffer
	bufflen         as integer

	union
		type
			buffptr             as zstring ptr
			buff                as zstring * LEX_MAXBUFFCHARS+1
		end type

		type
			buffptrw            as wstring ptr
			buffw               as wstring * LEX_MAXBUFFCHARS+1
		end type
	end union

	filepos         as integer
	lastfilepos     as integer
	physfilepos     as integer

	currline        as DZSTRING                 '' current line in text form

	after_space     as integer
end type

'' Temporary lexer state used by parser lookahead that must not consume input.
'' The token buffers and owned dynamic strings are copied into the probe
'' context so debug line collection cannot mutate the active parser context.
type LEX_PROBE_CTX
	ctx             as LEX_TKCTX
	parent          as LEX_TKCTX ptr
	insidemacro     as integer
	hostfilepos     as integer
	defptr_offset   as integer
	defptrw_offset  as integer
end type

type LEX_CTX
	ctxTB( 0 TO FB_MAXINCRECLEVEL-0 ) as LEX_TKCTX
	ctx             as LEX_TKCTX ptr

	insidemacro     as integer
end type


type LEXPP_ARG
	union
		text        as DZSTRING
		textw       as DWSTRING
	end union
	semantic_first as LEX_LOCATION
	semantic_last as LEX_LOCATION
	semantic_has_source as integer
	semantic_numeric_head as integer
end type

type LEXPP_ARGTB
	tb(0 to FB_MAXDEFINEARGS-1) as LEXPP_ARG
	count as integer
end type


declare sub lexInit _
	( _
		byval ctx_kind as LEX_TKCTX_CONTEXT _
	)

declare sub lexProbeBegin _
	( _
		byref probe as LEX_PROBE_CTX _
	)

declare sub lexProbeEnd _
	( _
		byref probe as LEX_PROBE_CTX _
	)

declare sub lexReinitEvalCtx _
	( _
	)

declare sub lexEnd _
	( _
	)

declare sub lexPushCtx _
	( _
	)

declare sub lexPopCtx _
	( _
	)

declare function lexGetToken _
	( _
		byval flags as LEXCHECK = LEXCHECK_EVERYTHING _
	) as integer

declare function lexGetClass _
	( _
		byval flags as LEXCHECK = LEXCHECK_EVERYTHING _
	) as integer

declare function lexGetText _
	( _
	) as zstring ptr

declare sub lexEatToken _
	( _
		byval token as zstring ptr, _
		byval flags as LEXCHECK = LEXCHECK_EVERYTHING _
	)

declare sub lexPPOnlyEmitToken( )
declare sub lexPPOnlyEmitText( byref s as string )
declare sub lexSkipToken( byval flags as LEXCHECK = LEXCHECK_EVERYTHING )

declare function lexGetLookAheadClass _
	( _
		byval k as integer, _
		byval flags as LEXCHECK = LEXCHECK_EVERYTHING _
	) as integer

declare function lexGetLookAhead _
	( _
		byval k as integer, _
		byval flags as LEXCHECK = LEXCHECK_EVERYTHING _
	) as integer

declare sub lexReadLine _
	( _
		byval endchar as uinteger = cuint( INVALID ), _
		byval dst as zstring ptr, _
		byval skipline as integer = FALSE _
	)

declare sub lexSkipLine _
	( _
	)

declare sub lexNextToken _
	( _
		byval t as FBTOKEN ptr, _
		byval flags as LEXCHECK = LEXCHECK_EVERYTHING _
	)

declare function lexGetCurrentLocation( ) as LEX_LOCATION
declare function lexGetLastLocation( ) as LEX_LOCATION
'' Output forms avoid filename-sized return buffers in recursive parsers.
declare sub lexCopyCurrentLocation( byref destination as LEX_LOCATION )
declare sub lexCopyLastLocation( byref destination as LEX_LOCATION )
declare function lexGetNonphysicalTokenCount( ) as longint
'' Logical replacement remainder, including already prefetched characters.
declare function lexGetMacroRemainingUnits( ) as longint

declare function lexCurrentChar _
	( _
	) as uinteger

declare function lexGetLookAheadChar _
	( _
	) as uinteger

declare function lexGetLookAheadChar2 _
	( _
	) as uinteger

declare sub lexAdvanceByteColumn(byval source_byte as uinteger, byref column as integer, _
	byref continuations_left as integer, byref sequence_first as integer)

declare sub lexEatChar( )

declare function lexEatWhitespace( ) as integer

declare function lexPeekCurrentLine _
	( _
		byref token_pos as string, _
		byval do_trim as integer _
	) as string

declare sub lexCheckToken _
	( _
		byval flags as LEXCHECK _
	)

declare function hMatchIdOrKw _
	( _
		byval txt as const zstring ptr, _
		byval flags as LEXCHECK = LEXCHECK_EVERYTHING _
	) as integer

declare function hMatch _
	( _
		byval token as integer, _
		byval flags as LEXCHECK = LEXCHECK_EVERYTHING _
	) as integer

''
'' macros
''

#define lexLineNum( ) (lex.ctx->linenum)

#define lexGetLastToken( ) (lex.ctx->lasttk_id)

#define lexGetTextW( ) (@lex.ctx->head->textw)

#define lexGetTextLen( ) (lex.ctx->head->len)

#define lexGetType( ) (lex.ctx->head->dtype)

declare function fbSemanticModelNamespaceLookupApplied _
	( byval chain_ as FBSYMCHAIN ptr, byref kind as const string ) as FBSYMCHAIN ptr

'' Observe parser requests, not the lexer lookahead that populated this cache.
'' The observer returns this exact chain without allocating native chain slots.
#define lexGetSymChain( ) (fbSemanticModelNamespaceLookupApplied(lex.ctx->head->sym_chain, "parser-token"))

#define lexGetPeriodPos( ) (lex.ctx->head->prdpos)

#define lexGetHasSlash( ) (lex.ctx->head->hasesc)

#define lexGetSuffixChar( ) (lex.ctx->head->suffixchar)

#define lexGetLiteralHasSuffix( ) (lex.ctx->head->hassuffix)

#define lexGetHead( ) (lex.ctx->head)

#define lexCurrLineGet( ) (lex.ctx->currline.data)

#define lexCurrLineReset( ) DZstrReset( lex.ctx->currline )

''
'' inter-module globals
''
extern lex as LEX_CTX

'' end of lexer/lex.bi
