/*
 * Project: FreeBASIC runtime library
 * File: drivers/darwin/sys_getexepath.c
 * Purpose: get the executable path.
 * Responsibilities: Target-specific runtime support for darwin.
 * This file intentionally does NOT contain: Compiler parsing or portable runtime policy.
 */
#include "../../fb.h"
#include "mach-o/dyld.h"
#include <TargetConditionals.h>

#if TARGET_OS_IOS
/* Like Android's app files path, this is installed before the BASIC thread
   starts. It remains immutable while the runtime serves EXEPATH requests. */
static char ios_files_path[MAX_PATH];

void fb_hIosSetAppFilesPath( const char *path );
void fb_hIosSetAppFilesPath( const char *path )
{
	size_t length = path != NULL ? strnlen( path, sizeof( ios_files_path ) ) : 0;

	ios_files_path[0] = '\0';
	if( length != 0 && length < sizeof( ios_files_path ) && path[0] == '/' )
		memcpy( ios_files_path, path, length + 1 );
}
#endif

char *fb_hGetExePath( char *dst, ssize_t maxlen )
{
	char *p;
	uint32_t len;

	if( dst == NULL || maxlen <= 0 || (size_t)maxlen > UINT32_MAX )
		return NULL;
	len = (uint32_t)maxlen;
#if TARGET_OS_IOS
	if( ios_files_path[0] != '\0' ) {
		size_t length = strlen( ios_files_path );
		if( length >= (size_t)maxlen ) {
			dst[0] = '\0';
			return NULL;
		}
		memcpy( dst, ios_files_path, length + 1 );
		return dst;
	}
#endif
	if (_NSGetExecutablePath(dst, &len) == 0) {
		p = strrchr(dst, '/');
		if (p == dst) /* keep the "/" rather than returning "" */
			*(p + 1) = '\0';
		else if (p) {
			*p = '\0';
			/* OS X likes to append "/." to the path, so remove it */
			if (p - dst >= 2 && *(p-2) == '/' && *(p-1) == '.')
				*(p-2) = '\0';
		} else
			dst[0] = '\0';
	} else {
		p = NULL;
	}

	return p;
}

/* end of drivers/darwin/sys_getexepath.c */
