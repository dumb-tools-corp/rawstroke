module main

import os
import rand
import time

// =====================================================================
// SCRIVANO (.scrvn) READER
// =====================================================================

@[inline]
fn parse_style_msg(parent &PbReader, field PbField) (ColorRGBA, f32) {
	mut col := color_black
	mut width := f32(1.97755)
	mut r := pb_reader_sub(parent, field)
	for {
		f, ok := r.next()
		if !ok {
			break
		}
		if f.num == 1 && f.wtype == .bytes {
			col = parse_color_argb(pb_field_str_view(&r, f), color_black)
		} else if f.num == 2 && f.wtype == .fixed32 {
			width = f.v_f32
		}
	}
	return col, width
}

@[inline]
fn parse_point_msg(parent &PbReader, field PbField) Point {
	mut pt := Point{}
	mut r := pb_reader_sub(parent, field)
	for {
		f, ok := r.next()
		if !ok {
			break
		}
		if f.num == 1 && f.wtype == .fixed32 {
			pt.x = f.v_f32
		} else if f.num == 2 && f.wtype == .fixed32 {
			pt.y = f.v_f32
		}
	}
	return pt
}

@[inline]
fn parse_rect_msg(parent &PbReader, field PbField) (f32, f32, f32, f32) {
	mut x := f32(0)
	mut y := f32(0)
	mut w := f32(0)
	mut h := f32(0)
	mut r := pb_reader_sub(parent, field)
	for {
		f, ok := r.next()
		if !ok {
			break
		}
		if f.wtype != .fixed32 {
			continue
		}
		match f.num {
			1 { x = f.v_f32 }
			2 { y = f.v_f32 }
			3 { w = f.v_f32 }
			4 { h = f.v_f32 }
			else {}
		}
	}
	return x, y, w, h
}

@[direct_array_access]
fn parse_stroke_msg(parent &PbReader, field PbField) Stroke {
	// Estimate points: each point message is 12 bytes
	est_pts := if field.v_len > 32 { field.v_len / 12 } else { 4 }
	mut st := Stroke{
		color:  color_black
		width:  1.97755
		points: []Point{cap: est_pts}
	}
	mut r := pb_reader_sub(parent, field)
	for {
		f, ok := r.next()
		if !ok {
			break
		}
		if f.num == 1 && f.wtype == .bytes {
			st.points << parse_point_msg(&r, f)
		} else if f.num == 2 && f.wtype == .bytes {
			st.color, st.width = parse_style_msg(&r, f)
		} else if f.num == 3 && f.wtype == .varint {
			st.timestamp = i64(f.v_u64)
		} else if f.num == 4 && f.wtype == .varint {
			st.stroke_id = i64(f.v_u64)
		}
	}
	st.is_highlighter = st.color.a < 255
	return st
}

fn parse_image_msg(parent &PbReader, field PbField, known &map[string][]u8) (ImageItem, bool) {
	mut item := ImageItem{
		extra_f4: 360.0
	}
	mut found_name := false
	mut r := pb_reader_sub(parent, field)
	for {
		f, ok := r.next()
		if !ok {
			break
		}
		if f.num == 1 && f.wtype == .bytes {
			raw_u := pb_field_str_view(&r, f).trim_string_right('.png')
			cand := '${raw_u}.png'
			if cand in known {
				item.name = cand
				found_name = true
			}
		} else if f.num == 2 && f.wtype == .bytes {
			item.x, item.y, item.w, item.h = parse_rect_msg(&r, f)
		} else if f.num == 3 && f.wtype == .varint {
			item.timestamp = i64(f.v_u64)
		} else if f.num == 4 && f.wtype == .fixed32 {
			item.extra_f4 = f.v_f32
		}
	}
	return item, found_name
}

fn parse_shape_msg(parent &PbReader, field PbField) (Shape, bool) {
	mut sh := Shape{
		kind:     .line
		color:    color_black
		width:    1.97755
		rotation: 0.0
	}
	mut has_geom := false
	mut kind_raw := u64(0)
	mut r := pb_reader_sub(parent, field)
	for {
		f, ok := r.next()
		if !ok {
			break
		}
		if f.num == 1 && f.wtype == .bytes {
			sh.color, sh.width = parse_style_msg(&r, f)
		} else if f.num == 2 && f.wtype == .varint {
			sh.timestamp = i64(f.v_u64)
		} else if f.num == 3 && f.wtype == .varint {
			kind_raw = f.v_u64
		} else if (f.num == 4 || f.num == 6) && f.wtype == .bytes {
			mut pr := pb_reader_sub(&r, f)
			mut pts := []Point{cap: 4}
			for {
				pf, pok := pr.next()
				if !pok {
					break
				}
				if pf.num == 1 && pf.wtype == .bytes {
					pts << parse_point_msg(&pr, pf)
				}
			}
			if pts.len >= 2 {
				sh.p0 = pts[0]
				sh.p1 = pts[pts.len - 1]
				sh.kind = if f.num == 6 || kind_raw == 2 { ShapeKind.arrow } else { ShapeKind.line }
				has_geom = true
			}
		} else if f.num == 5 && f.wtype == .bytes {
			mut er := pb_reader_sub(&r, f)
			for {
				ef, eok := er.next()
				if !eok {
					break
				}
				if ef.num == 1 && ef.wtype == .bytes {
					sh.x, sh.y, sh.w, sh.h = parse_rect_msg(&er, ef)
					sh.kind = .ellipse
					has_geom = true
				} else if ef.num == 2 && ef.wtype == .fixed32 {
					sh.rotation = ef.v_f32
				}
			}
		}
	}
	return sh, has_geom
}

fn extract_textbox_runs(parent &PbReader, field PbField, mut sb []u8, depth int) {
	if depth > 6 || field.v_len == 0 {
		return
	}
	mut r := pb_reader_sub(parent, field)
	for {
		f, ok := r.next()
		if !ok {
			break
		}
		if f.num == 1 && f.wtype == .bytes {
			if depth == 3 {
				if f.v_len > 0 {
					unsafe {
						sb.push_many(r.data + f.v_start, f.v_len)
					}
				}
			} else {
				if depth == 0 && sb.len > 0 {
					sb << `\n`
				}
				extract_textbox_runs(&r, f, mut sb, depth + 1)
			}
		}
	}
}

fn parse_textbox_msg(parent &PbReader, field PbField) (TextBox, bool) {
	mut tb := TextBox{
		font_family: 'Sans'
		font_size:   14.0
		font_weight: 400
		color:       color_black
	}
	mut sb := []u8{cap: 64}
	mut r := pb_reader_sub(parent, field)
	for {
		f, ok := r.next()
		if !ok {
			break
		}
		if f.num == 1 && f.wtype == .bytes {
			tb.x, tb.y, tb.w, tb.h = parse_rect_msg(&r, f)
		} else if f.num == 3 && f.wtype == .varint {
			tb.timestamp = i64(f.v_u64)
		} else if f.num == 4 && f.wtype == .bytes {
			mut fr := pb_reader_sub(&r, f)
			for {
				ff, fok := fr.next()
				if !fok {
					break
				}
				if ff.num == 1 && ff.wtype == .bytes {
					tb.font_family = pb_field_str(&fr, ff)
				} else if ff.num == 2 && ff.wtype == .fixed32 {
					if ff.v_f32 > 1.0 {
						tb.font_size = ff.v_f32
					}
				} else if ff.num == 4 && ff.wtype == .varint {
					tb.font_weight = int(ff.v_u64)
				} else if ff.num == 5 && ff.wtype == .varint {
					tb.italic = ff.v_u64 != 0
				}
			}
		} else if f.num == 5 && f.wtype == .bytes {
			extract_textbox_runs(&r, f, mut sb, 0)
		}
	}
	txt := sb.bytestr().trim_space()
	if txt.len == 0 {
		return tb, false
	}
	tb.text = txt
	return tb, true
}

fn parse_page_size_msg(parent &PbReader, field PbField, mut st PaperStyle) {
	mut r := pb_reader_sub(parent, field)
	for {
		f, ok := r.next()
		if !ok {
			break
		}
		if f.num == 1 && f.wtype == .bytes {
			st.size_name = pb_field_str(&r, f)
		} else if f.num == 2 && f.wtype == .fixed32 {
			st.width_mm = f.v_f32
		} else if f.num == 3 && f.wtype == .fixed32 {
			st.height_mm = f.v_f32
		}
	}
}

fn parse_documentinfo(raw []u8) (string, PaperStyle) {
	mut title := 'Note'
	mut st := default_paper_style()
	st.show_margin = false
	mut r := pb_reader(raw)
	for {
		f, ok := r.next()
		if !ok {
			break
		}
		if f.num == 1 && f.wtype == .bytes {
			title = pb_field_str(&r, f)
		} else if f.num == 7 && f.wtype == .bytes {
			mut sr := pb_reader_sub(&r, f)
			for {
				sf, sok := sr.next()
				if !sok {
					break
				}
				if sf.num == 1000 && sf.wtype == .bytes {
					mut br := pb_reader_sub(&sr, sf)
					for {
						bf, bok := br.next()
						if !bok {
							break
						}
						if bf.num == 1 && bf.wtype == .varint {
							st.paper_type = unsafe { PaperType(clamp_int(int(bf.v_u64), 0, 3)) }
						} else if bf.num == 2 && bf.wtype == .fixed32 {
							st.x_spacing_mm = bf.v_f32
						} else if bf.num == 3 && bf.wtype == .fixed32 {
							st.y_spacing_mm = bf.v_f32
						} else if bf.num == 4 && bf.wtype == .bytes {
							st.rule_color = pb_field_str(&br, bf)
						} else if bf.num == 5 && bf.wtype == .bytes {
							st.paper_color = pb_field_str(&br, bf)
						} else if bf.num == 6 && bf.wtype == .varint {
							st.show_margin = bf.v_u64 != 0
						} else if bf.num == 7 && bf.wtype == .fixed32 {
							st.margin_mm = bf.v_f32
						} else if bf.num == 8 && bf.wtype == .bytes {
							if bf.v_len > 0 && unsafe { br.data[bf.v_start] == `#` } {
								st.margin_color = pb_field_str(&br, bf)
							} else {
								parse_page_size_msg(&br, bf, mut st)
							}
						}
					}
				}
			}
		} else if f.num == 8 && f.wtype == .bytes {
			parse_page_size_msg(&r, f, mut st)
		}
	}
	if !st.show_margin && st.margin_mm > 0.0 && st.paper_color.to_lower() == 'black' {
		st.show_margin = true
	}
	return title, st
}

struct PageInfoEntry {
mut:
	idx int
	uid string
}

fn parse_scrvn_page_order(za &ZipArchive) []PageInfoEntry {
	mut order := []PageInfoEntry{cap: 16}
	pil, has_pil := za.read_entry('pages/pageinfolist')
	if !has_pil {
		return order
	}
	mut pr := pb_reader(pil)
	for {
		f, ok := pr.next()
		if !ok {
			break
		}
		if f.wtype != .bytes {
			continue
		}
		mut entry := PageInfoEntry{
			idx: order.len
		}
		mut er := pb_reader_sub(&pr, f)
		for {
			ef, eok := er.next()
			if !eok {
				break
			}
			if ef.num == 1 && ef.wtype == .varint {
				entry.idx = int(ef.v_u64)
			} else if ef.num == 2 && ef.wtype == .bytes {
				entry.uid = pb_field_str(&er, ef)
			}
		}
		if entry.uid.len > 0 {
			order << entry
		}
	}
	order.sort(a.idx < b.idx)
	return order
}

fn parse_scrvn_page_data(uid string, raw []u8, images &map[string][]u8) Page {
	mut pg := Page{
		uuid: uid
	}
	mut r := pb_reader(raw)
	for {
		f, ok := r.next()
		if !ok {
			break
		}
		if f.wtype != .bytes {
			continue
		}
		match f.num {
			1 {
				st := parse_stroke_msg(&r, f)
				if st.points.len > 0 {
					pg.strokes << st
				}
			}
			2 {
				img, iok := parse_image_msg(&r, f, images)
				if iok {
					pg.images << img
				}
			}
			3 {
				sh, sok := parse_shape_msg(&r, f)
				if sok {
					pg.shapes << sh
				}
			}
			4 {
				tb, tok := parse_textbox_msg(&r, f)
				if tok {
					pg.texts << tb
				}
			}
			else {}
		}
	}
	return pg
}

fn file_stem(path string) string {
	base := os.file_name(path)
	ext := os.file_ext(base)
	if ext.len > 0 && base.len > ext.len {
		return base[..base.len - ext.len]
	}
	return base
}

fn read_scrvn(path string) (Document, bool) {
	mut doc := Document{
		title: file_stem(path)
		style: default_paper_style()
	}

	za, zok := zip_open_file(path)
	if !zok {
		return doc, false
	}

	// Collect ONLY embedded images under images/*.png (skips thumbnail.png & thumbnail_dark.png!)
	for name, _ in za.entries {
		low := name.to_lower()
		if low.starts_with('images/') && low.ends_with('.png') {
			data, ok := za.read_entry(name)
			if ok {
				base := os.file_name(name)
				doc.images[base] = data
			}
		}
	}

	di, has_di := za.read_entry('documentinfo')
	if has_di {
		doc.title, doc.style = parse_documentinfo(di)
	}

	order := parse_scrvn_page_order(&za)
	doc.pages = []Page{cap: order.len}

	for entry in order {
		key := 'pages/${entry.uid}'
		raw, has_pg := za.read_entry(key)
		if !has_pg {
			doc.warnings << 'missing page ${entry.uid}'
			continue
		}
		doc.pages << parse_scrvn_page_data(entry.uid, raw, &doc.images)
	}

	// Trim trailing empty scratch pages
	for doc.pages.len > 1 {
		last := doc.pages[doc.pages.len - 1]
		if last.strokes.len == 0 && last.shapes.len == 0 && last.texts.len == 0
			&& last.images.len == 0 {
			doc.pages.pop()
		} else {
			break
		}
	}
	return doc, true
}

// Fast single-page loader for `render -p N` on .scrvn: only decompresses & parses page N!
fn read_scrvn_single_page(path string, target_idx int) (Document, int, bool) {
	mut doc := Document{
		title: file_stem(path)
		style: default_paper_style()
	}
	za, zok := zip_open_file(path)
	if !zok {
		return doc, 0, false
	}
	di, has_di := za.read_entry('documentinfo')
	if has_di {
		doc.title, doc.style = parse_documentinfo(di)
	}
	order := parse_scrvn_page_order(&za)
	if target_idx < 0 || target_idx >= order.len {
		return doc, order.len, false
	}
	for name, _ in za.entries {
		low := name.to_lower()
		if low.starts_with('images/') && low.ends_with('.png') {
			data, ok := za.read_entry(name)
			if ok {
				doc.images[os.file_name(name)] = data
			}
		}
	}
	entry := order[target_idx]
	raw, has_pg := za.read_entry('pages/${entry.uid}')
	if !has_pg {
		return doc, order.len, false
	}
	doc.pages << parse_scrvn_page_data(entry.uid, raw, &doc.images)
	return doc, order.len, true
}

struct ScrvnInfoSummary {
mut:
	title     string
	pages     int
	strokes   int
	shapes    int
	texts     int
	images    int
	width_mm  f32
	height_mm f32
}

// Ultra-fast `info` for .scrvn: skips all image/thumbnail decompression and skips parsing stroke points!
fn read_scrvn_info_fast(path string) (ScrvnInfoSummary, bool) {
	mut res := ScrvnInfoSummary{
		title: file_stem(path)
	}
	za, zok := zip_open_file(path)
	if !zok {
		return res, false
	}
	mut st := default_paper_style()
	di, has_di := za.read_entry('documentinfo')
	if has_di {
		res.title, st = parse_documentinfo(di)
	}
	res.width_mm = st.width_mm
	res.height_mm = st.height_mm

	order := parse_scrvn_page_order(&za)
	mut known_imgs := map[string]bool{}
	for name, _ in za.entries {
		low := name.to_lower()
		if low.starts_with('images/') && low.ends_with('.png') {
			known_imgs[os.file_name(name)] = true
		}
	}

	mut page_counts := [][4]int{cap: order.len}
	for entry in order {
		raw, has_pg := za.read_entry('pages/${entry.uid}')
		if !has_pg {
			continue
		}
		mut c := [4]int{} // strokes, images, shapes, texts
		mut r := pb_reader(raw)
		for {
			f, ok := r.next()
			if !ok {
				break
			}
			if f.wtype != .bytes {
				continue
			}
			match f.num {
				1 {
					if f.v_len > 0 {
						c[0]++
					}
				}
				2 {
					if known_imgs.len > 0 {
						c[1]++
					}
				}
				3 {
					c[2]++
				}
				4 {
					_, tok := parse_textbox_msg(&r, f)
					if tok {
						c[3]++
					}
				}
				else {}
			}
		}
		page_counts << c
	}
	// Trim trailing empty pages
	for page_counts.len > 1 {
		last := page_counts[page_counts.len - 1]
		if last[0] == 0 && last[1] == 0 && last[2] == 0 && last[3] == 0 {
			page_counts.pop()
		} else {
			break
		}
	}
	res.pages = page_counts.len
	for c in page_counts {
		res.strokes += c[0]
		res.images += c[1]
		res.shapes += c[2]
		res.texts += c[3]
	}
	return res, true
}

// Ultra-fast `text` for .scrvn: skips images, thumbnails, strokes, and shapes completely!
fn read_scrvn_text_fast(path string) ([][]string, bool) {
	za, zok := zip_open_file(path)
	if !zok {
		return [][]string{}, false
	}
	order := parse_scrvn_page_order(&za)
	mut pages_txt := [][]string{cap: order.len}
	mut page_has_content := []bool{cap: order.len}

	for entry in order {
		raw, has_pg := za.read_entry('pages/${entry.uid}')
		if !has_pg {
			continue
		}
		mut txts := []string{}
		mut any_item := false
		mut r := pb_reader(raw)
		for {
			f, ok := r.next()
			if !ok {
				break
			}
			if f.wtype != .bytes {
				continue
			}
			if f.num == 4 {
				tb, tok := parse_textbox_msg(&r, f)
				if tok {
					txts << tb.text
					any_item = true
				}
			} else if f.num == 1 || f.num == 2 || f.num == 3 {
				any_item = true
			}
		}
		pages_txt << txts
		page_has_content << any_item
	}
	for pages_txt.len > 1 && !page_has_content[page_has_content.len - 1] {
		pages_txt.pop()
		page_has_content.pop()
	}
	return pages_txt, true
}

// =====================================================================
// SCRIVANO (.scrvn) WRITER
// =====================================================================

fn gen_braced_uuid() string {
	mut b := [16]u8{}
	r0 := rand.u64()
	r1 := rand.u64()
	for i in 0 .. 8 {
		b[i] = u8((r0 >> u64(i * 8)) & 0xff)
		b[8 + i] = u8((r1 >> u64(i * 8)) & 0xff)
	}
	b[6] = (b[6] & 0x0f) | 0x40
	b[8] = (b[8] & 0x3f) | 0x80
	mut out := []u8{cap: 38}
	out << `{`
	for i in 0 .. 16 {
		if i == 4 || i == 6 || i == 8 || i == 10 {
			out << `-`
		}
		buf_push_hex_byte_lower(mut out, b[i])
	}
	out << `}`
	return out.bytestr()
}

@[inline]
fn now_ms() u64 {
	return u64(time.now().unix_milli())
}

fn build_style_pb(col ColorRGBA, width f32) []u8 {
	mut w := pb_writer_make(32)
	w.write_string(1, fmt_color_argb(col))
	w.write_f32(2, width)
	w.write_varint(5, 0)
	w.write_f32(8, 0.5)
	return w.buf
}

fn build_documentinfo_pb(doc &Document, ts u64) []u8 {
	s := doc.style
	mut sz := pb_writer_make(32)
	sz.write_string(1, if s.size_name.len > 0 { s.size_name } else { 'A4' })
	sz.write_f32(2, if s.width_mm > 1.0 { s.width_mm } else { f32(210.0) })
	sz.write_f32(3, if s.height_mm > 1.0 { s.height_mm } else { f32(297.0) })

	mut bg := pb_writer_make(96)
	bg.write_varint(1, u64(int(s.paper_type)))
	bg.write_f32(2, s.x_spacing_mm)
	bg.write_f32(3, s.y_spacing_mm)
	bg.write_string(4, s.rule_color.to_lower())
	bg.write_string(5, s.paper_color.to_lower())
	bg.write_varint(6, if s.show_margin { u64(1) } else { u64(0) })
	bg.write_f32(7, s.margin_mm)
	bg.write_string(8, s.margin_color.to_lower())

	mut f7 := pb_writer_make(128)
	f7.write_varint(1, 1)
	f7.write_bytes(1000, bg.buf)

	n := u64(if doc.pages.len > 1 { doc.pages.len } else { 1 })
	mut w := pb_writer_make(256)
	w.write_string(1, if doc.title.len > 0 { doc.title } else { 'Note' })
	w.write_varint(4, ts)
	w.write_varint(5, if n - 1 < 3 { n - 1 } else { u64(3) })
	w.write_varint(6, n)
	w.write_bytes(7, f7.buf)
	w.write_bytes(8, sz.buf)
	return w.buf
}

@[direct_array_access]
fn serialize_stroke_pb(st &Stroke, sid i64, default_ts u64) []u8 {
	mut w := pb_writer_make(64 + st.points.len * 12)
	for pt in st.points {
		w.write_point_field(1, pt)
	}
	w.write_bytes(2, build_style_pb(st.color, st.width))
	w.write_varint(3, if st.timestamp > 0 { u64(st.timestamp) } else { default_ts })
	w.write_varint(4, if st.stroke_id > 0 { u64(st.stroke_id) } else { u64(sid) })
	w.write_varint(5, 1)
	w.write_varint(6, 1)
	return w.buf
}

fn serialize_image_pb(im &ImageItem, default_ts u64) []u8 {
	mut w := pb_writer_make(96)
	w.write_string(1, im.name.trim_string_right('.png'))
	w.write_rect_field(2, im.x, im.y, im.w, im.h)
	w.write_varint(3, if im.timestamp > 0 { u64(im.timestamp) } else { default_ts })
	w.write_f32(4, if im.extra_f4 != 0 { im.extra_f4 } else { f32(360.0) })
	return w.buf
}

fn serialize_shape_pb(sh &Shape, default_ts u64) []u8 {
	mut w := pb_writer_make(96)
	w.write_bytes(1, build_style_pb(sh.color, sh.width))
	w.write_varint(2, if sh.timestamp > 0 { u64(sh.timestamp) } else { default_ts })
	match sh.kind {
		.line {
			mut ln := pb_writer_make(32)
			ln.write_point_field(1, sh.p0)
			ln.write_point_field(1, sh.p1)
			w.write_bytes(4, ln.buf)
		}
		.polyline {
			pts := shape_path_points(sh)
			mut ln := pb_writer_make(pts.len * 12 + 16)
			for pt in pts {
				ln.write_point_field(1, pt)
			}
			w.write_bytes(4, ln.buf)
		}
		.arrow {
			w.write_varint(3, 2)
			pts := shape_path_points(sh)
			mut ln := pb_writer_make(pts.len * 12 + 16)
			for pt in pts {
				ln.write_point_field(1, pt)
			}
			w.write_bytes(6, ln.buf)
		}
		.ellipse {
			w.write_varint(3, 1)
			mut el := pb_writer_make(32)
			el.write_rect_field(1, sh.x, sh.y, sh.w, sh.h)
			if sh.rotation != 0.0 {
				el.write_f32(2, sh.rotation)
			}
			w.write_bytes(5, el.buf)
		}
		.rectangle, .diamond {
			pts := shape_outline_polygon(sh)
			mut ln := pb_writer_make(pts.len * 12 + 16)
			for pt in pts {
				ln.write_point_field(1, pt)
			}
			w.write_bytes(4, ln.buf)
		}
	}
	return w.buf
}

fn serialize_textbox_pb(tb &TextBox, default_ts u64) []u8 {
	mut w := pb_writer_make(160)
	w.write_rect_field(1, tb.x, tb.y, if tb.w > 1 { tb.w } else { f32(400) }, if tb.h > 1 {
		tb.h
	} else {
		f32(40)
	})
	w.write_varint(3, if tb.timestamp > 0 { u64(tb.timestamp) } else { default_ts })

	mut font := pb_writer_make(48)
	font.write_string(1, if tb.font_family.len > 0 { tb.font_family } else { 'Sans' })
	font.write_f32(2, if tb.font_size > 1 { tb.font_size } else { f32(14.0) })
	font.write_varint(4, u64(if tb.font_weight > 0 { tb.font_weight } else { 400 }))
	font.write_varint(5, if tb.italic { u64(1) } else { u64(0) })
	w.write_bytes(4, font.buf)

	lines := tb.text.split_into_lines()
	mut doc_w := pb_writer_make(128)
	for line in lines {
		mut run_w := pb_writer_make(line.len + 8)
		run_w.write_string(1, line)
		mut blk_w := pb_writer_make(line.len + 16)
		blk_w.write_bytes(1, run_w.buf)
		mut par_w := pb_writer_make(line.len + 24)
		par_w.write_bytes(1, blk_w.buf)
		doc_w.write_bytes(1, par_w.buf)
	}
	w.write_bytes(5, doc_w.buf)
	w.write_bytes(6, []u8{})
	return w.buf
}

fn export_scrvn(mut doc Document, out_path string) bool {
	ts := now_ms()
	mut items := []ZipEntryInput{cap: doc.pages.len + doc.images.len + 4}

	for name, data in doc.images {
		items << ZipEntryInput{
			name: 'images/${name}'
			data: data
		}
	}

	items << ZipEntryInput{
		name: 'documentinfo'
		data: build_documentinfo_pb(&doc, ts)
	}

	mut list_w := pb_writer_make(doc.pages.len * 48)
	mut sid := i64(128)

	for i in 0 .. doc.pages.len {
		if doc.pages[i].uuid.len == 0 {
			doc.pages[i].uuid = gen_braced_uuid()
		}
		pg := &doc.pages[i]
		mut entry_w := pb_writer_make(48)
		if i > 0 {
			entry_w.write_varint(1, u64(i))
		}
		entry_w.write_string(2, pg.uuid)
		list_w.write_bytes(1, entry_w.buf)

		// Estimate page protobuf size to minimize reallocations
		mut est_sz := 1024
		for sk in pg.strokes {
			est_sz += sk.points.len * 12 + 48
		}
		mut pw := pb_writer_make(est_sz)
		for j in 0 .. pg.strokes.len {
			sid++
			pw.write_bytes(1, serialize_stroke_pb(&pg.strokes[j], sid, ts))
		}
		for j in 0 .. pg.images.len {
			if pg.images[j].name in doc.images {
				pw.write_bytes(2, serialize_image_pb(&pg.images[j], ts))
			}
		}
		for j in 0 .. pg.shapes.len {
			sh := &pg.shapes[j]
			if sh.fill_color.a > 0 && sh.fill_style != .none
				&& (sh.kind == .rectangle || sh.kind == .diamond || sh.kind == .ellipse
				|| (sh.kind == .polyline && sh.closed)) {
				poly := shape_outline_polygon(sh)
				spacing := if sh.fill_style == .solid { f64(6.0) } else { f64(10.0) }
				segs := compute_hachure_lines(poly, spacing, -41.0, sh.fill_style == .cross_hatch,
					sh.fill_style == .zigzag)
				for sg in segs {
					sid++
					h_sk := Stroke{
						color:  sh.fill_color
						width:  if sh.width > 1.0 { sh.width * 0.7 } else { f32(1.0) }
						points: [sg[0], sg[1]]
					}
					pw.write_bytes(1, serialize_stroke_pb(&h_sk, sid, ts))
				}
			}
			pw.write_bytes(3, serialize_shape_pb(sh, ts))
		}
		for j in 0 .. pg.texts.len {
			pw.write_bytes(4, serialize_textbox_pb(&pg.texts[j], ts))
		}
		pw.write_string(1000, pg.uuid)
		pw.write_varint(1002, 0)

		items << ZipEntryInput{
			name: 'pages/${pg.uuid}'
			data: pw.buf
		}
	}

	items << ZipEntryInput{
		name: 'pages/pageinfolist'
		data: list_w.buf
	}

	thumb_light, ok1 := render_page_png_bytes(&doc, 0, 400, false, true, false)
	if ok1 {
		items << ZipEntryInput{
			name: 'thumbnail.png'
			data: thumb_light
		}
	}
	thumb_dark, ok2 := render_page_png_bytes(&doc, 0, 400, true, false, false)
	if ok2 {
		items << ZipEntryInput{
			name: 'thumbnail_dark.png'
			data: thumb_dark
		}
	}

	return zip_write_file(out_path, items)
}
