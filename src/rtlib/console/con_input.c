/*
 * Project: FreeBASIC runtime library
 * File: console/con_input.c
 * Purpose: input function.
 * Responsibilities: Console input, output, cursor state and PRINT formatting.
 * This file intentionally does NOT contain: Compiler parsing or unrelated runtime subsystems.
 */
#include "fb.h"

FBCALL int fb_ConsoleInput( FBSTRING_ACCESS *text, int addquestion, int addnewline )
{
	FB_INPUTCTX *ctx;
	int res;

	fb_DevScrnInit_Read( );

	if( fb_IsRedirected( TRUE ) )
	{
		fb_PrintBufferEx( NULL, 0, FB_PRINT_FORCE_ADJUST );
		if( text != NULL )
		{
			if( text->data != NULL )
				fb_PrintString( 0, text, 0 );
			else
				fb_hStrDelTemp( text );

			if( addquestion != FB_FALSE )
				fb_PrintFixString( 0, "? ", 0 );
		}

		return fb_FileInput( 0 );
	}

    ctx = FB_TLSGETCTX( INPUT );

	fb_StrDelete( &ctx->str );
	ctx->handle = 0;
	ctx->status = 0;
	ctx->index = 0;

	res = fb_LineInput( text, &ctx->str, -1, 0, addquestion, addnewline );

	return res;
}

/* end of console/con_input.c */
