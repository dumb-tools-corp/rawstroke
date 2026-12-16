module main

import math
import os

// =====================================================================
// XOURNAL++ (.xopp) ZERO-COPY STREAMING READER
// =====================================================================

struct XmlAttr {
	key string
	val string
}

// Parse XML attributes from a tag's attribute byte slice [start..end).
@[direct_array_access]
fn parse_xml_attrs(data []u8, start int, end int) []XmlAttr {
	mut attrs := []XmlAttr{cap: 8}
	mut i := start
	for i < end {
		for i < end && (data[i] == ` ` || data[i] == `\t` || data[i] == `\n` || data[i] == `\r`
			|| data[i] == `/`) {
			i++
		}
		if i >= end {
			break
		}
		k_start := i
		for i < end && data[i] != `=` && data[i] != ` ` && data[i] != `\t` && data[i] != `\n`
			&& data[i] != `\r` && data[i] != `/` {
			i++
		}
		k_end := i
		for i < end && (data[i] == ` ` || data[i] == `\t` || data[i] == `\n` || data[i] == `\r`) {
			i++
		}
		if i >= end || data[i] != `=` {
			continue
		}
		i++ // skip '='
		for i < end && (data[i] == ` ` || data[i] == `\t` || data[i] == `\n` || data[i] == `\r`) {
			i++
		}
		if i >= end {
			break
		}
		quote := data[i]
		if quote != `"` && quote != `'` {
			continue
		}
		i++
		v_start := i
		for i < end && data[i] != quote {
			i++
		}
		v_end := i
		if i < end {
			i++
		}
		attrs << XmlAttr{
			key: unsafe { tos(&u8(data.data) + k_start, k_end - k_start) }
			val: unsafe { tos(&u8(data.data) + v_start, v_end - v_start) }
		}
	}
	return attrs
}

@[inline]
fn find_xml_attr(attrs []XmlAttr, key string) (string, bool) {
	for a in attrs {
		if a.key == key {
			return a.val, true
		}
	}
	return '', false
}

@[direct_array_access]
fn read_xopp(path string) (Document, bool) {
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

	xml_bytes, dec_ok := gzip_decompress(raw)
	if !dec_ok || xml_bytes.len == 0 {
		return doc, false
	}

	n := xml_bytes.len
	mut i := 0
	mut got_first_bg := false
	mut sid := i64(128)
	mut in_page := false
	mut skip_layer := false
	mut cur_w_pt := 595.28
	mut cur_page := Page{}

	for i < n {
		// Scan for '<'
		for i < n && xml_bytes[i] != `<` {
			i++
		}
		if i + 1 >= n {
			break
		}
		i++ // skip '<'

		// Skip comments <!-- ... -->, processing instructions <? ... ?>, doctype <! ... >
		if xml_bytes[i] == `?` {
			for i + 1 < n && !(xml_bytes[i] == `?` && xml_bytes[i + 1] == `>`) {
				i++
			}
			i += 2
			continue
		}
		if xml_bytes[i] == `!` {
			if i + 2 < n && xml_bytes[i + 1] == `-` && xml_bytes[i + 2] == `-` {
				i += 3
				for i + 2 < n
					&& !(xml_bytes[i] == `-` && xml_bytes[i + 1] == `-` && xml_bytes[i + 2] == `>`) {
					i++
				}
				i += 3
			} else {
				for i < n && xml_bytes[i] != `>` {
					i++
				}
				i++
			}
			continue
		}

		// Closing tag </...>
		if xml_bytes[i] == `/` {
			i++
			t_start := i
			for i < n && xml_bytes[i] != `>` && xml_bytes[i] != ` ` && xml_bytes[i] != `\t` {
				i++
			}
			tag := unsafe { tos(&u8(xml_bytes.data) + t_start, i - t_start) }
			for i < n && xml_bytes[i] != `>` {
				i++
			}
			if i < n {
				i++
			}
			if tag == 'page' && in_page {
				doc.pages << cur_page
				in_page = false
			} else if tag == 'layer' {
				skip_layer = false
			}
			continue
		}

		// Opening tag <name ...>
		t_start := i
		for i < n && xml_bytes[i] != ` ` && xml_bytes[i] != `\t` && xml_bytes[i] != `\n`
			&& xml_bytes[i] != `\r` && xml_bytes[i] != `>` && xml_bytes[i] != `/` {
			i++
		}
		tag := unsafe { tos(&u8(xml_bytes.data) + t_start, i - t_start) }
		attr_start := i

		// Find end of tag '>' (respecting quotes)
		mut in_q := u8(0)
		for i < n {
			c := xml_bytes[i]
			if in_q != 0 {
				if c == in_q {
					in_q = 0
				}
			} else if c == `"` || c == `'` {
				in_q = c
			} else if c == `>` {
				break
			}
			i++
		}
		tag_end := i
		self_closing := tag_end > attr_start && xml_bytes[tag_end - 1] == `/`
		if i < n {
			i++ // skip '>'
		}

		if tag == 'page' {
			attrs := parse_xml_attrs(xml_bytes, attr_start, tag_end)
			w_s, _ := find_xml_attr(attrs, 'width')
			h_s, _ := find_xml_attr(attrs, 'height')
			w_pt := fast_parse_f64_str(w_s, 595.28)
			h_pt := fast_parse_f64_str(h_s, 841.89)
			cur_w_pt = w_pt
			if doc.pages.len == 0 && !in_page {
				w_mm := f32(w_pt / 72.0 * mm_per_inch)
				h_mm := f32(h_pt / 72.0 * mm_per_inch)
				doc.style.size_name, doc.style.width_mm, doc.style.height_mm = match_page_size(w_mm,
					h_mm)
			}
			cur_page = Page{
				uuid:     gen_braced_uuid()
				width_u:  f32(w_pt * u_per_pt)
				height_u: f32(h_pt * u_per_pt)
				strokes:  []Stroke{cap: 128}
			}
			in_page = true
			skip_layer = false
		} else if tag == 'background' && in_page && !got_first_bg {
			got_first_bg = true
			attrs := parse_xml_attrs(xml_bytes, attr_start, tag_end)
			bg_type, _ := find_xml_attr(attrs, 'type')
			if bg_type == 'solid' {
				col_s, has_c := find_xml_attr(attrs, 'color')
				if has_c {
					c := parse_color_xopp(col_s, color_white)
					doc.style.paper_color = fmt_color_rgb(c)
				}
				st_s, has_s := find_xml_attr(attrs, 'style')
				if has_s {
					match st_s {
						'plain' {
							doc.style.paper_type = .blank
							doc.style.show_margin = false
						}
						'ruled' {
							doc.style.paper_type = .ruled
							doc.style.show_margin = false
						}
						'lined' {
							doc.style.paper_type = .ruled
							doc.style.show_margin = true
						}
						'graph' {
							doc.style.paper_type = .grid
							doc.style.show_margin = false
						}
						'dotted' {
							doc.style.paper_type = .dotted
							doc.style.show_margin = false
						}
						else {}
					}
				}
			}
		} else if tag == 'layer' && in_page {
			attrs := parse_xml_attrs(xml_bytes, attr_start, tag_end)
			lname, _ := find_xml_attr(attrs, 'name')
			if lname == 'Ruling' {
				doc.style.paper_type = .ruled
				skip_layer = true
			} else {
				skip_layer = false
			}
		} else if tag == 'stroke' && in_page && !self_closing {
			content_start := i
			for i < n && xml_bytes[i] != `<` {
				i++
			}
			content_end := i
			if !skip_layer {
				attrs := parse_xml_attrs(xml_bytes, attr_start, tag_end)
				tool, _ := find_xml_attr(attrs, 'tool')
				col_s, _ := find_xml_attr(attrs, 'color')
				w_s, _ := find_xml_attr(attrs, 'width')
				mut col := parse_color_xopp(col_s, color_black)
				is_hl := tool == 'highlighter' || col.a < 255
				if tool == 'highlighter' && col.a == 255 {
					col.a = 120
				}
				w_pt_val := fast_parse_f64_str(w_s, 1.4)
				w_u := w_pt_val * u_per_pt
				est_pts := (content_end - content_start) / 14 + 2
				mut pts := []Point{cap: est_pts}
				mut p := content_start
				for p < content_end {
					for p < content_end
						&& (xml_bytes[p] == ` ` || xml_bytes[p] == `\t` || xml_bytes[p] == `\n`
						|| xml_bytes[p] == `\r`) {
						p++
					}
					if p >= content_end {
						break
					}
					px, p1, ok1 := fast_parse_f64_at(xml_bytes.data, content_end, p)
					if !ok1 {
						break
					}
					p = p1
					for p < content_end
						&& (xml_bytes[p] == ` ` || xml_bytes[p] == `\t` || xml_bytes[p] == `\n`
						|| xml_bytes[p] == `\r`) {
						p++
					}
					if p >= content_end {
						break
					}
					py, p2, ok2 := fast_parse_f64_at(xml_bytes.data, content_end, p)
					if !ok2 {
						break
					}
					p = p2
					pts << Point{f32(px * u_per_pt), f32(py * u_per_pt)}
				}
				if pts.len > 0 {
					sid++
					cur_page.strokes << Stroke{
						color:          col
						width:          f32(if w_u > 0.3 { w_u } else { 0.3 })
						points:         pts
						stroke_id:      sid
						is_highlighter: is_hl
					}
				}
			}
		} else if tag == 'image' && in_page && !self_closing {
			content_start := i
			for i < n && xml_bytes[i] != `<` {
				i++
			}
			content_end := i
			if !skip_layer && content_end > content_start {
				attrs := parse_xml_attrs(xml_bytes, attr_start, tag_end)
				left_s, _ := find_xml_attr(attrs, 'left')
				top_s, _ := find_xml_attr(attrs, 'top')
				right_s, _ := find_xml_attr(attrs, 'right')
				bottom_s, _ := find_xml_attr(attrs, 'bottom')
				left := fast_parse_f64_str(left_s, 0)
				top := fast_parse_f64_str(top_s, 0)
				right := fast_parse_f64_str(right_s, 0)
				bottom := fast_parse_f64_str(bottom_s, 0)
				decoded := fast_base64_decode(unsafe { &u8(xml_bytes.data) + content_start },
					content_end - content_start)
				if decoded.len > 0 {
					img_name := '${gen_braced_uuid()}.png'
					doc.images[img_name] = decoded
					rw := (right - left) * u_per_pt
					rh := (bottom - top) * u_per_pt
					cur_page.images << ImageItem{
						name:     img_name
						x:        f32(left * u_per_pt)
						y:        f32(top * u_per_pt)
						w:        f32(if rw > 1.0 { rw } else { 1.0 })
						h:        f32(if rh > 1.0 { rh } else { 1.0 })
						extra_f4: 360.0
					}
				}
			}
		} else if tag == 'text' && in_page && !self_closing {
			content_start := i
			for i < n && xml_bytes[i] != `<` {
				i++
			}
			content_end := i
			if !skip_layer && content_end > content_start {
				attrs := parse_xml_attrs(xml_bytes, attr_start, tag_end)
				xs, _ := find_xml_attr(attrs, 'x')
				ys, _ := find_xml_attr(attrs, 'y')
				szs, _ := find_xml_attr(attrs, 'size')
				fnm, _ := find_xml_attr(attrs, 'font')
				cols, _ := find_xml_attr(attrs, 'color')
				x_pt := fast_parse_f64_str(xs, 0)
				y_pt := fast_parse_f64_str(ys, 0)
				f_sz := fast_parse_f64_str(szs, 12)
				raw_txt := xml_bytes[content_start..content_end].bytestr()
				txt := xml_unescape(raw_txt).trim_space()
				if txt.len > 0 {
					h_pt := if f_sz * 2.0 > 20.0 { f_sz * 2.0 } else { 20.0 }
					cur_page.texts << TextBox{
						x:           f32(x_pt * u_per_pt)
						y:           f32(y_pt * u_per_pt)
						w:           f32((cur_w_pt - x_pt) * u_per_pt)
						h:           f32(h_pt * u_per_pt)
						text:        txt
						font_family: if fnm.len > 0 { fnm.clone() } else { 'Sans' }
						font_size:   f32(f_sz)
						font_weight: 400
						color:       parse_color_xopp(cols, color_black)
					}
				}
			}
		}
	}
	if in_page {
		doc.pages << cur_page
	}

	return doc, doc.pages.len > 0
}

// =====================================================================
// XOURNAL++ (.xopp) FAST WRITER
// =====================================================================

@[direct_array_access]
fn write_xopp_stroke(mut sb []u8, tool string, col ColorRGBA, width_pt f64, cap string, pts []Point) {
	if pts.len == 0 {
		return
	}
	buf_push_str(mut sb, '<stroke tool="')
	buf_push_str(mut sb, tool)
	buf_push_str(mut sb, '" color="')
	buf_push_color_xopp(mut sb, col)
	buf_push_str(mut sb, '" width="')
	buf_push_f64_3(mut sb, if width_pt > 0.3 { width_pt } else { 0.3 })
	buf_push_str(mut sb, '" capStyle="')
	buf_push_str(mut sb, cap)
	buf_push_str(mut sb, '">')
	for i := 0; i < pts.len; i++ {
		if i > 0 {
			sb << ` `
		}
		buf_push_f64_3(mut sb, f64(pts[i].x) * pt_per_u)
		sb << ` `
		buf_push_f64_3(mut sb, f64(pts[i].y) * pt_per_u)
	}
	if pts.len == 1 {
		sb << ` `
		buf_push_f64_3(mut sb, f64(pts[0].x) * pt_per_u)
		sb << ` `
		buf_push_f64_3(mut sb, f64(pts[0].y) * pt_per_u)
	}
	buf_push_str(mut sb, '</stroke>\n')
}

fn export_xopp(doc &Document, out_path string, ruling_mode string, dark_override bool, light_override bool) bool {
	if doc.pages.len == 0 {
		return false
	}

	paper_col, rule_col, margin_col, is_dark := resolve_paper_colors(doc.style, dark_override,
		light_override)

	// Pre-estimate XML buffer size
	mut est := 4096
	for pg in doc.pages {
		for sk in pg.strokes {
			est += sk.points.len * 18 + 96
		}
		est += pg.shapes.len * 256 + pg.texts.len * 128
	}
	mut sb := []u8{cap: est}
	buf_push_str(mut sb, '<?xml version="1.0" standalone="no"?>\n')
	buf_push_str(mut sb, '<xournal creator="rawstroke" fileversion="4">\n')
	buf_push_str(mut sb, '<title>')
	buf_push_xml_escaped(mut sb, if doc.title.len > 0 { doc.title } else { 'Note' })
	buf_push_str(mut sb, '</title>\n')

	for i in 0 .. doc.pages.len {
		pg := &doc.pages[i]
		w_u, h_u := page_size_u(doc, i)
		pw_pt := w_u * pt_per_u
		ph_pt := h_u * pt_per_u
		geo := compute_ruling(doc.style, w_u, h_u)

		buf_push_str(mut sb, '<page width="')
		buf_push_f64_6(mut sb, pw_pt)
		buf_push_str(mut sb, '" height="')
		buf_push_f64_6(mut sb, ph_pt)
		buf_push_str(mut sb, '">\n')

		if ruling_mode == 'native' {
			style_name := match doc.style.paper_type {
				.blank { 'plain' }
				.grid { 'graph' }
				.dotted { 'dotted' }
				.ruled { if geo.has_margin { 'lined' } else { 'ruled' } }
			}
			buf_push_str(mut sb, '<background type="solid" color="')
			buf_push_color_xopp(mut sb, paper_col)
			buf_push_str(mut sb, '" style="')
			buf_push_str(mut sb, style_name)
			buf_push_str(mut sb, '"/>\n')
		} else {
			buf_push_str(mut sb, '<background type="solid" color="')
			buf_push_color_xopp(mut sb, paper_col)
			buf_push_str(mut sb, '" style="plain"/>\n')
			if geo.h_lines.len > 0 || geo.v_lines.len > 0 || geo.dot_rows.len > 0 || geo.has_margin {
				buf_push_str(mut sb, '<layer name="Ruling">\n')
				for y in geo.h_lines {
					pts := [Point{0, f32(y)}, Point{f32(w_u), f32(y)}]
					write_xopp_stroke(mut sb, 'pen', rule_col, 1.0 * pt_per_u, 'butt', pts)
				}
				for x in geo.v_lines {
					pts := [Point{f32(x), 0}, Point{f32(x), f32(h_u)}]
					write_xopp_stroke(mut sb, 'pen', rule_col, 1.0 * pt_per_u, 'butt', pts)
				}
				for y in geo.dot_rows {
					for x in geo.dot_cols {
						pts := [Point{f32(x), f32(y)}, Point{f32(x), f32(y)}]
						write_xopp_stroke(mut sb, 'pen', rule_col, 2.4 * pt_per_u, 'round', pts)
					}
				}
				if geo.has_margin {
					pts := [Point{f32(geo.margin_x), 0}, Point{f32(geo.margin_x), f32(h_u)}]
					write_xopp_stroke(mut sb, 'pen', margin_col, 1.6 * pt_per_u, 'butt', pts)
				}
				buf_push_str(mut sb, '</layer>\n')
			}
		}

		buf_push_str(mut sb, '<layer>\n')

		for im in pg.images {
			data := doc.images[im.name] or { continue }
			if data.len == 0 {
				continue
			}
			buf_push_str(mut sb, '<image left="')
			buf_push_f64_3(mut sb, f64(im.x) * pt_per_u)
			buf_push_str(mut sb, '" top="')
			buf_push_f64_3(mut sb, f64(im.y) * pt_per_u)
			buf_push_str(mut sb, '" right="')
			buf_push_f64_3(mut sb, f64(im.x + im.w) * pt_per_u)
			buf_push_str(mut sb, '" bottom="')
			buf_push_f64_3(mut sb, f64(im.y + im.h) * pt_per_u)
			buf_push_str(mut sb, '">')
			buf_push_base64(mut sb, data)
			buf_push_str(mut sb, '</image>\n')
		}

		for sk in pg.strokes {
			if sk.points.len == 0 {
				continue
			}
			col := adapt_ink_color(sk.color, is_dark, light_override)
			tool := if sk.is_highlighter || col.a < 255 { 'highlighter' } else { 'pen' }
			write_xopp_stroke(mut sb, tool, col, f64(sk.width) * pt_per_u, 'round', sk.points)
		}

		for sh in pg.shapes {
			col := adapt_ink_color(sh.color, is_dark, light_override)
			lw := f64(sh.width) * pt_per_u
			match sh.kind {
				.line {
					write_xopp_stroke(mut sb, 'pen', col, lw, 'round', [sh.p0, sh.p1])
				}
				.arrow {
					write_xopp_stroke(mut sb, 'pen', col, lw, 'round', [sh.p0, sh.p1])
					ang := math.atan2(f64(sh.p1.y - sh.p0.y), f64(sh.p1.x - sh.p0.x))
					h2 := f64(sh.width) * 4.5
					head := if h2 > 8.0 { h2 } else { 8.0 }
					spread := 0.45
					head_pts := [
						Point{f32(f64(sh.p1.x) - head * math.cos(ang - spread)), f32(f64(sh.p1.y) - head * math.sin(ang - spread))},
						sh.p1,
						Point{f32(f64(sh.p1.x) - head * math.cos(ang + spread)), f32(f64(sh.p1.y) - head * math.sin(ang + spread))},
					]
					write_xopp_stroke(mut sb, 'pen', col, lw, 'round', head_pts)
				}
				.ellipse {
					pts := sample_ellipse_points(sh.x, sh.y, sh.w, sh.h, sh.rotation, 48)
					write_xopp_stroke(mut sb, 'pen', col, lw, 'round', pts)
				}
				.rectangle {
					pts := sample_rect_points(sh.x, sh.y, sh.w, sh.h)
					write_xopp_stroke(mut sb, 'pen', col, lw, 'round', pts)
				}
			}
		}

		for tb in pg.texts {
			if tb.text.len == 0 {
				continue
			}
			col := adapt_ink_color(tb.color, is_dark, light_override)
			fam := if tb.font_family.len > 0 { tb.font_family } else { 'Sans' }
			sz := if tb.font_size > 1.0 { tb.font_size } else { f32(14.0) }
			buf_push_str(mut sb, '<text font="')
			buf_push_xml_escaped(mut sb, fam)
			buf_push_str(mut sb, '" size="')
			buf_push_f64_2(mut sb, f64(sz))
			buf_push_str(mut sb, '" x="')
			buf_push_f64_3(mut sb, f64(tb.x) * pt_per_u)
			buf_push_str(mut sb, '" y="')
			buf_push_f64_3(mut sb, f64(tb.y) * pt_per_u)
			buf_push_str(mut sb, '" color="')
			buf_push_color_xopp(mut sb, col)
			buf_push_str(mut sb, '">')
			buf_push_xml_escaped(mut sb, tb.text)
			buf_push_str(mut sb, '</text>\n')
		}

		buf_push_str(mut sb, '</layer>\n</page>\n')
	}
	buf_push_str(mut sb, '</xournal>\n')

	gz, gok := gzip_compress(sb)
	if !gok {
		return false
	}
	os.write_file_array(out_path, gz) or { return false }
	return true
}
