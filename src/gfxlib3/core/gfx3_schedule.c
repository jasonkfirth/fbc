/*
 * FreeBASIC gfxlib3: gfx3_schedule.c
 * Purpose: Expose independent draws to the existing GPU batch builders.
 * Responsibilities: Bound footprints, preserve hazards and group ready work.
 * This file intentionally does NOT contain queue locks, GPU calls or fences.
 */

#include "../gfx3_schedule.h"

/*
	Limit the all-pairs dependency scan to a small part of the producer's
	staging array. A window boundary costs an opportunity to batch, never an
	ordering guarantee. Regular tile maps have a linear path below.
*/
#define SCHEDULE_WINDOW 128u

typedef struct DRAW {
	FB_GFX3_HANDLE target;
	FB_GFX3_HANDLE source;
	FB_GFX3_RECT bounds;
	uint32_t kind;
	uint32_t mode;
	uint32_t alpha;
	int multiple_sources;
} DRAW;

/* ------------------------------------------------------------------------- */
/* Inclusive write bounds                                                    */
/* ------------------------------------------------------------------------- */

static void include_box(DRAW *draw, const FB_GFX3_RECT *clip,
	int32_t left, int32_t top, int64_t right, int64_t bottom)
{
	FB_GFX3_RECT *bounds = &draw->bounds;

	if (left < clip->x1)
		left = clip->x1;
	if (top < clip->y1)
		top = clip->y1;
	if (right > clip->x2)
		right = clip->x2;
	if (bottom > clip->y2)
		bottom = clip->y2;
	if ((left > right) || (top > bottom))
		return;
	if (left < bounds->x1)
		bounds->x1 = left;
	if (top < bounds->y1)
		bounds->y1 = top;
	if (right > bounds->x2)
		bounds->x2 = (int32_t)right;
	if (bottom > bounds->y2)
		bounds->y2 = (int32_t)bottom;
}

static void include_endpoints(DRAW *draw, const FB_GFX3_RECT *clip,
	int32_t x1, int32_t y1, int32_t x2, int32_t y2)
{
	include_box(draw, clip, (x1 < x2) ? x1 : x2, (y1 < y2) ? y1 : y2,
		(x1 > x2) ? x1 : x2, (y1 > y2) ? y1 : y2);
}

static int include_blit(DRAW *draw, const FB_GFX3_BLIT_COMMAND *blit)
{
	const FB_GFX3_RECT *source = &blit->source_rect;

	if ((blit->source == 0) || (blit->source == draw->target) ||
	    (source->x1 > source->x2) || (source->y1 > source->y2))
		return FALSE;
	if ((draw->source != 0) && (draw->source != blit->source))
		draw->multiple_sources = TRUE;
	draw->source = blit->source;
	draw->mode = blit->mode;
	draw->alpha = blit->alpha;
	include_box(draw, &blit->clip, blit->destination_x, blit->destination_y,
		(int64_t)blit->destination_x + source->x2 - source->x1,
		(int64_t)blit->destination_y + source->y2 - source->y1);
	return TRUE;
}

/* Both GPU backends already accept mixed primitive runs in one winner pass. */
static uint32_t batch_kind(uint32_t type)
{
	switch (type) {
	case FB_GFX3_COMMAND_LINE:
	case FB_GFX3_COMMAND_LINES:
	case FB_GFX3_COMMAND_RECTANGLE:
	case FB_GFX3_COMMAND_RECTANGLES:
	case FB_GFX3_COMMAND_ELLIPSE:
		return FB_GFX3_COMMAND_POINTS;
	default:
		return type;
	}
}

static void draw_init(DRAW *draw, FB_GFX3_HANDLE target, uint32_t kind)
{
	memset(draw, 0, sizeof(*draw));
	draw->target = target;
	draw->kind = kind;
	draw->bounds.x1 = INT32_MAX;
	draw->bounds.y1 = INT32_MAX;
	draw->bounds.x2 = INT32_MIN;
	draw->bounds.y2 = INT32_MIN;
}

/* Check the fixed prefix before reading count, even on a 32-bit host. */
#define PACKET_FITS(type, member, payload) \
	((size >= offsetof(type, member)) && ((payload)->count != 0u) && \
	 (((size - offsetof(type, member)) % sizeof((payload)->member[0])) == 0u) && \
	 (((size - offsetof(type, member)) / sizeof((payload)->member[0])) == (payload)->count))

static int describe_draw(const FB_GFX3_COMMAND *command, DRAW *draw)
{
	size_t size;
	uint32_t i;

	if ((command == NULL) || (command->target == 0) ||
	    (command->completion != NULL) || (command->sequence != 0) ||
	    (command->flags != 0u))
		return FALSE;
	size = fb_gfx3_command_payload_size(command);
	draw_init(draw, command->target, batch_kind(command->type));
	switch (command->type) {
	case FB_GFX3_COMMAND_CLEAR: {
		const FB_GFX3_CLEAR_COMMAND *p =
			FB_GFX3_COMMAND_PAYLOAD_AS(command, const FB_GFX3_CLEAR_COMMAND);

		if (size != sizeof(*p))
			return FALSE;
		draw->bounds = p->clip;
		break;
	}
	case FB_GFX3_COMMAND_POINTS: {
		const FB_GFX3_POINTS_COMMAND *p =
			FB_GFX3_COMMAND_PAYLOAD_AS(command, const FB_GFX3_POINTS_COMMAND);

		if (!PACKET_FITS(FB_GFX3_POINTS_COMMAND, point, p))
			return FALSE;
		for (i = 0; i < p->count; i++) {
			const FB_GFX3_POINT *point = &p->point[i];

			include_box(draw, &p->clip, point->x, point->y, point->x, point->y);
		}
		break;
	}
	case FB_GFX3_COMMAND_LINE:
	case FB_GFX3_COMMAND_LINES: {
		const FB_GFX3_LINE_COMMAND *line;
		uint32_t count = 1u;

		if (command->type == FB_GFX3_COMMAND_LINES) {
			const FB_GFX3_LINES_COMMAND *p =
				FB_GFX3_COMMAND_PAYLOAD_AS(command, const FB_GFX3_LINES_COMMAND);

			if (!PACKET_FITS(FB_GFX3_LINES_COMMAND, line, p))
				return FALSE;
			count = p->count;
			line = p->line;
		} else {
			if (size != sizeof(*line))
				return FALSE;
			line = FB_GFX3_COMMAND_PAYLOAD_AS(command, const FB_GFX3_LINE_COMMAND);
		}
		for (i = 0; i < count; i++, line++)
			include_endpoints(draw, &line->clip, line->x1, line->y1,
				line->x2, line->y2);
		break;
	}
	case FB_GFX3_COMMAND_RECTANGLE:
	case FB_GFX3_COMMAND_RECTANGLES: {
		const FB_GFX3_RECTANGLE_COMMAND *box;
		uint32_t count = 1u;

		if (command->type == FB_GFX3_COMMAND_RECTANGLES) {
			const FB_GFX3_RECTANGLES_COMMAND *p =
				FB_GFX3_COMMAND_PAYLOAD_AS(command, const FB_GFX3_RECTANGLES_COMMAND);

			if (!PACKET_FITS(FB_GFX3_RECTANGLES_COMMAND, rectangle, p))
				return FALSE;
			count = p->count;
			box = p->rectangle;
		} else {
			if (size != sizeof(*box))
				return FALSE;
			box = FB_GFX3_COMMAND_PAYLOAD_AS(command, const FB_GFX3_RECTANGLE_COMMAND);
		}
		for (i = 0; i < count; i++, box++)
			include_endpoints(draw, &box->clip, box->x1, box->y1,
				box->x2, box->y2);
		break;
	}
	case FB_GFX3_COMMAND_ELLIPSE: {
		const FB_GFX3_ELLIPSE_COMMAND *p =
			FB_GFX3_COMMAND_PAYLOAD_AS(command, const FB_GFX3_ELLIPSE_COMMAND);

		if (size != sizeof(*p))
			return FALSE;
		/* The backend owns midpoint rounding. The clip covers all spans. */
		draw->bounds = p->clip;
		break;
	}
	case FB_GFX3_COMMAND_GLYPHS: {
		const FB_GFX3_GLYPHS_COMMAND *p =
			FB_GFX3_COMMAND_PAYLOAD_AS(command, const FB_GFX3_GLYPHS_COMMAND);

		if (!PACKET_FITS(FB_GFX3_GLYPHS_COMMAND, glyph, p))
			return FALSE;
		for (i = 0; i < p->count; i++) {
			const FB_GFX3_GLYPH *g = &p->glyph[i];

			if ((g->width == 0u) || (g->width > 8u) ||
			    (g->height == 0u) || (g->height > 16u))
				return FALSE;
			include_box(draw, &p->clip, g->x, g->y,
				(int64_t)g->x + g->width - 1, (int64_t)g->y + g->height - 1);
		}
		break;
	}
	case FB_GFX3_COMMAND_BLIT:
		if ((size != sizeof(FB_GFX3_BLIT_COMMAND)) ||
		    !include_blit(draw, FB_GFX3_COMMAND_PAYLOAD_AS(command,
		     const FB_GFX3_BLIT_COMMAND)))
			return FALSE;
		break;
	case FB_GFX3_COMMAND_BLITS: {
		const FB_GFX3_BLITS_COMMAND *p =
			FB_GFX3_COMMAND_PAYLOAD_AS(command, const FB_GFX3_BLITS_COMMAND);

		if (!PACKET_FITS(FB_GFX3_BLITS_COMMAND, blit, p))
			return FALSE;
		for (i = 0; i < p->count; i++) {
			if (!include_blit(draw, &p->blit[i]))
				return FALSE;
		}
		break;
	}
	case FB_GFX3_COMMAND_TRANSFORM_BLIT: {
		const FB_GFX3_TRANSFORM_BLIT_COMMAND *p =
			FB_GFX3_COMMAND_PAYLOAD_AS(command, const FB_GFX3_TRANSFORM_BLIT_COMMAND);

		if ((size != sizeof(*p)) || (p->source == 0) ||
		    (p->source == command->target))
			return FALSE;
		draw->source = p->source;
		draw->bounds = p->clip;
		break;
	}
	default:
		/* Includes transfers, page state, PAINT, callbacks and future opcodes. */
		return FALSE;
	}
	return (draw->bounds.x1 <= draw->bounds.x2) &&
		(draw->bounds.y1 <= draw->bounds.y2);
}

#undef PACKET_FITS

/* ------------------------------------------------------------------------- */
/* Dependency levels and stable batches                                      */
/* ------------------------------------------------------------------------- */

static int depends_on(const DRAW *later, const DRAW *earlier)
{
	if (later->target != earlier->target) {
		/*
			Keep both write-before-sample and sample-before-overwrite edges.
			A filtered source can sample neighbours. Treat the entire source
			as live, and assume a multi-source packet samples any other target.
		*/
		return later->multiple_sources || earlier->multiple_sources ||
			(later->source == earlier->target) ||
			(earlier->source == later->target);
	}
	/* This also covers blending and logical operations which read the target. */
	return (later->bounds.x1 <= earlier->bounds.x2) &&
		(earlier->bounds.x1 <= later->bounds.x2) &&
		(later->bounds.y1 <= earlier->bounds.y2) &&
		(earlier->bounds.y1 <= later->bounds.y2);
}

static int same_batch(const DRAW *a, const DRAW *b)
{
	return (a->kind == b->kind) && (a->target == b->target) &&
		(a->source == b->source) && (a->mode == b->mode) &&
		(a->alpha == b->alpha);
}

static int schedule_window(const DRAW *draws, size_t count, unsigned *order)
{
	unsigned level[SCHEDULE_WINDOW];
	unsigned group[SCHEDULE_WINDOW];
	unsigned last_level = 0;
	unsigned old_runs = 1;
	unsigned new_runs = 1;
	unsigned i;
	unsigned j;

	if (count < 3u)
		return FALSE;
	for (i = 1; i < count; i++) {
		if (!same_batch(&draws[i - 1u], &draws[i]))
			old_runs++;
	}
	if (old_runs < 3u)
		return FALSE;

	/*
		All edges point forward in BASIC order, so one forward walk computes
		the longest prerequisite chain without allocating an adjacency matrix.
		Within a level keep the order of first use of each batch key. Identical
		keys at different levels can still share an ordered backend batch.
	*/
	for (i = 0; i < count; i++) {
		level[i] = 0;
		group[i] = i;
		for (j = 0; j < i; j++) {
			if ((level[j] >= level[i]) && depends_on(&draws[i], &draws[j]))
				level[i] = level[j] + 1u;
			if ((group[i] == i) && same_batch(&draws[i], &draws[j]))
				group[i] = j;
		}
		if (level[i] > last_level)
			last_level = level[i];
		j = i;
		while (j != 0u) {
			unsigned prior = order[j - 1u];

			if ((level[prior] < level[i]) ||
			    ((level[prior] == level[i]) && (group[prior] <= group[i])))
				break;
			order[j] = prior;
			j--;
		}
		order[j] = i;
	}
	if (last_level + 1u == count)
		return FALSE;
	for (i = 1; i < count; i++) {
		if (!same_batch(&draws[order[i - 1u]], &draws[order[i]]))
			new_runs++;
	}
	/* Never split a working FIFO batch just to produce a different order. */
	return new_runs < old_runs;
}

void fb_gfx3_schedule_commands(FB_GFX3_COMMAND **commands, size_t count)
{
	FB_GFX3_COMMAND *ordered[SCHEDULE_WINDOW];
	DRAW draws[SCHEDULE_WINDOW];
	unsigned order[SCHEDULE_WINDOW];
	size_t length;
	size_t i;

	/*
		A whole stream of text or primitives on one surface already has one
		batch key. Avoid walking thousands of point or glyph records merely
		to rediscover that there is nothing to regroup.
	*/
	if ((count >= 3u) && (commands[0] != NULL)) {
		uint32_t kind = batch_kind(commands[0]->type);

		if ((kind == FB_GFX3_COMMAND_POINTS) || (kind == FB_GFX3_COMMAND_GLYPHS)) {
			for (i = 1; i < count; i++) {
				if ((commands[i] == NULL) || (commands[i]->target != commands[0]->target) ||
				    (batch_kind(commands[i]->type) != kind))
					break;
			}
			if (i == count)
				return;
		}
	}
	while (count >= 3u) {
		for (length = 0; (length < count) && (length < SCHEDULE_WINDOW); length++) {
			if (!describe_draw(commands[length], &draws[length]))
				break;
		}
		if (schedule_window(draws, length, order)) {
			for (i = 0; i < length; i++)
				ordered[i] = commands[order[i]];
			memcpy(commands, ordered, length * sizeof(commands[0]));
		}
		/* A command we cannot describe ends the window and stays in place. */
		if ((length < count) && (length < SCHEDULE_WINDOW))
			length++;
		commands += length;
		count -= length;
	}
}

/* ------------------------------------------------------------------------- */
/* Packed PUTs and glyphs                                                    */
/* ------------------------------------------------------------------------- */

static int same_binding(const FB_GFX3_BLIT_COMMAND *a,
	const FB_GFX3_BLIT_COMMAND *b)
{
	return (a->source == b->source) && (a->mode == b->mode) &&
		(a->alpha == b->alpha);
}

/*
	A map normally uses a small set of textures. Count each binding, then
	scatter directly into the command's final allocation. The fixed table
	bounds lookup time even when every sprite has its own source.
*/
#define MAP_BINDINGS 32u

static int schedule_map(FB_GFX3_BLIT_COMMAND *output,
	const FB_GFX3_BLIT_COMMAND *input, uint32_t count)
{
	FB_GFX3_DRAW_BAND band = { 0 };
	const FB_GFX3_BLIT_COMMAND *keys[MAP_BINDINGS];
	uint32_t sizes[MAP_BINDINGS] = { 0 };
	uint32_t offsets[MAP_BINDINGS];
	uint32_t bindings = 0;
	uint32_t i;
	uint32_t key;

	for (i = 0; i < count; i++) {
		DRAW draw;

		draw_init(&draw, 0, FB_GFX3_COMMAND_BLIT);
		if (!include_blit(&draw, &input[i]) ||
		    !fb_gfx3_band_add(&band, draw.bounds.x1, draw.bounds.y1,
		     draw.bounds.x2, draw.bounds.y2))
			return FALSE;
		for (key = 0; key < bindings; key++) {
			if (same_binding(keys[key], &input[i]))
				break;
		}
		if (key == bindings) {
			if (bindings == MAP_BINDINGS)
				return FALSE;
			keys[bindings++] = &input[i];
		}
		sizes[key]++;
	}
	offsets[0] = 0;
	for (key = 1; key < bindings; key++)
		offsets[key] = offsets[key - 1u] + sizes[key - 1u];
	for (i = 0; i < count; i++) {
		for (key = 0; key < bindings; key++) {
			if (same_binding(keys[key], &input[i])) {
				output[offsets[key]++] = input[i];
				break;
			}
		}
	}
	return TRUE;
}

/*
	The producer only packs non-self blits to one target. Every source is
	therefore read-only for this entire call. The two arrays are disjoint.
*/
void fb_gfx3_schedule_blits(FB_GFX3_BLIT_COMMAND *output,
	const FB_GFX3_BLIT_COMMAND *input, uint32_t count)
{
	DRAW draws[SCHEDULE_WINDOW];
	unsigned order[SCHEDULE_WINDOW];
	uint32_t i;

	for (i = 1; i < count; i++) {
		if (!same_binding(&input[0], &input[i]))
			break;
	}
	if ((count < 3u) || (i == count)) {
		memcpy(output, input, count * sizeof(*input));
		return;
	}
	if (schedule_map(output, input, count))
		return;
	while (count != 0u) {
		uint32_t length = (count < SCHEDULE_WINDOW) ? count : SCHEDULE_WINDOW;

		for (i = 0; i < length; i++) {
			draw_init(&draws[i], 0, FB_GFX3_COMMAND_BLIT);
			if (!include_blit(&draws[i], &input[i]))
				break;
		}
		if ((i == length) && schedule_window(draws, length, order)) {
			for (i = 0; i < length; i++)
				output[i] = input[order[i]];
		} else
			memcpy(output, input, length * sizeof(*input));
		input += length;
		output += length;
		count -= length;
	}
}

int fb_gfx3_glyphs_disjoint(const FB_GFX3_GLYPH *glyphs, uint32_t count)
{
	FB_GFX3_DRAW_BAND band = { 0 };
	uint32_t i;

	for (i = 0; i < count; i++) {
		const FB_GFX3_GLYPH *g = &glyphs[i];
		int64_t right = (int64_t)g->x + g->width - 1;
		int64_t bottom = (int64_t)g->y + g->height - 1;

		if ((right > INT32_MAX) || (bottom > INT32_MAX) ||
		    (g->width == 0u) || (g->width > 8u) ||
		    (g->height == 0u) || (g->height > 16u) ||
		    !fb_gfx3_band_add(&band, g->x, g->y, (int32_t)right, (int32_t)bottom))
			return FALSE;
	}
	return count != 0u;
}

/* end of gfx3_schedule.c */
