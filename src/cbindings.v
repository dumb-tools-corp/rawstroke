module main

#pkgconfig cairo libzstd zlib
#include <zstd.h>
#include <zlib.h>
#include <cairo.h>
#include <string.h>

// ---- libzstd ----
const zstd_contentsize_unknown = u64(0xffffffffffffffff)
const zstd_contentsize_error = u64(0xfffffffffffffffe)

fn C.ZSTD_getFrameContentSize(src voidptr, src_size u64) u64
fn C.ZSTD_decompress(dst voidptr, dst_capacity u64, src voidptr, compressed_size u64) u64
fn C.ZSTD_isError(code u64) u32

// ---- zlib ----
const z_ok = 0
const z_stream_end = 1
const z_buf_error = -5
const z_no_flush = 0
const z_finish = 4
const z_deflated = 8
const z_default_strategy = 0
const z_best_speed = 1

@[typedef]
struct C.z_stream {
mut:
	next_in   &u8
	avail_in  u32
	total_in  u64
	next_out  &u8
	avail_out u32
	total_out u64
	msg       &char
	state     voidptr
	zalloc    voidptr
	zfree     voidptr
	opaque    voidptr
	data_type int
	adler     u64
	reserved  u64
}

fn C.zlibVersion() &char
fn C.crc32(crc u64, buf &u8, len u32) u64
fn C.deflateInit2_(strm &C.z_stream, level int, method int, window_bits int, mem_level int, strategy int, version &char, stream_size int) int
fn C.deflate(strm &C.z_stream, flush int) int
fn C.deflateEnd(strm &C.z_stream) int
fn C.deflateBound(strm &C.z_stream, source_len u64) u64
fn C.inflateInit2_(strm &C.z_stream, window_bits int, version &char, stream_size int) int
fn C.inflate(strm &C.z_stream, flush int) int
fn C.inflateEnd(strm &C.z_stream) int

// ---- Cairo ----
@[typedef]
struct C.cairo_t {}

@[typedef]
struct C.cairo_surface_t {}

@[typedef]
struct C.cairo_text_extents_t {
mut:
	x_bearing f64
	y_bearing f64
	width     f64
	height    f64
	x_advance f64
	y_advance f64
}

const cairo_status_success = 0
const cairo_status_read_error = 10
const cairo_format_rgb24 = 1
const cairo_line_cap_butt = 0
const cairo_line_cap_round = 1
const cairo_line_join_round = 1
const cairo_font_slant_normal = 0
const cairo_font_slant_italic = 1
const cairo_font_weight_normal = 0
const cairo_font_weight_bold = 1

type CairoReadFunc = fn (closure voidptr, data &u8, length u32) int

fn C.cairo_image_surface_create(format int, width int, height int) &C.cairo_surface_t
fn C.cairo_image_surface_create_from_png_stream(read_func CairoReadFunc, closure voidptr) &C.cairo_surface_t
fn C.cairo_image_surface_get_data(surface &C.cairo_surface_t) &u8
fn C.cairo_image_surface_get_stride(surface &C.cairo_surface_t) int
fn C.cairo_image_surface_get_width(surface &C.cairo_surface_t) int
fn C.cairo_image_surface_get_height(surface &C.cairo_surface_t) int
fn C.cairo_surface_status(surface &C.cairo_surface_t) int
fn C.cairo_surface_flush(surface &C.cairo_surface_t)
fn C.cairo_surface_destroy(surface &C.cairo_surface_t)

fn C.cairo_create(target &C.cairo_surface_t) &C.cairo_t
fn C.cairo_destroy(cr &C.cairo_t)
fn C.cairo_save(cr &C.cairo_t)
fn C.cairo_restore(cr &C.cairo_t)

fn C.cairo_set_source_rgba(cr &C.cairo_t, red f64, green f64, blue f64, alpha f64)
fn C.cairo_set_source_surface(cr &C.cairo_t, surface &C.cairo_surface_t, x f64, y f64)
fn C.cairo_set_line_width(cr &C.cairo_t, width f64)
fn C.cairo_set_line_cap(cr &C.cairo_t, line_cap int)
fn C.cairo_set_line_join(cr &C.cairo_t, line_join int)
fn C.cairo_set_dash(cr &C.cairo_t, dashes &f64, num_dashes int, offset f64)

fn C.cairo_translate(cr &C.cairo_t, tx f64, ty f64)
fn C.cairo_scale(cr &C.cairo_t, sx f64, sy f64)
fn C.cairo_rotate(cr &C.cairo_t, angle f64)

fn C.cairo_new_path(cr &C.cairo_t)
fn C.cairo_new_sub_path(cr &C.cairo_t)
fn C.cairo_close_path(cr &C.cairo_t)
fn C.cairo_move_to(cr &C.cairo_t, x f64, y f64)
fn C.cairo_line_to(cr &C.cairo_t, x f64, y f64)
fn C.cairo_rectangle(cr &C.cairo_t, x f64, y f64, width f64, height f64)
fn C.cairo_arc(cr &C.cairo_t, xc f64, yc f64, radius f64, angle1 f64, angle2 f64)

fn C.cairo_paint(cr &C.cairo_t)
fn C.cairo_paint_with_alpha(cr &C.cairo_t, alpha f64)
fn C.cairo_fill(cr &C.cairo_t)
fn C.cairo_fill_preserve(cr &C.cairo_t)
fn C.cairo_stroke(cr &C.cairo_t)
fn C.cairo_stroke_preserve(cr &C.cairo_t)
fn C.cairo_clip(cr &C.cairo_t)

fn C.cairo_select_font_face(cr &C.cairo_t, family &char, slant int, weight int)
fn C.cairo_set_font_size(cr &C.cairo_t, size f64)
fn C.cairo_text_extents(cr &C.cairo_t, utf8 &char, extents &C.cairo_text_extents_t)
fn C.cairo_show_text(cr &C.cairo_t, utf8 &char)
