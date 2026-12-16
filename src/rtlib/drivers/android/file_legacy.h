/*
 * Project: FreeBASIC Android runtime
 * File: drivers/android/file_legacy.h
 * Purpose: Resolve existing files for programs written on Windows or DOS.
 * Responsibilities: Handle BASIC string padding and unambiguous case changes.
 * Directory components and creation of new files keep Android's spelling.
 */
#ifndef FB_ANDROID_FILE_LEGACY_H
#define FB_ANDROID_FILE_LEGACY_H

#include <dirent.h>
#include <errno.h>
#include <limits.h>
#include <strings.h>

/* A fixed-length BASIC string is padded on the right with spaces. On Linux
   those spaces are legal filename bytes. In particular OPEN FOR BINARY can
   silently create an empty second file if its first r+b lookup misses.
   Keep exact names first and leave unusual names alone unless requested. */
static const char *fb_hAndroidReadPath( const char *path, const char *mode,
                                      char *buffer )
{
	const char *enabled;
	const char *base, *separator;
	size_t prefix, length;
	struct stat info;
	DIR *dir;
	struct dirent *entry;
	int found = FALSE;

	if( mode[0] != 'r' )
		return path;
	enabled = getenv( "FB_ANDROID_LEGACY_FILENAMES" );
	if( enabled == NULL || strcmp( enabled, "1" ) != 0 )
		return path;

	if( lstat( path, &info ) == 0 || errno != ENOENT )
		return path;

	/* OPEN normalizes separators before it calls us. FILEEXISTS and
	   FILELEN also come here, but pass the original BASIC string. */
	base = strrchr( path, '/' );
	separator = strrchr( path, '\\' );
	if( separator && (!base || separator > base) )
		base = separator;
	base = base ? base + 1 : path;
	prefix = (size_t)(base - path);
	length = strlen( base );
	if( prefix >= PATH_MAX || length >= PATH_MAX - prefix )
		return path;

	while( length > 0 && base[length - 1] == ' ' )
		--length;
	if( length == 0 || (length == 1 && base[0] == '.') ||
	    (length == 2 && base[0] == '.' && base[1] == '.') )
		return path;

	memcpy( buffer, path, prefix + length );
	buffer[prefix + length] = '\0';
	if( separator )
		fb_hConvertPath( buffer );
	if( separator || base[length] != '\0' ) {
		if( lstat( buffer, &info ) == 0 )
			return buffer;
		if( errno != ENOENT )
			return path;
	}

	/* Each lookup owns a directory stream. Using BASIC's DIR iterator here
	   would disturb programs that open files as they enumerate them. */
	buffer[prefix] = '\0';
	dir = opendir( prefix ? buffer : "." );
	if( dir == NULL )
		return path;
	errno = 0;
	while( (entry = readdir( dir )) != NULL ) {
		if( strlen( entry->d_name ) != length ||
		    strncasecmp( entry->d_name, base, length ) != 0 )
			continue;
		if( found ) {
			/* Never choose between two names by directory iteration order. */
			found = FALSE;
			break;
		}
		memcpy( buffer + prefix, entry->d_name, length + 1 );
		found = TRUE;
	}
	if( errno != 0 )
		found = FALSE;
	closedir( dir );
	return found ? buffer : path;
}

#endif
/* end of drivers/android/file_legacy.h */
