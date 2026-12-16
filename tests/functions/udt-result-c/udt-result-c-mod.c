/*
    Project: FreeBASIC compiler tests
    File: udt-result-c-mod.c
    Purpose: Check native C interoperability for small record returns.
    Responsibilities: Generate and check byte patterns for both call directions.
    This file intentionally does NOT implement the FreeBASIC test driver.
*/

#define DEFINE_T( N ) \
	typedef struct { unsigned char b[N]; } T##N; \
	T##N c##N( void ) \
	{ \
		T##N r; \
		int i; \
		for( i = 0; i < N; i++ ) \
			r.b[i] = 10 * N + i; \
		return r; \
	} \
	T##N fb##N( void ); \
	int check_fb##N( void ) \
	{ \
		T##N a[2]; \
		int i, ok = 1; \
		a[1].b[0] = 0xAA; \
		a[0] = fb##N(); \
		for( i = 0; i < N; i++ ) \
			ok &= ( a[0].b[i] == 20 * N + i ); \
		ok &= ( a[1].b[0] == 0xAA ); \
		return ok; \
	}

DEFINE_T( 1 )
DEFINE_T( 2 )
DEFINE_T( 3 )
DEFINE_T( 4 )
DEFINE_T( 5 )
DEFINE_T( 6 )
DEFINE_T( 7 )
DEFINE_T( 8 )

/* end of udt-result-c-mod.c */
