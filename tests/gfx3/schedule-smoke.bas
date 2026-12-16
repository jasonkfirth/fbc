''
'' Project: FreeBASIC gfxlib3 tests
'' File: schedule-smoke.bas
'' Purpose: Check a tiled background and independent text against every pixel.
'' Responsibilities: Exercise mixed texture runs, dependencies and readback.
'' This file intentionally does NOT contain driver-specific timing thresholds.
''

#lang "fb"
#include once "fbgfx3.bi"

#ifdef GFX3_VULKAN_TEST
	const backend_flags = fb.GFX_VULKAN
#else
	const backend_flags = fb.GFX_OPENGL
#endif

const columns = 32
const rows = 16
const tile_w = 8
const tile_h = 16
const page_w = columns * tile_w
const page_h = rows * tile_h
const ink = rgb( 255, 240, 192 )
const marker = rgb( 170, 80, 32 )
const paper = rgb( 8, 12, 16 )

dim as ulong tile_color(0 to 1) = { rgb( 32, 48, 88 ), rgb( 64, 104, 144 ) }
dim as any ptr tile(0 to 1)
dim as fb.Gfx3Glyph glyph
dim as any ptr page_image
dim as double started, elapsed

if screenres( page_w, page_h, 32, 1, backend_flags ) <> 0 then end 1
for i as integer = 0 to 1
	tile(i) = fb.Gfx3SurfaceCreate( tile_w, tile_h, 32, , tile_color(i) )
	if tile(i) = 0 then end 2
next
page_image = imagecreate( page_w, page_h, 0, 32 )
if page_image = 0 then end 3

glyph.width = tile_w
glyph.height = tile_h
glyph.foreground = ink
glyph.background = paper
for y as integer = 0 to tile_h - 1
	glyph.row(y) = 1u shl (y mod tile_w)
next

'' Capture forces completion. Exclude the first frame's shader warmup.
const frames = 10
for frame as integer = 0 to frames
	if frame = 1 then started = timer
	for y as integer = 0 to rows - 1
		for x as integer = 0 to columns - 1
			dim as integer index = (x + y + frame) and 1
			if fb.Gfx3SurfaceBlit( 0, tile(index), 0, 0, tile_w, tile_h, _
				x * tile_w, y * tile_h ) <> 0 then end 4
		next
	next

	'' The marker between letters depends on the map, but no letter reads it.
	for x as integer = 0 to columns - 1
		glyph.x = x * tile_w
		glyph.flags = iif( (x and 1) = 0, fb.GFX3_GLYPH_BACKGROUND, 0u )
		if fb.Gfx3DrawGlyphs( @glyph, 1 ) <> 0 then end 5
		pset (csng( x * tile_w ), page_h - 1), marker
	next
	if fb.Gfx3ScreenCapture( page_image, 0, 0, page_w, page_h ) <> 0 then end 6
next
elapsed = timer - started

for y as integer = 0 to page_h - 1
	for x as integer = 0 to page_w - 1
		dim as integer column = x \ tile_w
		dim as ulong expected = tile_color((column + y \ tile_h + frames) and 1)
		if y < tile_h then
			if (x mod tile_w) = (y mod tile_w) then
				expected = ink
			elseif (column and 1) = 0 then
				expected = paper
			end if
		elseif y = page_h - 1 andalso (x mod tile_w) = 0 then
			expected = marker
		end if
		dim as ulong actual = point( csng( x ), csng( y ), page_image )
		if actual <> expected then
			screen 0
			print "GFX3_SCHEDULE_FAIL at "; x; y; " expected "; hex( expected ); _
				" got "; hex( actual )
			end 7
		end if
	next
next

'' The same two cells now overlap. Only the latter glyph's set bits
'' replace the opaque background left by the first one.
glyph.x = -1
glyph.flags = fb.GFX3_GLYPH_BACKGROUND
if fb.Gfx3DrawGlyphs( @glyph, 1 ) <> 0 then end 8
glyph.flags = 0
glyph.foreground = marker
if fb.Gfx3DrawGlyphs( @glyph, 1 ) <> 0 then end 9
if point( 0, 1 ) <> marker then end 10
if point( 1, 1 ) <> paper then end 11

'' Sampling a source must stay between the writes that define its contents.
if fb.Gfx3SurfaceClear( tile(0), ink ) <> 0 then end 12
put (0, 0), tile(0), pset
if fb.Gfx3SurfaceClear( tile(0), paper ) <> 0 then end 13
put (8, 0), tile(0), pset
put (0, 0), tile(1), xor
if point( 0, 0 ) <> (ink xor tile_color(1)) then end 14
if point( 8, 0 ) <> paper then end 15

'' One atlas supplies 2,048 independent 4 by 8 tiles. This exceeds the
'' Vulkan slot's initial 1,024 records and varies both source coordinates.
const cell_w = tile_w \ 2
const cell_h = tile_h \ 2
dim as ulong atlas(0 to tile_w * tile_h - 1)
for y as integer = 0 to tile_h - 1
	for x as integer = 0 to tile_w - 1
		atlas(y * tile_w + x) = rgb( x * 32, y * 16, 200 )
	next
next
if fb.Gfx3SurfaceUpload( tile(0), 0, 0, tile_w, tile_h, _
	tile_w * sizeof( ulong ), @atlas(0) ) <> 0 then end 17
for y as integer = 0 to page_h - 1 step cell_h
	for x as integer = 0 to page_w - 1 step cell_w
		if fb.Gfx3SurfaceBlit( 0, tile(0), x mod tile_w, y mod tile_h, _
			cell_w, cell_h, x, y ) <> 0 then end 18
	next
next
if fb.Gfx3ScreenCapture( page_image, 0, 0, page_w, page_h ) <> 0 then end 19
for y as integer = 0 to page_h - 1
	for x as integer = 0 to page_w - 1
		dim as ulong expected = atlas((y mod tile_h) * tile_w + (x mod tile_w))
		if point( csng( x ), csng( y ), page_image ) <> expected then end 20
	next
next

imagedestroy page_image
for i as integer = 0 to 1
	if fb.Gfx3SurfaceDestroy( tile(i) ) <> 0 then end 16
next
screen 0
print "GFX3_SCHEDULE_PASS pixels="; page_w * page_h; " frames="; frames; _
	" completed_ms="; elapsed * 1000.0

'' end of schedule-smoke.bas
