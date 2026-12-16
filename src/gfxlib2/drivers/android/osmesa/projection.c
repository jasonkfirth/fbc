/*
 * FreeBASIC Android desktop OpenGL support
 * File: osmesa/projection.c
 * Purpose: Supply the GLU camera transforms used by legacy BASIC programs.
 * Responsibilities: Construct a view basis and a perspective frustum.
 * No context management, rendering loop or other GLU services belong here.
 */
#include <GL/gl.h>
#include <math.h>

/* The BASIC GLU bindings declare both functions with C double arguments.
 * Weak definitions let a separately linked GLU implementation own them. */
void gluPerspective(double fovy, double aspect, double near_z, double far_z);
void gluLookAt(double eye_x, double eye_y, double eye_z,
               double center_x, double center_y, double center_z,
               double up_x, double up_y, double up_z);

__attribute__((weak))
void gluPerspective(double fovy, double aspect, double near_z, double far_z)
{
	/* GLU supplies a full vertical angle in degrees. The frustum uses
	 * the half angle, converted to radians, at the near clipping plane. */
	const double half_angle = fovy * (3.14159265358979323846 / 360.0);
	const double top = near_z * tan(half_angle);
	const double right = top * aspect;

	if (aspect == 0.0 || near_z == far_z || top == 0.0)
		return;
	glFrustum(-right, right, -top, top, near_z, far_z);
}

typedef struct {
	double x, y, z;
} VECTOR;

static int normalize(VECTOR *v)
{
	double length = sqrt(v->x * v->x + v->y * v->y + v->z * v->z);

	if (length == 0.0 || !isfinite(length))
		return 0;

	v->x /= length;
	v->y /= length;
	v->z /= length;
	return 1;
}

static VECTOR cross(VECTOR a, VECTOR b)
{
	VECTOR result = {
		a.y * b.z - a.z * b.y,
		a.z * b.x - a.x * b.z,
		a.x * b.y - a.y * b.x
	};
	return result;
}

__attribute__((weak))
void gluLookAt(double eye_x, double eye_y, double eye_z,
               double center_x, double center_y, double center_z,
               double up_x, double up_y, double up_z)
{
	VECTOR forward = { center_x - eye_x, center_y - eye_y, center_z - eye_z };
	VECTOR up = { up_x, up_y, up_z };
	VECTOR side;

	if (!normalize(&forward))
		return;
	side = cross(forward, up);
	if (!normalize(&side))
		return;
	up = cross(side, forward);

	/* OpenGL consumes columns and looks down negative Z. The translation
	 * is post-multiplied so the eye moves to the origin before rotation. */
	const GLdouble view[16] = {
		side.x, up.x, -forward.x, 0.0,
		side.y, up.y, -forward.y, 0.0,
		side.z, up.z, -forward.z, 0.0,
		0.0,    0.0,  0.0,        1.0
	};
	glMultMatrixd(view);
	glTranslated(-eye_x, -eye_y, -eye_z);
}

/* end of osmesa/projection.c */
