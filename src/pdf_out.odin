package scrvn2write

import "base:runtime"
import "core:c"
import "core:math"
import "core:strings"

@(private = "file")
Png_Read_Ctx :: struct {
	data: []u8,
	off:  int,
}

@(private = "file")
png_read_cb :: proc "c" (closure: rawptr, out: [^]u8, length: c.uint) -> cairo_status_t {
	ctx := (^Png_Read_Ctx)(closure)
	n := int(length)
	if ctx.off + n > len(ctx.data) {
		return .READ_ERROR
	}
	for i in 0..<n {
		out[i] = ctx.data[ctx.off + i]
	}
	ctx.off += n
	return .SUCCESS
}

@(private = "file")
Png_Write_Ctx :: struct {
	buf: ^[dynamic]u8,
	alloc: runtime.Allocator,
}

@(private = "file")
png_write_cb :: proc "c" (closure: rawptr, data: [^]u8, length: c.uint) -> cairo_status_t {
	ctx := (^Png_Write_Ctx)(closure)
	context = runtime.default_context()
	context.allocator = ctx.alloc
	n := int(length)
	if n > 0 {
		append(ctx.buf, ..data[:n])
	}
	return .SUCCESS
}

@(private = "file")
set_rgba :: proc(cr: ^cairo_t, col: ColorRGBA) {
	cairo_set_source_rgba(cr, f64(col.r) / 255.0, f64(col.g) / 255.0, f64(col.b) / 255.0, f64(col.a) / 255.0)
}

// Render one Document page onto a Cairo context scaled so 1 unit in `cr` == `scale` output units
// (for PDF: scale = PT_PER_U = 0.45 so output is in PDF points; for PNG: scale = width_px / page_w_u).
render_page_to_cairo :: proc(cr: ^cairo_t, doc: ^Document, page_idx: int, scale: f64, dark_override: bool, light_override: bool, ocr_mode := false) {
	if page_idx < 0 || page_idx >= len(doc.pages) do return
	pg := &doc.pages[page_idx]
	w_u, h_u := page_size_u(doc, page_idx)
	pw := w_u * scale
	ph := h_u * scale

	paper_col, rule_col, margin_col, is_dark := resolve_paper_colors(doc.style, dark_override, light_override || ocr_mode)
	if ocr_mode {
		paper_col = ColorRGBA{255, 255, 255, 255}
		is_dark = false
	}

	// 1. Paper background
	cairo_save(cr)
	set_rgba(cr, paper_col)
	cairo_rectangle(cr, 0, 0, pw, ph)
	cairo_fill(cr)
	cairo_restore(cr)

	// 2. Ruling / Grid / Dots / Margin (skipped in --ocr mode so lines never intersect handwriting)
	if !ocr_mode {
	geo := compute_ruling(doc.style, w_u, h_u, context.temp_allocator)
	if len(geo.h_lines) > 0 || len(geo.v_lines) > 0 {
		cairo_save(cr)
		set_rgba(cr, rule_col)
		cairo_set_line_width(cr, max(0.5, 1.0 * scale))
		cairo_set_line_cap(cr, .BUTT)
		for y in geo.h_lines {
			cairo_move_to(cr, 0, y * scale)
			cairo_line_to(cr, pw, y * scale)
		}
		for x in geo.v_lines {
			cairo_move_to(cr, x * scale, 0)
			cairo_line_to(cr, x * scale, ph)
		}
		cairo_stroke(cr)
		cairo_restore(cr)
	}
	if len(geo.dot_rows) > 0 && len(geo.dot_cols) > 0 {
		cairo_save(cr)
		set_rgba(cr, rule_col)
		rad := max(0.6, 1.2 * scale)
		for y in geo.dot_rows {
			for x in geo.dot_cols {
				cairo_new_path(cr)
				cairo_arc(cr, x * scale, y * scale, rad, 0, 2.0 * math.PI)
				cairo_fill(cr)
			}
		}
		cairo_restore(cr)
	}
	if geo.has_margin {
		cairo_save(cr)
		set_rgba(cr, margin_col)
		cairo_set_line_width(cr, max(0.6, 1.4 * scale))
		cairo_set_line_cap(cr, .BUTT)
		mx := geo.margin_x * scale
		cairo_move_to(cr, mx, 0)
		cairo_line_to(cr, mx, ph)
		cairo_stroke(cr)
		cairo_restore(cr)
	}
	}

	// 3. Embedded Images
	for im in pg.images {
		png_bytes, ok := doc.images[im.name]
		if !ok || len(png_bytes) == 0 do continue
		rctx := Png_Read_Ctx{data = png_bytes, off = 0}
		img_surf := cairo_image_surface_create_from_png_stream(png_read_cb, &rctx)
		if img_surf == nil do continue
		defer cairo_surface_destroy(img_surf)
		if cairo_surface_status(img_surf) != .SUCCESS do continue

		iw := f64(cairo_image_surface_get_width(img_surf))
		ih := f64(cairo_image_surface_get_height(img_surf))
		if iw <= 0 || ih <= 0 do continue

		dx := f64(im.x) * scale
		dy := f64(im.y) * scale
		dw := f64(im.w) * scale
		dh := f64(im.h) * scale
		if dw <= 0 || dh <= 0 do continue

		cairo_save(cr)
		cairo_translate(cr, dx, dy)
		cairo_scale(cr, dw / iw, dh / ih)
		cairo_set_source_surface(cr, img_surf, 0, 0)
		cairo_paint(cr)
		cairo_restore(cr)
	}

	// 4. Strokes (highlighters + pen strokes)
	cairo_save(cr)
	cairo_set_line_cap(cr, .ROUND)
	cairo_set_line_join(cr, .ROUND)
	for sk in pg.strokes {
		if len(sk.points) == 0 do continue
		if ocr_mode && (sk.is_highlighter || sk.color.a < 140) do continue
		col := ocr_mode ? ColorRGBA{0, 0, 0, 255} : adapt_ink_color(sk.color, is_dark, light_override)
		set_rgba(cr, col)
		min_w := ocr_mode ? 1.35 : 0.4
		cairo_set_line_width(cr, max(min_w, f64(sk.width) * scale))
		cairo_new_path(cr)
		p0 := sk.points[0]
		cairo_move_to(cr, f64(p0.x) * scale, f64(p0.y) * scale)
		if len(sk.points) == 1 {
			cairo_line_to(cr, f64(p0.x) * scale + 0.01, f64(p0.y) * scale)
		} else {
			for i in 1..<len(sk.points) {
				pt := sk.points[i]
				cairo_line_to(cr, f64(pt.x) * scale, f64(pt.y) * scale)
			}
		}
		cairo_stroke(cr)
	}
	cairo_restore(cr)

	// 5. Shapes (Lines, Ellipses/Circles, Arrows, Rectangles)
	cairo_save(cr)
	cairo_set_line_cap(cr, .ROUND)
	cairo_set_line_join(cr, .ROUND)
	for sh in pg.shapes {
		col := ocr_mode ? ColorRGBA{0, 0, 0, 255} : adapt_ink_color(sh.color, is_dark, light_override)
		set_rgba(cr, col)
		lw := max(ocr_mode ? 1.2 : 0.5, f64(sh.width) * scale)
		cairo_set_line_width(cr, lw)

		switch sh.kind {
		case .Line:
			cairo_new_path(cr)
			cairo_move_to(cr, f64(sh.p0.x) * scale, f64(sh.p0.y) * scale)
			cairo_line_to(cr, f64(sh.p1.x) * scale, f64(sh.p1.y) * scale)
			cairo_stroke(cr)
		case .Arrow:
			x0, y0 := f64(sh.p0.x) * scale, f64(sh.p0.y) * scale
			x1, y1 := f64(sh.p1.x) * scale, f64(sh.p1.y) * scale
			cairo_new_path(cr)
			cairo_move_to(cr, x0, y0)
			cairo_line_to(cr, x1, y1)
			cairo_stroke(cr)
			ang := math.atan2(y1 - y0, x1 - x0)
			head := max(6.0 * scale, lw * 4.5)
			spread := 0.45
			cairo_new_path(cr)
			cairo_move_to(cr, x1 - head * math.cos(ang - spread), y1 - head * math.sin(ang - spread))
			cairo_line_to(cr, x1, y1)
			cairo_line_to(cr, x1 - head * math.cos(ang + spread), y1 - head * math.sin(ang + spread))
			cairo_stroke(cr)
		case .Ellipse:
			rx := f64(sh.w) * 0.5 * scale
			ry := f64(sh.h) * 0.5 * scale
			if rx > 0.1 && ry > 0.1 {
				cx := (f64(sh.x) + f64(sh.w) * 0.5) * scale
				cy := (f64(sh.y) + f64(sh.h) * 0.5) * scale
				cairo_save(cr)
				cairo_translate(cr, cx, cy)
				if sh.rotation != 0.0 && sh.rotation != 360.0 {
					cairo_rotate(cr, f64(sh.rotation) * math.PI / 180.0)
				}
				cairo_scale(cr, rx, ry)
				cairo_new_path(cr)
				cairo_arc(cr, 0, 0, 1.0, 0, 2.0 * math.PI)
				cairo_restore(cr)
				cairo_stroke(cr)
			}
		case .Rectangle:
			cairo_new_path(cr)
			cairo_rectangle(cr, f64(sh.x) * scale, f64(sh.y) * scale, f64(sh.w) * scale, f64(sh.h) * scale)
			cairo_stroke(cr)
		}
	}
	cairo_restore(cr)

	// 6. Rich Text Boxes (wrapped to box width, real vector text in PDF!)
	for tb in pg.texts {
		if len(tb.text) == 0 do continue
		cairo_save(cr)
		col := ocr_mode ? ColorRGBA{0, 0, 0, 255} : adapt_ink_color(tb.color, is_dark, light_override)
		set_rgba(cr, col)

		fam := strings.clone_to_cstring(len(tb.font_family) > 0 ? tb.font_family : "Sans", context.temp_allocator)
		slant: cairo_font_slant_t = tb.italic ? .ITALIC : .NORMAL
		weight: cairo_font_weight_t = tb.font_weight >= 600 ? .BOLD : .NORMAL
		cairo_select_font_face(cr, fam, slant, weight)

		// Font size in Scrivano is in pt; convert to current scale via U_PER_PT * scale
		font_px := f64(tb.font_size > 1.0 ? tb.font_size : 14.0) * (scale / PT_PER_U)
		cairo_set_font_size(cr, font_px)

		tx := f64(tb.x) * scale
		ty := f64(tb.y) * scale + font_px
		max_w := f64(tb.w > 20.0 ? tb.w : 1000.0) * scale
		line_h := font_px * 1.32

		paras := strings.split_lines(tb.text, context.temp_allocator)
		for para in paras {
			if len(strings.trim_space(para)) == 0 {
				ty += line_h
				continue
			}
			words := strings.fields(para, context.temp_allocator)
			cur := strings.builder_make(context.temp_allocator)
			for word in words {
				cand: string
				if strings.builder_len(cur) == 0 {
					cand = word
				} else {
					cand = strings.concatenate({strings.to_string(cur), " ", word}, context.temp_allocator)
				}
				c_cand := strings.clone_to_cstring(cand, context.temp_allocator)
				ext: cairo_text_extents_t
				cairo_text_extents(cr, c_cand, &ext)
				if strings.builder_len(cur) > 0 && ext.x_advance > max_w {
					c_line := strings.clone_to_cstring(strings.to_string(cur), context.temp_allocator)
					cairo_move_to(cr, tx, ty)
					cairo_show_text(cr, c_line)
					ty += line_h
					strings.builder_reset(&cur)
					strings.write_string(&cur, word)
				} else {
					if strings.builder_len(cur) > 0 do strings.write_byte(&cur, ' ')
					strings.write_string(&cur, word)
				}
			}
			if strings.builder_len(cur) > 0 {
				c_line := strings.clone_to_cstring(strings.to_string(cur), context.temp_allocator)
				cairo_move_to(cr, tx, ty)
				cairo_show_text(cr, c_line)
				ty += line_h
			}
		}
		cairo_restore(cr)
	}
}

export_pdf :: proc(doc: ^Document, out_path: string, dark_override := false, light_override := false) -> bool {
	if len(doc.pages) == 0 do return false
	w0_u, h0_u := page_size_u(doc, 0)
	c_out := strings.clone_to_cstring(out_path, context.temp_allocator)
	surf := cairo_pdf_surface_create(c_out, w0_u * PT_PER_U, h0_u * PT_PER_U)
	if surf == nil do return false
	defer cairo_surface_destroy(surf)
	if cairo_surface_status(surf) != .SUCCESS do return false

	cr := cairo_create(surf)
	if cr == nil do return false
	defer cairo_destroy(cr)

	for i in 0..<len(doc.pages) {
		wi_u, hi_u := page_size_u(doc, i)
		cairo_pdf_surface_set_size(surf, wi_u * PT_PER_U, hi_u * PT_PER_U)
		render_page_to_cairo(cr, doc, i, PT_PER_U, dark_override, light_override)
		cairo_show_page(cr)
	}
	cairo_surface_finish(surf)
	return cairo_surface_status(surf) == .SUCCESS
}

// Render a single page to PNG bytes in memory (scale_to = longest edge in pixels, e.g. 900 for OCR/previews).
render_page_png_bytes :: proc(doc: ^Document, page_idx: int, scale_to: int, dark_override: bool, light_override: bool, allocator := context.allocator, ocr_mode := false) -> ([]u8, bool) {
	if page_idx < 0 || page_idx >= len(doc.pages) do return nil, false
	w_u, h_u := page_size_u(doc, page_idx)
	target := f64(max(64, scale_to))
	scale := target / max(w_u, h_u)
	px_w := max(1, int(math.round(w_u * scale)))
	px_h := max(1, int(math.round(h_u * scale)))

	surf := cairo_image_surface_create(.ARGB32, c.int(px_w), c.int(px_h))
	if surf == nil do return nil, false
	defer cairo_surface_destroy(surf)
	if cairo_surface_status(surf) != .SUCCESS do return nil, false

	cr := cairo_create(surf)
	if cr == nil do return nil, false
	defer cairo_destroy(cr)

	render_page_to_cairo(cr, doc, page_idx, scale, dark_override, light_override, ocr_mode)
	cairo_surface_flush(surf)

	buf := make([dynamic]u8, 0, 16384, allocator)
	wctx := Png_Write_Ctx{buf = &buf, alloc = allocator}
	st := cairo_surface_write_to_png_stream(surf, png_write_cb, &wctx)
	if st != .SUCCESS {
		delete(buf)
		return nil, false
	}
	return buf[:], true
}

render_page_png_file :: proc(doc: ^Document, page_idx: int, out_path: string, scale_to: int, dark_override: bool, light_override: bool, ocr_mode := false) -> bool {
	if page_idx < 0 || page_idx >= len(doc.pages) do return false
	w_u, h_u := page_size_u(doc, page_idx)
	target := f64(max(64, scale_to))
	scale := target / max(w_u, h_u)
	px_w := max(1, int(math.round(w_u * scale)))
	px_h := max(1, int(math.round(h_u * scale)))

	surf := cairo_image_surface_create(.ARGB32, c.int(px_w), c.int(px_h))
	if surf == nil do return false
	defer cairo_surface_destroy(surf)
	if cairo_surface_status(surf) != .SUCCESS do return false

	cr := cairo_create(surf)
	if cr == nil do return false
	defer cairo_destroy(cr)

	render_page_to_cairo(cr, doc, page_idx, scale, dark_override, light_override, ocr_mode)
	cairo_surface_flush(surf)
	c_out := strings.clone_to_cstring(out_path, context.temp_allocator)
	return cairo_surface_write_to_png(surf, c_out) == .SUCCESS
}
