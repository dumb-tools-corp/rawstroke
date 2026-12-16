module main

import math
import os

// =====================================================================
// EXCALIDRAW (.excalidraw) ZERO-COPY READER & FAST WRITER
// Coordinate system: 96 px/in (CSS pixels) => Scrivano->Excalidraw = 96/160 = 0.6
// Multi-page documents are laid out vertically at page_h_ex intervals.
// =====================================================================

const excalidraw_dpi = 96.0
const ex_per_u = excalidraw_dpi / u_per_inch // 0.6
const u_per_ex = u_per_inch / excalidraw_dpi // 1.6666667

struct ExcalidrawElem {
mut:
	elem_type    string
	x            f64
	y            f64
	w            f64
	h            f64
	angle        f64 // radians
	stroke_color string = '#000000'
	stroke_width f64    = 2.0
	opacity      f64    = 100.0
	points       []Point
	text         string
	font_size    f64 = 16.0
	font_family  int = 2
	file_id      string
	is_deleted   bool
}

fn ensure_excalidraw_page(mut doc Document, y_ex f64, page_w_ex f64, page_h_ex f64) (int, f64) {
	rel_y := if y_ex > 0.0 { y_ex } else { 0.0 }
	mut idx := int(math.floor(rel_y / page_h_ex))
	if idx < 0 {
		idx = 0
	}
	if idx > 200 {
		idx = 200
	}
	for doc.pages.len <= idx {
		doc.pages << Page{
			uuid:     gen_braced_uuid()
			width_u:  f32(page_w_ex * u_per_ex)
			height_u: f32(page_h_ex * u_per_ex)
		}
	}
	return idx, rel_y - f64(idx) * page_h_ex
}

@[direct_array_access]
fn (mut js JsonScanner) read_excalidraw_points() []Point {
	mut pts := []Point{cap: 32}
	if !js.consume(`[`) {
		js.skip_value()
		return pts
	}
	for js.peek() != `]` && js.pos < js.len {
		if js.consume(`[`) {
			px := js.read_f64(0.0)
			js.consume(`,`)
			py := js.read_f64(0.0)
			for js.peek() != `]` && js.pos < js.len {
				js.consume(`,`)
				if js.peek() == `]` {
					break
				}
				js.skip_value()
			}
			js.consume(`]`)
			pts << Point{f32(px), f32(py)}
		} else {
			js.skip_value()
		}
		js.consume(`,`)
	}
	js.consume(`]`)
	return pts
}

fn (mut js JsonScanner) parse_excalidraw_element() (ExcalidrawElem, bool) {
	mut el := ExcalidrawElem{}
	if !js.consume(`{`) {
		js.skip_value()
		return el, false
	}
	for js.peek() != `}` && js.pos < js.len {
		k, ok := js.read_string()
		if !ok || !js.consume(`:`) {
			break
		}
		match k {
			'type' {
				s, _ := js.read_string()
				el.elem_type = s.clone()
			}
			'x' {
				el.x = js.read_f64(0.0)
			}
			'y' {
				el.y = js.read_f64(0.0)
			}
			'width' {
				el.w = js.read_f64(0.0)
			}
			'height' {
				el.h = js.read_f64(0.0)
			}
			'angle' {
				el.angle = js.read_f64(0.0)
			}
			'strokeColor' {
				s, _ := js.read_string()
				el.stroke_color = s.clone()
			}
			'strokeWidth' {
				el.stroke_width = js.read_f64(2.0)
			}
			'opacity' {
				el.opacity = js.read_f64(100.0)
			}
			'points' {
				el.points = js.read_excalidraw_points()
			}
			'text' {
				s, _ := js.read_string()
				el.text = s.clone()
			}
			'fontSize' {
				el.font_size = js.read_f64(16.0)
			}
			'fontFamily' {
				el.font_family = int(js.read_f64(2.0))
			}
			'fileId' {
				if js.peek() == `"` {
					s, _ := js.read_string()
					el.file_id = s.clone()
				} else {
					js.skip_value()
				}
			}
			'isDeleted' {
				el.is_deleted = js.read_bool(false)
			}
			else {
				js.skip_value()
			}
		}
		js.consume(`,`)
	}
	js.consume(`}`)
	return el, !el.is_deleted && el.elem_type.len > 0
}

fn read_excalidraw(path string) (Document, bool) {
	mut doc := Document{
		title: file_stem(path)
		style: default_paper_style()
	}
	doc.style.paper_type = .blank
	doc.style.show_margin = false

	raw := os.read_bytes(path) or { return doc, false }
	if raw.len == 0 {
		return doc, false
	}

	// Support both plain JSON and gzipped .excalidraw transparently
	json_bytes, dec_ok := gzip_decompress(raw)
	if !dec_ok || json_bytes.len == 0 {
		return doc, false
	}

	mut js := JsonScanner{
		data: json_bytes.data
		len:  json_bytes.len
		pos:  0
	}
	if !js.consume(`{`) {
		return doc, false
	}

	mut elems := []ExcalidrawElem{cap: 128}
	mut file_map := map[string][]u8{}
	mut page_w_ex := 210.0 / mm_per_inch * excalidraw_dpi
	mut page_h_ex := 297.0 / mm_per_inch * excalidraw_dpi
	mut has_frame := false

	for js.peek() != `}` && js.pos < js.len {
		k, ok := js.read_string()
		if !ok || !js.consume(`:`) {
			break
		}
		if k == 'elements' && js.consume(`[`) {
			for js.peek() != `]` && js.pos < js.len {
				el, eok := js.parse_excalidraw_element()
				if eok {
					if el.elem_type == 'frame' && !has_frame && el.w > 50.0 && el.h > 50.0 {
						page_w_ex = el.w
						page_h_ex = el.h
						has_frame = true
					}
					elems << el
				}
				js.consume(`,`)
			}
			js.consume(`]`)
		} else if k == 'appState' && js.consume(`{`) {
			for js.peek() != `}` && js.pos < js.len {
				ak, aok := js.read_string()
				if !aok || !js.consume(`:`) {
					break
				}
				if ak == 'viewBackgroundColor' && js.peek() == `"` {
					bg, _ := js.read_string()
					c := parse_color_argb(bg, color_white)
					doc.style.paper_color = fmt_color_rgb(c)
				} else if ak == 'gridSize' {
					if js.peek() != `n` {
						gs := js.read_f64(0.0)
						if gs > 2.0 {
							doc.style.paper_type = .grid
							sp_mm := f32(gs / excalidraw_dpi * mm_per_inch)
							doc.style.x_spacing_mm = sp_mm
							doc.style.y_spacing_mm = sp_mm
						}
					} else {
						js.skip_value()
					}
				} else {
					js.skip_value()
				}
				js.consume(`,`)
			}
			js.consume(`}`)
		} else if k == 'files' && js.consume(`{`) {
			for js.peek() != `}` && js.pos < js.len {
				fid, fok := js.read_string()
				if !fok || !js.consume(`:`) {
					break
				}
				fid_owned := fid.clone()
				if js.consume(`{`) {
					for js.peek() != `}` && js.pos < js.len {
						fk, fkok := js.read_string()
						if !fkok || !js.consume(`:`) {
							break
						}
						if fk == 'dataURL' {
							s, e, sok := js.read_string_bounds()
							if sok && e > s {
								// Find "base64," inside [s..e)
								mut b64_start := s
								for p := s; p + 7 <= e; p++ {
									if unsafe {
										js.data[p] == `b` && js.data[p + 1] == `a`
											&& js.data[p + 2] == `s` && js.data[p + 3] == `e`
											&& js.data[p + 4] == `6` && js.data[p + 5] == `4`
											&& js.data[p + 6] == `,`
									} {
										b64_start = p + 7
										break
									}
								}
								decoded := fast_base64_decode(unsafe { js.data + b64_start },
									e - b64_start)
								if decoded.len > 0 {
									file_map[fid_owned] = decoded
								}
							}
						} else {
							js.skip_value()
						}
						js.consume(`,`)
					}
					js.consume(`}`)
				} else {
					js.skip_value()
				}
				js.consume(`,`)
			}
			js.consume(`}`)
		} else {
			js.skip_value()
		}
		js.consume(`,`)
	}
	js.consume(`}`)

	w_mm := f32(page_w_ex / excalidraw_dpi * mm_per_inch)
	h_mm := f32(page_h_ex / excalidraw_dpi * mm_per_inch)
	doc.style.size_name, doc.style.width_mm, doc.style.height_mm = match_page_size(w_mm, h_mm)

	// Always ensure at least 1 page
	doc.pages << Page{
		uuid:     gen_braced_uuid()
		width_u:  f32(page_w_ex * u_per_ex)
		height_u: f32(page_h_ex * u_per_ex)
	}

	mut sid := i64(128)
	for el in elems {
		mut col := parse_color_argb(el.stroke_color, color_black)
		if el.opacity < 100.0 {
			a_val := int(math.round(clamp_f64(el.opacity, 0.0, 100.0) * 2.55))
			col.a = u8(clamp_int(a_val, 0, 255))
		}
		w_u_raw := el.stroke_width * u_per_ex
		w_u := f32(if w_u_raw > 0.4 { w_u_raw } else { 0.4 })

		match el.elem_type {
			'freedraw' {
				if el.points.len == 0 {
					continue
				}
				pidx, _ := ensure_excalidraw_page(mut doc, el.y + f64(el.points[0].y),
					page_w_ex, page_h_ex)
				page_top := f64(pidx) * page_h_ex
				mut pts := []Point{cap: el.points.len}
				for pt in el.points {
					pts << Point{
						x: f32((el.x + f64(pt.x)) * u_per_ex)
						y: f32((el.y + f64(pt.y) - page_top) * u_per_ex)
					}
				}
				sid++
				doc.pages[pidx].strokes << Stroke{
					color:          col
					width:          w_u
					points:         pts
					stroke_id:      sid
					is_highlighter: col.a < 255
				}
			}
			'line' {
				if el.points.len == 2 {
					pidx, _ := ensure_excalidraw_page(mut doc, el.y + f64(el.points[0].y),
						page_w_ex, page_h_ex)
					page_top := f64(pidx) * page_h_ex
					doc.pages[pidx].shapes << Shape{
						kind:  .line
						color: col
						width: w_u
						p0:    Point{f32((el.x + f64(el.points[0].x)) * u_per_ex), f32((el.y + f64(el.points[0].y) - page_top) * u_per_ex)}
						p1:    Point{f32((el.x + f64(el.points[1].x)) * u_per_ex), f32((el.y + f64(el.points[1].y) - page_top) * u_per_ex)}
					}
				} else if el.points.len > 2 {
					pidx, _ := ensure_excalidraw_page(mut doc, el.y + f64(el.points[0].y),
						page_w_ex, page_h_ex)
					page_top := f64(pidx) * page_h_ex
					mut pts := []Point{cap: el.points.len}
					for pt in el.points {
						pts << Point{
							x: f32((el.x + f64(pt.x)) * u_per_ex)
							y: f32((el.y + f64(pt.y) - page_top) * u_per_ex)
						}
					}
					sid++
					doc.pages[pidx].strokes << Stroke{
						color:          col
						width:          w_u
						points:         pts
						stroke_id:      sid
						is_highlighter: col.a < 255
					}
				}
			}
			'arrow' {
				if el.points.len >= 2 {
					pidx, _ := ensure_excalidraw_page(mut doc, el.y + f64(el.points[0].y),
						page_w_ex, page_h_ex)
					page_top := f64(pidx) * page_h_ex
					last := el.points[el.points.len - 1]
					doc.pages[pidx].shapes << Shape{
						kind:  .arrow
						color: col
						width: w_u
						p0:    Point{f32((el.x + f64(el.points[0].x)) * u_per_ex), f32((el.y + f64(el.points[0].y) - page_top) * u_per_ex)}
						p1:    Point{f32((el.x + f64(last.x)) * u_per_ex), f32((el.y + f64(last.y) - page_top) * u_per_ex)}
					}
				}
			}
			'ellipse' {
				pidx, local_y := ensure_excalidraw_page(mut doc, el.y, page_w_ex, page_h_ex)
				doc.pages[pidx].shapes << Shape{
					kind:     .ellipse
					color:    col
					width:    w_u
					x:        f32(el.x * u_per_ex)
					y:        f32(local_y * u_per_ex)
					w:        f32(math.abs(el.w) * u_per_ex)
					h:        f32(math.abs(el.h) * u_per_ex)
					rotation: f32(el.angle * 180.0 / math.pi)
				}
			}
			'rectangle', 'diamond' {
				pidx, local_y := ensure_excalidraw_page(mut doc, el.y, page_w_ex, page_h_ex)
				doc.pages[pidx].shapes << Shape{
					kind:     .rectangle
					color:    col
					width:    w_u
					x:        f32(el.x * u_per_ex)
					y:        f32(local_y * u_per_ex)
					w:        f32(math.abs(el.w) * u_per_ex)
					h:        f32(math.abs(el.h) * u_per_ex)
					rotation: f32(el.angle * 180.0 / math.pi)
				}
			}
			'text' {
				txt := el.text.trim_space()
				if txt.len > 0 {
					pidx, local_y := ensure_excalidraw_page(mut doc, el.y, page_w_ex, page_h_ex)
					fam := match el.font_family {
						1 { 'Virgil' }
						3 { 'Monospace' }
						else { 'Sans' }
					}
					tw := if el.w > 10.0 { el.w } else { page_w_ex - el.x }
					th := if el.h > 10.0 { el.h } else { el.font_size * 2.0 }
					doc.pages[pidx].texts << TextBox{
						x:           f32(el.x * u_per_ex)
						y:           f32(local_y * u_per_ex)
						w:           f32(tw * u_per_ex)
						h:           f32(th * u_per_ex)
						text:        txt
						font_family: fam
						font_size:   f32(el.font_size * 72.0 / excalidraw_dpi)
						font_weight: 400
						color:       col
					}
				}
			}
			'image' {
				if el.file_id.len > 0 {
					if img_bytes := file_map[el.file_id] {
						pidx, local_y := ensure_excalidraw_page(mut doc, el.y, page_w_ex,
							page_h_ex)
						img_name := '${gen_braced_uuid()}.png'
						doc.images[img_name] = img_bytes
						doc.pages[pidx].images << ImageItem{
							name:     img_name
							x:        f32(el.x * u_per_ex)
							y:        f32(local_y * u_per_ex)
							w:        f32(math.abs(el.w) * u_per_ex)
							h:        f32(math.abs(el.h) * u_per_ex)
							extra_f4: 360.0
						}
					}
				}
			}
			else {}
		}
	}

	return doc, true
}

// =====================================================================
// EXCALIDRAW (.excalidraw) FAST WRITER
// =====================================================================

@[inline]
fn write_ex_common_prefix(mut sb []u8, id_num int, elem_type string, x f64, y f64, w f64, h f64, angle f64, col ColorRGBA, stroke_w f64, ts u64) {
	op := int(math.round(f64(col.a) / 255.0 * 100.0))
	buf_push_str(mut sb, '{"id":"el_')
	buf_push_int(mut sb, id_num)
	buf_push_str(mut sb, '","type":"')
	buf_push_str(mut sb, elem_type)
	buf_push_str(mut sb, '","x":')
	buf_push_f64_2(mut sb, x)
	buf_push_str(mut sb, ',"y":')
	buf_push_f64_2(mut sb, y)
	buf_push_str(mut sb, ',"width":')
	buf_push_f64_2(mut sb, w)
	buf_push_str(mut sb, ',"height":')
	buf_push_f64_2(mut sb, h)
	buf_push_str(mut sb, ',"angle":')
	buf_push_f64_4(mut sb, angle)
	buf_push_str(mut sb, ',"strokeColor":"')
	buf_push_color_rgb(mut sb, col)
	buf_push_str(mut sb, '","backgroundColor":"transparent","fillStyle":"solid","strokeWidth":')
	buf_push_f64_2(mut sb, if stroke_w > 0.5 { stroke_w } else { 0.5 })
	buf_push_str(mut sb, ',"strokeStyle":"solid","roughness":0,"opacity":')
	buf_push_int(mut sb, op)
	buf_push_str(mut sb, ',"groupIds":[],"frameId":null,"roundness":null,"seed":')
	buf_push_int(mut sb, id_num * 7919 + 1)
	buf_push_str(mut sb, ',"version":1,"versionNonce":')
	buf_push_int(mut sb, id_num * 104729 + 3)
	buf_push_str(mut sb, ',"isDeleted":false,"boundElements":null,"updated":')
	buf_push_int(mut sb, i64(ts))
	buf_push_str(mut sb, ',"link":null,"locked":false')
}

@[direct_array_access]
fn export_excalidraw(doc &Document, out_path string, dark_override bool, light_override bool) bool {
	if doc.pages.len == 0 {
		return false
	}

	ts := now_ms()
	w0_u, h0_u := page_size_u(doc, 0)
	page_w_ex := w0_u * ex_per_u
	page_h_ex := h0_u * ex_per_u

	paper_col, _, _, is_dark := resolve_paper_colors(doc.style, dark_override, light_override)

	mut est := 4096
	for pg in doc.pages {
		for sk in pg.strokes {
			est += sk.points.len * 18 + 256
		}
		est += pg.shapes.len * 320 + pg.texts.len * 320
	}
	mut sb := []u8{cap: est}
	buf_push_str(mut sb, '{"type":"excalidraw","version":2,"source":"rawstroke","elements":[')

	mut id_num := 0
	mut used_files := map[string]string{} // doc.images key -> excalidraw fileId

	for i in 0 .. doc.pages.len {
		pg := &doc.pages[i]
		y_off := f64(i) * page_h_ex

		// Emit a page frame when multi-page so pages stay cleanly bounded
		if doc.pages.len > 1 {
			if id_num > 0 {
				sb << `,`
			}
			id_num++
			buf_push_str(mut sb, '{"id":"frame_')
			buf_push_int(mut sb, i + 1)
			buf_push_str(mut sb, '","type":"frame","x":0,"y":')
			buf_push_f64_2(mut sb, y_off)
			buf_push_str(mut sb, ',"width":')
			buf_push_f64_2(mut sb, page_w_ex)
			buf_push_str(mut sb, ',"height":')
			buf_push_f64_2(mut sb, page_h_ex)
			buf_push_str(mut sb, ',"angle":0,"strokeColor":"#bbb","backgroundColor":"transparent","fillStyle":"solid","strokeWidth":1,"strokeStyle":"solid","roughness":0,"opacity":100,"groupIds":[],"frameId":null,"roundness":null,"seed":1,"version":1,"versionNonce":1,"isDeleted":false,"boundElements":null,"updated":')
			buf_push_int(mut sb, i64(ts))
			buf_push_str(mut sb, ',"link":null,"locked":false,"name":"Page ')
			buf_push_int(mut sb, i + 1)
			buf_push_str(mut sb, '"}')
		}

		// 1. Images
		for im in pg.images {
			if im.name !in doc.images {
				continue
			}
			data := doc.images[im.name] or { continue }
			if data.len == 0 {
				continue
			}
			fid := used_files[im.name] or {
				new_fid := 'img_${used_files.len + 1}'
				used_files[im.name] = new_fid
				new_fid
			}
			if id_num > 0 {
				sb << `,`
			}
			id_num++
			write_ex_common_prefix(mut sb, id_num, 'image', f64(im.x) * ex_per_u,
				y_off + f64(im.y) * ex_per_u, f64(im.w) * ex_per_u, f64(im.h) * ex_per_u,
				0.0, color_black, 1.0, ts)
			buf_push_str(mut sb, ',"status":"saved","fileId":"')
			buf_push_str(mut sb, fid)
			buf_push_str(mut sb, '","scale":[1,1]}')
		}

		// 2. Strokes -> freedraw
		for sk in pg.strokes {
			if sk.points.len == 0 {
				continue
			}
			col := adapt_ink_color(sk.color, is_dark, light_override)
			p0 := sk.points[0]
			x0 := f64(p0.x) * ex_per_u
			y0 := y_off + f64(p0.y) * ex_per_u
			mut min_x := x0
			mut max_x := x0
			mut min_y := y0
			mut max_y := y0
			for j := 1; j < sk.points.len; j++ {
				px := f64(sk.points[j].x) * ex_per_u
				py := y_off + f64(sk.points[j].y) * ex_per_u
				if px < min_x {
					min_x = px
				}
				if px > max_x {
					max_x = px
				}
				if py < min_y {
					min_y = py
				}
				if py > max_y {
					max_y = py
				}
			}
			if id_num > 0 {
				sb << `,`
			}
			id_num++
			write_ex_common_prefix(mut sb, id_num, 'freedraw', x0, y0, max_x - min_x, max_y - min_y,
				0.0, col, f64(sk.width) * ex_per_u, ts)
			buf_push_str(mut sb, ',"points":[')
			for j := 0; j < sk.points.len; j++ {
				if j > 0 {
					sb << `,`
				}
				sb << `[`
				buf_push_f64_2(mut sb, f64(sk.points[j].x) * ex_per_u - x0)
				sb << `,`
				buf_push_f64_2(mut sb, y_off + f64(sk.points[j].y) * ex_per_u - y0)
				sb << `]`
			}
			buf_push_str(mut sb, '],"pressures":[],"simulatePressure":false,"lastCommittedPoint":null}')
		}

		// 3. Shapes
		for sh in pg.shapes {
			col := adapt_ink_color(sh.color, is_dark, light_override)
			w_ex := f64(sh.width) * ex_per_u
			if id_num > 0 {
				sb << `,`
			}
			id_num++
			match sh.kind {
				.line {
					x0 := f64(sh.p0.x) * ex_per_u
					y0 := y_off + f64(sh.p0.y) * ex_per_u
					dx := (f64(sh.p1.x) - f64(sh.p0.x)) * ex_per_u
					dy := (f64(sh.p1.y) - f64(sh.p0.y)) * ex_per_u
					write_ex_common_prefix(mut sb, id_num, 'line', x0, y0, math.abs(dx),
						math.abs(dy), 0.0, col, w_ex, ts)
					buf_push_str(mut sb, ',"points":[[0,0],[')
					buf_push_f64_2(mut sb, dx)
					sb << `,`
					buf_push_f64_2(mut sb, dy)
					buf_push_str(mut sb, ']],"lastCommittedPoint":null,"startBinding":null,"endBinding":null,"startArrowhead":null,"endArrowhead":null}')
				}
				.arrow {
					x0 := f64(sh.p0.x) * ex_per_u
					y0 := y_off + f64(sh.p0.y) * ex_per_u
					dx := (f64(sh.p1.x) - f64(sh.p0.x)) * ex_per_u
					dy := (f64(sh.p1.y) - f64(sh.p0.y)) * ex_per_u
					write_ex_common_prefix(mut sb, id_num, 'arrow', x0, y0, math.abs(dx),
						math.abs(dy), 0.0, col, w_ex, ts)
					buf_push_str(mut sb, ',"points":[[0,0],[')
					buf_push_f64_2(mut sb, dx)
					sb << `,`
					buf_push_f64_2(mut sb, dy)
					buf_push_str(mut sb, ']],"lastCommittedPoint":null,"startBinding":null,"endBinding":null,"startArrowhead":null,"endArrowhead":"arrow"}')
				}
				.ellipse {
					ang := f64(sh.rotation) * math.pi / 180.0
					write_ex_common_prefix(mut sb, id_num, 'ellipse', f64(sh.x) * ex_per_u,
						y_off + f64(sh.y) * ex_per_u, f64(sh.w) * ex_per_u, f64(sh.h) * ex_per_u,
						ang, col, w_ex, ts)
					sb << `}`
				}
				.rectangle {
					ang := f64(sh.rotation) * math.pi / 180.0
					write_ex_common_prefix(mut sb, id_num, 'rectangle', f64(sh.x) * ex_per_u,
						y_off + f64(sh.y) * ex_per_u, f64(sh.w) * ex_per_u, f64(sh.h) * ex_per_u,
						ang, col, w_ex, ts)
					sb << `}`
				}
			}
		}

		// 4. Texts
		for tb in pg.texts {
			if tb.text.len == 0 {
				continue
			}
			col := adapt_ink_color(tb.color, is_dark, light_override)
			f_sz := f64(if tb.font_size > 1.0 { tb.font_size } else { f32(14.0) }) * excalidraw_dpi / 72.0
			tw := f64(if tb.w > 10.0 { tb.w } else { f32(400.0) }) * ex_per_u
			th := f64(if tb.h > 10.0 { tb.h } else { f32(40.0) }) * ex_per_u
			if id_num > 0 {
				sb << `,`
			}
			id_num++
			write_ex_common_prefix(mut sb, id_num, 'text', f64(tb.x) * ex_per_u,
				y_off + f64(tb.y) * ex_per_u, tw, th, 0.0, col, 1.0, ts)
			buf_push_str(mut sb, ',"text":')
			buf_push_json_escaped(mut sb, tb.text)
			buf_push_str(mut sb, ',"fontSize":')
			buf_push_f64_2(mut sb, f_sz)
			buf_push_str(mut sb, ',"fontFamily":2,"textAlign":"left","verticalAlign":"top","containerId":null,"originalText":')
			buf_push_json_escaped(mut sb, tb.text)
			buf_push_str(mut sb, ',"lineHeight":1.25}')
		}
	}

	// appState
	buf_push_str(mut sb, '],"appState":{"gridSize":')
	if doc.style.paper_type == .grid && doc.style.x_spacing_mm > 1.0 {
		gs := int(math.round(f64(doc.style.x_spacing_mm) / mm_per_inch * excalidraw_dpi))
		buf_push_int(mut sb, if gs > 4 { gs } else { 20 })
	} else {
		buf_push_str(mut sb, 'null')
	}
	buf_push_str(mut sb, ',"viewBackgroundColor":"')
	buf_push_color_rgb(mut sb, paper_col)
	buf_push_str(mut sb, '"},"files":{')

	mut f_cnt := 0
	for img_name, fid in used_files {
		data := doc.images[img_name] or { continue }
		if f_cnt > 0 {
			sb << `,`
		}
		f_cnt++
		buf_push_str(mut sb, '"')
		buf_push_str(mut sb, fid)
		buf_push_str(mut sb, '":{"mimeType":"image/png","id":"')
		buf_push_str(mut sb, fid)
		buf_push_str(mut sb, '","dataURL":"data:image/png;base64,')
		buf_push_base64(mut sb, data)
		buf_push_str(mut sb, '","created":')
		buf_push_int(mut sb, i64(ts))
		sb << `}`
	}
	buf_push_str(mut sb, '}}\n')

	os.write_file_array(out_path, sb) or { return false }
	return true
}
