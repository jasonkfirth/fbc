/*
 * Project: FreeBASIC runtime library
 * File: drivers/unix/file_dir.c
 * Purpose: dir().
 * Responsibilities: Target-specific runtime support for unix.
 * This file intentionally does NOT contain: Compiler parsing or portable runtime policy.
 */
#include "../../fb.h"
#include <sys/stat.h>
#include <dirent.h>
#ifdef HOST_ANDROID
#include "../android/file_legacy.h"
#endif

typedef struct _FB_DIRCTX {
	int in_use;
	int attrib;
	DIR *dir;
	char filespec[MAX_PATH];
	char dirname[MAX_PATH];
} FB_DIRCTX;

static void close_dir_internal ( FB_DIRCTX *ctx )
{
	closedir( ctx->dir );
	ctx->in_use = FALSE;
}

void fb_DIRCTX_Destructor ( void* data )
{
	FB_DIRCTX *ctx = (FB_DIRCTX *)data;
	if( ctx->in_use )
		close_dir_internal( ctx );
}

static void close_dir ( void )
{
	FB_DIRCTX *ctx = FB_TLSGETCTX( DIR );
	close_dir_internal( ctx );
}

static int get_attrib ( const char *name, struct stat *info )
{
	int attrib = 0;
	mode_t mask;

	/* read only */
	if( info->st_uid == geteuid() )
		mask = S_IWUSR;
	else if( info->st_gid == getegid() ) 
		mask = S_IWGRP;
	else
		mask = S_IWOTH;

    if( (info->st_mode & mask) == 0 )
		attrib |= 0x1;

	if( name[0] == '.' )
		attrib |= 0x2;	/* hidden */

	if( S_ISCHR( info->st_mode ) || S_ISBLK( info->st_mode ) || S_ISFIFO( info->st_mode ) || S_ISSOCK( info->st_mode ) )
		attrib |= 0x4;	/* system */

	if( S_ISDIR( info->st_mode ) )
		attrib |= 0x10;	/* directory */
	else
		attrib |= 0x20;	/* archive */

	return attrib;
}

static int match_spec( char *name )
{
	FB_DIRCTX *ctx = FB_TLSGETCTX( DIR );
	char *any = NULL;
	char *spec;

	spec = ctx->filespec;

	while( ( *spec ) || ( *name ) )
	{
		switch( *spec )
		{
			case '*':
				any = spec;
				spec++;
				while( ( *name != *spec ) && ( *name ) )
					name++;
				break;

			case '?':
				spec++;
				if( *name )
					name++;
				break;

			default:
				if( *spec != *name )
				{
					if( ( any ) && ( *name ) )
						spec = any;
					else
						return FALSE;
				}
				else
				{
					spec++;
					name++;
				}
				break;
		}
	}

	return TRUE;
}

static char *find_next ( int *attrib )
{
	FB_DIRCTX *ctx = FB_TLSGETCTX( DIR );
	char *name = NULL;
	struct stat	info;
	struct dirent *entry;
	char buffer[MAX_PATH];

	for( ;; )
	{
		entry = readdir( ctx->dir );
		if( !entry )
		{
			close_dir( );
			return NULL;
		}
		name = entry->d_name;
		strncpy( buffer, ctx->dirname, MAX_PATH );
		buffer[MAX_PATH-1] = '\0';
		strncat( buffer, name, MAX_PATH - strlen( buffer ) - 1 );
		buffer[MAX_PATH-1] = '\0';

		if( stat( buffer, &info ) )
			continue;

		*attrib = get_attrib( name, &info );
		if( ( ( *attrib & ~ctx->attrib ) == 0 ) && match_spec( name ) )
			return name;
	}
}

FBCALL FBSTRING_ACCESS *fb_Dir( FBSTRING_ACCESS *filespec, int attrib, int *out_attrib )
{
	FB_DIRCTX *ctx;
	FBSTRING_ACCESS *res;
	ssize_t len;
	int tmp_attrib;
	const char *name;
	char *p;
#ifdef HOST_ANDROID
	/* The selected basename remains live until the final BASIC string copy. */
	char resolved[PATH_MAX];
#endif
	struct stat	info;
	
	if( out_attrib == NULL ) 
		out_attrib = &tmp_attrib;

	len = FB_STRSIZE( filespec );
	name = NULL;

	ctx = FB_TLSGETCTX( DIR );

	if( len > 0 )
	{
		/* findfirst */

		if( ctx->in_use )
			close_dir( );

		if( strchr( filespec->data, '*' ) || strchr( filespec->data, '?' ) )
		{
			/* we have a pattern */

			p = strrchr( filespec->data, '/' );
			if( p )
			{
				strncpy( ctx->filespec, p + 1, MAX_PATH );
				ctx->filespec[MAX_PATH-1] = '\0';
				len = (p - filespec->data) + 1;
				if( len > MAX_PATH - 1 )
					len = MAX_PATH - 1;
				memcpy( ctx->dirname, filespec->data, (size_t)len );
				ctx->dirname[len] = '\0';
			}
				else
				{
					strncpy( ctx->filespec, filespec->data, MAX_PATH );
					ctx->filespec[MAX_PATH-1] = '\0';
					memcpy( ctx->dirname, "./", sizeof( "./" ) );
				}

				/* Make sure these patterns work just like on Win32/DOS */
				if( (!strcmp( ctx->filespec, "*.*" )) || (!strcmp( ctx->filespec, "*." )) )
				{
					ctx->filespec[0] = '*';
					ctx->filespec[1] = '\0';
				}

			if( (attrib & 0x10) == 0 )
				attrib |= 0x20;
			ctx->attrib = attrib;
			ctx->dir = opendir( ctx->dirname );
			if( ctx->dir )
			{
				name = find_next( out_attrib );
				if( name )
					ctx->in_use = TRUE;
			}
		}
		else
		{
			/* A direct DIR query must see the same file as OPEN. Keep
			   wildcard enumeration on the original directory stream. */
			const char *path = filespec->data;
#ifdef HOST_ANDROID
			path = fb_hAndroidReadPath( path, "r", resolved );
#endif
			if( !stat( path, &info ) )
			{
				tmp_attrib = get_attrib( path, &info );
				if( (tmp_attrib & ~attrib ) == 0 )
				{
					name = strrchr( path, '/' );
					if( !name )
						name = path;
					else
						name++;
					*out_attrib = tmp_attrib;
				}
			}
		}
	}
	else 
	{
		/* findnext */
		if( ctx->in_use )
			name = find_next( out_attrib );
	}

	FB_STRLOCK();

	/* store filename if found */
	if( name ) {
		size_t name_len = strlen( name );
		res = NULL;
		if( name_len <= (size_t)FB_STRSIZEMSK ) {
			len = (ssize_t)name_len;
			res = fb_hStrAllocTemp_NoLock( NULL, len );
		}
		if( res )
			fb_hStrCopy( res->data, name, len );
		else
			res = &fb_ctx.null_desc;
	} else {
		res = &fb_ctx.null_desc;
		*out_attrib = 0;
	}

	fb_hStrDelTemp_NoLock( filespec );

	FB_STRUNLOCK();

	return res;
}

/* end of drivers/unix/file_dir.c */
