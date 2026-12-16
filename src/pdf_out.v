module main

import math
import os

struct PngReadCtx {
mut:
	data &u8
	len  int
	off  int
}

fn png_read_cb(closure voidptr, out &u8, length u32) int {
	mut ctx := unsafe { &PngReadCtx(closure) }
	n := int(length)
	if ctx.off + n > ctx.len {
		return cairo_status_read_error
	}
	unsafe {
		C.memcpy(out, ctx.data + ctx.off, u64(n))
	}
	ctx.off += n
	return cairo_status_success
}

@[inline]
fn put_u32_be(mut buf []u8, v u32) {
	buf << u8((v >> 24) & 0xff)
	buf << u8((v >> 16) & 0xff)
	buf << u8((v >> 8) & 0xff)
	buf << u8(v & 0xff)
}

fn append_png_chunk(mut out []u8, chunk_type string, payload []u8) {
	put_u32_be(mut out, u32(payload.len))
	start := out.len
	buf_push_str(mut out, chunk_type)
	if payload.len > 0 {
		unsafe { out.push_many(payload.data, payload.len) }
	}
	crc := calc_crc32(out[start..])
	put_u32_be(mut out, crc)
}

// Blazing-fast PNG encoder directly from a Cairo RGB24 image surface using zlib level 1.
// ~10x faster than cairo_surface_write_to_png (which uses libpng level 6 + Paeth filtering).
@[direct_array_access]
fn fast_encode_png_from_cairo_rgb24(surf &C.cairo_surface_t) ([]u8, bool) {
	w := C.cairo_image_surface_get_width(surf)
	h := C.cairo_image_surface_get_height(surf)
	stride := C.cairo_image_surface_get_stride(surf)
	src_ptr := C.cairo_image_surface_get_data(surf)
	if w <= 0 || h <= 0 || src_ptr == unsafe { nil } {
		return []u8{}, false
	}

	row_bytes := 1 + w * 3
	mut raw := []u8{len: h * row_bytes}
	unsafe {
		for y := 0; y < h; y++ {
			src_row := src_ptr + y * stride
			dst_off := y * row_bytes
			raw[dst_off] = 0 // filter type 0 (None)
			mut di := dst_off + 1
			for x := 0; x < w; x++ {
				so := x * 4
				// Little-endian Cairo RGB24 pixel layout: [B, G, R, X]
				raw[di] = src_row[so + 2]
				raw[di + 1] = src_row[so + 1]
				raw[di + 2] = src_row[so]
				di += 3
			}
		}
	}

	idat, ok := zlib_deflate(raw, 15, z_best_speed)
	if !ok {
		return []u8{}, false
	}

	mut out := []u8{cap: idat.len + 64}
	// PNG signature
	out << [u8(137), 80, 78, 71, 13, 10, 26, 10]

	// IHDR (13 bytes): width, height, bit_depth=8, color_type=2 (RGB), compression=0, filter=0, interlace=0
	mut ihdr := []u8{cap: 13}
	put_u32_be(mut ihdr, u32(w))
	put_u32_be(mut ihdr, u32(h))
	ihdr << [u8(8), 2, 0, 0, 0]
	append_png_chunk(mut out, 'IHDR', ihdr)
	append_png_chunk(mut out, 'IDAT', idat)
	append_png_chunk(mut out, 'IEND', []u8{})
	return out, true
}

@[inline]
fn set_rgba(cr &C.cairo_t, col ColorRGBA) {
	C.cairo_set_source_rgba(cr, f64(col.r) / 255.0, f64(col.g) / 255.0, f64(col.b) / 255.0,
		f64(col.a) / 255.0)
}

// Render one Document page onto a Cairo context scaled so 1 unit in `cr` == `scale` output units.
@[direct_array_access]
fn render_page_to_cairo(cr &C.cairo_t, doc &Document, page_idx int, scale f64, dark_override bool, light_override bool, ocr_mode bool) {
	if page_idx < 0 || page_idx >= doc.pages.len {
		return
	}
	pg := &doc.pages[page_idx]
	w_u, h_u := page_size_u(doc, page_idx)
	pw := w_u * scale
	ph := h_u * scale

	mut paper_col, rule_col, margin_col, mut is_dark := resolve_paper_colors(doc.style,
		dark_override, light_override || ocr_mode)
	if ocr_mode {
		paper_col = color_white
		is_dark = false
	}

	// 1. Paper background
	C.cairo_save(cr)
	set_rgba(cr, paper_col)
	C.cairo_rectangle(cr, 0, 0, pw, ph)
	C.cairo_fill(cr)
	C.cairo_restore(cr)

	// 2. Ruling / Grid / Dots / Margin (skipped in --ocr mode)
	if !ocr_mode {
		geo := compute_ruling(doc.style, w_u, h_u)
		if geo.h_lines.len > 0 || geo.v_lines.len > 0 {
			C.cairo_save(cr)
			set_rgba(cr, rule_col)
			lw := if 1.0 * scale > 0.5 { 1.0 * scale } else { 0.5 }
			C.cairo_set_line_width(cr, lw)
			C.cairo_set_line_cap(cr, cairo_line_cap_butt)
			for y in geo.h_lines {
				C.cairo_move_to(cr, 0, y * scale)
				C.cairo_line_to(cr, pw, y * scale)
			}
			for x in geo.v_lines {
				C.cairo_move_to(cr, x * scale, 0)
				C.cairo_line_to(cr, x * scale, ph)
			}
			C.cairo_stroke(cr)
			C.cairo_restore(cr)
		}
		if geo.dot_rows.len > 0 && geo.dot_cols.len > 0 {
			C.cairo_save(cr)
			set_rgba(cr, rule_col)
			rad := if 1.2 * scale > 0.6 { 1.2 * scale } else { 0.6 }
			two_pi := 2.0 * math.pi
			C.cairo_new_path(cr)
			for y in geo.dot_rows {
				ys := y * scale
				for x in geo.dot_cols {
					C.cairo_new_sub_path(cr)
					C.cairo_arc(cr, x * scale, ys, rad, 0, two_pi)
				}
			}
			C.cairo_fill(cr)
			C.cairo_restore(cr)
		}
		if geo.has_margin {
			C.cairo_save(cr)
			set_rgba(cr, margin_col)
			lw := if 1.4 * scale > 0.6 { 1.4 * scale } else { 0.6 }
			C.cairo_set_line_width(cr, lw)
			C.cairo_set_line_cap(cr, cairo_line_cap_butt)
			mx := geo.margin_x * scale
			C.cairo_move_to(cr, mx, 0)
			C.cairo_line_to(cr, mx, ph)
			C.cairo_stroke(cr)
			C.cairo_restore(cr)
		}
	}

	// 3. Embedded Images
	for im in pg.images {
		png_bytes := doc.images[im.name] or { continue }
		if png_bytes.len == 0 {
			continue
		}
		mut rctx := PngReadCtx{
			data: png_bytes.data
			len:  png_bytes.len
			off:  0
		}
		img_surf := C.cairo_image_surface_create_from_png_stream(png_read_cb, &rctx)
		if img_surf == unsafe { nil } {
			continue
		}
		if C.cairo_surface_status(img_surf) != cairo_status_success {
			C.cairo_surface_destroy(img_surf)
			continue
		}

		iw := f64(C.cairo_image_surface_get_width(img_surf))
		ih := f64(C.cairo_image_surface_get_height(img_surf))
		if iw > 0 && ih > 0 {
			dx := f64(im.x) * scale
			dy := f64(im.y) * scale
			dw := f64(im.w) * scale
			dh := f64(im.h) * scale
			if dw > 0 && dh > 0 {
				C.cairo_save(cr)
				C.cairo_translate(cr, dx, dy)
				C.cairo_scale(cr, dw / iw, dh / ih)
				C.cairo_set_source_surface(cr, img_surf, 0, 0)
				C.cairo_paint(cr)
				C.cairo_restore(cr)
			}
		}
		C.cairo_surface_destroy(img_surf)
	}

	// 4. Strokes (batched by identical opaque color + width)
	C.cairo_save(cr)
	C.cairo_set_line_cap(cr, cairo_line_cap_round)
	C.cairo_set_line_join(cr, cairo_line_join_round)
	min_w := if ocr_mode { 1.35 } else { 0.4 }
	mut batch_open := false
	mut cur_col := ColorRGBA{}
	mut cur_lw := f64(-1.0)
	mut cur_batch_pts := 0

	for sk in pg.strokes {
		npts := sk.points.len
		if npts == 0 {
			continue
		}
		if ocr_mode && (sk.is_highlighter || sk.color.a < 140) {
			continue
		}
		col := if ocr_mode {
			color_black
		} else {
			adapt_ink_color(sk.color, is_dark, light_override)
		}
		raw_lw := f64(sk.width) * scale
		lw := if raw_lw > min_w { raw_lw } else { min_w }

		is_opaque := col.a == 255
		can_batch := batch_open && is_opaque && col.r == cur_col.r && col.g == cur_col.g
			&& col.b == cur_col.b && col.a == cur_col.a && math.abs(lw - cur_lw) < 1e-4
			&& cur_batch_pts < 4096

		if !can_batch {
			if batch_open {
				C.cairo_stroke(cr)
				batch_open = false
				cur_batch_pts = 0
			}
			set_rgba(cr, col)
			C.cairo_set_line_width(cr, lw)
			C.cairo_new_path(cr)
			cur_col = col
			cur_lw = lw
		}

		p0 := sk.points[0]
		C.cairo_move_to(cr, f64(p0.x) * scale, f64(p0.y) * scale)
		if npts == 1 {
			C.cairo_line_to(cr, f64(p0.x) * scale + 0.01, f64(p0.y) * scale)
		} else {
			for i := 1; i < npts; i++ {
				pt := sk.points[i]
				C.cairo_line_to(cr, f64(pt.x) * scale, f64(pt.y) * scale)
			}
		}

		if is_opaque {
			batch_open = true
			cur_batch_pts += npts
		} else {
			C.cairo_stroke(cr)
			batch_open = false
			cur_batch_pts = 0
		}
	}
	if batch_open {
		C.cairo_stroke(cr)
	}
	C.cairo_restore(cr)

	// 5. Shapes
	C.cairo_save(cr)
	C.cairo_set_line_cap(cr, cairo_line_cap_round)
	C.cairo_set_line_join(cr, cairo_line_join_round)
	shape_min_w := if ocr_mode { 1.2 } else { 0.5 }
	for sh in pg.shapes {
		col := if ocr_mode {
			color_black
		} else {
			adapt_ink_color(sh.color, is_dark, light_override)
		}
		set_rgba(cr, col)
		raw_lw := f64(sh.width) * scale
		lw := if raw_lw > shape_min_w { raw_lw } else { shape_min_w }
		C.cairo_set_line_width(cr, lw)

		match sh.kind {
			.line {
				C.cairo_new_path(cr)
				C.cairo_move_to(cr, f64(sh.p0.x) * scale, f64(sh.p0.y) * scale)
				C.cairo_line_to(cr, f64(sh.p1.x) * scale, f64(sh.p1.y) * scale)
				C.cairo_stroke(cr)
			}
			.arrow {
				x0 := f64(sh.p0.x) * scale
				y0 := f64(sh.p0.y) * scale
				x1 := f64(sh.p1.x) * scale
				y1 := f64(sh.p1.y) * scale
				C.cairo_new_path(cr)
				C.cairo_move_to(cr, x0, y0)
				C.cairo_line_to(cr, x1, y1)
				C.cairo_stroke(cr)
				ang := math.atan2(y1 - y0, x1 - x0)
				h1 := 6.0 * scale
				h2 := lw * 4.5
				head := if h1 > h2 { h1 } else { h2 }
				spread := 0.45
				C.cairo_new_path(cr)
				C.cairo_move_to(cr, x1 - head * math.cos(ang - spread), y1 - head * math.sin(ang - spread))
				C.cairo_line_to(cr, x1, y1)
				C.cairo_line_to(cr, x1 - head * math.cos(ang + spread), y1 - head * math.sin(ang + spread))
				C.cairo_stroke(cr)
			}
			.ellipse {
				rx := f64(sh.w) * 0.5 * scale
				ry := f64(sh.h) * 0.5 * scale
				if rx > 0.1 && ry > 0.1 {
					cx := (f64(sh.x) + f64(sh.w) * 0.5) * scale
					cy := (f64(sh.y) + f64(sh.h) * 0.5) * scale
					C.cairo_save(cr)
					C.cairo_translate(cr, cx, cy)
					if sh.rotation != 0.0 && sh.rotation != 360.0 {
						C.cairo_rotate(cr, f64(sh.rotation) * math.pi / 180.0)
					}
					C.cairo_scale(cr, rx, ry)
					C.cairo_new_path(cr)
					C.cairo_arc(cr, 0, 0, 1.0, 0, 2.0 * math.pi)
					C.cairo_restore(cr)
					C.cairo_stroke(cr)
				}
			}
			.rectangle {
				C.cairo_new_path(cr)
				C.cairo_rectangle(cr, f64(sh.x) * scale, f64(sh.y) * scale, f64(sh.w) * scale,
					f64(sh.h) * scale)
				C.cairo_stroke(cr)
			}
		}
	}
	C.cairo_restore(cr)

	// 6. Rich Text Boxes
	for tb in pg.texts {
		if tb.text.len == 0 {
			continue
		}
		C.cairo_save(cr)
		col := if ocr_mode {
			color_black
		} else {
			adapt_ink_color(tb.color, is_dark, light_override)
		}
		set_rgba(cr, col)

		fam := if tb.font_family.len > 0 { tb.font_family } else { 'Sans' }
		slant := if tb.italic { cairo_font_slant_italic } else { cairo_font_slant_normal }
		weight := if tb.font_weight >= 600 { cairo_font_weight_bold } else { cairo_font_weight_normal }
		C.cairo_select_font_face(cr, &char(fam.str), slant, weight)

		font_px := f64(if tb.font_size > 1.0 { tb.font_size } else { f32(14.0) }) * (scale / pt_per_u)
		C.cairo_set_font_size(cr, font_px)

		tx := f64(tb.x) * scale
		mut ty := f64(tb.y) * scale + font_px
		max_w := f64(if tb.w > 20.0 { tb.w } else { f32(1000.0) }) * scale
		line_h := font_px * 1.32

		paras := tb.text.split_into_lines()
		for para in paras {
			if para.trim_space().len == 0 {
				ty += line_h
				continue
			}
			words := para.fields()
			mut cur := ''
			for word in words {
				cand := if cur.len == 0 { word } else { '${cur} ${word}' }
				mut ext := C.cairo_text_extents_t{}
				C.cairo_text_extents(cr, &char(cand.str), &ext)
				if cur.len > 0 && ext.x_advance > max_w {
					C.cairo_move_to(cr, tx, ty)
					C.cairo_show_text(cr, &char(cur.str))
					ty += line_h
					cur = word
				} else {
					cur = cand
				}
			}
			if cur.len > 0 {
				C.cairo_move_to(cr, tx, ty)
				C.cairo_show_text(cr, &char(cur.str))
				ty += line_h
			}
		}
		C.cairo_restore(cr)
	}
}

// =====================================================================
// ULTRA-FAST DIRECT NATIVE VECTOR PDF 1.4 WRITER
// ~12x faster than Cairo PDF surface!
// =====================================================================

struct PdfWriter {
mut:
	out     []u8
	offsets []int // 1-based object offsets (offsets[obj_id - 1])
}

fn pdf_writer_make(cap_hint int) PdfWriter {
	mut out := []u8{cap: cap_hint}
	buf_push_str(mut out, '%PDF-1.4\n%\xe2\xe3\xcf\xd3\n')
	return PdfWriter{
		out:     out
		offsets: []int{cap: 64}
	}
}

fn (mut pw PdfWriter) alloc_obj() int {
	pw.offsets << 0
	return pw.offsets.len
}

fn (mut pw PdfWriter) start_obj(id int) {
	pw.offsets[id - 1] = pw.out.len
	buf_push_int(mut pw.out, id)
	buf_push_str(mut pw.out, ' 0 obj\n')
}

fn (mut pw PdfWriter) end_obj() {
	buf_push_str(mut pw.out, '\nendobj\n')
}

fn (mut pw PdfWriter) finish(catalog_id int) []u8 {
	xref_off := pw.out.len
	n_objs := pw.offsets.len + 1
	buf_push_str(mut pw.out, 'xref\n0 ')
	buf_push_int(mut pw.out, n_objs)
	buf_push_str(mut pw.out, '\n0000000000 65535 f \n')
	for off in pw.offsets {
		// 10-digit zero-padded offset
		mut tmp := [10]u8{}
		mut v := off
		for k := 9; k >= 0; k-- {
			tmp[k] = u8(`0` + (v % 10))
			v /= 10
		}
		unsafe { pw.out.push_many(&tmp[0], 10) }
		buf_push_str(mut pw.out, ' 00000 n \n')
	}
	buf_push_str(mut pw.out, 'trailer\n<< /Size ')
	buf_push_int(mut pw.out, n_objs)
	buf_push_str(mut pw.out, ' /Root ')
	buf_push_int(mut pw.out, catalog_id)
	buf_push_str(mut pw.out, ' 0 R >>\nstartxref\n')
	buf_push_int(mut pw.out, xref_off)
	buf_push_str(mut pw.out, '\n%%EOF\n')
	return pw.out
}

@[inline]
fn pdf_push_rgb_fill(mut s []u8, c ColorRGBA) {
	buf_push_f64_3(mut s, f64(c.r) / 255.0)
	s << ` `
	buf_push_f64_3(mut s, f64(c.g) / 255.0)
	s << ` `
	buf_push_f64_3(mut s, f64(c.b) / 255.0)
	buf_push_str(mut s, ' rg\n')
}

@[inline]
fn pdf_push_rgb_stroke(mut s []u8, c ColorRGBA) {
	buf_push_f64_3(mut s, f64(c.r) / 255.0)
	s << ` `
	buf_push_f64_3(mut s, f64(c.g) / 255.0)
	s << ` `
	buf_push_f64_3(mut s, f64(c.b) / 255.0)
	buf_push_str(mut s, ' RG\n')
}

@[direct_array_access]
fn pdf_push_text_str(mut s []u8, txt string) {
	s << `(`
	for i := 0; i < txt.len; i++ {
		c := txt[i]
		if c == `(` || c == `)` || c == `\\` {
			s << `\\`
			s << c
		} else if c >= 32 && c < 127 {
			s << c
		} else if c >= 128 {
			// Pass through latin-1 / replace non-ascii safely
			s << `?`
		}
	}
	s << `)`
}

struct PdfImgObj {
	name   string
	obj_id int
}

@[direct_array_access]
fn export_pdf(doc &Document, out_path string, dark_override bool, light_override bool) bool {
	if doc.pages.len == 0 {
		return false
	}

	paper_col, rule_col, margin_col, is_dark := resolve_paper_colors(doc.style, dark_override,
		light_override)

	mut pw := pdf_writer_make(doc.pages.len * 16384 + 4096)
	catalog_id := pw.alloc_obj()
	pages_id := pw.alloc_obj()

	// Standard Type1 fonts (F1=Helvetica, F2=Helvetica-Bold, F3=Helvetica-Oblique, F4=Helvetica-BoldOblique)
	f1_id := pw.alloc_obj()
	pw.start_obj(f1_id)
	buf_push_str(mut pw.out, '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>')
	pw.end_obj()

	f2_id := pw.alloc_obj()
	pw.start_obj(f2_id)
	buf_push_str(mut pw.out, '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold /Encoding /WinAnsiEncoding >>')
	pw.end_obj()

	f3_id := pw.alloc_obj()
	pw.start_obj(f3_id)
	buf_push_str(mut pw.out, '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Oblique /Encoding /WinAnsiEncoding >>')
	pw.end_obj()

	f4_id := pw.alloc_obj()
	pw.start_obj(f4_id)
	buf_push_str(mut pw.out, '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-BoldOblique /Encoding /WinAnsiEncoding >>')
	pw.end_obj()

	// Collect all distinct alpha levels used by translucent strokes/shapes (for /ExtGState)
	mut gs_objs := map[u8]int{}
	gs_opaque_id := pw.alloc_obj()
	pw.start_obj(gs_opaque_id)
	buf_push_str(mut pw.out, '<< /Type /ExtGState /CA 1.0 /ca 1.0 >>')
	pw.end_obj()
	gs_objs[255] = gs_opaque_id

	// Embed any referenced PNG images as FlateDecode RGB XObjects (once per unique image)
	mut img_objs := map[string]PdfImgObj{}
	for name, png_bytes in doc.images {
		if png_bytes.len == 0 {
			continue
		}
		mut rctx := PngReadCtx{
			data: png_bytes.data
			len:  png_bytes.len
			off:  0
		}
		img_surf := C.cairo_image_surface_create_from_png_stream(png_read_cb, &rctx)
		if img_surf == unsafe { nil } {
			continue
		}
		if C.cairo_surface_status(img_surf) != cairo_status_success {
			C.cairo_surface_destroy(img_surf)
			continue
		}
		iw := C.cairo_image_surface_get_width(img_surf)
		ih := C.cairo_image_surface_get_height(img_surf)
		stride := C.cairo_image_surface_get_stride(img_surf)
		src_ptr := C.cairo_image_surface_get_data(img_surf)
		if iw > 0 && ih > 0 && src_ptr != unsafe { nil } {
			mut rgb := []u8{len: iw * ih * 3}
			unsafe {
				mut di := 0
				for y := 0; y < ih; y++ {
					row := src_ptr + y * stride
					for x := 0; x < iw; x++ {
						so := x * 4
						rgb[di] = row[so + 2]
						rgb[di + 1] = row[so + 1]
						rgb[di + 2] = row[so]
						di += 3
					}
				}
			}
			comp, cok := zlib_deflate(rgb, 15, z_best_speed)
			if cok {
				obj_id := pw.alloc_obj()
				xname := 'Im${img_objs.len + 1}'
				pw.start_obj(obj_id)
				buf_push_str(mut pw.out, '<< /Type /XObject /Subtype /Image /Width ')
				buf_push_int(mut pw.out, iw)
				buf_push_str(mut pw.out, ' /Height ')
				buf_push_int(mut pw.out, ih)
				buf_push_str(mut pw.out, ' /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /FlateDecode /Length ')
				buf_push_int(mut pw.out, comp.len)
				buf_push_str(mut pw.out, ' >>\nstream\n')
				unsafe { pw.out.push_many(comp.data, comp.len) }
				buf_push_str(mut pw.out, '\nendstream')
				pw.end_obj()
				img_objs[name] = PdfImgObj{
					name:   xname
					obj_id: obj_id
				}
			}
		}
		C.cairo_surface_destroy(img_surf)
	}

	mut page_ids := []int{cap: doc.pages.len}
	for i in 0 .. doc.pages.len {
		pg := &doc.pages[i]
		w_u, h_u := page_size_u(doc, i)
		pw_pt := w_u * pt_per_u
		ph_pt := h_u * pt_per_u

		mut est := 2048
		for sk in pg.strokes {
			est += sk.points.len * 16 + 48
		}
		mut s := []u8{cap: est}

		// 1. Paper background
		pdf_push_rgb_fill(mut s, paper_col)
		buf_push_str(mut s, '0 0 ')
		buf_push_f64_2(mut s, pw_pt)
		s << ` `
		buf_push_f64_2(mut s, ph_pt)
		buf_push_str(mut s, ' re f\n')

		// 2. Ruling / Grid / Dots / Margin
		geo := compute_ruling(doc.style, w_u, h_u)
		if geo.h_lines.len > 0 || geo.v_lines.len > 0 {
			pdf_push_rgb_stroke(mut s, rule_col)
			buf_push_str(mut s, '0.50 w 0 J\n')
			for y in geo.h_lines {
				yp := ph_pt - y * pt_per_u
				buf_push_str(mut s, '0 ')
				buf_push_f64_2(mut s, yp)
				buf_push_str(mut s, ' m ')
				buf_push_f64_2(mut s, pw_pt)
				s << ` `
				buf_push_f64_2(mut s, yp)
				buf_push_str(mut s, ' l\n')
			}
			for x in geo.v_lines {
				xp := x * pt_per_u
				buf_push_f64_2(mut s, xp)
				buf_push_str(mut s, ' 0 m ')
				buf_push_f64_2(mut s, xp)
				s << ` `
				buf_push_f64_2(mut s, ph_pt)
				buf_push_str(mut s, ' l\n')
			}
			buf_push_str(mut s, 'S\n')
		}
		if geo.dot_rows.len > 0 && geo.dot_cols.len > 0 {
			pdf_push_rgb_stroke(mut s, rule_col)
			buf_push_str(mut s, '1.20 w 1 J\n')
			for y in geo.dot_rows {
				yp := ph_pt - y * pt_per_u
				for x in geo.dot_cols {
					xp := x * pt_per_u
					buf_push_f64_2(mut s, xp)
					s << ` `
					buf_push_f64_2(mut s, yp)
					buf_push_str(mut s, ' m ')
					buf_push_f64_2(mut s, xp + 0.01)
					s << ` `
					buf_push_f64_2(mut s, yp)
					buf_push_str(mut s, ' l\n')
				}
			}
			buf_push_str(mut s, 'S\n')
		}
		if geo.has_margin {
			pdf_push_rgb_stroke(mut s, margin_col)
			buf_push_str(mut s, '0.63 w 0 J\n')
			mx := geo.margin_x * pt_per_u
			buf_push_f64_2(mut s, mx)
			buf_push_str(mut s, ' 0 m ')
			buf_push_f64_2(mut s, mx)
			s << ` `
			buf_push_f64_2(mut s, ph_pt)
			buf_push_str(mut s, ' l S\n')
		}

		// 3. Embedded Images
		for im in pg.images {
			io := img_objs[im.name] or { continue }
			dx := f64(im.x) * pt_per_u
			dw := f64(im.w) * pt_per_u
			dh := f64(im.h) * pt_per_u
			dy := ph_pt - (f64(im.y) * pt_per_u + dh)
			if dw > 0 && dh > 0 {
				buf_push_str(mut s, 'q ')
				buf_push_f64_2(mut s, dw)
				buf_push_str(mut s, ' 0 0 ')
				buf_push_f64_2(mut s, dh)
				s << ` `
				buf_push_f64_2(mut s, dx)
				s << ` `
				buf_push_f64_2(mut s, dy)
				buf_push_str(mut s, ' cm /')
				buf_push_str(mut s, io.name)
				buf_push_str(mut s, ' Do Q\n')
			}
		}

		// 4. Strokes (batched by color + width + alpha!)
		buf_push_str(mut s, '1 J 1 j\n')
		mut batch_open := false
		mut cur_col := ColorRGBA{}
		mut cur_lw := f64(-1.0)
		mut cur_alpha := u8(255)
		mut cur_pts := 0

		for sk in pg.strokes {
			npts := sk.points.len
			if npts == 0 {
				continue
			}
			col := adapt_ink_color(sk.color, is_dark, light_override)
			raw_lw := f64(sk.width) * pt_per_u
			lw := if raw_lw > 0.4 { raw_lw } else { 0.4 }
			is_opaque := col.a == 255
			can_batch := batch_open && is_opaque && col.r == cur_col.r && col.g == cur_col.g
				&& col.b == cur_col.b && col.a == cur_col.a && math.abs(lw - cur_lw) < 1e-3
				&& cur_pts < 4096

			if !can_batch {
				if batch_open {
					buf_push_str(mut s, 'S\n')
					batch_open = false
					cur_pts = 0
				}
				if col.a != cur_alpha {
					if col.a !in gs_objs {
						gid := pw.alloc_obj()
						pw.start_obj(gid)
						mut a_buf := []u8{cap: 16}
						buf_push_f64_3(mut a_buf, f64(col.a) / 255.0)
						astr := a_buf.bytestr()
						buf_push_str(mut pw.out, '<< /Type /ExtGState /CA ${astr} /ca ${astr} >>')
						pw.end_obj()
						gs_objs[col.a] = gid
					}
					buf_push_str(mut s, '/GS')
					buf_push_int(mut s, int(col.a))
					buf_push_str(mut s, ' gs\n')
					cur_alpha = col.a
				}
				pdf_push_rgb_stroke(mut s, col)
				buf_push_f64_2(mut s, lw)
				buf_push_str(mut s, ' w\n')
				cur_col = col
				cur_lw = lw
			}

			p0 := sk.points[0]
			buf_push_f64_2(mut s, f64(p0.x) * pt_per_u)
			s << ` `
			buf_push_f64_2(mut s, ph_pt - f64(p0.y) * pt_per_u)
			buf_push_str(mut s, ' m\n')
			if npts == 1 {
				buf_push_f64_2(mut s, f64(p0.x) * pt_per_u + 0.01)
				s << ` `
				buf_push_f64_2(mut s, ph_pt - f64(p0.y) * pt_per_u)
				buf_push_str(mut s, ' l\n')
			} else {
				for k := 1; k < npts; k++ {
					pt := sk.points[k]
					buf_push_f64_2(mut s, f64(pt.x) * pt_per_u)
					s << ` `
					buf_push_f64_2(mut s, ph_pt - f64(pt.y) * pt_per_u)
					buf_push_str(mut s, ' l\n')
				}
			}

			if is_opaque {
				batch_open = true
				cur_pts += npts
			} else {
				buf_push_str(mut s, 'S\n')
				batch_open = false
				cur_pts = 0
			}
		}
		if batch_open {
			buf_push_str(mut s, 'S\n')
		}
		if cur_alpha != 255 {
			buf_push_str(mut s, '/GS255 gs\n')
			cur_alpha = 255
		}

		// 5. Shapes
		for sh in pg.shapes {
			col := adapt_ink_color(sh.color, is_dark, light_override)
			raw_lw := f64(sh.width) * pt_per_u
			lw := if raw_lw > 0.5 { raw_lw } else { 0.5 }
			pdf_push_rgb_stroke(mut s, col)
			buf_push_f64_2(mut s, lw)
			buf_push_str(mut s, ' w\n')

			match sh.kind {
				.line {
					buf_push_f64_2(mut s, f64(sh.p0.x) * pt_per_u)
					s << ` `
					buf_push_f64_2(mut s, ph_pt - f64(sh.p0.y) * pt_per_u)
					buf_push_str(mut s, ' m ')
					buf_push_f64_2(mut s, f64(sh.p1.x) * pt_per_u)
					s << ` `
					buf_push_f64_2(mut s, ph_pt - f64(sh.p1.y) * pt_per_u)
					buf_push_str(mut s, ' l S\n')
				}
				.arrow {
					x0 := f64(sh.p0.x) * pt_per_u
					y0 := ph_pt - f64(sh.p0.y) * pt_per_u
					x1 := f64(sh.p1.x) * pt_per_u
					y1 := ph_pt - f64(sh.p1.y) * pt_per_u
					buf_push_f64_2(mut s, x0)
					s << ` `
					buf_push_f64_2(mut s, y0)
					buf_push_str(mut s, ' m ')
					buf_push_f64_2(mut s, x1)
					s << ` `
					buf_push_f64_2(mut s, y1)
					buf_push_str(mut s, ' l S\n')
					ang := math.atan2(y1 - y0, x1 - x0)
					h1 := 6.0 * pt_per_u
					h2 := lw * 4.5
					head := if h1 > h2 { h1 } else { h2 }
					spread := 0.45
					buf_push_f64_2(mut s, x1 - head * math.cos(ang - spread))
					s << ` `
					buf_push_f64_2(mut s, y1 - head * math.sin(ang - spread))
					buf_push_str(mut s, ' m ')
					buf_push_f64_2(mut s, x1)
					s << ` `
					buf_push_f64_2(mut s, y1)
					buf_push_str(mut s, ' l ')
					buf_push_f64_2(mut s, x1 - head * math.cos(ang + spread))
					s << ` `
					buf_push_f64_2(mut s, y1 - head * math.sin(ang + spread))
					buf_push_str(mut s, ' l S\n')
				}
				.ellipse {
					rx := f64(sh.w) * 0.5 * pt_per_u
					ry := f64(sh.h) * 0.5 * pt_per_u
					if rx > 0.1 && ry > 0.1 {
						cx := (f64(sh.x) + f64(sh.w) * 0.5) * pt_per_u
						cy := ph_pt - (f64(sh.y) + f64(sh.h) * 0.5) * pt_per_u
						k_bez := 0.5522847498
						kx := rx * k_bez
						ky := ry * k_bez
						buf_push_str(mut s, 'q ')
						if sh.rotation != 0.0 && sh.rotation != 360.0 {
							rad := -f64(sh.rotation) * math.pi / 180.0
							cr := math.cos(rad)
							sr := math.sin(rad)
							buf_push_f64_4(mut s, cr)
							s << ` `
							buf_push_f64_4(mut s, sr)
							s << ` `
							buf_push_f64_4(mut s, -sr)
							s << ` `
							buf_push_f64_4(mut s, cr)
							s << ` `
							buf_push_f64_2(mut s, cx)
							s << ` `
							buf_push_f64_2(mut s, cy)
							buf_push_str(mut s, ' cm\n')
						} else {
							buf_push_str(mut s, '1 0 0 1 ')
							buf_push_f64_2(mut s, cx)
							s << ` `
							buf_push_f64_2(mut s, cy)
							buf_push_str(mut s, ' cm\n')
						}
						// 4-segment cubic Bezier ellipse centered at (0,0)
						buf_push_f64_2(mut s, rx)
						buf_push_str(mut s, ' 0 m ')
						buf_push_f64_2(mut s, rx)
						s << ` `
						buf_push_f64_2(mut s, ky)
						s << ` `
						buf_push_f64_2(mut s, kx)
						s << ` `
						buf_push_f64_2(mut s, ry)
						buf_push_str(mut s, ' 0 ')
						buf_push_f64_2(mut s, ry)
						buf_push_str(mut s, ' c ')
						buf_push_f64_2(mut s, -kx)
						s << ` `
						buf_push_f64_2(mut s, ry)
						s << ` `
						buf_push_f64_2(mut s, -rx)
						s << ` `
						buf_push_f64_2(mut s, ky)
						s << ` `
						buf_push_f64_2(mut s, -rx)
						buf_push_str(mut s, ' 0 c ')
						buf_push_f64_2(mut s, -rx)
						s << ` `
						buf_push_f64_2(mut s, -ky)
						s << ` `
						buf_push_f64_2(mut s, -kx)
						s << ` `
						buf_push_f64_2(mut s, -ry)
						buf_push_str(mut s, ' 0 ')
						buf_push_f64_2(mut s, -ry)
						buf_push_str(mut s, ' c ')
						buf_push_f64_2(mut s, kx)
						s << ` `
						buf_push_f64_2(mut s, -ry)
						s << ` `
						buf_push_f64_2(mut s, rx)
						s << ` `
						buf_push_f64_2(mut s, -ky)
						s << ` `
						buf_push_f64_2(mut s, rx)
						buf_push_str(mut s, ' 0 c S Q\n')
					}
				}
				.rectangle {
					rx := f64(sh.x) * pt_per_u
					rw := f64(sh.w) * pt_per_u
					rh := f64(sh.h) * pt_per_u
					ry := ph_pt - (f64(sh.y) * pt_per_u + rh)
					buf_push_f64_2(mut s, rx)
					s << ` `
					buf_push_f64_2(mut s, ry)
					s << ` `
					buf_push_f64_2(mut s, rw)
					s << ` `
					buf_push_f64_2(mut s, rh)
					buf_push_str(mut s, ' re S\n')
				}
			}
		}

		// 6. Text boxes
		for tb in pg.texts {
			if tb.text.len == 0 {
				continue
			}
			col := adapt_ink_color(tb.color, is_dark, light_override)
			pdf_push_rgb_fill(mut s, col)
			fsz := f64(if tb.font_size > 1.0 { tb.font_size } else { f32(14.0) })
			fname := if tb.font_weight >= 600 && tb.italic {
				'/F4'
			} else if tb.font_weight >= 600 {
				'/F2'
			} else if tb.italic {
				'/F3'
			} else {
				'/F1'
			}
			tx := f64(tb.x) * pt_per_u
			mut ty := ph_pt - (f64(tb.y) * pt_per_u + fsz)
			line_h := fsz * 1.32

			buf_push_str(mut s, 'BT ')
			buf_push_str(mut s, fname)
			s << ` `
			buf_push_f64_2(mut s, fsz)
			buf_push_str(mut s, ' Tf\n')
			for line in tb.text.split_into_lines() {
				if line.trim_space().len > 0 {
					buf_push_str(mut s, '1 0 0 1 ')
					buf_push_f64_2(mut s, tx)
					s << ` `
					buf_push_f64_2(mut s, ty)
					buf_push_str(mut s, ' Tm ')
					pdf_push_text_str(mut s, line)
					buf_push_str(mut s, ' Tj\n')
				}
				ty -= line_h
			}
			buf_push_str(mut s, 'ET\n')
		}

		// Compress page content stream with fast FlateDecode (level 1)
		comp_s, cok := zlib_deflate(s, 15, z_best_speed)
		if !cok {
			return false
		}
		content_id := pw.alloc_obj()
		pw.start_obj(content_id)
		buf_push_str(mut pw.out, '<< /Filter /FlateDecode /Length ')
		buf_push_int(mut pw.out, comp_s.len)
		buf_push_str(mut pw.out, ' >>\nstream\n')
		unsafe { pw.out.push_many(comp_s.data, comp_s.len) }
		buf_push_str(mut pw.out, '\nendstream')
		pw.end_obj()

		// Emit page object
		pg_id := pw.alloc_obj()
		page_ids << pg_id
		pw.start_obj(pg_id)
		buf_push_str(mut pw.out, '<< /Type /Page /Parent ')
		buf_push_int(mut pw.out, pages_id)
		buf_push_str(mut pw.out, ' 0 R /MediaBox [0 0 ')
		buf_push_f64_2(mut pw.out, pw_pt)
		s_space := ' '
		buf_push_str(mut pw.out, s_space)
		buf_push_f64_2(mut pw.out, ph_pt)
		buf_push_str(mut pw.out, '] /Contents ')
		buf_push_int(mut pw.out, content_id)
		buf_push_str(mut pw.out, ' 0 R /Resources << /Font << /F1 ')
		buf_push_int(mut pw.out, f1_id)
		buf_push_str(mut pw.out, ' 0 R /F2 ')
		buf_push_int(mut pw.out, f2_id)
		buf_push_str(mut pw.out, ' 0 R /F3 ')
		buf_push_int(mut pw.out, f3_id)
		buf_push_str(mut pw.out, ' 0 R /F4 ')
		buf_push_int(mut pw.out, f4_id)
		buf_push_str(mut pw.out, ' 0 R >>')
		if gs_objs.len > 0 {
			buf_push_str(mut pw.out, ' /ExtGState <<')
			for a_key, gid in gs_objs {
				buf_push_str(mut pw.out, ' /GS')
				buf_push_int(mut pw.out, int(a_key))
				buf_push_str(mut pw.out, ' ')
				buf_push_int(mut pw.out, gid)
				buf_push_str(mut pw.out, ' 0 R')
			}
			buf_push_str(mut pw.out, ' >>')
		}
		if img_objs.len > 0 {
			buf_push_str(mut pw.out, ' /XObject <<')
			for _, io in img_objs {
				buf_push_str(mut pw.out, ' /')
				buf_push_str(mut pw.out, io.name)
				buf_push_str(mut pw.out, ' ')
				buf_push_int(mut pw.out, io.obj_id)
				buf_push_str(mut pw.out, ' 0 R')
			}
			buf_push_str(mut pw.out, ' >>')
		}
		buf_push_str(mut pw.out, ' >> >>')
		pw.end_obj()
	}

	// Pages tree
	pw.start_obj(pages_id)
	buf_push_str(mut pw.out, '<< /Type /Pages /Kids [')
	for pid in page_ids {
		buf_push_int(mut pw.out, pid)
		buf_push_str(mut pw.out, ' 0 R ')
	}
	buf_push_str(mut pw.out, '] /Count ')
	buf_push_int(mut pw.out, page_ids.len)
	buf_push_str(mut pw.out, ' >>')
	pw.end_obj()

	// Catalog
	pw.start_obj(catalog_id)
	buf_push_str(mut pw.out, '<< /Type /Catalog /Pages ')
	buf_push_int(mut pw.out, pages_id)
	buf_push_str(mut pw.out, ' 0 R >>')
	pw.end_obj()

	final_bytes := pw.finish(catalog_id)
	os.write_file_array(out_path, final_bytes) or { return false }
	return true
}

fn render_page_png_bytes(doc &Document, page_idx int, scale_to int, dark_override bool, light_override bool, ocr_mode bool) ([]u8, bool) {
	if page_idx < 0 || page_idx >= doc.pages.len {
		return []u8{}, false
	}
	w_u, h_u := page_size_u(doc, page_idx)
	target := f64(if scale_to > 64 { scale_to } else { 64 })
	max_dim := if w_u > h_u { w_u } else { h_u }
	scale := target / max_dim
	px_w := int(math.round(w_u * scale))
	px_h := int(math.round(h_u * scale))
	w := if px_w > 1 { px_w } else { 1 }
	h := if px_h > 1 { px_h } else { 1 }

	surf := C.cairo_image_surface_create(cairo_format_rgb24, w, h)
	if surf == unsafe { nil } {
		return []u8{}, false
	}
	defer {
		C.cairo_surface_destroy(surf)
	}
	if C.cairo_surface_status(surf) != cairo_status_success {
		return []u8{}, false
	}

	cr := C.cairo_create(surf)
	if cr == unsafe { nil } {
		return []u8{}, false
	}
	defer {
		C.cairo_destroy(cr)
	}

	render_page_to_cairo(cr, doc, page_idx, scale, dark_override, light_override, ocr_mode)
	C.cairo_surface_flush(surf)
	return fast_encode_png_from_cairo_rgb24(surf)
}

fn render_page_png_file(doc &Document, page_idx int, out_path string, scale_to int, dark_override bool, light_override bool, ocr_mode bool) bool {
	png_bytes, ok := render_page_png_bytes(doc, page_idx, scale_to, dark_override, light_override,
		ocr_mode)
	if !ok {
		return false
	}
	os.write_file_array(out_path, png_bytes) or { return false }
	return true
}
