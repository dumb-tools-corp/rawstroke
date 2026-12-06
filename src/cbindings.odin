package scrvn2write

import "core:c"

// Foreign bindings to system C libraries:
//   - libzstd (Zstandard compression for .scrvn ZIP method 93)
//   - zlib    (Deflate/Inflate & gzip for ZIP method 8, .xopp, .rnote)
//   - cairo   (Vector PDF export & PNG page/thumbnail rendering)
//   - poppler-glib (PDF import: page sizes, text extraction, page rendering)

foreign import libzstd "system:zstd"
foreign import libz "system:z"
foreign import libcairo "system:cairo"
foreign import libpoppler "system:poppler-glib"
foreign import libgobject "system:gobject-2.0"
foreign import libglib "system:glib-2.0"

// ---- libzstd ----
ZSTD_CONTENTSIZE_UNKNOWN :: ~u64(0)
ZSTD_CONTENTSIZE_ERROR   :: ~u64(0) - 1

@(default_calling_convention = "c")
foreign libzstd {
	ZSTD_getFrameContentSize :: proc(src: rawptr, srcSize: c.size_t) -> u64 ---
	ZSTD_decompress :: proc(dst: rawptr, dstCapacity: c.size_t, src: rawptr, compressedSize: c.size_t) -> c.size_t ---
	ZSTD_compress :: proc(dst: rawptr, dstCapacity: c.size_t, src: rawptr, srcSize: c.size_t, compressionLevel: c.int) -> c.size_t ---
	ZSTD_compressBound :: proc(srcSize: c.size_t) -> c.size_t ---
	ZSTD_isError :: proc(code: c.size_t) -> c.uint ---
}

// ---- zlib ----
Z_OK            :: 0
Z_STREAM_END    :: 1
Z_BUF_ERROR     :: -5
Z_NO_FLUSH      :: 0
Z_FINISH        :: 4
Z_DEFLATED      :: 8
Z_DEFAULT_STRATEGY :: 0
Z_DEFAULT_COMPRESSION :: -1

z_stream :: struct {
	next_in:   [^]u8,
	avail_in:  c.uint,
	total_in:  c.ulong,
	next_out:  [^]u8,
	avail_out: c.uint,
	total_out: c.ulong,
	msg:       cstring,
	state:     rawptr,
	zalloc:    rawptr,
	zfree:     rawptr,
	opaque:    rawptr,
	data_type: c.int,
	adler:     c.ulong,
	reserved:  c.ulong,
}

@(default_calling_convention = "c")
foreign libz {
	zlibVersion :: proc() -> cstring ---
	crc32 :: proc(crc: c.ulong, buf: [^]u8, len: c.uint) -> c.ulong ---
	deflateInit2_ :: proc(strm: ^z_stream, level: c.int, method: c.int, windowBits: c.int, memLevel: c.int, strategy: c.int, version: cstring, stream_size: c.int) -> c.int ---
	deflate :: proc(strm: ^z_stream, flush: c.int) -> c.int ---
	deflateEnd :: proc(strm: ^z_stream) -> c.int ---
	inflateInit2_ :: proc(strm: ^z_stream, windowBits: c.int, version: cstring, stream_size: c.int) -> c.int ---
	inflate :: proc(strm: ^z_stream, flush: c.int) -> c.int ---
	inflateEnd :: proc(strm: ^z_stream) -> c.int ---
}

// ---- Cairo ----
cairo_t :: struct {}
cairo_surface_t :: struct {}

cairo_status_t :: enum c.int {
	SUCCESS = 0,
	NO_MEMORY = 1,
	READ_ERROR = 10,
	WRITE_ERROR = 11,
}

cairo_format_t :: enum c.int {
	ARGB32 = 0,
	RGB24  = 1,
}

cairo_line_cap_t :: enum c.int {
	BUTT   = 0,
	ROUND  = 1,
	SQUARE = 2,
}

cairo_line_join_t :: enum c.int {
	MITER = 0,
	ROUND = 1,
	BEVEL = 2,
}

cairo_font_slant_t :: enum c.int {
	NORMAL  = 0,
	ITALIC  = 1,
	OBLIQUE = 2,
}

cairo_font_weight_t :: enum c.int {
	NORMAL = 0,
	BOLD   = 1,
}

cairo_text_extents_t :: struct {
	x_bearing: f64,
	y_bearing: f64,
	width:     f64,
	height:    f64,
	x_advance: f64,
	y_advance: f64,
}

cairo_read_func_t  :: #type proc "c" (closure: rawptr, data: [^]u8, length: c.uint) -> cairo_status_t
cairo_write_func_t :: #type proc "c" (closure: rawptr, data: [^]u8, length: c.uint) -> cairo_status_t

@(default_calling_convention = "c")
foreign libcairo {
	cairo_pdf_surface_create :: proc(filename: cstring, width_in_points: f64, height_in_points: f64) -> ^cairo_surface_t ---
	cairo_pdf_surface_set_size :: proc(surface: ^cairo_surface_t, width_in_points: f64, height_in_points: f64) ---
	cairo_image_surface_create :: proc(format: cairo_format_t, width: c.int, height: c.int) -> ^cairo_surface_t ---
	cairo_image_surface_create_from_png_stream :: proc(read_func: cairo_read_func_t, closure: rawptr) -> ^cairo_surface_t ---
	cairo_image_surface_get_width :: proc(surface: ^cairo_surface_t) -> c.int ---
	cairo_image_surface_get_height :: proc(surface: ^cairo_surface_t) -> c.int ---
	cairo_surface_write_to_png :: proc(surface: ^cairo_surface_t, filename: cstring) -> cairo_status_t ---
	cairo_surface_write_to_png_stream :: proc(surface: ^cairo_surface_t, write_func: cairo_write_func_t, closure: rawptr) -> cairo_status_t ---
	cairo_surface_status :: proc(surface: ^cairo_surface_t) -> cairo_status_t ---
	cairo_surface_flush :: proc(surface: ^cairo_surface_t) ---
	cairo_surface_finish :: proc(surface: ^cairo_surface_t) ---
	cairo_surface_destroy :: proc(surface: ^cairo_surface_t) ---

	cairo_create :: proc(target: ^cairo_surface_t) -> ^cairo_t ---
	cairo_destroy :: proc(cr: ^cairo_t) ---
	cairo_save :: proc(cr: ^cairo_t) ---
	cairo_restore :: proc(cr: ^cairo_t) ---
	cairo_show_page :: proc(cr: ^cairo_t) ---

	cairo_set_source_rgba :: proc(cr: ^cairo_t, red, green, blue, alpha: f64) ---
	cairo_set_source_surface :: proc(cr: ^cairo_t, surface: ^cairo_surface_t, x, y: f64) ---
	cairo_set_line_width :: proc(cr: ^cairo_t, width: f64) ---
	cairo_set_line_cap :: proc(cr: ^cairo_t, line_cap: cairo_line_cap_t) ---
	cairo_set_line_join :: proc(cr: ^cairo_t, line_join: cairo_line_join_t) ---

	cairo_translate :: proc(cr: ^cairo_t, tx, ty: f64) ---
	cairo_scale :: proc(cr: ^cairo_t, sx, sy: f64) ---
	cairo_rotate :: proc(cr: ^cairo_t, angle: f64) ---

	cairo_new_path :: proc(cr: ^cairo_t) ---
	cairo_move_to :: proc(cr: ^cairo_t, x, y: f64) ---
	cairo_line_to :: proc(cr: ^cairo_t, x, y: f64) ---
	cairo_close_path :: proc(cr: ^cairo_t) ---
	cairo_rectangle :: proc(cr: ^cairo_t, x, y, width, height: f64) ---
	cairo_arc :: proc(cr: ^cairo_t, xc, yc, radius, angle1, angle2: f64) ---

	cairo_paint :: proc(cr: ^cairo_t) ---
	cairo_fill :: proc(cr: ^cairo_t) ---
	cairo_stroke :: proc(cr: ^cairo_t) ---
	cairo_clip :: proc(cr: ^cairo_t) ---

	cairo_select_font_face :: proc(cr: ^cairo_t, family: cstring, slant: cairo_font_slant_t, weight: cairo_font_weight_t) ---
	cairo_set_font_size :: proc(cr: ^cairo_t, size: f64) ---
	cairo_text_extents :: proc(cr: ^cairo_t, utf8: cstring, extents: ^cairo_text_extents_t) ---
	cairo_show_text :: proc(cr: ^cairo_t, utf8: cstring) ---
}

// ---- Poppler-GLib ----
PopplerDocument :: struct {}
PopplerPage :: struct {}
GError :: struct {
	domain:  u32,
	code:    c.int,
	message: cstring,
}

@(default_calling_convention = "c")
foreign libpoppler {
	poppler_document_new_from_data :: proc(data: [^]u8, length: c.int, password: cstring, err: ^^GError) -> ^PopplerDocument ---
	poppler_document_get_n_pages :: proc(document: ^PopplerDocument) -> c.int ---
	poppler_document_get_page :: proc(document: ^PopplerDocument, index: c.int) -> ^PopplerPage ---
	poppler_document_get_title :: proc(document: ^PopplerDocument) -> [^]u8 ---
	poppler_page_get_size :: proc(page: ^PopplerPage, width: ^f64, height: ^f64) ---
	poppler_page_get_text :: proc(page: ^PopplerPage) -> [^]u8 ---
	poppler_page_render :: proc(page: ^PopplerPage, cairo: ^cairo_t) ---
}

@(default_calling_convention = "c")
foreign libgobject {
	g_object_unref :: proc(object: rawptr) ---
}

@(default_calling_convention = "c")
foreign libglib {
	g_free :: proc(mem: rawptr) ---
	g_error_free :: proc(err: ^GError) ---
}
