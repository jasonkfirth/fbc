/*
    Project: FreeBASIC runtime console input
    ------------------------------
    File: drivers/unix/io_readstr.c
    Purpose: Read console lines through the active platform input service.
    Responsibilities: Retain interactive editing and bounded stream reads.
    This file intentionally does NOT contain: file ownership or key translation.
*/

#include "../../fb.h"
#include "fb_private_console.h"
#include <fcntl.h>
#include <limits.h>
#include <termios.h>

static size_t hUtf8ExpectedLength( unsigned char first_byte )
{
	if( first_byte >= 0xC2 && first_byte <= 0xDF )
		return 2;
	if( first_byte >= 0xE0 && first_byte <= 0xEF )
		return 3;
	if( first_byte >= 0xF0 && first_byte <= 0xF4 )
		return 4;
	return 1;
}

static int hUtf8SequenceIsValid( const unsigned char *text, size_t length )
{
	size_t index;
	unsigned char first_byte = text[0];

	if( hUtf8ExpectedLength( first_byte ) != length )
		return FALSE;
	for( index = 1; index < length; ++index ) {
		if( (text[index] & 0xC0) != 0x80 )
			return FALSE;
	}
	if( length == 3 && first_byte == 0xE0 && text[1] < 0xA0 )
		return FALSE;
	if( length == 3 && first_byte == 0xED && text[1] >= 0xA0 )
		return FALSE;
	if( length == 4 && first_byte == 0xF0 && text[1] < 0x90 )
		return FALSE;
	if( length == 4 && first_byte == 0xF4 && text[1] > 0x8F )
		return FALSE;
	return TRUE;
}

static size_t hUtf8PreviousCharacterLength( const char *text, size_t length )
{
	size_t start = length - 1;
	unsigned char byte = (unsigned char)text[start];
	size_t sequence_length;

	if( (byte & 0xC0) == 0x80 ) {
		while( start > 0 && length - start < 4 &&
		       (((unsigned char)text[start] & 0xC0) == 0x80) )
			--start;
	}
	sequence_length = length - start;
	if( hUtf8SequenceIsValid( (const unsigned char *)text + start, sequence_length ) )
		return sequence_length;
	return 1;
}

#if !defined(HOST_LINUX) || !defined(IUTF8)
static int hUtf8IsPendingContinuation( const char *text, size_t length,
	                                  int character, size_t expected_length )
{
	size_t start = length;
	size_t present_length;

	if( character < 0x80 || character > 0xBF || length == 0 )
		return FALSE;
	--start;
	while( start > 0 && length - start < 4 &&
	       (((unsigned char)text[start] & 0xC0) == 0x80) )
		--start;
	present_length = length - start;
	if( hUtf8ExpectedLength( (unsigned char)text[start] ) != expected_length ||
	    present_length >= expected_length )
		return FALSE;
	while( ++start < length ) {
		if( ((unsigned char)text[start] & 0xC0) != 0x80 )
			return FALSE;
	}
	return TRUE;
}

static void hSetCursorAfterCharacter( int column, int row, int columns )
{
	BG_LOCK();
	if( column >= columns - 1 ) {
		fb_console_context.cur_x = 1;
		if( row < fb_console_context.h )
			fb_console_context.cur_y = row + 1;
	} else {
		fb_console_context.cur_x = column + 1;
		fb_console_context.cur_y = row;
	}
	BG_UNLOCK();
}
#endif

#if defined(HOST_LINUX) && defined(IUTF8)
static char *hReadUtf8Line( char *buffer, int len, int *handled )
{
	FILE *input = fb_console_context.f_in;
	struct termios saved_mode, line_mode;
	int saved_flags, descriptor = fb_console_context.h_in;
	int start_x, start_y;
	char *result;

	*handled = FALSE;
	if( input == NULL || descriptor < 0 )
		return NULL;
	BG_LOCK();
	start_x = fb_console_context.cur_x;
	start_y = fb_console_context.cur_y;
	BG_UNLOCK();

	saved_flags = fcntl( descriptor, F_GETFL, 0 );
	if( saved_flags == -1 || tcgetattr( descriptor, &saved_mode ) != 0 )
		return NULL;

	line_mode = saved_mode;
	line_mode.c_lflag |= (tcflag_t)(ICANON | ECHO);
	line_mode.c_iflag |= (tcflag_t)IUTF8;

	/* Canonical UTF-8 erase requires blocking input and IUTF8 on Linux. */
	if( fcntl( descriptor, F_SETFL, saved_flags & ~O_NONBLOCK ) == -1 )
		return NULL;
	if( tcsetattr( descriptor, TCSANOW, &line_mode ) != 0 ) {
		fcntl( descriptor, F_SETFL, saved_flags );
		return NULL;
	}
	*handled = TRUE;

	clearerr( input );
	result = fgets( buffer, len, input );

	if( tcsetattr( descriptor, TCSANOW, &saved_mode ) != 0 )
		result = NULL;
	if( fcntl( descriptor, F_SETFL, saved_flags ) == -1 )
		result = NULL;
	if( result != NULL ) {
		BG_LOCK();
		fb_console_context.cur_x = start_x;
		fb_console_context.cur_y = start_y;
		BG_UNLOCK();
		fb_hConsoleUpdateBuffer( buffer, strlen( buffer ) );
	}

	return result;
}
#endif

char *fb_ConsoleReadStr( char *buffer, ssize_t len )
{
	int k, x, y, cols;
	size_t pos = 0u;
	char ch[2] = { 0, '\0' };
#if !defined(HOST_LINUX) || !defined(IUTF8)
	size_t utf8_expected_length = 0, utf8_pending_length = 0;
	int utf8_start_x = 1, utf8_start_y = 1;
#endif

	if( (buffer == NULL) || (len <= 0) )
		return NULL;
	/* libc fgets takes an int capacity, matching the public read dispatcher. */
	if( len > INT_MAX )
		len = INT_MAX;

#ifdef HOST_AMIGA
	/* The native console remains initialized when Input() is redirected.
	   Files carry LF line endings and do not implement console key polling;
	   sending them through the interactive CR editor can wait forever. */
	if (fb_ConsoleIsRedirected(TRUE))
		return fgets(buffer, (int)len, stdin);
#endif
	if (!fb_console_context.inited)
		return fgets(buffer, (int)len, stdin);

	fb_ConsoleGetSize(&cols, NULL);
	if (cols <= 0)
		cols = 1;

#if defined(HOST_LINUX) && defined(IUTF8)
	{
		int handled;
		char *result = hReadUtf8Line( buffer, (int)len, &handled );
		if( handled )
			return result;
	}
#endif

	do {
		while( ((k = fb_hGetCh(TRUE)) < 0) || (k > 0xFF) )
			fb_Delay( 10 );

		fb_ConsoleGetXY(&x, &y);

		if (k == 8) {
			if (pos > 0u) {
				size_t delete_bytes;

#if !defined(HOST_LINUX) || !defined(IUTF8)
				if( utf8_expected_length != 0 && utf8_pending_length < pos ) {
					delete_bytes = utf8_pending_length;
					utf8_expected_length = 0;
					utf8_pending_length = 0;
				} else
#endif
					delete_bytes = hUtf8PreviousCharacterLength( buffer, pos );

				if (x > 1) {
					x--;
				} else {
					x = cols;
					if (y > 1)
						y--;
					else {
						x = y = 1;
					}
				}
				fb_hTermOut(SEQ_LOCATE, x-1, y-1);
				fb_hTermOut(SEQ_DEL_CHAR, 0, 0);
				pos -= delete_bytes;
			}
		} else if (k != '\t') {
			if (pos + 1u < (size_t)len) {
#if !defined(HOST_LINUX) || !defined(IUTF8)
					int utf8_continuation = FALSE;
					int utf8_character_x = x, utf8_character_y = y;

				if( utf8_expected_length != 0 ) {
					utf8_continuation = hUtf8IsPendingContinuation(
						buffer, pos, k, utf8_expected_length );
					if( utf8_continuation ) {
						utf8_character_x = utf8_start_x;
						utf8_character_y = utf8_start_y;
						++utf8_pending_length;
					} else {
						utf8_expected_length = 0;
						utf8_pending_length = 0;
					}
				}
#endif

				/* Only byte-valued keys reach the line buffer. */
				buffer[pos++] = ch[0] = (char)k;
				fb_ConsolePrintBuffer(ch, 0);
#if !defined(HOST_LINUX) || !defined(IUTF8)
					if( utf8_continuation ) {
						hSetCursorAfterCharacter( utf8_character_x, utf8_character_y, cols );
						if( utf8_pending_length == utf8_expected_length ) {
							utf8_expected_length = 0;
							utf8_pending_length = 0;
						}
					} else {
						utf8_expected_length = hUtf8ExpectedLength( (unsigned char)k );
						if( utf8_expected_length > 1 ) {
							utf8_pending_length = 1;
							utf8_start_x = x;
							utf8_start_y = y;
						} else {
							utf8_expected_length = 0;
							utf8_pending_length = 0;
						}
					}
#endif
				if (x == cols && k < 0x80)
					fputc( '\n', stdout );
			}
		}
	} while (k != '\r');

	fputc( '\n', stdout );
	buffer[pos] = '\0';

	return buffer;
}

/* end of drivers/unix/io_readstr.c */
