module main

import math
import os

// =====================================================================
// EXCALIDRAW (.excalidraw) ZERO-COPY READER & FAST WRITER
// Coordinate system: 96 px/in (CSS pixels) => Scrivano->Excalidraw = 96/160 = 0.6
// Supports all Excalidraw v2 elements, styles, arrowheads, fills, curves,
// text alignment/bindings, image transforms, links, frames, and infinite canvases.
// =====================================================================

const excalidraw_dpi = 96.0
const ex_per_u = excalidraw_dpi / u_per_inch // 0.6
const u_per_ex = u_per_inch / excalidraw_dpi // 1.6666667

struct ExFileEntry {
	data      []u8
	mime_type string
}

struct ExcalidrawElem {
mut:
	id                string
	elem_type         string
	name              string // frame name
	x                 f64
	y                 f64
	w                 f64
	h                 f64
	angle             f64 // radians
	stroke_color      string = '#000000'
	bg_color          string = 'transparent'
	fill_style        string = 'solid'
	stroke_width      f64    = 2.0
	stroke_style      string = 'solid'
	roughness         int
	opacity           f64 = 100.0
	roundness_type    int
	roundness_val     f64
	points            []Point
	pressures         []f32
	simulate_pressure bool
	polygon           bool
	elbowed           bool
	has_start_ah      bool
	start_arrowhead   string
	has_end_ah        bool
	end_arrowhead     string
	start_binding_id  string
	end_binding_id    string
	text              string
	original_text     string
	font_size         f64 = 16.0
	font_family       int = 2
	text_align        string = 'left'
	vertical_align    string = 'top'
	line_height       f64    = 1.25
	container_id      string
	file_id           string
	scale_x           f64 = 1.0
	scale_y           f64 = 1.0
	frame_id          string
	group_ids         []string
	link              string
	locked            bool
	is_deleted        bool
}

fn parse_ex_fill_style(s string) FillStyle {
	match s {
		'solid' { return .solid }
		'hachure' { return .hachure }
		'cross-hatch' { return .cross_hatch }
		'zigzag' { return .zigzag }
		else { return .solid }
	}
}

fn fmt_ex_fill_style(f FillStyle) string {
	match f {
		.solid, .none { return 'solid' }
		.hachure { return 'hachure' }
		.cross_hatch { return 'cross-hatch' }
		.zigzag { return 'zigzag' }
	}
}

fn parse_ex_stroke_style(s string) StrokeStyle {
	match s {
		'dashed' { return .dashed }
		'dotted' { return .dotted }
		else { return .solid }
	}
}

fn fmt_ex_stroke_style(s StrokeStyle) string {
	match s {
		.solid { return 'solid' }
		.dashed { return 'dashed' }
		.dotted { return 'dotted' }
	}
}

fn parse_ex_arrowhead(s string) ArrowheadKind {
	match s {
		'arrow' { return .arrow }
		'bar' { return .bar }
		'dot', 'circle' { return .dot }
		'circle_outline' { return .circle_outline }
		'triangle' { return .triangle }
		'triangle_outline' { return .triangle_outline }
		'diamond' { return .diamond }
		'diamond_outline' { return .diamond_outline }
		'crowfoot_one' { return .crowfoot_one }
		'crowfoot_many' { return .crowfoot_many }
		'crowfoot_one_or_many' { return .crowfoot_one_or_many }
		else { return .none }
	}
}

fn fmt_ex_arrowhead(k ArrowheadKind) string {
	match k {
		.none { return '' }
		.arrow { return 'arrow' }
		.bar { return 'bar' }
		.dot { return 'dot' }
		.circle_outline { return 'circle_outline' }
		.triangle { return 'triangle' }
		.triangle_outline { return 'triangle_outline' }
		.diamond { return 'diamond' }
		.diamond_outline { return 'diamond_outline' }
		.crowfoot_one { return 'crowfoot_one' }
		.crowfoot_many { return 'crowfoot_many' }
		.crowfoot_one_or_many { return 'crowfoot_one_or_many' }
	}
}

fn ex_font_family_to_name(id int) string {
	match id {
		1 { return 'Virgil' }
		2 { return 'Helvetica' }
		3 { return 'Monospace' }
		4 { return 'Assistant' }
		5 { return 'Excalifont' }
		6 { return 'Nunito' }
		7 { return 'Lilita One' }
		8 { return 'Comic Shanns' }
		else { return 'Sans' }
	}
}

fn font_name_to_ex_family(name string, ex_id int) int {
	if ex_id >= 1 && ex_id <= 8 {
		return ex_id
	}
	low := name.to_lower()
	if low.contains('virgil') {
		return 1
	}
	if low.contains('mono') || low.contains('cascadia') || low.contains('courier')
		|| low.contains('code') {
		return 3
	}
	if low.contains('assistant') {
		return 4
	}
	if low.contains('excalifont') {
		return 5
	}
	if low.contains('nunito') {
		return 6
	}
	if low.contains('lilita') {
		return 7
	}
	if low.contains('comic') {
		return 8
	}
	return 2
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

@[direct_array_access]
fn (mut js JsonScanner) read_ex_f32_array() []f32 {
	mut out := []f32{cap: 16}
	if !js.consume(`[`) {
		js.skip_value()
		return out
	}
	for js.peek() != `]` && js.pos < js.len {
		out << f32(js.read_f64(0.0))
		js.consume(`,`)
	}
	js.consume(`]`)
	return out
}

@[direct_array_access]
fn (mut js JsonScanner) read_ex_string_array() []string {
	mut out := []string{cap: 4}
	if !js.consume(`[`) {
		js.skip_value()
		return out
	}
	for js.peek() != `]` && js.pos < js.len {
		if js.peek() == `"` {
			s, ok := js.read_string()
			if ok {
				out << s.clone()
			}
		} else {
			js.skip_value()
		}
		js.consume(`,`)
	}
	js.consume(`]`)
	return out
}

fn (mut js JsonScanner) read_ex_nullable_string() (string, bool) {
	if js.peek() == `"` {
		s, ok := js.read_string()
		return s.clone(), ok
	}
	js.skip_value()
	return '', false
}

fn (mut js JsonScanner) read_ex_roundness() (int, f64) {
	if js.peek() != `{` {
		js.skip_value()
		return 0, 0.0
	}
	js.consume(`{`)
	mut rtype := 0
	mut rval := 0.0
	for js.peek() != `}` && js.pos < js.len {
		k, ok := js.read_string()
		if !ok || !js.consume(`:`) {
			break
		}
		if k == 'type' {
			rtype = int(js.read_f64(0.0))
		} else if k == 'value' {
			rval = js.read_f64(0.0)
		} else {
			js.skip_value()
		}
		js.consume(`,`)
	}
	js.consume(`}`)
	return rtype, rval
}

fn (mut js JsonScanner) read_ex_binding_id() string {
	if js.peek() != `{` {
		js.skip_value()
		return ''
	}
	js.consume(`{`)
	mut eid := ''
	for js.peek() != `}` && js.pos < js.len {
		k, ok := js.read_string()
		if !ok || !js.consume(`:`) {
			break
		}
		if k == 'elementId' {
			s, sok := js.read_ex_nullable_string()
			if sok {
				eid = s
			}
		} else {
			js.skip_value()
		}
		js.consume(`,`)
	}
	js.consume(`}`)
	return eid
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
			'id' {
				s, sok := js.read_ex_nullable_string()
				if sok {
					el.id = s
				}
			}
			'type' {
				s, sok := js.read_ex_nullable_string()
				if sok {
					el.elem_type = s
				}
			}
			'name' {
				s, sok := js.read_ex_nullable_string()
				if sok {
					el.name = s
				}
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
				s, sok := js.read_ex_nullable_string()
				if sok {
					el.stroke_color = s
				}
			}
			'backgroundColor' {
				s, sok := js.read_ex_nullable_string()
				if sok {
					el.bg_color = s
				}
			}
			'fillStyle' {
				s, sok := js.read_ex_nullable_string()
				if sok {
					el.fill_style = s
				}
			}
			'strokeWidth' {
				el.stroke_width = js.read_f64(2.0)
			}
			'strokeStyle' {
				s, sok := js.read_ex_nullable_string()
				if sok {
					el.stroke_style = s
				}
			}
			'roughness' {
				el.roughness = int(js.read_f64(0.0))
			}
			'opacity' {
				el.opacity = js.read_f64(100.0)
			}
			'roundness' {
				el.roundness_type, el.roundness_val = js.read_ex_roundness()
			}
			'points' {
				el.points = js.read_excalidraw_points()
			}
			'pressures' {
				el.pressures = js.read_ex_f32_array()
			}
			'simulatePressure' {
				el.simulate_pressure = js.read_bool(false)
			}
			'polygon' {
				el.polygon = js.read_bool(false)
			}
			'elbowed' {
				el.elbowed = js.read_bool(false)
			}
			'startArrowhead' {
				el.has_start_ah = true
				s, sok := js.read_ex_nullable_string()
				if sok {
					el.start_arrowhead = s
				}
			}
			'endArrowhead' {
				el.has_end_ah = true
				s, sok := js.read_ex_nullable_string()
				if sok {
					el.end_arrowhead = s
				}
			}
			'startBinding' {
				el.start_binding_id = js.read_ex_binding_id()
			}
			'endBinding' {
				el.end_binding_id = js.read_ex_binding_id()
			}
			'text' {
				s, sok := js.read_ex_nullable_string()
				if sok {
					el.text = s
				}
			}
			'originalText' {
				s, sok := js.read_ex_nullable_string()
				if sok {
					el.original_text = s
				}
			}
			'fontSize' {
				el.font_size = js.read_f64(16.0)
			}
			'fontFamily' {
				el.font_family = int(js.read_f64(2.0))
			}
			'textAlign' {
				s, sok := js.read_ex_nullable_string()
				if sok {
					el.text_align = s
				}
			}
			'verticalAlign' {
				s, sok := js.read_ex_nullable_string()
				if sok {
					el.vertical_align = s
				}
			}
			'lineHeight' {
				el.line_height = js.read_f64(1.25)
			}
			'containerId' {
				s, sok := js.read_ex_nullable_string()
				if sok {
					el.container_id = s
				}
			}
			'fileId' {
				s, sok := js.read_ex_nullable_string()
				if sok {
					el.file_id = s
				}
			}
			'scale' {
				arr := js.read_ex_f32_array()
				if arr.len >= 1 && arr[0] != 0.0 {
					el.scale_x = f64(arr[0])
				}
				if arr.len >= 2 && arr[1] != 0.0 {
					el.scale_y = f64(arr[1])
				}
			}
			'frameId' {
				s, sok := js.read_ex_nullable_string()
				if sok {
					el.frame_id = s
				}
			}
			'groupIds' {
				el.group_ids = js.read_ex_string_array()
			}
			'link' {
				s, sok := js.read_ex_nullable_string()
				if sok {
					el.link = s
				}
			}
			'locked' {
				el.locked = js.read_bool(false)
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

// Compute absolute points in Excalidraw px, applying element rotation around points bbox center.
fn ex_elem_abs_points(el &ExcalidrawElem) []Point {
	mut pts := []Point{cap: el.points.len}
	if el.points.len == 0 {
		return pts
	}
	mut min_x := f64(el.points[0].x)
	mut max_x := min_x
	mut min_y := f64(el.points[0].y)
	mut max_y := min_y
	for pt in el.points {
		px := f64(pt.x)
		py := f64(pt.y)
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
	cx := el.x + (min_x + max_x) * 0.5
	cy := el.y + (min_y + max_y) * 0.5
	for pt in el.points {
		ax := el.x + f64(pt.x)
		ay := el.y + f64(pt.y)
		pts << rotate_pt(ax, ay, cx, cy, el.angle)
	}
	return pts
}

fn ex_elem_bbox(el &ExcalidrawElem) (f64, f64, f64, f64) {
	if el.points.len > 0 {
		pts := ex_elem_abs_points(el)
		mut min_x := f64(pts[0].x)
		mut max_x := min_x
		mut min_y := f64(pts[0].y)
		mut max_y := min_y
		for pt in pts {
			if f64(pt.x) < min_x {
				min_x = f64(pt.x)
			}
			if f64(pt.x) > max_x {
				max_x = f64(pt.x)
			}
			if f64(pt.y) < min_y {
				min_y = f64(pt.y)
			}
			if f64(pt.y) > max_y {
				max_y = f64(pt.y)
			}
		}
		return min_x, min_y, max_x, max_y
	}
	x0 := el.x
	y0 := el.y
	x1 := el.x + el.w
	y1 := el.y + el.h
	return math.min(x0, x1), math.min(y0, y1), math.max(x0, x1), math.max(y0, y1)
}

fn ex_parse_fill_color(bg_str string, opacity_pct f64) ColorRGBA {
	trimmed := bg_str.trim_space().to_lower()
	if trimmed.len == 0 || trimmed == 'transparent' || trimmed == 'none' {
		return ColorRGBA{0, 0, 0, 0}
	}
	mut c := parse_color_argb(bg_str, ColorRGBA{0, 0, 0, 0})
	if c.a == 0 {
		return c
	}
	if opacity_pct < 100.0 {
		a_val := int(math.round(f64(c.a) * clamp_f64(opacity_pct, 0.0, 100.0) / 100.0))
		c.a = u8(clamp_int(a_val, 0, 255))
	}
	return c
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
	mut frames := []ExcalidrawElem{cap: 8}
	mut file_map := map[string]ExFileEntry{}
	mut page_w_ex := 210.0 / mm_per_inch * excalidraw_dpi
	mut page_h_ex := 297.0 / mm_per_inch * excalidraw_dpi

	for js.peek() != `}` && js.pos < js.len {
		k, ok := js.read_string()
		if !ok || !js.consume(`:`) {
			break
		}
		if k == 'elements' && js.consume(`[`) {
			for js.peek() != `]` && js.pos < js.len {
				el, eok := js.parse_excalidraw_element()
				if eok {
					if (el.elem_type == 'frame' || el.elem_type == 'magicframe') && el.w > 20.0
						&& el.h > 20.0 {
						frames << el
					} else {
						elems << el
					}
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
					mut f_data := []u8{}
					mut f_mime := 'image/png'
					for js.peek() != `}` && js.pos < js.len {
						fk, fkok := js.read_string()
						if !fkok || !js.consume(`:`) {
							break
						}
						if fk == 'mimeType' && js.peek() == `"` {
							ms, _ := js.read_string()
							if ms.len > 0 {
								f_mime = ms.clone()
							}
						} else if fk == 'dataURL' {
							s, e, sok := js.read_string_bounds()
							if sok && e > s {
								// Extract mimeType from data:<mime>;base64, if present
								mut b64_start := s
								for p := s; p + 7 <= e; p++ {
									if unsafe {
										js.data[p] == `b` && js.data[p + 1] == `a`
											&& js.data[p + 2] == `s` && js.data[p + 3] == `e`
											&& js.data[p + 4] == `6` && js.data[p + 5] == `4`
											&& js.data[p + 6] == `,`
									} {
										if f_mime == 'image/png' && p > s + 6 {
											hdr := unsafe { tos(js.data + s, p - s) }
											if hdr.starts_with('data:') {
												m := hdr[5..].trim_right(';')
												if m.len > 0 {
													f_mime = m.clone()
												}
											}
										}
										b64_start = p + 7
										break
									}
								}
								decoded := fast_base64_decode(unsafe { js.data + b64_start },
									e - b64_start)
								if decoded.len > 0 {
									f_data = decoded.clone()
								}
							}
						} else {
							js.skip_value()
						}
						js.consume(`,`)
					}
					js.consume(`}`)
					if f_data.len > 0 {
						file_map[fid_owned] = ExFileEntry{
							data:      f_data
							mime_type: f_mime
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

	// Determine page layout:
	// 1. Multi-frame / named-frame mode (supports arbitrary X/Y frame placement!)
	// 2. Infinite canvas auto-fit (when unframed elements have negative coords or exceed A4 width)
	// 3. Standard vertical A4 pagination (default)
	mut frame_id_to_page := map[string]int{}
	mut frame_origins_x := []f64{}
	mut frame_origins_y := []f64{}
	mut use_frames := frames.len > 0
	mut use_canvas_origin := false
	mut canvas_ox := 0.0
	mut canvas_oy := 0.0

	if use_frames {
		// Sort frames in reading order (top-to-bottom bands of 60px, then left-to-right)
		frames.sort_with_compare(fn (a &ExcalidrawElem, b &ExcalidrawElem) int {
			if math.abs(a.y - b.y) > 60.0 {
				return if a.y < b.y { -1 } else { 1 }
			}
			if a.x < b.x {
				return -1
			}
			if a.x > b.x {
				return 1
			}
			return 0
		})
		page_w_ex = frames[0].w
		page_h_ex = frames[0].h
		for fi, fr in frames {
			doc.pages << Page{
				uuid:     gen_braced_uuid()
				name:     fr.name
				width_u:  f32(fr.w * u_per_ex)
				height_u: f32(fr.h * u_per_ex)
			}
			if fr.id.len > 0 {
				frame_id_to_page[fr.id] = fi
			}
			frame_origins_x << fr.x
			frame_origins_y << fr.y
		}
	} else {
		// Check bounding box of all elements to detect infinite canvas with negative/wide coords
		if elems.len > 0 {
			mut min_x := 1e30
			mut min_y := 1e30
			mut max_x := -1e30
			mut max_y := -1e30
			for el in elems {
				bx0, by0, bx1, by1 := ex_elem_bbox(&el)
				if bx0 < min_x {
					min_x = bx0
				}
				if by0 < min_y {
					min_y = by0
				}
				if bx1 > max_x {
					max_x = bx1
				}
				if by1 > max_y {
					max_y = by1
				}
			}
			if min_x < -20.0 || min_y < -20.0 || max_x > page_w_ex + 20.0 {
				pad := 32.0
				use_canvas_origin = true
				canvas_ox = min_x - pad
				canvas_oy = min_y - pad
				page_w_ex = math.max(200.0, (max_x - min_x) + 2.0 * pad)
				page_h_ex = math.max(200.0, (max_y - min_y) + 2.0 * pad)
			}
		}
		doc.pages << Page{
			uuid:     gen_braced_uuid()
			width_u:  f32(page_w_ex * u_per_ex)
			height_u: f32(page_h_ex * u_per_ex)
		}
	}

	w_mm := f32(page_w_ex / excalidraw_dpi * mm_per_inch)
	h_mm := f32(page_h_ex / excalidraw_dpi * mm_per_inch)
	doc.style.size_name, doc.style.width_mm, doc.style.height_mm = match_page_size(w_mm, h_mm)

	mut sid := i64(128)
	for el in elems {
		mut col := parse_color_argb(el.stroke_color, color_black)
		if el.opacity < 100.0 {
			a_val := int(math.round(clamp_f64(el.opacity, 0.0, 100.0) * 2.55))
			col.a = u8(clamp_int(a_val, 0, 255))
		}
		fill_col := ex_parse_fill_color(el.bg_color, el.opacity)
		fill_st := if fill_col.a > 0 { parse_ex_fill_style(el.fill_style) } else { FillStyle.none }
		stroke_st := parse_ex_stroke_style(el.stroke_style)
		w_u_raw := el.stroke_width * u_per_ex
		w_u := f32(if w_u_raw > 0.4 { w_u_raw } else { 0.4 })
		rot_deg := f32(el.angle * 180.0 / math.pi)
		round_u := f32(el.roundness_val * u_per_ex)

		// Resolve target page and local origin (ox, oy) in Excalidraw px
		mut pidx := 0
		mut ox := 0.0
		mut oy := 0.0
		if use_frames {
			if el.frame_id.len > 0 && el.frame_id in frame_id_to_page {
				pidx = frame_id_to_page[el.frame_id]
				ox = frame_origins_x[pidx]
				oy = frame_origins_y[pidx]
			} else {
				bx0, by0, bx1, by1 := ex_elem_bbox(&el)
				ecx := (bx0 + bx1) * 0.5
				ecy := (by0 + by1) * 0.5
				mut found := false
				for fi, fr in frames {
					if ecx >= fr.x && ecx <= fr.x + fr.w && ecy >= fr.y && ecy <= fr.y + fr.h {
						pidx = fi
						ox = fr.x
						oy = fr.y
						found = true
						break
					}
				}
				if !found {
					pidx = 0
					ox = frame_origins_x[0]
					oy = frame_origins_y[0]
				}
			}
		} else if use_canvas_origin {
			pidx = 0
			ox = canvas_ox
			oy = canvas_oy
		} else {
			ref_y := if el.points.len > 0 { el.y + f64(el.points[0].y) } else { el.y }
			pidx, _ = ensure_excalidraw_page(mut doc, ref_y, page_w_ex, page_h_ex)
			ox = 0.0
			oy = f64(pidx) * page_h_ex
		}

		match el.elem_type {
			'freedraw' {
				if el.points.len == 0 {
					continue
				}
				abs_pts := ex_elem_abs_points(&el)
				mut pts := []Point{cap: abs_pts.len}
				for pt in abs_pts {
					pts << Point{
						x: f32((f64(pt.x) - ox) * u_per_ex)
						y: f32((f64(pt.y) - oy) * u_per_ex)
					}
				}
				sid++
				doc.pages[pidx].strokes << Stroke{
					color:             col
					width:             w_u
					points:            pts
					pressures:         el.pressures.clone()
					simulate_pressure: el.simulate_pressure
					fill_color:        fill_col
					fill_style:        fill_st
					stroke_id:         sid
					is_highlighter:    col.a < 255
					link:              el.link
					group_ids:         el.group_ids.clone()
					locked:            el.locked
					ex_id:             el.id
				}
			}
			'line' {
				if el.points.len < 2 {
					continue
				}
				abs_pts := ex_elem_abs_points(&el)
				mut pts := []Point{cap: abs_pts.len}
				for pt in abs_pts {
					pts << Point{
						x: f32((f64(pt.x) - ox) * u_per_ex)
						y: f32((f64(pt.y) - oy) * u_per_ex)
					}
				}
				first := pts[0]
				last := pts[pts.len - 1]
				is_closed := el.polygon
					|| (pts.len >= 3 && math.hypot(f64(first.x - last.x), f64(first.y - last.y)) < 1.5)
				kind := if pts.len == 2 && !is_closed { ShapeKind.line } else { ShapeKind.polyline }
				doc.pages[pidx].shapes << Shape{
					kind:           kind
					color:          col
					width:          w_u
					p0:             first
					p1:             last
					points:         pts
					closed:         is_closed
					curved:         el.roundness_type != 0 && pts.len >= 3
					fill_color:     if is_closed { fill_col } else { ColorRGBA{0, 0, 0, 0} }
					fill_style:     if is_closed { fill_st } else { FillStyle.none }
					stroke_style:   stroke_st
					roundness:      round_u
					roundness_type: el.roundness_type
					roughness:      el.roughness
					link:           el.link
					group_ids:      el.group_ids.clone()
					locked:         el.locked
					ex_id:          el.id
				}
			}
			'arrow' {
				if el.points.len < 2 {
					continue
				}
				abs_pts := ex_elem_abs_points(&el)
				mut pts := []Point{cap: abs_pts.len}
				for pt in abs_pts {
					pts << Point{
						x: f32((f64(pt.x) - ox) * u_per_ex)
						y: f32((f64(pt.y) - oy) * u_per_ex)
					}
				}
				start_ah := if el.has_start_ah {
					parse_ex_arrowhead(el.start_arrowhead)
				} else {
					ArrowheadKind.none
				}
				end_ah := if el.has_end_ah {
					parse_ex_arrowhead(el.end_arrowhead)
				} else {
					ArrowheadKind.arrow
				}
				doc.pages[pidx].shapes << Shape{
					kind:                .arrow
					color:               col
					width:               w_u
					p0:                  pts[0]
					p1:                  pts[pts.len - 1]
					points:              pts
					curved:              el.roundness_type != 0 && !el.elbowed && pts.len >= 3
					elbowed:             el.elbowed
					stroke_style:        stroke_st
					roundness:           round_u
					roundness_type:      el.roundness_type
					roughness:           el.roughness
					start_arrowhead:     start_ah
					end_arrowhead:       end_ah
					explicit_arrowheads: el.has_start_ah || el.has_end_ah
					start_binding_id:    el.start_binding_id
					end_binding_id:      el.end_binding_id
					link:                el.link
					group_ids:           el.group_ids.clone()
					locked:              el.locked
					ex_id:               el.id
				}
			}
			'ellipse', 'rectangle', 'diamond' {
				skind := match el.elem_type {
					'ellipse' { ShapeKind.ellipse }
					'diamond' { ShapeKind.diamond }
					else { ShapeKind.rectangle }
				}
				rx := math.min(el.x, el.x + el.w) - ox
				ry := math.min(el.y, el.y + el.h) - oy
				doc.pages[pidx].shapes << Shape{
					kind:           skind
					color:          col
					width:          w_u
					x:              f32(rx * u_per_ex)
					y:              f32(ry * u_per_ex)
					w:              f32(math.abs(el.w) * u_per_ex)
					h:              f32(math.abs(el.h) * u_per_ex)
					rotation:       rot_deg
					fill_color:     fill_col
					fill_style:     fill_st
					stroke_style:   stroke_st
					roundness:      round_u
					roundness_type: el.roundness_type
					roughness:      el.roughness
					link:           el.link
					group_ids:      el.group_ids.clone()
					locked:         el.locked
					ex_id:          el.id
				}
			}
			'text' {
				txt := if el.text.len > 0 { el.text } else { el.original_text }
				if txt.trim_space().len > 0 {
					fam := ex_font_family_to_name(el.font_family)
					tw := if el.w > 4.0 { el.w } else { page_w_ex - (el.x - ox) }
					th := if el.h > 4.0 { el.h } else { el.font_size * 2.0 }
					ta := match el.text_align {
						'center' { TextAlign.center }
						'right' { TextAlign.right }
						else { TextAlign.left }
					}
					va := match el.vertical_align {
						'middle' { VerticalAlign.middle }
						'bottom' { VerticalAlign.bottom }
						else { VerticalAlign.top }
					}
					doc.pages[pidx].texts << TextBox{
						x:              f32((el.x - ox) * u_per_ex)
						y:              f32((el.y - oy) * u_per_ex)
						w:              f32(tw * u_per_ex)
						h:              f32(th * u_per_ex)
						rotation:       rot_deg
						text:           txt
						font_family:    fam
						ex_font_family: el.font_family
						font_size:      f32(el.font_size * 72.0 / excalidraw_dpi)
						font_weight:    400
						color:          col
						text_align:     ta
						vertical_align: va
						line_height:    f32(if el.line_height > 0.5 { el.line_height } else { 1.25 })
						container_id:   el.container_id
						link:           el.link
						group_ids:      el.group_ids.clone()
						locked:         el.locked
						ex_id:          el.id
					}
				}
			}
			'image' {
				if el.file_id.len > 0 {
					if fentry := file_map[el.file_id] {
						img_ext := match fentry.mime_type {
							'image/jpeg' { '.jpg' }
							'image/webp' { '.webp' }
							'image/svg+xml' { '.svg' }
							else { '.png' }
						}
						img_name := '${gen_braced_uuid()}${img_ext}'
						doc.images[img_name] = fentry.data
						img_a := u8(clamp_int(int(math.round(clamp_f64(el.opacity, 0.0, 100.0) * 2.55)),
							0, 255))
						doc.pages[pidx].images << ImageItem{
							name:      img_name
							mime_type: fentry.mime_type
							x:         f32((el.x - ox) * u_per_ex)
							y:         f32((el.y - oy) * u_per_ex)
							w:         f32(math.abs(el.w) * u_per_ex)
							h:         f32(math.abs(el.h) * u_per_ex)
							rotation:  rot_deg
							alpha:     img_a
							scale_x:   f32(el.scale_x)
							scale_y:   f32(el.scale_y)
							extra_f4:  360.0
							link:      el.link
							group_ids: el.group_ids.clone()
							locked:    el.locked
							ex_id:     el.id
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

struct ExCommonOpts {
	id             string
	elem_type      string
	x              f64
	y              f64
	w              f64
	h              f64
	angle          f64
	stroke_col     ColorRGBA
	bg_col         ColorRGBA
	fill_style     FillStyle
	stroke_w       f64
	stroke_style   StrokeStyle
	roughness      int
	opacity        int
	roundness_type int
	roundness_val  f64
	group_ids      []string
	frame_id       string
	bound_text_id  string
	link           string
	locked         bool
	seed_num       int
	ts             u64
}

fn write_ex_common_prefix(mut sb []u8, o ExCommonOpts) {
	buf_push_str(mut sb, '{"id":')
	buf_push_json_escaped(mut sb, o.id)
	buf_push_str(mut sb, ',"type":"')
	buf_push_str(mut sb, o.elem_type)
	buf_push_str(mut sb, '","x":')
	buf_push_f64_2(mut sb, o.x)
	buf_push_str(mut sb, ',"y":')
	buf_push_f64_2(mut sb, o.y)
	buf_push_str(mut sb, ',"width":')
	buf_push_f64_2(mut sb, o.w)
	buf_push_str(mut sb, ',"height":')
	buf_push_f64_2(mut sb, o.h)
	buf_push_str(mut sb, ',"angle":')
	buf_push_f64_4(mut sb, o.angle)
	buf_push_str(mut sb, ',"strokeColor":"')
	buf_push_color_rgb(mut sb, o.stroke_col)
	buf_push_str(mut sb, '","backgroundColor":"')
	if o.bg_col.a > 0 && o.fill_style != .none {
		buf_push_color_rgb(mut sb, o.bg_col)
	} else {
		buf_push_str(mut sb, 'transparent')
	}
	buf_push_str(mut sb, '","fillStyle":"')
	buf_push_str(mut sb, fmt_ex_fill_style(o.fill_style))
	buf_push_str(mut sb, '","strokeWidth":')
	buf_push_f64_2(mut sb, if o.stroke_w > 0.5 { o.stroke_w } else { 0.5 })
	buf_push_str(mut sb, ',"strokeStyle":"')
	buf_push_str(mut sb, fmt_ex_stroke_style(o.stroke_style))
	buf_push_str(mut sb, '","roughness":')
	buf_push_int(mut sb, o.roughness)
	buf_push_str(mut sb, ',"opacity":')
	buf_push_int(mut sb, clamp_int(o.opacity, 0, 100))
	buf_push_str(mut sb, ',"groupIds":[')
	for gi, gid in o.group_ids {
		if gi > 0 {
			sb << `,`
		}
		buf_push_json_escaped(mut sb, gid)
	}
	buf_push_str(mut sb, '],"frameId":')
	if o.frame_id.len > 0 {
		buf_push_json_escaped(mut sb, o.frame_id)
	} else {
		buf_push_str(mut sb, 'null')
	}
	buf_push_str(mut sb, ',"roundness":')
	if o.roundness_type > 0 {
		buf_push_str(mut sb, '{"type":')
		buf_push_int(mut sb, o.roundness_type)
		if o.roundness_val > 0.0 {
			buf_push_str(mut sb, ',"value":')
			buf_push_f64_2(mut sb, o.roundness_val)
		}
		sb << `}`
	} else {
		buf_push_str(mut sb, 'null')
	}
	buf_push_str(mut sb, ',"seed":')
	buf_push_int(mut sb, o.seed_num * 7919 + 1)
	buf_push_str(mut sb, ',"version":1,"versionNonce":')
	buf_push_int(mut sb, o.seed_num * 104729 + 3)
	buf_push_str(mut sb, ',"isDeleted":false,"boundElements":')
	if o.bound_text_id.len > 0 {
		buf_push_str(mut sb, '[{"id":')
		buf_push_json_escaped(mut sb, o.bound_text_id)
		buf_push_str(mut sb, ',"type":"text"}]')
	} else {
		buf_push_str(mut sb, 'null')
	}
	buf_push_str(mut sb, ',"updated":')
	buf_push_int(mut sb, i64(o.ts))
	buf_push_str(mut sb, ',"link":')
	if o.link.len > 0 {
		buf_push_json_escaped(mut sb, o.link)
	} else {
		buf_push_str(mut sb, 'null')
	}
	buf_push_str(mut sb, ',"locked":')
	buf_push_str(mut sb, if o.locked { 'true' } else { 'false' })
}

fn alloc_ex_id(preferred string, mut id_num []int, mut used_ids map[string]bool) string {
	if preferred.len > 0 && preferred !in used_ids {
		used_ids[preferred] = true
		return preferred
	}
	for {
		id_num[0]++
		cand := 'el_${id_num[0]}'
		if cand !in used_ids {
			used_ids[cand] = true
			return cand
		}
	}
	return 'el_0'
}

fn write_ex_arrowhead_field(mut sb []u8, key string, k ArrowheadKind) {
	buf_push_str(mut sb, ',"')
	buf_push_str(mut sb, key)
	buf_push_str(mut sb, '":')
	s := fmt_ex_arrowhead(k)
	if s.len == 0 {
		buf_push_str(mut sb, 'null')
	} else {
		sb << `"`
		buf_push_str(mut sb, s)
		sb << `"`
	}
}

fn write_ex_binding_field(mut sb []u8, key string, target_id string) {
	buf_push_str(mut sb, ',"')
	buf_push_str(mut sb, key)
	buf_push_str(mut sb, '":')
	if target_id.len == 0 {
		buf_push_str(mut sb, 'null')
	} else {
		buf_push_str(mut sb, '{"elementId":')
		buf_push_json_escaped(mut sb, target_id)
		buf_push_str(mut sb, ',"focus":0,"gap":1}')
	}
}

@[direct_array_access]
fn export_excalidraw(doc &Document, out_path string, dark_override bool, light_override bool) bool {
	if doc.pages.len == 0 {
		return false
	}

	ts := now_ms()
	paper_col, _, _, is_dark := resolve_paper_colors(doc.style, dark_override, light_override)

	mut est := 4096
	for pg in doc.pages {
		for sk in pg.strokes {
			est += sk.points.len * 18 + 256
		}
		est += pg.shapes.len * 380 + pg.texts.len * 360
	}
	mut sb := []u8{cap: est}
	buf_push_str(mut sb, '{"type":"excalidraw","version":2,"source":"rawstroke","elements":[')

	mut id_num := [0]
	mut elem_cnt := 0
	mut used_ids := map[string]bool{}
	mut used_files := map[string]string{} // doc.images key -> excalidraw fileId
	mut file_mimes := map[string]string{} // doc.images key -> mimeType
	mut y_off := 0.0

	for i in 0 .. doc.pages.len {
		pg := &doc.pages[i]
		wu, hu := page_size_u(doc, i)
		pg_w_ex := wu * ex_per_u
		pg_h_ex := hu * ex_per_u

		// Pre-map bound text container_id -> text element id
		mut container_to_text := map[string]string{}
		for tb in pg.texts {
			if tb.container_id.len > 0 && tb.ex_id.len > 0 {
				container_to_text[tb.container_id] = tb.ex_id
			}
		}

		emit_frame := doc.pages.len > 1 || pg.name.len > 0
		mut cur_frame_id := ''
		if emit_frame {
			cur_frame_id = 'frame_${i + 1}'
			used_ids[cur_frame_id] = true
			if elem_cnt > 0 {
				sb << `,`
			}
			elem_cnt++
			fname := if pg.name.len > 0 { pg.name } else { 'Page ${i + 1}' }
			buf_push_str(mut sb, '{"id":"')
			buf_push_str(mut sb, cur_frame_id)
			buf_push_str(mut sb, '","type":"frame","x":0,"y":')
			buf_push_f64_2(mut sb, y_off)
			buf_push_str(mut sb, ',"width":')
			buf_push_f64_2(mut sb, pg_w_ex)
			buf_push_str(mut sb, ',"height":')
			buf_push_f64_2(mut sb, pg_h_ex)
			buf_push_str(mut sb, ',"angle":0,"strokeColor":"#bbb","backgroundColor":"transparent","fillStyle":"solid","strokeWidth":1,"strokeStyle":"solid","roughness":0,"opacity":100,"groupIds":[],"frameId":null,"roundness":null,"seed":1,"version":1,"versionNonce":1,"isDeleted":false,"boundElements":null,"updated":')
			buf_push_int(mut sb, i64(ts))
			buf_push_str(mut sb, ',"link":null,"locked":false,"name":')
			buf_push_json_escaped(mut sb, fname)
			sb << `}`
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
				file_mimes[im.name] = if im.mime_type.len > 0 { im.mime_type } else { 'image/png' }
				new_fid
			}
			if elem_cnt > 0 {
				sb << `,`
			}
			elem_cnt++
			eid := alloc_ex_id(im.ex_id, mut id_num, mut used_ids)
			op := int(math.round(f64(im.alpha) / 255.0 * 100.0))
			sx := if im.scale_x != 0.0 { f64(im.scale_x) } else { 1.0 }
			sy := if im.scale_y != 0.0 { f64(im.scale_y) } else { 1.0 }
			write_ex_common_prefix(mut sb, ExCommonOpts{
				id:         eid
				elem_type:  'image'
				x:          f64(im.x) * ex_per_u
				y:          y_off + f64(im.y) * ex_per_u
				w:          f64(im.w) * ex_per_u
				h:          f64(im.h) * ex_per_u
				angle:      f64(im.rotation) * math.pi / 180.0
				stroke_col: color_black
				stroke_w:   1.0
				opacity:    op
				group_ids:  im.group_ids
				frame_id:   cur_frame_id
				link:       im.link
				locked:     im.locked
				seed_num:   elem_cnt
				ts:         ts
			})
			buf_push_str(mut sb, ',"status":"saved","fileId":"')
			buf_push_str(mut sb, fid)
			buf_push_str(mut sb, '","scale":[')
			buf_push_f64_2(mut sb, sx)
			sb << `,`
			buf_push_f64_2(mut sb, sy)
			buf_push_str(mut sb, ']}')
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
			if elem_cnt > 0 {
				sb << `,`
			}
			elem_cnt++
			eid := alloc_ex_id(sk.ex_id, mut id_num, mut used_ids)
			op := int(math.round(f64(col.a) / 255.0 * 100.0))
			write_ex_common_prefix(mut sb, ExCommonOpts{
				id:         eid
				elem_type:  'freedraw'
				x:          x0
				y:          y0
				w:          max_x - min_x
				h:          max_y - min_y
				stroke_col: col
				bg_col:     sk.fill_color
				fill_style: sk.fill_style
				stroke_w:   f64(sk.width) * ex_per_u
				opacity:    op
				group_ids:  sk.group_ids
				frame_id:   cur_frame_id
				link:       sk.link
				locked:     sk.locked
				seed_num:   elem_cnt
				ts:         ts
			})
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
			buf_push_str(mut sb, '],"pressures":[')
			for j, pr in sk.pressures {
				if j > 0 {
					sb << `,`
				}
				buf_push_f64_3(mut sb, f64(pr))
			}
			buf_push_str(mut sb, '],"simulatePressure":')
			buf_push_str(mut sb, if sk.simulate_pressure { 'true' } else { 'false' })
			buf_push_str(mut sb, ',"lastCommittedPoint":null}')
		}

		// 3. Shapes
		for sh in pg.shapes {
			col := adapt_ink_color(sh.color, is_dark, light_override)
			w_ex := f64(sh.width) * ex_per_u
			op := int(math.round(f64(col.a) / 255.0 * 100.0))
			if elem_cnt > 0 {
				sb << `,`
			}
			elem_cnt++
			eid := alloc_ex_id(sh.ex_id, mut id_num, mut used_ids)
			bound_tid := container_to_text[eid] or { '' }
			r_type := if sh.roundness_type > 0 {
				sh.roundness_type
			} else if sh.roundness > 0.0 || sh.curved {
				2
			} else {
				0
			}
			r_val := if sh.roundness > 0.0 { f64(sh.roundness) * ex_per_u } else { 0.0 }

			match sh.kind {
				.line, .polyline {
					raw_pts := if sh.points.len >= 2 { sh.points } else { [sh.p0, sh.p1] }
					x0 := f64(raw_pts[0].x) * ex_per_u
					y0 := y_off + f64(raw_pts[0].y) * ex_per_u
					mut min_x := x0
					mut max_x := x0
					mut min_y := y0
					mut max_y := y0
					for j := 1; j < raw_pts.len; j++ {
						px := f64(raw_pts[j].x) * ex_per_u
						py := y_off + f64(raw_pts[j].y) * ex_per_u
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
					write_ex_common_prefix(mut sb, ExCommonOpts{
						id:             eid
						elem_type:      'line'
						x:              x0
						y:              y0
						w:              max_x - min_x
						h:              max_y - min_y
						stroke_col:     col
						bg_col:         sh.fill_color
						fill_style:     sh.fill_style
						stroke_w:       w_ex
						stroke_style:   sh.stroke_style
						roughness:      sh.roughness
						opacity:        op
						roundness_type: if sh.curved {
							if r_type > 0 { r_type } else { 2 }
						} else {
							0
						}
						roundness_val:  r_val
						group_ids:      sh.group_ids
						frame_id:       cur_frame_id
						bound_text_id:  bound_tid
						link:           sh.link
						locked:         sh.locked
						seed_num:       elem_cnt
						ts:             ts
					})
					buf_push_str(mut sb, ',"points":[')
					for j := 0; j < raw_pts.len; j++ {
						if j > 0 {
							sb << `,`
						}
						sb << `[`
						buf_push_f64_2(mut sb, f64(raw_pts[j].x) * ex_per_u - x0)
						sb << `,`
						buf_push_f64_2(mut sb, y_off + f64(raw_pts[j].y) * ex_per_u - y0)
						sb << `]`
					}
					buf_push_str(mut sb, '],"polygon":')
					buf_push_str(mut sb, if sh.closed { 'true' } else { 'false' })
					buf_push_str(mut sb, ',"lastCommittedPoint":null,"startBinding":null,"endBinding":null,"startArrowhead":null,"endArrowhead":null}')
				}
				.arrow {
					raw_pts := if sh.points.len >= 2 { sh.points } else { [sh.p0, sh.p1] }
					x0 := f64(raw_pts[0].x) * ex_per_u
					y0 := y_off + f64(raw_pts[0].y) * ex_per_u
					mut min_x := x0
					mut max_x := x0
					mut min_y := y0
					mut max_y := y0
					for j := 1; j < raw_pts.len; j++ {
						px := f64(raw_pts[j].x) * ex_per_u
						py := y_off + f64(raw_pts[j].y) * ex_per_u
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
					s_ah, e_ah := shape_effective_arrowheads(&sh)
					write_ex_common_prefix(mut sb, ExCommonOpts{
						id:             eid
						elem_type:      'arrow'
						x:              x0
						y:              y0
						w:              max_x - min_x
						h:              max_y - min_y
						stroke_col:     col
						stroke_w:       w_ex
						stroke_style:   sh.stroke_style
						roughness:      sh.roughness
						opacity:        op
						roundness_type: if sh.curved {
							if r_type > 0 { r_type } else { 2 }
						} else {
							0
						}
						roundness_val:  r_val
						group_ids:      sh.group_ids
						frame_id:       cur_frame_id
						bound_text_id:  bound_tid
						link:           sh.link
						locked:         sh.locked
						seed_num:       elem_cnt
						ts:             ts
					})
					buf_push_str(mut sb, ',"points":[')
					for j := 0; j < raw_pts.len; j++ {
						if j > 0 {
							sb << `,`
						}
						sb << `[`
						buf_push_f64_2(mut sb, f64(raw_pts[j].x) * ex_per_u - x0)
						sb << `,`
						buf_push_f64_2(mut sb, y_off + f64(raw_pts[j].y) * ex_per_u - y0)
						sb << `]`
					}
					buf_push_str(mut sb, '],"elbowed":')
					buf_push_str(mut sb, if sh.elbowed { 'true' } else { 'false' })
					buf_push_str(mut sb, ',"lastCommittedPoint":null')
					write_ex_binding_field(mut sb, 'startBinding', sh.start_binding_id)
					write_ex_binding_field(mut sb, 'endBinding', sh.end_binding_id)
					write_ex_arrowhead_field(mut sb, 'startArrowhead', s_ah)
					write_ex_arrowhead_field(mut sb, 'endArrowhead', e_ah)
					sb << `}`
				}
				.ellipse, .rectangle, .diamond {
					etype := match sh.kind {
						.ellipse { 'ellipse' }
						.diamond { 'diamond' }
						else { 'rectangle' }
					}
					ang := f64(sh.rotation) * math.pi / 180.0
					write_ex_common_prefix(mut sb, ExCommonOpts{
						id:             eid
						elem_type:      etype
						x:              f64(sh.x) * ex_per_u
						y:              y_off + f64(sh.y) * ex_per_u
						w:              f64(sh.w) * ex_per_u
						h:              f64(sh.h) * ex_per_u
						angle:          ang
						stroke_col:     col
						bg_col:         sh.fill_color
						fill_style:     sh.fill_style
						stroke_w:       w_ex
						stroke_style:   sh.stroke_style
						roughness:      sh.roughness
						opacity:        op
						roundness_type: r_type
						roundness_val:  r_val
						group_ids:      sh.group_ids
						frame_id:       cur_frame_id
						bound_text_id:  bound_tid
						link:           sh.link
						locked:         sh.locked
						seed_num:       elem_cnt
						ts:             ts
					})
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
			tw := f64(if tb.w > 4.0 { tb.w } else { f32(400.0) }) * ex_per_u
			th := f64(if tb.h > 4.0 { tb.h } else { f32(40.0) }) * ex_per_u
			op := int(math.round(f64(col.a) / 255.0 * 100.0))
			if elem_cnt > 0 {
				sb << `,`
			}
			elem_cnt++
			eid := alloc_ex_id(tb.ex_id, mut id_num, mut used_ids)
			ffam := font_name_to_ex_family(tb.font_family, tb.ex_font_family)
			ta_str := match tb.text_align {
				.center { 'center' }
				.right { 'right' }
				else { 'left' }
			}
			va_str := match tb.vertical_align {
				.middle { 'middle' }
				.bottom { 'bottom' }
				else { 'top' }
			}
			lh := if tb.line_height > 0.5 { f64(tb.line_height) } else { 1.25 }

			write_ex_common_prefix(mut sb, ExCommonOpts{
				id:         eid
				elem_type:  'text'
				x:          f64(tb.x) * ex_per_u
				y:          y_off + f64(tb.y) * ex_per_u
				w:          tw
				h:          th
				angle:      f64(tb.rotation) * math.pi / 180.0
				stroke_col: col
				stroke_w:   1.0
				opacity:    op
				group_ids:  tb.group_ids
				frame_id:   cur_frame_id
				link:       tb.link
				locked:     tb.locked
				seed_num:   elem_cnt
				ts:         ts
			})
			buf_push_str(mut sb, ',"text":')
			buf_push_json_escaped(mut sb, tb.text)
			buf_push_str(mut sb, ',"fontSize":')
			buf_push_f64_2(mut sb, f_sz)
			buf_push_str(mut sb, ',"fontFamily":')
			buf_push_int(mut sb, ffam)
			buf_push_str(mut sb, ',"textAlign":"')
			buf_push_str(mut sb, ta_str)
			buf_push_str(mut sb, '","verticalAlign":"')
			buf_push_str(mut sb, va_str)
			buf_push_str(mut sb, '","containerId":')
			if tb.container_id.len > 0 {
				buf_push_json_escaped(mut sb, tb.container_id)
			} else {
				buf_push_str(mut sb, 'null')
			}
			buf_push_str(mut sb, ',"originalText":')
			buf_push_json_escaped(mut sb, tb.text)
			buf_push_str(mut sb, ',"lineHeight":')
			buf_push_f64_2(mut sb, lh)
			sb << `}`
		}

		y_off += pg_h_ex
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
		mime := file_mimes[img_name] or { 'image/png' }
		if f_cnt > 0 {
			sb << `,`
		}
		f_cnt++
		buf_push_str(mut sb, '"')
		buf_push_str(mut sb, fid)
		buf_push_str(mut sb, '":{"mimeType":"')
		buf_push_str(mut sb, mime)
		buf_push_str(mut sb, '","id":"')
		buf_push_str(mut sb, fid)
		buf_push_str(mut sb, '","dataURL":"data:')
		buf_push_str(mut sb, mime)
		buf_push_str(mut sb, ';base64,')
		buf_push_base64(mut sb, data)
		buf_push_str(mut sb, '","created":')
		buf_push_int(mut sb, i64(ts))
		sb << `}`
	}
	buf_push_str(mut sb, '}}\n')

	os.write_file_array(out_path, sb) or { return false }
	return true
}
