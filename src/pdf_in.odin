package scrvn2write

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:strings"

@(private = "file")
Pdf_Png_Ctx :: struct {
	buf:   ^[dynamic]u8,
	alloc: runtime.Allocator,
}

@(private = "file")
pdf_png_write_cb :: proc "c" (closure: rawptr, data: [^]u8, length: c.uint) -> cairo_status_t {
	ctx := (^Pdf_Png_Ctx)(closure)
	context = runtime.default_context()
	context.allocator = ctx.alloc
	n := int(length)
	if n > 0 do append(ctx.buf, ..data[:n])
	return .SUCCESS
}

// Import a PDF file into our canonical Document IR using Poppler-GLib + Cairo.
// Each PDF page is rasterized at `dpi` (default 150) as an embedded full-page PNG
// so it can be cleanly exported to .scrvn, .xopp, or .rnote while preserving exact
// page geometry and embedded text.
read_pdf :: proc(path: string, dpi: f64 = 150.0) -> (doc: Document, ok: bool) {
	raw, read_err := os.read_entire_file(path, context.temp_allocator)
	if read_err != nil || len(raw) == 0 do return doc, false

	gerr: ^GError = nil
	pdoc := poppler_document_new_from_data(raw_data(raw), c.int(len(raw)), nil, &gerr)
	if gerr != nil {
		g_error_free(gerr)
	}
	if pdoc == nil do return doc, false
	defer g_object_unref(pdoc)

	doc.style = default_paper_style()
	doc.style.paper_type = .Blank
	doc.style.show_margin = false

	title_ptr := poppler_document_get_title(pdoc)
	if title_ptr != nil {
		t := strings.trim_space(string(cstring(title_ptr)))
		if len(t) > 0 do doc.title = strings.clone(t)
		g_free(title_ptr)
	}
	if len(doc.title) == 0 {
		doc.title = strings.clone(strings.trim_suffix(filepath.base(path), filepath.ext(path)))
	}

	n_pages := int(poppler_document_get_n_pages(pdoc))
	if n_pages <= 0 do return doc, false

	render_dpi := clamp(dpi, 72.0, 300.0)
	pt_to_px := render_dpi / 72.0

	for i in 0..<n_pages {
		ppg := poppler_document_get_page(pdoc, c.int(i))
		if ppg == nil do continue
		defer g_object_unref(ppg)

		w_pt, h_pt: f64
		poppler_page_get_size(ppg, &w_pt, &h_pt)
		if w_pt < 10.0 do w_pt = 595.28
		if h_pt < 10.0 do h_pt = 841.89

		w_mm := f32(w_pt / 72.0 * MM_PER_INCH)
		h_mm := f32(h_pt / 72.0 * MM_PER_INCH)
		if i == 0 {
			doc.style.size_name, doc.style.width_mm, doc.style.height_mm = match_page_size(w_mm, h_mm)
		}

		w_u := f32(w_pt * U_PER_PT)
		h_u := f32(h_pt * U_PER_PT)

		pg := Page{
			uuid     = gen_braced_uuid(),
			width_u  = w_u,
			height_u = h_u,
		}

		// Render PDF page to PNG bytes
		px_w := max(1, int(math.round(w_pt * pt_to_px)))
		px_h := max(1, int(math.round(h_pt * pt_to_px)))
		surf := cairo_image_surface_create(.ARGB32, c.int(px_w), c.int(px_h))
		if surf != nil {
			cr := cairo_create(surf)
			if cr != nil {
				cairo_set_source_rgba(cr, 1, 1, 1, 1)
				cairo_paint(cr)
				cairo_scale(cr, pt_to_px, pt_to_px)
				poppler_page_render(ppg, cr)
				cairo_destroy(cr)
			}
			cairo_surface_flush(surf)
			png_buf := make([dynamic]u8, 0, 32768)
			wctx := Pdf_Png_Ctx{buf = &png_buf, alloc = context.allocator}
			if cairo_surface_write_to_png_stream(surf, pdf_png_write_cb, &wctx) == .SUCCESS && len(png_buf) > 0 {
				img_name := fmt.aprintf("%s.png", gen_braced_uuid(context.temp_allocator))
				doc.images[img_name] = png_buf[:]
				append(&pg.images, ImageItem{
					name     = img_name,
					x        = 0,
					y        = 0,
					w        = w_u,
					h        = h_u,
					extra_f4 = 360.0,
				})
			} else {
				delete(png_buf)
			}
			cairo_surface_destroy(surf)
		}

		append(&doc.pages, pg)
	}

	return doc, len(doc.pages) > 0
}
