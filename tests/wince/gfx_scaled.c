/*
    FreeBASIC gfxlib2 for Windows CE
    File: gfx_scaled.c

    Compare clipped draws with a complete GDI stretch in two memory DCs.
    Run under CERF with the shared Storage Card mounted. No window, event
    loop or FreeBASIC runtime is required.

    arm-mingw32ce-gcc -std=gnu99 -D_WIN32_WCE=0x0500 -DDISABLE_OPENGL \
        -O2 tests/wince/gfx_scaled.c -o scaled.exe -lcoredll
*/
#include "../../src/gfxlib2/drivers/wince/gfx_stretch.h"

/* Odd dimensions exercise fractional mapping. The DIB contains two
   physical rows per logical row in the doubled scanline test. */
enum { WIDTH = 79, HEIGHT = 54 };
static unsigned int pixels[HEIGHT][WIDTH];
FB_WINCE_GFX_STATE fb_wince_gfx;

static int compare_scale(HDC screen, int width, int height, int repeat)
{
    HDC reference = CreateCompatibleDC(screen);
    HDC clipped = CreateCompatibleDC(screen);
    HBITMAP a = CreateCompatibleBitmap(screen, width, height);
    HBITMAP b = CreateCompatibleBitmap(screen, width, height);
    int success = 0;
    int x, y, i, j;
    int rows = HEIGHT / repeat;
    FB_DAMAGE edits[] = {
        { { { 0, 0, 1, 1 } }, 1 },
        { { { WIDTH - 1, rows - 1, WIDTH, rows } }, 1 },
        { { { 11, 3, 21, 7 }, { 42, 13, 43, 18 } }, 2 },
        { { { 0, 0, WIDTH, rows } }, 1 }
    };

    if (!reference || !clipped || !a || !b ||
        !SelectObject(reference, a) || !SelectObject(clipped, b))
        goto done;

    for (y = 0; y < HEIGHT; ++y)
        for (x = 0; x < WIDTH; ++x)
            pixels[y][x] = ((y / repeat * WIDTH + x) * 938103U) & 0xffffffU;
    if (!wince_stretch(clipped, width, height))
        goto done;

    for (i = 0; i < (int)(sizeof(edits) / sizeof(edits[0])); ++i) {
        for (j = 0; j < edits[i].count; ++j) {
            FB_DAMAGE_RECT r = edits[i].rect[j];
            for (y = r.top * repeat; y < r.bottom * repeat; ++y)
                for (x = r.left; x < r.right; ++x)
                    pixels[HEIGHT - 1 - y][x] ^= 0xffffffU;
        }
        if (!wince_stretch(reference, width, height) ||
            !wince_stretch_damage(clipped, width, height, &edits[i], repeat))
            goto done;
        for (y = 0; y < height; ++y) {
            for (x = 0; x < width; ++x) {
                COLORREF expected = GetPixel(reference, x, y);
                if (expected == CLR_INVALID || expected != GetPixel(clipped, x, y))
                    goto done;
            }
        }
    }
    success = 1;

done:
    if (reference) DeleteDC(reference);
    if (clipped) DeleteDC(clipped);
    if (a) DeleteObject(a);
    if (b) DeleteObject(b);
    return success;
}

int WINAPI WinMain(HINSTANCE instance, HINSTANCE previous, LPWSTR command, int show)
{
    BITMAPINFOHEADER *header = &fb_wince_gfx.bitmap_info.bmiHeader;
    HDC screen = GetDC(NULL);
    FILE *report;
    int success;

    (void)instance;
    (void)previous;
    (void)command;
    (void)show;
    fb_wince_gfx.present_buffer = (unsigned char *)pixels;
    header->biSize = sizeof(*header);
    header->biWidth = fb_wince_gfx.width = WIDTH;
    header->biHeight = fb_wince_gfx.height = HEIGHT;
    header->biPlanes = 1;
    header->biBitCount = 32;
    header->biCompression = BI_RGB;
    header->biSizeImage = sizeof(pixels);
    success = screen && compare_scale(screen, 65, 39, 1) &&
        compare_scale(screen, 117, 83, 1) && compare_scale(screen, 79, 41, 2) &&
        compare_scale(screen, 103, 37, 2);
    if (screen) ReleaseDC(NULL, screen);
    report = fopen("\\Storage Card\\scaled.txt", "w");
    if (!report) return 1;
    fprintf(report, "WINCE_SCALED_%s\n", success ? "PASS" : "FAIL");
    fclose(report);
    return !success;
}

/* end of gfx_scaled.c */
