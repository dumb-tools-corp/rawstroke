package scrvn2write

import "core:encoding/uuid"
import "core:fmt"
import "core:math/rand"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:time"

// =====================================================================
// SCRIVANO (.scrvn) READER
// =====================================================================

@(private = "file")
parse_style_msg :: proc(data: []u8) -> (col: ColorRGBA, width: f32) {
	col = COLOR_BLACK
	width = 1.97755
	r := pb_reader(data)
	for f in pb_next(&r) {
		if f.num == 1 && f.wtype == .Bytes {
			col = parse_color_argb(string(f.v_bytes), COLOR_BLACK)
		} else if f.num == 2 && f.wtype == .Fixed32 {
			width = f.v_f32
		}
	}
	return
}

@(private = "file")
parse_point_msg :: proc(data: []u8) -> Point {
	pt: Point
	r := pb_reader(data)
	for f in pb_next(&r) {
		if f.num == 1 && f.wtype == .Fixed32 do pt.x = f.v_f32
		else if f.num == 2 && f.wtype == .Fixed32 do pt.y = f.v_f32
	}
	return pt
}

@(private = "file")
parse_rect_msg :: proc(data: []u8) -> (x, y, w, h: f32) {
	r := pb_reader(data)
	for f in pb_next(&r) {
		if f.wtype != .Fixed32 do continue
		switch f.num {
		case 1: x = f.v_f32
		case 2: y = f.v_f32
		case 3: w = f.v_f32
		case 4: h = f.v_f32
		}
	}
	return
}

@(private = "file")
parse_stroke_msg :: proc(data: []u8) -> Stroke {
	st := Stroke{color = COLOR_BLACK, width = 1.97755}
	r := pb_reader(data)
	for f in pb_next(&r) {
		switch {
		case f.num == 1 && f.wtype == .Bytes:
			append(&st.points, parse_point_msg(f.v_bytes))
		case f.num == 2 && f.wtype == .Bytes:
			st.color, st.width = parse_style_msg(f.v_bytes)
		case f.num == 3 && f.wtype == .Varint:
			st.timestamp = i64(f.v_u64)
		case f.num == 4 && f.wtype == .Varint:
			st.stroke_id = i64(f.v_u64)
		}
	}
	st.is_highlighter = st.color.a < 255
	return st
}

@(private = "file")
parse_image_msg :: proc(data: []u8, known: ^map[string][]u8) -> (ImageItem, bool) {
	item := ImageItem{extra_f4 = 360.0}
	found_name := false
	r := pb_reader(data)
	for f in pb_next(&r) {
		switch {
		case f.num == 1 && f.wtype == .Bytes:
			raw_u := strings.trim_suffix(string(f.v_bytes), ".png")
			cand := fmt.tprintf("%s.png", raw_u)
			if cand in known^ {
				item.name = strings.clone(cand)
				found_name = true
			}
		case f.num == 2 && f.wtype == .Bytes:
			item.x, item.y, item.w, item.h = parse_rect_msg(f.v_bytes)
		case f.num == 3 && f.wtype == .Varint:
			item.timestamp = i64(f.v_u64)
		case f.num == 4 && f.wtype == .Fixed32:
			item.extra_f4 = f.v_f32
		}
	}
	return item, found_name
}

@(private = "file")
parse_shape_msg :: proc(data: []u8) -> (Shape, bool) {
	sh := Shape{kind = .Line, color = COLOR_BLACK, width = 1.97755, rotation = 0.0}
	has_geom := false
	kind_raw: u64 = 0
	r := pb_reader(data)
	for f in pb_next(&r) {
		switch {
		case f.num == 1 && f.wtype == .Bytes:
			sh.color, sh.width = parse_style_msg(f.v_bytes)
		case f.num == 2 && f.wtype == .Varint:
			sh.timestamp = i64(f.v_u64)
		case f.num == 3 && f.wtype == .Varint:
			kind_raw = f.v_u64
		case (f.num == 4 || f.num == 6) && f.wtype == .Bytes:
			// Line (field 4) or Arrow/VectorLine (field 6): repeated field 1 Point
			pr := pb_reader(f.v_bytes)
			pts := make([dynamic]Point, 0, 4, context.temp_allocator)
			for pf in pb_next(&pr) {
				if pf.num == 1 && pf.wtype == .Bytes {
					append(&pts, parse_point_msg(pf.v_bytes))
				}
			}
			if len(pts) >= 2 {
				sh.p0 = pts[0]
				sh.p1 = pts[len(pts) - 1]
				sh.kind = .Arrow if (f.num == 6 || kind_raw == 2) else .Line
				has_geom = true
			}
		case f.num == 5 && f.wtype == .Bytes:
			// Ellipse / Circle: field 1 Rect {x,y,w,h}, field 2 rotation (deg)
			er := pb_reader(f.v_bytes)
			for ef in pb_next(&er) {
				if ef.num == 1 && ef.wtype == .Bytes {
					sh.x, sh.y, sh.w, sh.h = parse_rect_msg(ef.v_bytes)
					sh.kind = .Ellipse
					has_geom = true
				} else if ef.num == 2 && ef.wtype == .Fixed32 {
					sh.rotation = ef.v_f32
				}
			}
		}
	}
	return sh, has_geom
}

// Recursively extract UTF-8 text runs from Scrivano TextBox field 5 (RichTextDoc).
@(private = "file")
extract_textbox_runs :: proc(data: []u8, sb: ^strings.Builder, depth := 0) {
	if depth > 6 || len(data) == 0 do return
	r := pb_reader(data)
	for f in pb_next(&r) {
		if f.num == 1 && f.wtype == .Bytes {
			// Leaf text runs live at depth 3 (doc -> para(0) -> block(1) -> run(2) -> text(3)).
			if depth == 3 {
				s := string(f.v_bytes)
				if len(s) > 0 {
					strings.write_string(sb, s)
				}
			} else {
				if depth == 0 && strings.builder_len(sb^) > 0 {
					strings.write_byte(sb, '\n')
				}
				extract_textbox_runs(f.v_bytes, sb, depth + 1)
			}
		}
	}
}

@(private = "file")
parse_textbox_msg :: proc(data: []u8) -> (TextBox, bool) {
	tb := TextBox{
		font_family = "Sans",
		font_size   = 14.0,
		font_weight = 400,
		color       = COLOR_BLACK,
	}
	sb := strings.builder_make(context.temp_allocator)
	r := pb_reader(data)
	for f in pb_next(&r) {
		switch {
		case f.num == 1 && f.wtype == .Bytes:
			tb.x, tb.y, tb.w, tb.h = parse_rect_msg(f.v_bytes)
		case f.num == 3 && f.wtype == .Varint:
			tb.timestamp = i64(f.v_u64)
		case f.num == 4 && f.wtype == .Bytes:
			fr := pb_reader(f.v_bytes)
			for ff in pb_next(&fr) {
				switch {
				case ff.num == 1 && ff.wtype == .Bytes:
					tb.font_family = strings.clone(string(ff.v_bytes))
				case ff.num == 2 && ff.wtype == .Fixed32:
					if ff.v_f32 > 1.0 do tb.font_size = ff.v_f32
				case ff.num == 4 && ff.wtype == .Varint:
					tb.font_weight = int(ff.v_u64)
				case ff.num == 5 && ff.wtype == .Varint:
					tb.italic = ff.v_u64 != 0
				}
			}
		case f.num == 5 && f.wtype == .Bytes:
			extract_textbox_runs(f.v_bytes, &sb, 0)
		}
	}
	txt := strings.trim_space(strings.to_string(sb))
	if len(txt) == 0 do return tb, false
	tb.text = strings.clone(txt)
	return tb, true
}

@(private = "file")
parse_page_size_msg :: proc(data: []u8, st: ^PaperStyle) {
	r := pb_reader(data)
	for f in pb_next(&r) {
		if f.num == 1 && f.wtype == .Bytes {
			st.size_name = strings.clone(string(f.v_bytes))
		} else if f.num == 2 && f.wtype == .Fixed32 {
			st.width_mm = f.v_f32
		} else if f.num == 3 && f.wtype == .Fixed32 {
			st.height_mm = f.v_f32
		}
	}
}

@(private = "file")
parse_documentinfo :: proc(raw: []u8) -> (title: string, st: PaperStyle) {
	title = "Note"
	st = default_paper_style()
	st.show_margin = false // only true if field 6 is explicitly set to 1
	r := pb_reader(raw)
	for f in pb_next(&r) {
		switch {
		case f.num == 1 && f.wtype == .Bytes:
			title = strings.clone(string(f.v_bytes))
		case f.num == 7 && f.wtype == .Bytes:
			sr := pb_reader(f.v_bytes)
			for sf in pb_next(&sr) {
				if sf.num == 1000 && sf.wtype == .Bytes {
					br := pb_reader(sf.v_bytes)
					for bf in pb_next(&br) {
						switch {
						case bf.num == 1 && bf.wtype == .Varint:
							st.paper_type = Paper_Type(clamp(int(bf.v_u64), 0, 3))
						case bf.num == 2 && bf.wtype == .Fixed32:
							st.x_spacing_mm = bf.v_f32
						case bf.num == 3 && bf.wtype == .Fixed32:
							st.y_spacing_mm = bf.v_f32
						case bf.num == 4 && bf.wtype == .Bytes:
							st.rule_color = strings.clone(string(bf.v_bytes))
						case bf.num == 5 && bf.wtype == .Bytes:
							st.paper_color = strings.clone(string(bf.v_bytes))
						case bf.num == 6 && bf.wtype == .Varint:
							st.show_margin = bf.v_u64 != 0
						case bf.num == 7 && bf.wtype == .Fixed32:
							st.margin_mm = bf.v_f32
						case bf.num == 8 && bf.wtype == .Bytes:
							if len(bf.v_bytes) > 0 && bf.v_bytes[0] == '#' {
								st.margin_color = strings.clone(string(bf.v_bytes))
							} else {
								parse_page_size_msg(bf.v_bytes, &st)
							}
						}
					}
				}
			}
		case f.num == 8 && f.wtype == .Bytes:
			parse_page_size_msg(f.v_bytes, &st)
		}
	}
	// Note: In Scrivano dark-paper docs (Assignment 2), field 6 is omitted while margin_mm=15 is set
	// AND Scrivano still draws the margin line when paper_color == "black" and margin_mm > 0.
	if !st.show_margin && st.margin_mm > 0.0 && strings.to_lower(st.paper_color, context.temp_allocator) == "black" {
		st.show_margin = true
	}
	return
}

PageInfoEntry :: struct {
	idx: int,
	uid: string,
}

read_scrvn :: proc(path: string) -> (doc: Document, ok: bool) {
	doc.title = strings.clone(strings.trim_suffix(filepath.base(path), filepath.ext(path)))
	doc.style = default_paper_style()

	files, zok := zip_read_file(path)
	if !zok do return doc, false

	// Collect embedded images
	for name, data in files {
		low := strings.to_lower(name, context.temp_allocator)
		if strings.has_prefix(low, "images/") && strings.has_suffix(low, ".png") {
			base := strings.clone(filepath.base(name))
			doc.images[base] = data
		}
	}

	if di, has_di := files["documentinfo"]; has_di {
		doc.title, doc.style = parse_documentinfo(di)
	}

	// Parse page order from pages/pageinfolist
	order := make([dynamic]PageInfoEntry, 0, 16, context.temp_allocator)
	if pil, has_pil := files["pages/pageinfolist"]; has_pil {
		pr := pb_reader(pil)
		for f in pb_next(&pr) {
			if f.wtype != .Bytes do continue
			entry := PageInfoEntry{idx = len(order)}
			er := pb_reader(f.v_bytes)
			for ef in pb_next(&er) {
				if ef.num == 1 && ef.wtype == .Varint {
					entry.idx = int(ef.v_u64)
				} else if ef.num == 2 && ef.wtype == .Bytes {
					entry.uid = strings.clone(string(ef.v_bytes))
				}
			}
			if len(entry.uid) > 0 {
				append(&order, entry)
			}
		}
	}
	slice.sort_by(order[:], proc(a, b: PageInfoEntry) -> bool { return a.idx < b.idx })

	for entry in order {
		key := fmt.tprintf("pages/%s", entry.uid)
		raw, has_pg := files[key]
		if !has_pg {
			append(&doc.warnings, fmt.aprintf("missing page %s", entry.uid))
			continue
		}
		pg := Page{uuid = entry.uid}
		r := pb_reader(raw)
		for f in pb_next(&r) {
			if f.wtype != .Bytes do continue
			switch f.num {
			case 1:
				st := parse_stroke_msg(f.v_bytes)
				if len(st.points) > 0 do append(&pg.strokes, st)
			case 2:
				if img, iok := parse_image_msg(f.v_bytes, &doc.images); iok {
					append(&pg.images, img)
				}
			case 3:
				if sh, sok := parse_shape_msg(f.v_bytes); sok {
					append(&pg.shapes, sh)
				}
			case 4:
				if tb, tok := parse_textbox_msg(f.v_bytes); tok {
					append(&pg.texts, tb)
				}
			}
		}
		append(&doc.pages, pg)
	}

	// Trim trailing empty scratch pages that Scrivano automatically appends (matches Scrivano's PDF export).
	for len(doc.pages) > 1 {
		last := &doc.pages[len(doc.pages) - 1]
		if len(last.strokes) == 0 && len(last.shapes) == 0 && len(last.texts) == 0 && len(last.images) == 0 {
			pop(&doc.pages)
		} else {
			break
		}
	}
	return doc, true
}

// =====================================================================
// SCRIVANO (.scrvn) WRITER
// =====================================================================

gen_braced_uuid :: proc(allocator := context.allocator) -> string {
	// Generate a v4 UUID formatted as "{xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx}"
	b: [16]u8
	for i in 0..<16 {
		b[i] = u8(rand.uint32() & 0xff)
	}
	b[6] = (b[6] & 0x0f) | 0x40
	b[8] = (b[8] & 0x3f) | 0x80
	return fmt.aprintf(
		"{%02x%02x%02x%02x-%02x%02x-%02x%02x-%02x%02x-%02x%02x%02x%02x%02x%02x}",
		b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
		b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15],
		allocator = allocator,
	)
}

@(private = "file")
now_ms :: proc() -> u64 {
	return u64(time.time_to_unix_nano(time.now()) / 1_000_000)
}

@(private = "file")
build_style_pb :: proc(col: ColorRGBA, width: f32) -> []u8 {
	w := pb_writer_make(48, context.temp_allocator)
	pb_write_string(&w, 1, fmt_color_argb(col, context.temp_allocator))
	pb_write_f32(&w, 2, width)
	pb_write_varint(&w, 5, 0)
	pb_write_f32(&w, 8, 0.5)
	return pb_bytes(&w)
}

@(private = "file")
build_rect_pb :: proc(x, y, rw, rh: f32) -> []u8 {
	w := pb_writer_make(32, context.temp_allocator)
	pb_write_f32(&w, 1, x)
	pb_write_f32(&w, 2, y)
	pb_write_f32(&w, 3, rw)
	pb_write_f32(&w, 4, rh)
	return pb_bytes(&w)
}

@(private = "file")
build_point_pb :: proc(pt: Point) -> []u8 {
	w := pb_writer_make(16, context.temp_allocator)
	pb_write_f32(&w, 1, pt.x)
	pb_write_f32(&w, 2, pt.y)
	return pb_bytes(&w)
}

@(private = "file")
build_documentinfo_pb :: proc(doc: ^Document) -> []u8 {
	s := doc.style
	sz := pb_writer_make(32, context.temp_allocator)
	pb_write_string(&sz, 1, len(s.size_name) > 0 ? s.size_name : "A4")
	pb_write_f32(&sz, 2, s.width_mm > 1.0 ? s.width_mm : 210.0)
	pb_write_f32(&sz, 3, s.height_mm > 1.0 ? s.height_mm : 297.0)

	bg := pb_writer_make(96, context.temp_allocator)
	pb_write_varint(&bg, 1, u64(s.paper_type))
	pb_write_f32(&bg, 2, s.x_spacing_mm)
	pb_write_f32(&bg, 3, s.y_spacing_mm)
	pb_write_string(&bg, 4, strings.to_lower(s.rule_color, context.temp_allocator))
	pb_write_string(&bg, 5, strings.to_lower(s.paper_color, context.temp_allocator))
	pb_write_varint(&bg, 6, s.show_margin ? 1 : 0)
	pb_write_f32(&bg, 7, s.margin_mm)
	pb_write_string(&bg, 8, strings.to_lower(s.margin_color, context.temp_allocator))

	f7 := pb_writer_make(128, context.temp_allocator)
	pb_write_varint(&f7, 1, 1)
	pb_write_bytes(&f7, 1000, pb_bytes(&bg))

	n := u64(max(1, len(doc.pages)))
	w := pb_writer_make(256, context.temp_allocator)
	pb_write_string(&w, 1, len(doc.title) > 0 ? doc.title : "Note")
	pb_write_varint(&w, 4, now_ms())
	pb_write_varint(&w, 5, min(u64(3), n - 1))
	pb_write_varint(&w, 6, n)
	pb_write_bytes(&w, 7, pb_bytes(&f7))
	pb_write_bytes(&w, 8, pb_bytes(&sz))
	return pb_bytes(&w)
}

@(private = "file")
serialize_stroke_pb :: proc(st: ^Stroke, sid: i64) -> []u8 {
	w := pb_writer_make(64 + len(st.points) * 14, context.temp_allocator)
	for pt in st.points {
		pb_write_bytes(&w, 1, build_point_pb(pt))
	}
	pb_write_bytes(&w, 2, build_style_pb(st.color, st.width))
	pb_write_varint(&w, 3, st.timestamp > 0 ? u64(st.timestamp) : now_ms())
	pb_write_varint(&w, 4, st.stroke_id > 0 ? u64(st.stroke_id) : u64(sid))
	pb_write_varint(&w, 5, 1)
	pb_write_varint(&w, 6, 1)
	return pb_bytes(&w)
}

@(private = "file")
serialize_image_pb :: proc(im: ^ImageItem) -> []u8 {
	w := pb_writer_make(96, context.temp_allocator)
	pb_write_string(&w, 1, strings.trim_suffix(im.name, ".png"))
	pb_write_bytes(&w, 2, build_rect_pb(im.x, im.y, im.w, im.h))
	pb_write_varint(&w, 3, im.timestamp > 0 ? u64(im.timestamp) : now_ms())
	pb_write_f32(&w, 4, im.extra_f4 != 0 ? im.extra_f4 : 360.0)
	return pb_bytes(&w)
}

@(private = "file")
serialize_shape_pb :: proc(sh: ^Shape) -> []u8 {
	w := pb_writer_make(96, context.temp_allocator)
	pb_write_bytes(&w, 1, build_style_pb(sh.color, sh.width))
	pb_write_varint(&w, 2, sh.timestamp > 0 ? u64(sh.timestamp) : now_ms())
	switch sh.kind {
	case .Line:
		ln := pb_writer_make(40, context.temp_allocator)
		pb_write_bytes(&ln, 1, build_point_pb(sh.p0))
		pb_write_bytes(&ln, 1, build_point_pb(sh.p1))
		pb_write_bytes(&w, 4, pb_bytes(&ln))
	case .Arrow:
		pb_write_varint(&w, 3, 2)
		ln := pb_writer_make(40, context.temp_allocator)
		pb_write_bytes(&ln, 1, build_point_pb(sh.p0))
		pb_write_bytes(&ln, 1, build_point_pb(sh.p1))
		pb_write_bytes(&w, 6, pb_bytes(&ln))
	case .Ellipse:
		pb_write_varint(&w, 3, 1)
		el := pb_writer_make(48, context.temp_allocator)
		pb_write_bytes(&el, 1, build_rect_pb(sh.x, sh.y, sh.w, sh.h))
		if sh.rotation != 0.0 do pb_write_f32(&el, 2, sh.rotation)
		pb_write_bytes(&w, 5, pb_bytes(&el))
	case .Rectangle:
		// Represent rectangle as 4-edge polyline in field 4 for universal Scrivano compatibility
		ln := pb_writer_make(80, context.temp_allocator)
		pts := sample_rect_points(sh.x, sh.y, sh.w, sh.h, context.temp_allocator)
		for pt in pts do pb_write_bytes(&ln, 1, build_point_pb(pt))
		pb_write_bytes(&w, 4, pb_bytes(&ln))
	}
	return pb_bytes(&w)
}

@(private = "file")
serialize_textbox_pb :: proc(tb: ^TextBox) -> []u8 {
	w := pb_writer_make(160, context.temp_allocator)
	pb_write_bytes(&w, 1, build_rect_pb(tb.x, tb.y, tb.w > 1 ? tb.w : 400, tb.h > 1 ? tb.h : 40))
	pb_write_varint(&w, 3, tb.timestamp > 0 ? u64(tb.timestamp) : now_ms())

	font := pb_writer_make(48, context.temp_allocator)
	pb_write_string(&font, 1, len(tb.font_family) > 0 ? tb.font_family : "Sans")
	pb_write_f32(&font, 2, tb.font_size > 1 ? tb.font_size : 14.0)
	pb_write_varint(&font, 4, u64(tb.font_weight > 0 ? tb.font_weight : 400))
	pb_write_varint(&font, 5, tb.italic ? 1 : 0)
	pb_write_bytes(&w, 4, pb_bytes(&font))

	// RichTextDoc: 5 -> { 1: para -> { 1: block -> { 1: run -> { 1: text } } } }
	lines := strings.split_lines(tb.text, context.temp_allocator)
	doc_w := pb_writer_make(128, context.temp_allocator)
	for line in lines {
		run_w := pb_writer_make(len(line) + 8, context.temp_allocator)
		pb_write_string(&run_w, 1, line)
		blk_w := pb_writer_make(len(line) + 16, context.temp_allocator)
		pb_write_bytes(&blk_w, 1, pb_bytes(&run_w))
		par_w := pb_writer_make(len(line) + 24, context.temp_allocator)
		pb_write_bytes(&par_w, 1, pb_bytes(&blk_w))
		pb_write_bytes(&doc_w, 1, pb_bytes(&par_w))
	}
	pb_write_bytes(&w, 5, pb_bytes(&doc_w))
	pb_write_bytes(&w, 6, nil)
	return pb_bytes(&w)
}

export_scrvn :: proc(doc: ^Document, out_path: string) -> bool {
	items := make([dynamic]Zip_Entry_Input, 0, len(doc.pages) + len(doc.images) + 4, context.temp_allocator)

	for name, data in doc.images {
		append(&items, Zip_Entry_Input{
			name = fmt.tprintf("images/%s", name),
			data = data,
		})
	}

	append(&items, Zip_Entry_Input{
		name = "documentinfo",
		data = build_documentinfo_pb(doc),
	})

	list_w := pb_writer_make(len(doc.pages) * 48, context.temp_allocator)
	sid: i64 = 128

	for i in 0..<len(doc.pages) {
		pg := &doc.pages[i]
		if len(pg.uuid) == 0 {
			pg.uuid = gen_braced_uuid()
		}
		entry_w := pb_writer_make(48, context.temp_allocator)
		if i > 0 do pb_write_varint(&entry_w, 1, u64(i))
		pb_write_string(&entry_w, 2, pg.uuid)
		pb_write_bytes(&list_w, 1, pb_bytes(&entry_w))

		pw := pb_writer_make(1024, context.temp_allocator)
		for j in 0..<len(pg.strokes) {
			sid += 1
			pb_write_bytes(&pw, 1, serialize_stroke_pb(&pg.strokes[j], sid))
		}
		for j in 0..<len(pg.images) {
			if pg.images[j].name in doc.images {
				pb_write_bytes(&pw, 2, serialize_image_pb(&pg.images[j]))
			}
		}
		for j in 0..<len(pg.shapes) {
			pb_write_bytes(&pw, 3, serialize_shape_pb(&pg.shapes[j]))
		}
		for j in 0..<len(pg.texts) {
			pb_write_bytes(&pw, 4, serialize_textbox_pb(&pg.texts[j]))
		}
		pb_write_string(&pw, 1000, pg.uuid)
		pb_write_varint(&pw, 1002, 0)

		append(&items, Zip_Entry_Input{
			name = fmt.tprintf("pages/%s", pg.uuid),
			data = pb_bytes(&pw),
		})
	}

	append(&items, Zip_Entry_Input{
		name = "pages/pageinfolist",
		data = pb_bytes(&list_w),
	})

	if thumb_light, ok1 := render_page_png_bytes(doc, 0, 400, false, true, context.temp_allocator); ok1 {
		append(&items, Zip_Entry_Input{name = "thumbnail.png", data = thumb_light})
	}
	if thumb_dark, ok2 := render_page_png_bytes(doc, 0, 400, true, false, context.temp_allocator); ok2 {
		append(&items, Zip_Entry_Input{name = "thumbnail_dark.png", data = thumb_dark})
	}

	return zip_write_file(out_path, items[:])
}
