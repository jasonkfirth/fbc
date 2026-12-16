/*
    FreeBASIC gfxlib2 for classic AmigaOS
    -------------------------------------

    File: gfx_display.c

    Purpose:
        Present gfxlib2's software framebuffer through native Amiga graphics.

    Responsibilities:
        - own Intuition, graphics, and optional CyberGraphX library bases
        - use an RTG public screen when available or a private chipset screen
        - convert dirty rows to ARGB or planar-compatible palette indices
        - skip unchanged planar rows and invalidate them after window damage
        - release windows and screens before closing their supporting libraries

    This file intentionally does NOT contain:
        - input translation, drawing primitives, or direct chipset programming

    The RTG conversion follows the AROS backend. The chipset path uses the
    WritePixelLine8 scratch-RastPort model from FreeBASIC-NG's Amiga backend.
    A private screen owns its palette; changing the desktop palette would
    change unrelated applications. True-colour BASIC framebuffers are reduced
    to an exact private palette when possible, with a fixed RGB fallback for
    richer frames, without changing BASIC's pixels.
*/

#include "fb_gfx_amiga.h"
#include "../gfx_packed_page.h"

#include <cybergraphx/cybergraphics.h>
#include <exec/memory.h>
#include <graphics/displayinfo.h>
#include <graphics/gfxbase.h>
#include <graphics/modeid.h>
#include <proto/exec.h>
#include <proto/dos.h>
#include <proto/cybergraphics.h>
#include <proto/graphics.h>
#include <proto/intuition.h>

#include <limits.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

/* Reserve enough private-screen area for ordinary size-gadget drags. */
#define AMIGA_RESIZE_SCREEN_MARGIN 16
/* A valid Amiga display database contains far fewer than 256 mode IDs. */
#define AMIGA_DISPLAY_MODE_LIMIT 256U

/* Classic library-vector inlines obtain their base from these globals.
   This module owns them, and every display/input call stays inside their
   open lifetime. gfxlib2 serializes foreground rendering through its lock. */
struct IntuitionBase *IntuitionBase;
struct GfxBase *GfxBase;
struct Library *CyberGfxBase;
FB_AMIGA_GFX_STATE fb_amiga_gfx;

static int amiga_open_libraries(void)
{
    fb_amigaGfxDebug("opening intuition.library v39");
    IntuitionBase = (struct IntuitionBase *)OpenLibrary("intuition.library", 39);
    fb_amigaGfxDebug("intuition.library=%p", IntuitionBase);
    fb_amigaGfxDebug("opening graphics.library v39");
    GfxBase = (struct GfxBase *)OpenLibrary("graphics.library", 39);
    fb_amigaGfxDebug("graphics.library=%p", GfxBase);
    fb_amigaGfxDebug("opening cybergraphics.library v41");
    CyberGfxBase = OpenLibrary("cybergraphics.library", 41);
    fb_amigaGfxDebug("cybergraphics.library=%p", CyberGfxBase);
    fb_amigaGfxDebug("libraries intuition=%p graphics=%p cyber=%p", IntuitionBase, GfxBase, CyberGfxBase);
    return IntuitionBase != NULL && GfxBase != NULL;
}

static void amiga_close_libraries(void)
{
    if (CyberGfxBase != NULL) CloseLibrary(CyberGfxBase);
    if (GfxBase != NULL) CloseLibrary((struct Library *)GfxBase);
    if (IntuitionBase != NULL) CloseLibrary((struct Library *)IntuitionBase);
    CyberGfxBase = NULL;
    GfxBase = NULL;
    IntuitionBase = NULL;
}

/* Private true-colour palettes use a 24-bit RGB key. Ignore alpha
   when deciding whether another pen is required. */
static inline unsigned int amiga_source_colour(const unsigned char *source, int x)
{
    if (fb_gfx->depth == 16)
        return fb_hExpand565(((const FB_PACKED_HALF *)source)[x]);
    return ((const FB_PACKED_WORD *)source)[x] & 0x00ffffffU;
}

void fb_amigaGfxSetPalette(int index, int red, int green, int blue)
{
    if (!fb_amiga_gfx.private_screen || fb_amiga_gfx.screen == NULL ||
        fb_gfx == NULL || fb_gfx->depth > 8 ||
        index < 0 || index >= (1 << fb_amiga_gfx.screen_depth))
        return;

    /* SetRGB32 uses the most significant bits of each component. */
    SetRGB32(&fb_amiga_gfx.screen->ViewPort, (ULONG)index,
        (ULONG)(red & 255) * 0x01010101UL,
        (ULONG)(green & 255) * 0x01010101UL,
        (ULONG)(blue & 255) * 0x01010101UL);
}

static unsigned char amiga_nearest_component(unsigned int value, int bits)
{
    unsigned int maximum, step, index;
    int best = 0, best_distance = 256;

    if (bits < 1 || bits > 3) return 0;
    maximum = (1U << bits) - 1U;
    step = 0xffffffffUL / maximum;
    for (index = 0; index <= maximum; ++index) {
        int component = (int)((index * step) >> 24);
        int distance = (int)value - component;
        if (distance < 0) distance = -distance;
        if (distance < best_distance) {
            best = (int)index;
            best_distance = distance;
        }
    }
    return (unsigned char)best;
}

static void amiga_set_truecolour_palette(void)
{
    int index;
    int red_bits = fb_amiga_gfx.screen_depth == 8 ? 3 : 2;
    int green_bits = red_bits;
    int blue_bits = fb_amiga_gfx.screen_depth == 8 ? 2 : 1;
    unsigned int green_mask = (1U << green_bits) - 1U;
    unsigned int blue_mask = (1U << blue_bits) - 1U;

    for (index = 0; index < (1 << fb_amiga_gfx.screen_depth); ++index) {
        ULONG red = (ULONG)(index >> (green_bits + blue_bits));
        ULONG green = (ULONG)((index >> blue_bits) & green_mask);
        ULONG blue = (ULONG)(index & blue_mask);

        SetRGB32(&fb_amiga_gfx.screen->ViewPort, (ULONG)index,
            red * (0xffffffffUL / ((1U << red_bits) - 1U)),
            green * (0xffffffffUL / green_mask),
            blue * (0xffffffffUL / blue_mask));
    }

    /* High-bit truncation chooses the wrong entry near palette boundaries.
       Select the closest actual level once, without divisions or allocation
       in the per-pixel presentation loop. Indexed images keep their own palette. */
    for (index = 0; index < 256; ++index) {
        fb_amiga_gfx.red_pen[index] =
            amiga_nearest_component((unsigned int)index, red_bits) << (green_bits + blue_bits);
        fb_amiga_gfx.green_pen[index] =
            amiga_nearest_component((unsigned int)index, green_bits) << blue_bits;
        fb_amiga_gfx.blue_pen[index] =
            amiga_nearest_component((unsigned int)index, blue_bits);
    }
}

/* ------------------------------------------------------------------------- */
/* True-colour private palettes                                              */
/* ------------------------------------------------------------------------- */

/* The graphics lock protects this display-owned state. At most 256 colours
   occupy the 1024-slot table, so a bounded linear probe always finds room.
   Slots store pen+1 because RGB black and pen zero are both valid values. */
#define AMIGA_EXACT_COLOURS 256
#define AMIGA_COLOUR_SLOTS 1024
static unsigned int amiga_exact_colours[AMIGA_EXACT_COLOURS];
static UWORD amiga_colour_slots[AMIGA_COLOUR_SLOTS];
static unsigned char *amiga_colour_pixels;
static int amiga_colour_count;
enum { AMIGA_PALETTE_FIXED, AMIGA_PALETTE_EXACT, AMIGA_PALETTE_DOMINANT };
static int amiga_palette_mode;

static int amiga_colour_pen(unsigned int colour)
{
    unsigned int slot = (colour ^ (colour >> 10) ^ (colour >> 20)) &
        (AMIGA_COLOUR_SLOTS - 1U);
    unsigned int probe;

    for (probe = 0; probe < AMIGA_COLOUR_SLOTS; ++probe) {
        unsigned int entry = amiga_colour_slots[slot];
        if (entry == 0) {
            int pen = amiga_colour_count;
            if (pen >= (1 << fb_amiga_gfx.screen_depth)) return -1;
            amiga_exact_colours[pen] = colour;
            amiga_colour_slots[slot] = (UWORD)(pen + 1);
            ++amiga_colour_count;
            return pen;
        }
        if (amiga_exact_colours[entry - 1U] == colour) return (int)entry - 1;
        slot = (slot + 1U) & (AMIGA_COLOUR_SLOTS - 1U);
    }
    return -1;
}

static void amiga_reset_colour_table(void)
{
    /* Intuition's default draw pens use the first four entries. Keep their
       light background, black detail, white shine and grey shadow stable.
       Source pixels may share these colours; indexed BASIC modes retain
       complete ownership of their original palette and never enter here. */
    static const unsigned int ui_colours[] = {
        0xaaaaaaU, 0x000000U, 0xffffffU, 0x555555U
    };
    unsigned int index;

    memset(amiga_colour_slots, 0, sizeof(amiga_colour_slots));
    amiga_colour_count = 0;
    /* Borderless displays have no window decorations. Reserve only black
       for the private screen's area outside the BASIC client framebuffer. */
    if (fb_amiga_gfx.window != NULL &&
        (fb_amiga_gfx.window->Flags & WFLG_BORDERLESS)) {
        amiga_colour_pen(0);
        return;
    }
    for (index = 0; index < sizeof(ui_colours) / sizeof(ui_colours[0]); ++index)
        amiga_colour_pen(ui_colours[index]);
}

/* Palette and cache storage follow display rows. Modes 2 and 8 read
   each logical source row twice before its dirty flag can be retired. */
static const unsigned char *amiga_source_row(int row)
{
    return fb_gfx->framebuffer +
        (size_t)(row / fb_gfx->scanline_size) * (size_t)fb_gfx->pitch;
}

/* Compare each marked planar row once under the graphics lock. A
   palette remap can still force a complete upload in the next phase.
   The cache has one validity byte per physical row, so a failed second
   copy of a doubled scanline cannot be hidden by a successful first one. */
static int amiga_planar_changes(void)
{
    int y, copy, changed = FALSE;
    int repeat = fb_gfx->scanline_size;

    if (!fb_gfx->dirty) return TRUE;
    for (y = 0; y < fb_gfx->h; ++y) {
        if (!fb_gfx->dirty[y]) continue;
        if (fb_amiga_gfx.present_cache) {
            size_t bytes = fb_amiga_gfx.present_cache_row_bytes;
            const unsigned char *source = fb_gfx->framebuffer +
                (size_t)y * (size_t)fb_gfx->pitch;
            for (copy = 0; copy < repeat; ++copy) {
                int row = y * repeat + copy;
                if (!fb_amiga_gfx.present_cache_valid[row] ||
                    memcmp(source, fb_amiga_gfx.present_cache + (size_t)row * bytes, bytes))
                    break;
            }
            if (copy == repeat) {
                fb_gfx->dirty[y] = FALSE;
                continue;
            }
        }
        changed = TRUE;
    }
    return changed;
}

static int amiga_collect_colour_row(int row)
{
    const unsigned char *source = amiga_source_row(row);
    unsigned char *pixels = amiga_colour_pixels +
        (size_t)row * (size_t)fb_amiga_gfx.width;
    int x, pen = -1;
    unsigned int previous = 0;

    /* Flat backgrounds and text runs frequently reuse the last pen. */
    for (x = 0; x < fb_amiga_gfx.width; ++x) {
        unsigned int colour = amiga_source_colour(source, x);
        if (pen < 0 || colour != previous) {
            pen = amiga_colour_pen(colour);
            if (pen < 0) return FALSE;
            previous = colour;
        }
        pixels[x] = (unsigned char)pen;
    }
    return TRUE;
}

static void amiga_upload_exact_colours(int first)
{
    int index;
    for (index = first; index < amiga_colour_count; ++index) {
        unsigned int colour = amiga_exact_colours[index];
        SetRGB32(&fb_amiga_gfx.screen->ViewPort, (ULONG)index,
            (ULONG)((colour >> 16) & 255U) * 0x01010101UL,
            (ULONG)((colour >> 8) & 255U) * 0x01010101UL,
            (ULONG)(colour & 255U) * 0x01010101UL);
    }
}

/* Sparse antialiasing can introduce hundreds of shades around a few large
   flat regions. Keep those regions exact instead of reducing the entire UI
   to RGB332. Rich images still use the existing fixed palette: this path
   admits at most 4096 colours, with four covering at least three quarters of
   the canvas. The separate 8192-slot hash remains at most half full. */
#define AMIGA_FRAME_COLOURS 4096
#define AMIGA_FRAME_COLOUR_SLOTS 8192
struct amiga_frame_colour {
    unsigned int colour;
    size_t count;
    int distance;
    int pen;
};
static struct amiga_frame_colour amiga_frame_colours[AMIGA_FRAME_COLOURS];
static UWORD amiga_frame_slots[AMIGA_FRAME_COLOUR_SLOTS];
/* Selection runs under the graphics lock. Keep its bounded scratch order
   here rather than adding 8 KiB to every native graphics caller's stack. */
static UWORD amiga_frame_order[AMIGA_FRAME_COLOURS];
static int amiga_frame_count;

static int amiga_frame_colour_index(unsigned int colour, int insert)
{
    unsigned int slot = (colour ^ (colour >> 10) ^ (colour >> 20)) &
        (AMIGA_FRAME_COLOUR_SLOTS - 1U);
    unsigned int probe;

    for (probe = 0; probe < AMIGA_FRAME_COLOUR_SLOTS; ++probe) {
        unsigned int entry = amiga_frame_slots[slot];
        if (entry == 0) {
            int index = amiga_frame_count;
            if (!insert || index >= AMIGA_FRAME_COLOURS) return -1;
            amiga_frame_colours[index].colour = colour;
            amiga_frame_colours[index].count = 0;
            amiga_frame_slots[slot] = (UWORD)(index + 1);
            ++amiga_frame_count;
            return index;
        }
        if (amiga_frame_colours[entry - 1U].colour == colour)
            return (int)entry - 1;
        slot = (slot + 1U) & (AMIGA_FRAME_COLOUR_SLOTS - 1U);
    }
    return -1;
}

static int amiga_compare_colour_counts(const void *left, const void *right)
{
    const struct amiga_frame_colour *a = &amiga_frame_colours[*(const UWORD *)left];
    const struct amiga_frame_colour *b = &amiga_frame_colours[*(const UWORD *)right];
    if (a->count > b->count) return -1;
    if (a->count < b->count) return 1;
    /* RGB breaks frequency ties independently of libc's equal-key order. */
    if (a->colour < b->colour) return -1;
    if (a->colour > b->colour) return 1;
    return 0;
}

static int amiga_nearest_colour_pen(unsigned int colour, int *distance)
{
    /* Three squared 8-bit component differences fit a signed 32-bit int. */
    int best_distance = 3 * 255 * 255 + 1;
    int best = 0, pen;
    for (pen = 0; pen < amiga_colour_count; ++pen) {
        unsigned int candidate = amiga_exact_colours[pen];
        int red = (int)((colour >> 16) & 255U) -
            (int)((candidate >> 16) & 255U);
        int green = (int)((colour >> 8) & 255U) -
            (int)((candidate >> 8) & 255U);
        int blue = (int)(colour & 255U) - (int)(candidate & 255U);
        int distance = red * red + green * green + blue * blue;
        if (distance < best_distance) {
            best = pen;
            best_distance = distance;
        }
    }
    *distance = best_distance;
    return best;
}

static int amiga_prepare_dominant_colours(void)
{
    size_t covered = 0;
    size_t total = (size_t)fb_amiga_gfx.width * (size_t)fb_amiga_gfx.height;
    int row, x, index;

    memset(amiga_frame_slots, 0, sizeof(amiga_frame_slots));
    amiga_frame_count = 0;
    /* The framebuffer allocation already bounds width*height to size_t.
       Each pixel belongs to one bucket, so bucket counts cannot overflow. */
    for (row = 0; row < fb_amiga_gfx.height; ++row) {
        const unsigned char *source = amiga_source_row(row);
        for (x = 0; x < fb_amiga_gfx.width; ++x) {
            unsigned int colour = amiga_source_colour(source, x);
            index = amiga_frame_colour_index(colour, TRUE);
            if (index < 0) return FALSE;
            ++amiga_frame_colours[index].count;
        }
    }
    for (index = 0; index < amiga_frame_count; ++index) amiga_frame_order[index] = (UWORD)index;
    qsort(amiga_frame_order, (size_t)amiga_frame_count, sizeof(amiga_frame_order[0]), amiga_compare_colour_counts);
    for (index = 0; index < amiga_frame_count && index < 4; ++index)
        covered += amiga_frame_colours[amiga_frame_order[index]].count;
    if (covered < total - total / 4) return FALSE;

    amiga_reset_colour_table();
    for (index = 0; index < amiga_frame_count && index < 4; ++index)
        amiga_colour_pen(amiga_frame_colours[amiga_frame_order[index]].colour);
    for (index = 0; index < amiga_frame_count; ++index)
        amiga_frame_colours[index].pen = amiga_nearest_colour_pen(
            amiga_frame_colours[index].colour, &amiga_frame_colours[index].distance);

    /* The four dominant regions are exact. Spend remaining pens on the
       largest remaining squared RGB error, weighted by pixel frequency.
       This also represents rare coloured text edges instead of consuming
       every pen with nearly identical grey shades. The checked 32-bit
       framebuffer size and 8-bit RGB distances keep the score in uint64_t. */
    while (amiga_colour_count < (1 << fb_amiga_gfx.screen_depth)) {
        uint64_t best_score = 0;
        int chosen = -1, pen;
        unsigned int colour;
        for (index = 0; index < amiga_frame_count; ++index) {
            uint64_t score = (uint64_t)amiga_frame_colours[index].distance *
                amiga_frame_colours[index].count;
            if (score > best_score || (score != 0 && score == best_score &&
                amiga_frame_colours[index].colour < amiga_frame_colours[chosen].colour)) {
                chosen = index;
                best_score = score;
            }
        }
        if (chosen < 0) break;
        colour = amiga_frame_colours[chosen].colour;
        pen = amiga_colour_pen(colour);
        if (pen < 0) return FALSE;
        for (index = 0; index < amiga_frame_count; ++index) {
            unsigned int candidate = amiga_frame_colours[index].colour;
            int red = (int)((colour >> 16) & 255U) -
                (int)((candidate >> 16) & 255U);
            int green = (int)((colour >> 8) & 255U) -
                (int)((candidate >> 8) & 255U);
            int blue = (int)(colour & 255U) - (int)(candidate & 255U);
            int distance = red * red + green * green + blue * blue;
            if (distance < amiga_frame_colours[index].distance) {
                amiga_frame_colours[index].distance = distance;
                amiga_frame_colours[index].pen = pen;
            }
        }
    }
    for (row = 0; row < fb_amiga_gfx.height; ++row) {
        const unsigned char *source = amiga_source_row(row);
        unsigned char *pixels = amiga_colour_pixels +
            (size_t)row * (size_t)fb_amiga_gfx.width;
        for (x = 0; x < fb_amiga_gfx.width; ++x) {
            unsigned int colour = amiga_source_colour(source, x);
            index = amiga_frame_colour_index(colour, FALSE);
            if (index < 0) return FALSE;
            pixels[x] = (unsigned char)amiga_frame_colours[index].pen;
        }
    }
    return TRUE;
}


/* Convert changed rows once, before uploading any palette-dependent pixels.
   Append-only additions preserve old pen meanings. If that table fills, a
   full-frame scan discards unused old colours. A richer frame retains the
   existing nearest RGB fallback. Only a remapping forces unchanged rows to
   be uploaded again; the BASIC framebuffer and dirty/cache contracts stay
   separate from this native pen cache. */
static int amiga_prepare_colour_frame(void)
{
    int row;
    int was_private = amiga_palette_mode != AMIGA_PALETTE_FIXED;
    int first_new = amiga_colour_count;

    if (amiga_palette_mode == AMIGA_PALETTE_EXACT) {
        for (row = 0; row < fb_amiga_gfx.height; ++row) {
            if ((!fb_gfx->dirty || fb_gfx->dirty[row / fb_gfx->scanline_size]) &&
                !amiga_collect_colour_row(row))
                break;
        }
        if (row == fb_amiga_gfx.height) {
            amiga_upload_exact_colours(first_new);
            return FALSE;
        }
    }

    amiga_reset_colour_table();
    for (row = 0; row < fb_amiga_gfx.height; ++row) {
        if (!amiga_collect_colour_row(row)) {
            if (amiga_prepare_dominant_colours()) {
                amiga_upload_exact_colours(0);
                amiga_palette_mode = AMIGA_PALETTE_DOMINANT;
                return TRUE;
            }
            if (was_private) amiga_set_truecolour_palette();
            amiga_palette_mode = AMIGA_PALETTE_FIXED;
            return was_private;
        }
    }
    amiga_upload_exact_colours(0);
    amiga_palette_mode = AMIGA_PALETTE_EXACT;
    return TRUE;
}


static ULONG amiga_select_mode(int width, int height, int depth)
{
    struct DimensionInfo dimensions;
    struct DisplayInfo display;
    struct TagItem tags[] = {
        { BIDTAG_NominalWidth, (ULONG)width },
        { BIDTAG_NominalHeight, (ULONG)height },
        { BIDTAG_DesiredWidth, (ULONG)width },
        { BIDTAG_DesiredHeight, (ULONG)height },
        { BIDTAG_Depth, (ULONG)depth },
        { TAG_IGNORE, 0 },
        { TAG_DONE, 0 }
    };
    ULONG mode = BestModeIDA(tags), candidate = (ULONG)INVALID_ID;
    ULONG monitor = mode & MONITOR_ID_MASK, length;
    ULONG visited_modes[AMIGA_DISPLAY_MODE_LIMIT];
    int max_width = 0, max_height = 0;
    unsigned int count, visited_index;

    if (mode == (ULONG)INVALID_ID) return mode;
    length = GetDisplayInfoData(NULL, (UBYTE *)&dimensions,
        sizeof(dimensions), DTAG_DIMS, mode);
    if (length >= offsetof(struct DimensionInfo, Nominal) + sizeof(dimensions.Nominal) &&
        dimensions.Nominal.MaxX - dimensions.Nominal.MinX + 1 >= width &&
        dimensions.Nominal.MaxY - dimensions.Nominal.MinY + 1 >= height)
        return mode;

    /* BestModeID can select a tiny viewport when the desired dimensions
       exceed every physical mode. Keep the requested virtual bitmap, but
       bound the desired display dimensions to this monitor's actual modes.
       Nominal dimensions continue to describe the original aspect ratio. */
    for (count = 0; count < AMIGA_DISPLAY_MODE_LIMIT; ++count) {
        /* Detect a multi-mode cycle as well as a corrupt, unbounded list. */
        ULONG next = NextDisplayInfo(candidate);
        int nominal_width, nominal_height;
        if (next == (ULONG)INVALID_ID || next == candidate) break;
        for (visited_index = 0; visited_index < count; ++visited_index)
            if (visited_modes[visited_index] == next) break;
        if (visited_index != count) break;
        visited_modes[count] = next;
        candidate = next;
        if ((candidate & MONITOR_ID_MASK) != monitor) continue;
        length = GetDisplayInfoData(NULL, (UBYTE *)&display,
            sizeof(display), DTAG_DISP, candidate);
        if (length < offsetof(struct DisplayInfo, PropertyFlags) + sizeof(display.PropertyFlags) ||
            display.NotAvailable != 0 || (display.PropertyFlags & SPECIAL_FLAGS) != 0)
            continue;
        length = GetDisplayInfoData(NULL, (UBYTE *)&dimensions,
            sizeof(dimensions), DTAG_DIMS, candidate);
        if (length < offsetof(struct DimensionInfo, Nominal) + sizeof(dimensions.Nominal) ||
            dimensions.MaxDepth < depth)
            continue;
        nominal_width = dimensions.Nominal.MaxX - dimensions.Nominal.MinX + 1;
        nominal_height = dimensions.Nominal.MaxY - dimensions.Nominal.MinY + 1;
        if (nominal_width > max_width) max_width = nominal_width;
        if (nominal_height > max_height) max_height = nominal_height;
    }
    if (max_width <= 0 || max_height <= 0 ||
        (width <= max_width && height <= max_height))
        return mode;
    tags[2].ti_Data = (ULONG)MIN(width, max_width);
    tags[3].ti_Data = (ULONG)MIN(height, max_height);
    tags[5].ti_Tag = BIDTAG_MonitorID;
    tags[5].ti_Data = monitor;
    candidate = BestModeIDA(tags);
    return candidate != (ULONG)INVALID_ID ? candidate : mode;
}

/* Palette ownership does not imply a borderless window. Intuition needs
   space for decorations around a requested client area on a private screen. */
static struct Screen *amiga_open_private_screen(ULONG mode_id, int width,
    int height, const char *title, ULONG *screen_error)
{
    return OpenScreenTags(NULL,
        SA_DisplayID, mode_id, SA_ErrorCode, (ULONG)screen_error,
        SA_Width, (ULONG)width, SA_Height, (ULONG)height,
        SA_Depth, (ULONG)fb_amiga_gfx.screen_depth,
        SA_Title, (ULONG)(title != NULL ? title : "FreeBASIC"),
        SA_ShowTitle, FALSE, SA_Quiet, TRUE, TAG_DONE);
}

/* Keep RTG scratch space small on machines sharing RAM with the
   application. One complete row is sufficient even if a larger band
   cannot be allocated. Planar WritePixelLine8 always uses a single row. */
#define AMIGA_RTG_ROWS 16
#define AMIGA_RTG_BYTES (32U * 1024U)

static unsigned char *amiga_allocate_rows(size_t *size, int height)
{
    unsigned char *buffer;
    size_t rows;

    if (*size == 0) return NULL;
    rows = AMIGA_RTG_BYTES / *size;
    if (rows > AMIGA_RTG_ROWS) rows = AMIGA_RTG_ROWS;
    if (rows > (size_t)height) rows = (size_t)height;
    if (fb_amiga_gfx.rtg && rows > 1) {
        buffer = calloc(rows, *size);
        if (buffer) {
            *size *= rows;
            return buffer;
        }
    }
    return calloc(1, *size);
}

int fb_amigaGfxDisplayInit(const char *title, int width, int height,
    int refresh_rate, int flags)
{
    struct Screen *desktop;
    struct TagItem window_tags[] = {
        { WA_CustomScreen, 0 },
        { WA_InnerWidth, 0 },
        { WA_InnerHeight, 0 },
        { WA_Title, 0 },
        { WA_Borderless, 0 },
        { WA_DragBar, 0 },
        { WA_DepthGadget, 0 },
        { WA_CloseGadget, 0 },
        { WA_SizeGadget, 0 },
        { WA_SizeBRight, 0 },
        { WA_SizeBBottom, 0 },
        { WA_MinWidth, 0 },
        { WA_MinHeight, 0 },
        { WA_MaxWidth, 0 },
        { WA_MaxHeight, 0 },
        { WA_AutoAdjust, 0 },
        { WA_Activate, TRUE },
        { WA_RMBTrap, TRUE },
        { WA_ReportMouse, TRUE },
        { WA_IDCMP, 0 },
        { TAG_DONE, 0 }
    };
    int maximum_depth;
    int borderless = (flags & (DRIVER_FULLSCREEN | DRIVER_NO_FRAME)) != 0;
    int resizable = (flags & DRIVER_RESIZABLE) != 0;
    int border_width = 0, border_height = 0;
    int minimum_width, minimum_height;
    int actual_width, actual_height;
    int requested_width = width, requested_height = height;
    int window_width = width, window_height = height;
    int maximum_client_width, maximum_client_height;
    int resize_margin_width, resize_margin_height;
    ULONG mode_id = (ULONG)INVALID_ID, screen_error = 0;

    (void)refresh_rate;
    fb_amigaGfxDebug("opening %dx%d depth=%d", width, height, fb_gfx != NULL ? fb_gfx->depth : 0);
    memset(&fb_amiga_gfx, 0, sizeof(fb_amiga_gfx));

    /* Both pixel-transfer APIs use unsigned 16-bit dimensions and pitch.
       Conversion needs one scratch row. The optional planar cache below
       retains source bytes only to avoid uploading unchanged rows. */
    if (width <= 0 || height <= 0 || width > 16383 || height > 32767 ||
        fb_gfx == NULL || !amiga_open_libraries())
        goto fail;

    desktop = LockPubScreen(NULL);
    if (desktop != NULL && CyberGfxBase != NULL &&
        GetCyberMapAttr(desktop->RastPort.BitMap, CYBRMATTR_ISCYBERGFX) &&
        !(flags & DRIVER_FULLSCREEN)) {
        fb_amiga_gfx.screen = desktop;
        fb_amiga_gfx.rtg = TRUE;
    } else {
        if (desktop != NULL) UnlockPubScreen(NULL, desktop);
        /* AA_LISA describes enabled AGA modes. The internal MLISA bit may
           be set before SetPatch enables those modes, so it cannot establish
           the depth accepted by graphics.library's display database. */
        maximum_depth = (GfxBase->ChipRevBits0 & GFXF_AA_LISA) ? 8 : 5;
        fb_amigaGfxDebug("chip revision=%u maximum depth=%d", GfxBase->ChipRevBits0, maximum_depth);
        fb_amiga_gfx.screen_depth = fb_gfx->depth <= 8
            ? MIN(fb_gfx->depth, maximum_depth) : maximum_depth;
        if (fb_gfx->depth <= 8 && fb_gfx->depth > maximum_depth)
            goto fail;
        mode_id = amiga_select_mode(width, height, fb_amiga_gfx.screen_depth);
        fb_amigaGfxDebug("selected mode=%lx", mode_id);
        if (mode_id == (ULONG)INVALID_ID) goto fail;
        fb_amiga_gfx.screen = amiga_open_private_screen(mode_id, width,
            height, title, &screen_error);
        fb_amigaGfxDebug("mode=%lx screen error=%lu", mode_id, screen_error);
        fb_amiga_gfx.private_screen = TRUE;
    }
    if (fb_amiga_gfx.screen == NULL) goto fail;
    fb_amigaGfxDebug("screen opened");

    if (!borderless) {
        struct Screen *screen = fb_amiga_gfx.screen;

        /* screens.h defines a window title's height as WBorTop plus the
           screen font height plus one. Use the opened screen's actual
           metrics for window validation and native resize limits. */
        if (screen->WBorLeft < 0 || screen->WBorRight < 0 ||
            screen->WBorTop < 0 || screen->WBorBottom < 0 ||
            screen->RastPort.TxHeight <= 0)
            goto fail;
        border_width = screen->WBorLeft + screen->WBorRight;
        border_height = screen->WBorTop + screen->RastPort.TxHeight + 1 +
            screen->WBorBottom;
    }

    if (fb_amiga_gfx.private_screen && !borderless) {
        struct Screen *screen = fb_amiga_gfx.screen;
        int screen_width = width + border_width;
        int screen_height = height + border_height;

        /* Intuition stores screen and window dimensions in signed WORDs. */
        if (screen_width > SHRT_MAX || screen_height > SHRT_MAX)
            goto fail;
        if (resizable) {
            /* Leave room for Intuition to grow the window without doubling
               the chip-memory allocation used by the requested framebuffer. */
            resize_margin_width = MAX(width / 2,
                AMIGA_RESIZE_SCREEN_MARGIN);
            resize_margin_height = MAX(height / 2,
                AMIGA_RESIZE_SCREEN_MARGIN);
            if (screen_width <= SHRT_MAX - resize_margin_width)
                screen_width += resize_margin_width;
            if (screen_height <= SHRT_MAX - resize_margin_height)
                screen_height += resize_margin_height;
        }
        if (!CloseScreen(screen)) goto fail;
        fb_amiga_gfx.screen = amiga_open_private_screen(mode_id,
            screen_width, screen_height, title, &screen_error);
        if (fb_amiga_gfx.screen == NULL && resizable) {
            fb_amiga_gfx.screen = amiga_open_private_screen(mode_id,
                width + border_width, height + border_height,
                title, &screen_error);
        }
        if (fb_amiga_gfx.screen == NULL) goto fail;
    }

    /* Intuition's outer minimum must preserve a positive client area. */
    minimum_width = border_width + 1;
    minimum_height = border_height + 1;
    if (minimum_width > fb_amiga_gfx.screen->Width)
        minimum_width = fb_amiga_gfx.screen->Width;
    if (minimum_height > fb_amiga_gfx.screen->Height)
        minimum_height = fb_amiga_gfx.screen->Height;
    maximum_client_width = fb_amiga_gfx.screen->Width - border_width;
    maximum_client_height = fb_amiga_gfx.screen->Height - border_height;
    if (resizable && !borderless) {
        if (maximum_client_width > AMIGA_RESIZE_SCREEN_MARGIN &&
            window_width > maximum_client_width - AMIGA_RESIZE_SCREEN_MARGIN)
            window_width = maximum_client_width - AMIGA_RESIZE_SCREEN_MARGIN;
        if (maximum_client_height > AMIGA_RESIZE_SCREEN_MARGIN &&
            window_height > maximum_client_height - AMIGA_RESIZE_SCREEN_MARGIN)
            window_height = maximum_client_height - AMIGA_RESIZE_SCREEN_MARGIN;
    }
    window_tags[0].ti_Data = (ULONG)fb_amiga_gfx.screen;
    window_tags[1].ti_Data = (ULONG)window_width;
    window_tags[2].ti_Data = (ULONG)window_height;
    /* A title alone reserves a top border even with WA_Borderless. */
    window_tags[3].ti_Data = (ULONG)(borderless ? NULL :
        (title != NULL ? title : "FreeBASIC"));
    window_tags[4].ti_Data = (ULONG)borderless;
    window_tags[5].ti_Data = (ULONG)!borderless;
    window_tags[6].ti_Data = (ULONG)!borderless;
    window_tags[7].ti_Data = (ULONG)!borderless;
    if (resizable && !borderless) {
        window_tags[8].ti_Data = TRUE;
        window_tags[9].ti_Data = TRUE;
        window_tags[10].ti_Data = TRUE;
        window_tags[11].ti_Data = (ULONG)minimum_width;
        window_tags[12].ti_Data = (ULONG)minimum_height;
        window_tags[13].ti_Data = (ULONG)fb_amiga_gfx.screen->Width;
        window_tags[14].ti_Data = (ULONG)fb_amiga_gfx.screen->Height;
        window_tags[15].ti_Data = TRUE;
    } else {
        /* Zero is not a valid size limit. Omit resize-only numeric tags on
           fixed windows instead of asking Intuition to open a zero range. */
        window_tags[8].ti_Tag = TAG_IGNORE;
        window_tags[9].ti_Tag = TAG_IGNORE;
        window_tags[10].ti_Tag = TAG_IGNORE;
        window_tags[11].ti_Tag = TAG_IGNORE;
        window_tags[12].ti_Tag = TAG_IGNORE;
        window_tags[13].ti_Tag = TAG_IGNORE;
        window_tags[14].ti_Tag = TAG_IGNORE;
        window_tags[15].ti_Tag = TAG_IGNORE;
    }
    window_tags[19].ti_Data = IDCMP_CLOSEWINDOW | IDCMP_RAWKEY |
        IDCMP_MOUSEBUTTONS | IDCMP_MOUSEMOVE | IDCMP_ACTIVEWINDOW |
        IDCMP_INACTIVEWINDOW | IDCMP_REFRESHWINDOW;
    if (resizable && !borderless)
        window_tags[19].ti_Data |= IDCMP_NEWSIZE;
    fb_amigaGfxDebug("opening intuition window resize=%d inner=%dx%d limits=%dx%d..%dx%d",
        resizable, width, height, minimum_width, minimum_height,
        fb_amiga_gfx.screen->Width, fb_amiga_gfx.screen->Height);
    fb_amiga_gfx.window = OpenWindowTagList(NULL, window_tags);
    if (fb_amiga_gfx.window == NULL) {
        fb_amigaGfxDebug("OpenWindowTagList failed");
        goto fail;
    }
    actual_width = fb_amiga_gfx.window->Width -
        fb_amiga_gfx.window->BorderLeft - fb_amiga_gfx.window->BorderRight;
    actual_height = fb_amiga_gfx.window->Height -
        fb_amiga_gfx.window->BorderTop - fb_amiga_gfx.window->BorderBottom;
    fb_amigaGfxDebug("window outer=%dx%d client=%dx%d borders=%d,%d,%d,%d flags=%lx",
        fb_amiga_gfx.window->Width, fb_amiga_gfx.window->Height,
        actual_width, actual_height,
        fb_amiga_gfx.window->BorderLeft, fb_amiga_gfx.window->BorderTop,
        fb_amiga_gfx.window->BorderRight, fb_amiga_gfx.window->BorderBottom,
        fb_amiga_gfx.window->Flags);
    if (actual_width <= 0 || actual_height <= 0) {
        fb_amigaGfxDebug("Intuition returned an empty client area");
        goto fail;
    }
    if (actual_width != requested_width || actual_height != requested_height) {
        if (!resizable) {
            fb_amigaGfxDebug("fixed window was reduced by Intuition");
            goto fail;
        }
        /* Let gfxlib and the GUI adopt Intuition's actual drawable area. */
        fb_hRequestResize(actual_width, actual_height);
        width = actual_width;
        height = actual_height;
    }
    fb_amigaGfxDebug("window opened");

    /* One transparent sprite row needs two control words, two image words,
       and two terminating words. Intuition requires DMA-accessible chip RAM
       and may retain the data while the window is inactive. */
    fb_amiga_gfx.blank_pointer = AllocMem(6 * sizeof(UWORD), MEMF_CHIP | MEMF_CLEAR);
    if (fb_amiga_gfx.blank_pointer == NULL) goto fail;

    /* WritePixelLine8 needs a one-row temporary bitmap with a word-aligned
       planar pitch. AllocBitMap performs that alignment, including odd widths. */
    fb_amiga_gfx.present_buffer_size = ((size_t)width + 15U) & ~(size_t)15U;
    if (fb_amiga_gfx.rtg)
        fb_amiga_gfx.present_buffer_size *= 4U;
    else {
        fb_amiga_gfx.line_bitmap = AllocBitMap((ULONG)width, 1,
            (ULONG)fb_amiga_gfx.screen_depth, BMF_CLEAR | BMF_DISPLAYABLE, NULL);
        if (fb_amiga_gfx.line_bitmap == NULL) goto fail;
        InitRastPort(&fb_amiga_gfx.line_rastport);
        fb_amiga_gfx.line_rastport.BitMap = fb_amiga_gfx.line_bitmap;
        if (fb_gfx->depth > 8) amiga_set_truecolour_palette();
    }
    fb_amiga_gfx.present_buffer = amiga_allocate_rows(&fb_amiga_gfx.present_buffer_size, height);
    if (fb_amiga_gfx.present_buffer == NULL) goto fail;
    fb_amiga_gfx.width = width;
    fb_amiga_gfx.height = height;
    if (!fb_amiga_gfx.rtg && fb_gfx->depth > 8) {
        /* This optional byte-per-pixel cache avoids a second RGB conversion.
           Allocation failure keeps the existing fixed-palette renderer. */
        amiga_colour_pixels = malloc((size_t)width * (size_t)height);
    }
    if (!fb_amiga_gfx.rtg) {
        size_t row_bytes = (size_t)width * (size_t)fb_gfx->bpp;

        /* PALETTE marks every software row dirty even when SetRGB32 has
           already changed the displayed colours. Compare actual source
           bytes so palette updates and repeated frames need no planar
           transfer. Allocation failure only disables this optimization.
           The mode bounds above keep this product within 32-bit size_t. */
        fb_amiga_gfx.present_cache = malloc((row_bytes + 1U) * (size_t)height);
        if (fb_amiga_gfx.present_cache != NULL) {
            fb_amiga_gfx.present_cache_row_bytes = row_bytes;
            fb_amiga_gfx.present_cache_valid = fb_amiga_gfx.present_cache +
                row_bytes * (size_t)height;
            memset(fb_amiga_gfx.present_cache_valid, FALSE, (size_t)height);
        }
    }
    fb_amiga_gfx.refresh_rate = GfxBase->DisplayFlags & PAL ? 50 : 60;
    fb_amiga_gfx.cursor_visible = TRUE;
    fb_amiga_gfx.active = TRUE;
    fb_amigaGfxDebug("display ready");
    ScreenToFront(fb_amiga_gfx.screen);
    return 0;

fail:
    fb_amigaGfxDebug("display setup failed, DOS error=%ld", IoErr());
    fb_amigaGfxDisplayExit();
    return -1;
}

/* The Amiga window owns the native size change. Prepare replacement display
   storage first so allocation failure leaves the prior framebuffer usable. */
int fb_amigaGfxResize(int width, int height)
{
    struct BitMap *new_line_bitmap = NULL;
    struct RastPort new_line_rastport;
    unsigned char *new_present_buffer = NULL;
    unsigned char *new_present_cache = NULL;
    unsigned char *new_colour_pixels = NULL;
    size_t row_bytes, aligned_width, buffer_size, pixel_count, cache_size;
    size_t bytes_per_pixel;
    int window_width, window_height;

    if (!fb_amiga_gfx.active || fb_amiga_gfx.window == NULL || fb_gfx == NULL ||
        width <= 0 || height <= 0 || width > 16383 || height > 32767 ||
        fb_gfx->bpp <= 0)
        return -1;

    window_width = fb_amiga_gfx.window->Width -
        fb_amiga_gfx.window->BorderLeft - fb_amiga_gfx.window->BorderRight;
    window_height = fb_amiga_gfx.window->Height -
        fb_amiga_gfx.window->BorderTop - fb_amiga_gfx.window->BorderBottom;
    if (window_width != width || window_height != height)
        return -1;

    bytes_per_pixel = (size_t)fb_gfx->bpp;
    if ((size_t)width > ((size_t)-1 / bytes_per_pixel) ||
        (size_t)width > ((size_t)-1 / (size_t)height))
        return -1;
    row_bytes = (size_t)width * bytes_per_pixel;
    pixel_count = (size_t)width * (size_t)height;
    aligned_width = ((size_t)width + 15U) & ~(size_t)15U;
    if (aligned_width > ((size_t)-1 / (fb_amiga_gfx.rtg ? 4U : 1U)))
        return -1;
    buffer_size = aligned_width * (fb_amiga_gfx.rtg ? 4U : 1U);
    if (buffer_size == 0 || row_bytes == 0 || pixel_count == 0)
        return -1;

    new_present_buffer = amiga_allocate_rows(&buffer_size, height);
    if (new_present_buffer == NULL) goto fail;

    if (!fb_amiga_gfx.rtg) {
        new_line_bitmap = AllocBitMap((ULONG)width, 1,
            (ULONG)fb_amiga_gfx.screen_depth, BMF_CLEAR | BMF_DISPLAYABLE, NULL);
        if (new_line_bitmap == NULL) goto fail;
        InitRastPort(&new_line_rastport);
        new_line_rastport.BitMap = new_line_bitmap;

        if (row_bytes < (size_t)-1 &&
            (size_t)height <= ((size_t)-1 / (row_bytes + 1U))) {
            cache_size = (row_bytes + 1U) * (size_t)height;
            new_present_cache = malloc(cache_size);
            if (new_present_cache != NULL) {
                memset(new_present_cache + row_bytes * (size_t)height,
                    FALSE, (size_t)height);
            }
        }
        if (fb_gfx->depth > 8)
            new_colour_pixels = malloc(pixel_count);
    }

    {
        unsigned char *old_present_buffer = fb_amiga_gfx.present_buffer;
        unsigned char *old_present_cache = fb_amiga_gfx.present_cache;
        struct BitMap *old_line_bitmap = fb_amiga_gfx.line_bitmap;
        unsigned char *old_colour_pixels = amiga_colour_pixels;

        fb_amiga_gfx.present_buffer = new_present_buffer;
        fb_amiga_gfx.present_buffer_size = buffer_size;
        fb_amiga_gfx.present_cache = new_present_cache;
        fb_amiga_gfx.present_cache_row_bytes = new_present_cache != NULL
            ? row_bytes : 0;
        fb_amiga_gfx.present_cache_valid = new_present_cache != NULL
            ? new_present_cache + row_bytes * (size_t)height : NULL;
        fb_amiga_gfx.line_bitmap = new_line_bitmap;
        if (new_line_bitmap != NULL)
            fb_amiga_gfx.line_rastport = new_line_rastport;
        fb_amiga_gfx.width = width;
        fb_amiga_gfx.height = height;
        amiga_colour_pixels = new_colour_pixels;
        amiga_colour_count = 0;
        amiga_palette_mode = AMIGA_PALETTE_FIXED;

        new_present_buffer = NULL;
        new_present_cache = NULL;
        new_line_bitmap = NULL;
        new_colour_pixels = NULL;

        free(old_present_buffer);
        free(old_present_cache);
        if (old_line_bitmap != NULL) FreeBitMap(old_line_bitmap);
        free(old_colour_pixels);
    }

    if (!fb_amiga_gfx.rtg) {
        if (fb_gfx->depth > 8)
            amiga_set_truecolour_palette();
        amiga_reset_colour_table();
    }
    return 0;

fail:
    free(new_present_buffer);
    free(new_present_cache);
    free(new_colour_pixels);
    if (new_line_bitmap != NULL) FreeBitMap(new_line_bitmap);
    return -1;
}

void fb_amigaGfxDisplayExit(void)
{
    fb_amigaGfxDebug("closing display");
    fb_amiga_gfx.active = FALSE;
    if (fb_amiga_gfx.window != NULL) CloseWindow(fb_amiga_gfx.window);
    if (fb_amiga_gfx.blank_pointer != NULL)
        FreeMem(fb_amiga_gfx.blank_pointer, 6 * sizeof(UWORD));
    if (fb_amiga_gfx.line_bitmap != NULL) FreeBitMap(fb_amiga_gfx.line_bitmap);
    if (fb_amiga_gfx.screen != NULL) {
        if (fb_amiga_gfx.private_screen) CloseScreen(fb_amiga_gfx.screen);
        else UnlockPubScreen(NULL, fb_amiga_gfx.screen);
    }
    free(fb_amiga_gfx.present_buffer);
    free(fb_amiga_gfx.present_cache);
    free(amiga_colour_pixels);
    amiga_colour_pixels = NULL;
    amiga_colour_count = 0;
    amiga_palette_mode = AMIGA_PALETTE_FIXED;
    memset(&fb_amiga_gfx, 0, sizeof(fb_amiga_gfx));
    amiga_close_libraries();
}

void fb_amigaGfxInvalidate(void)
{
    if (fb_amiga_gfx.present_cache_valid != NULL)
        memset(fb_amiga_gfx.present_cache_valid, FALSE, (size_t)fb_amiga_gfx.height);
}

/* CyberGraphX accepts several rows per call. Pack just the requested
   columns so the source stride fits its UWORD even on a wide screen.
   Never bridge a clean row: this scratch buffer retains no old pixels. */
static int amiga_present_rtg(void)
{
    int y = 0;
    int repeat = fb_gfx->scanline_size;
    int width = fb_amiga_gfx.width;
    int height = fb_amiga_gfx.height;

    while (y < height) {
        int logical = y / repeat;
        FB_DAMAGE_ROW span;
        int rows = 0, pixels;
        size_t stride;

        if (fb_gfx->dirty && !fb_gfx->dirty[logical]) {
            y += repeat;
            continue;
        }
        span = fb_hDamageRow(fb_gfx, logical, width);
        pixels = span.right - span.left;
        stride = (size_t)pixels * 4U;
        if (pixels <= 0 || stride > USHRT_MAX || stride > fb_amiga_gfx.present_buffer_size)
            return FALSE;

        while (rows < AMIGA_RTG_ROWS && y + rows < height &&
               (size_t)(rows + 1) * stride <= fb_amiga_gfx.present_buffer_size) {
            int next = (y + rows) / repeat;
            const unsigned char *source;
            unsigned char *destination;
            if (rows) {
                FB_DAMAGE_ROW candidate;
                if (fb_gfx->dirty && !fb_gfx->dirty[next]) break;
                candidate = fb_hDamageRow(fb_gfx, next, width);
                if (candidate.left != span.left || candidate.right != span.right) break;
            }
            source = fb_gfx->framebuffer + (size_t)next * (size_t)fb_gfx->pitch +
                (size_t)span.left * (size_t)fb_gfx->bpp;
            destination = fb_amiga_gfx.present_buffer + (size_t)rows * stride;
            fb_hPackedLine(destination, source, pixels, fb_gfx->depth,
                fb_gfx->device_palette, FB_PACKED_ARGB);
            ++rows;
        }
        if (WritePixelArray(fb_amiga_gfx.present_buffer, 0, 0, (UWORD)stride,
            fb_amiga_gfx.window->RPort,
            (UWORD)(fb_amiga_gfx.window->BorderLeft + span.left),
            (UWORD)(fb_amiga_gfx.window->BorderTop + y),
            (UWORD)pixels, (UWORD)rows, RECTFMT_ARGB) != (ULONG)pixels * (ULONG)rows)
            return FALSE;
        y += rows;
    }
    return TRUE;
}

void fb_amigaGfxPresent(void)
{
    int row, force_all = FALSE, success = TRUE;

    if (!fb_amiga_gfx.active || !fb_amiga_gfx.window || !fb_amiga_gfx.present_buffer ||
        !fb_hPackedSourceValid(fb_gfx, fb_amiga_gfx.width, fb_amiga_gfx.height))
        return;

    if (fb_amiga_gfx.rtg) {
        fb_hDamageEnd(fb_gfx, amiga_present_rtg());
        return;
    }
    /* The screen core normalizes true-colour modes to 565 or 32-bit
       words. The planar pen mapper reads only those two layouts. */
    if (fb_gfx->depth > 8 && fb_gfx->depth != 16 && fb_gfx->depth != 32)
        return;
    if (!amiga_planar_changes()) return;

    fb_amigaGfxDebug("present begin");
    if (fb_gfx->depth > 8 && amiga_colour_pixels != NULL)
        force_all = amiga_prepare_colour_frame();

    for (row = 0; row < fb_amiga_gfx.height; ++row) {
        const unsigned char *source;
        unsigned char *destination = fb_amiga_gfx.present_buffer;
        LONG written;
        int x;

        if (!force_all && fb_gfx->dirty && !fb_gfx->dirty[row / fb_gfx->scanline_size])
            continue;
        source = amiga_source_row(row);

        /* WritePixelLine8 consumes a whole padded row, even for a single
           pixel change. Indexed pages already contain native pen numbers. */
        if (amiga_palette_mode != AMIGA_PALETTE_FIXED) {
            memcpy(destination, amiga_colour_pixels +
                (size_t)row * (size_t)fb_amiga_gfx.width,
                (size_t)fb_amiga_gfx.width);
        } else if (fb_gfx->depth <= 8) {
            memcpy(destination, source, (size_t)fb_amiga_gfx.width);
        } else {
            for (x = 0; x < fb_amiga_gfx.width; ++x) {
                unsigned int colour = amiga_source_colour(source, x);
                destination[x] = fb_amiga_gfx.red_pen[colour >> 16] |
                    fb_amiga_gfx.green_pen[(colour >> 8) & 255U] |
                    fb_amiga_gfx.blue_pen[colour & 255U];
            }
        }
        written = WritePixelLine8(fb_amiga_gfx.window->RPort,
            (ULONG)fb_amiga_gfx.window->BorderLeft,
            (ULONG)(fb_amiga_gfx.window->BorderTop + row),
            (ULONG)fb_amiga_gfx.width, destination, &fb_amiga_gfx.line_rastport);
        if (written != fb_amiga_gfx.width) {
            success = FALSE;
            if (fb_amiga_gfx.present_cache_valid)
                fb_amiga_gfx.present_cache_valid[row] = FALSE;
            continue;
        }
        if (fb_amiga_gfx.present_cache) {
            size_t bytes = fb_amiga_gfx.present_cache_row_bytes;
            memcpy(fb_amiga_gfx.present_cache + (size_t)row * bytes, source, bytes);
            fb_amiga_gfx.present_cache_valid[row] = TRUE;
        }
    }
    fb_hDamageEnd(fb_gfx, success);
    fb_amigaGfxDebug("present end");
}

void fb_amigaGfxWaitVSync(void)
{
    if (GfxBase != NULL) WaitTOF();
}

void fb_amigaGfxSetWindowTitle(char *title)
{
    if (fb_amiga_gfx.window != NULL && title != NULL) {
        SetWindowTitles(fb_amiga_gfx.window, title, (UBYTE *)~0UL);
        /* Intuition can repaint a title strip even on our borderless window.
           Its pixels belong to the BASIC canvas on a private screen. Restore
           them immediately, including rows whose source bytes did not change.
           RTG public-screen windows retain their ordinary native decorations. */
        if (fb_amiga_gfx.private_screen) {
            fb_amigaGfxInvalidate();
            if (fb_gfx != NULL && fb_gfx->dirty != NULL)
                memset(fb_gfx->dirty, TRUE, (size_t)fb_amiga_gfx.height);
            fb_amigaGfxPresent();
        }
    }
}

int fb_amigaGfxSetWindowPosition(int x, int y)
{
    struct Window *window = fb_amiga_gfx.window;

    if (window == NULL) return 0;
    if (!fb_amiga_gfx.private_screen)
        MoveWindow(window, x == INT_MIN ? 0 : x - window->LeftEdge,
            y == INT_MIN ? 0 : y - window->TopEdge);
    /* Cast before shifting: off-screen negative coordinates are valid. */
    return (int)((unsigned int)(UWORD)window->LeftEdge |
        ((unsigned int)(UWORD)window->TopEdge << 16));
}

void fb_amigaGfxReadScreenInfo(ssize_t *width, ssize_t *height,
    ssize_t *depth, ssize_t *refresh)
{
    struct Screen *screen;
    int opened = IntuitionBase == NULL;

    *width = *height = *depth = *refresh = 0;
    if (opened && !amiga_open_libraries()) {
        amiga_close_libraries();
        return;
    }
    screen = fb_amiga_gfx.screen != NULL ? fb_amiga_gfx.screen : LockPubScreen(NULL);
    if (screen != NULL) {
        *width = screen->Width;
        *height = screen->Height;
        *depth = GetBitMapAttr(screen->RastPort.BitMap, BMA_DEPTH);
        *refresh = GfxBase->DisplayFlags & PAL ? 50 : 60;
        if (screen != fb_amiga_gfx.screen) UnlockPubScreen(NULL, screen);
    }
    if (opened) amiga_close_libraries();
}

/* end of gfx_display.c */
