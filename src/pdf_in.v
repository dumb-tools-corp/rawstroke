module main

import dl
import math
import os
import runtime

// Lazy-loaded Poppler-GLib bindings (loaded via dlopen ONLY when reading PDFs,
// saving ~28ms of dynamic-linker startup time for all non-PDF operations!).
type FnPopplerDocNewFromData = fn (data &char, length int, password &char, err &voidptr) voidptr
type FnPopplerDocGetNPages = fn (doc voidptr) int
type FnPopplerDocGetPage = fn (doc voidptr, index int) voidptr
type FnPopplerDocGetTitle = fn (doc voidptr) &char
type FnPopplerPageGetSize = fn (page voidptr, width &f64, height &f64)
type FnPopplerPageRender = fn (page voidptr, cr &C.cairo_t)
type FnGObjectUnref = fn (obj voidptr)
type FnGFree = fn (mem voidptr)
type FnGErrorFree = fn (err voidptr)

struct PopplerApi {
mut:
	doc_new_from_data FnPopplerDocNewFromData = unsafe { nil }
	doc_get_n_pages   FnPopplerDocGetNPages   = unsafe { nil }
	doc_get_page      FnPopplerDocGetPage     = unsafe { nil }
	doc_get_title     FnPopplerDocGetTitle    = unsafe { nil }
	page_get_size     FnPopplerPageGetSize    = unsafe { nil }
	page_render       FnPopplerPageRender     = unsafe { nil }
	g_object_unref    FnGObjectUnref          = unsafe { nil }
	g_free            FnGFree                 = unsafe { nil }
	g_error_free      FnGErrorFree            = unsafe { nil }
}

fn load_poppler_api() (PopplerApi, bool) {
	mut handle := dl.open('libpoppler-glib.so.8', dl.rtld_lazy)
	if handle == unsafe { nil } {
		handle = dl.open('libpoppler-glib.so', dl.rtld_lazy)
	}
	if handle == unsafe { nil } {
		return PopplerApi{}, false
	}
	api := PopplerApi{
		doc_new_from_data: FnPopplerDocNewFromData(dl.sym(handle, 'poppler_document_new_from_data'))
		doc_get_n_pages:   FnPopplerDocGetNPages(dl.sym(handle, 'poppler_document_get_n_pages'))
		doc_get_page:      FnPopplerDocGetPage(dl.sym(handle, 'poppler_document_get_page'))
		doc_get_title:     FnPopplerDocGetTitle(dl.sym(handle, 'poppler_document_get_title'))
		page_get_size:     FnPopplerPageGetSize(dl.sym(handle, 'poppler_page_get_size'))
		page_render:       FnPopplerPageRender(dl.sym(handle, 'poppler_page_render'))
		g_object_unref:    FnGObjectUnref(dl.sym(handle, 'g_object_unref'))
		g_free:            FnGFree(dl.sym(handle, 'g_free'))
		g_error_free:      FnGErrorFree(dl.sym(handle, 'g_error_free'))
	}
	if voidptr(api.doc_new_from_data) == unsafe { nil }
		|| voidptr(api.page_render) == unsafe { nil } {
		return PopplerApi{}, false
	}
	return api, true
}

struct PdfPageResult {
mut:
	page     Page
	img_name string
	png_data []u8
	w_mm     f32
	h_mm     f32
	ok       bool
}

fn render_pdf_page_range(api PopplerApi, raw &[]u8, start_idx int, end_idx int, pt_to_px f64, mut results []PdfPageResult) {
	mut gerr := unsafe { nil }
	pdoc := api.doc_new_from_data(&char(raw.data), raw.len, unsafe { nil }, &gerr)
	if gerr != unsafe { nil } {
		api.g_error_free(gerr)
	}
	if pdoc == unsafe { nil } {
		return
	}
	defer {
		api.g_object_unref(pdoc)
	}

	for i := start_idx; i < end_idx; i++ {
		ppg := api.doc_get_page(pdoc, i)
		if ppg == unsafe { nil } {
			continue
		}
		mut w_pt := 0.0
		mut h_pt := 0.0
		api.page_get_size(ppg, &w_pt, &h_pt)
		if w_pt < 10.0 {
			w_pt = 595.28
		}
		if h_pt < 10.0 {
			h_pt = 841.89
		}
		w_mm := f32(w_pt / 72.0 * mm_per_inch)
		h_mm := f32(h_pt / 72.0 * mm_per_inch)
		w_u := f32(w_pt * u_per_pt)
		h_u := f32(h_pt * u_per_pt)

		mut pg := Page{
			uuid:     gen_braced_uuid()
			width_u:  w_u
			height_u: h_u
		}

		px_w := int(math.round(w_pt * pt_to_px))
		px_h := int(math.round(h_pt * pt_to_px))
		cw := if px_w > 1 { px_w } else { 1 }
		ch := if px_h > 1 { px_h } else { 1 }

		mut img_name := ''
		mut png_data := []u8{}
		surf := C.cairo_image_surface_create(cairo_format_rgb24, cw, ch)
		if surf != unsafe { nil } {
			cr := C.cairo_create(surf)
			if cr != unsafe { nil } {
				C.cairo_set_source_rgba(cr, 1, 1, 1, 1)
				C.cairo_paint(cr)
				C.cairo_scale(cr, pt_to_px, pt_to_px)
				api.page_render(ppg, cr)
				C.cairo_destroy(cr)
			}
			C.cairo_surface_flush(surf)
			png_buf, pok := fast_encode_png_from_cairo_rgb24(surf)
			if pok && png_buf.len > 0 {
				img_name = '${gen_braced_uuid()}.png'
				unsafe {
					png_data = png_buf
				}
				pg.images << ImageItem{
					name:     img_name
					x:        0
					y:        0
					w:        w_u
					h:        h_u
					extra_f4: 360.0
				}
			}
			C.cairo_surface_destroy(surf)
		}
		api.g_object_unref(ppg)

		results[i] = PdfPageResult{
			page:     pg
			img_name: img_name
			png_data: png_data
			w_mm:     w_mm
			h_mm:     h_mm
			ok:       true
		}
	}
}

fn read_pdf(path string, dpi f64) (Document, bool) {
	mut doc := Document{
		style: default_paper_style()
	}
	api, aok := load_poppler_api()
	if !aok {
		return doc, false
	}

	raw := os.read_bytes(path) or { return doc, false }
	if raw.len == 0 {
		return doc, false
	}

	mut gerr := unsafe { nil }
	pdoc := api.doc_new_from_data(&char(raw.data), raw.len, unsafe { nil }, &gerr)
	if gerr != unsafe { nil } {
		api.g_error_free(gerr)
	}
	if pdoc == unsafe { nil } {
		return doc, false
	}

	doc.style.paper_type = .blank
	doc.style.show_margin = false

	title_ptr := api.doc_get_title(pdoc)
	if title_ptr != unsafe { nil } {
		t := unsafe { cstring_to_vstring(title_ptr) }.trim_space()
		if t.len > 0 {
			doc.title = t
		}
		api.g_free(title_ptr)
	}
	if doc.title.len == 0 {
		doc.title = file_stem(path)
	}

	n_pages := api.doc_get_n_pages(pdoc)
	api.g_object_unref(pdoc)
	if n_pages <= 0 {
		return doc, false
	}

	render_dpi := clamp_f64(dpi, 72.0, 300.0)
	pt_to_px := render_dpi / 72.0

	mut results := []PdfPageResult{len: n_pages}
	n_cpus := runtime.nr_cpus()
	mut n_workers := if n_cpus > 1 { n_cpus } else { 1 }
	if n_workers > n_pages {
		n_workers = n_pages
	}
	if n_workers > 8 {
		n_workers = 8
	}

	if n_workers <= 1 {
		render_pdf_page_range(api, &raw, 0, n_pages, pt_to_px, mut results)
	} else {
		mut threads := []thread{cap: n_workers}
		chunk := (n_pages + n_workers - 1) / n_workers
		for w := 0; w < n_workers; w++ {
			s := w * chunk
			if s >= n_pages {
				break
			}
			e := if s + chunk < n_pages { s + chunk } else { n_pages }
			threads << spawn render_pdf_page_range(api, &raw, s, e, pt_to_px, mut results)
		}
		threads.wait()
	}

	doc.pages = []Page{cap: n_pages}
	for i := 0; i < n_pages; i++ {
		res := results[i]
		if !res.ok {
			continue
		}
		if doc.pages.len == 0 {
			doc.style.size_name, doc.style.width_mm, doc.style.height_mm = match_page_size(res.w_mm,
				res.h_mm)
		}
		if res.img_name.len > 0 && res.png_data.len > 0 {
			doc.images[res.img_name] = res.png_data
		}
		doc.pages << res.page
	}

	return doc, doc.pages.len > 0
}
