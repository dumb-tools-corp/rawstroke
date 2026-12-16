module main

import os

fn test_protobuf_roundtrip() {
	mut w := pb_writer_make(64)
	w.write_varint(1, 42)
	w.write_f32(2, 12.5)
	w.write_string(3, 'hello rawstroke')

	mut r := pb_reader(w.buf)
	f1, ok1 := r.next()
	assert ok1 && f1.num == 1 && f1.v_u64 == 42
	f2, ok2 := r.next()
	assert ok2 && f2.num == 2 && f2.v_f32 == 12.5
	f3, ok3 := r.next()
	assert ok3 && f3.num == 3 && pb_field_str(&r, f3) == 'hello rawstroke'
}

fn test_color_parsing() {
	c1 := parse_color_argb('#80ff1020', color_black)
	assert c1.a == 0x80 && c1.r == 0xff && c1.g == 0x10 && c1.b == 0x20

	c2 := parse_color_xopp('#ff102080', color_black)
	assert c2.r == 0xff && c2.g == 0x10 && c2.b == 0x20 && c2.a == 0x80

	mut st := default_paper_style()
	st.paper_color = 'black'
	st.rule_color = 'black'
	p, r, _, is_dark := resolve_paper_colors(st, false, false)
	assert is_dark && p.r == 0x1e && r.r == 0x42

	ink := adapt_ink_color(color_black, is_dark, false)
	assert ink.r == 255 && ink.g == 255 && ink.b == 255
}

fn test_all_formats_roundtrip() {
	mut doc := Document{
		title: 'Unit Test Note'
		style: default_paper_style()
	}
	mut pg := Page{
		uuid: gen_braced_uuid()
	}

	pg.strokes << Stroke{
		color:  ColorRGBA{20, 40, 200, 255}
		width:  2.0
		points: [Point{100, 120}, Point{300, 240}, Point{500, 260}]
	}

	pg.shapes << Shape{
		kind:  .ellipse
		color: ColorRGBA{10, 200, 150, 255}
		width: 2.5
		x:     400
		y:     500
		w:     200
		h:     150
	}
	pg.shapes << Shape{
		kind:  .arrow
		color: ColorRGBA{200, 50, 40, 255}
		width: 2.0
		p0:    Point{120, 600}
		p1:    Point{360, 620}
	}
	pg.texts << TextBox{
		x:           120
		y:           80
		w:           600
		h:           50
		text:        'Conservation of Mass'
		font_family: 'Sans'
		font_size:   14
		font_weight: 400
		color:       color_black
	}
	doc.pages << pg

	tmp := '/tmp/rawstroke_unit_test'
	os.mkdir_all(tmp) or {}
	p_scrvn := os.join_path(tmp, 'out.scrvn')
	p_xopp := os.join_path(tmp, 'out.xopp')
	p_excal := os.join_path(tmp, 'out.excalidraw')
	p_pdf := os.join_path(tmp, 'out.pdf')
	p_svgz := os.join_path(tmp, 'out.svgz')

	ok_exp := export_scrvn(mut doc, p_scrvn)
	assert ok_exp
	d_scrvn, ok_s := read_scrvn(p_scrvn)
	assert ok_s && d_scrvn.pages.len == 1
	assert d_scrvn.pages[0].strokes.len == 1
	assert d_scrvn.pages[0].shapes.len == 2
	assert d_scrvn.pages[0].texts.len == 1
	assert d_scrvn.pages[0].texts[0].text.contains('Conservation of Mass')

	assert export_xopp(&doc, p_xopp, 'layer', false, false)
	d_xopp, ok_x := read_xopp(p_xopp)
	assert ok_x && d_xopp.pages.len == 1
	assert d_xopp.pages[0].strokes.len >= 3
	assert d_xopp.pages[0].texts.len == 1

	assert export_excalidraw(&doc, p_excal, false, false)
	d_ex, ok_e := read_excalidraw(p_excal)
	assert ok_e && d_ex.pages.len == 1
	assert d_ex.pages[0].strokes.len == 1
	assert d_ex.pages[0].shapes.len == 2
	assert d_ex.pages[0].texts.len == 1
	assert d_ex.pages[0].texts[0].text.contains('Conservation of Mass')

	assert export_pdf(&doc, p_pdf, false, false)
	d_pdf, ok_p := read_pdf(p_pdf, 96.0)
	assert ok_p && d_pdf.pages.len == 1 && d_pdf.pages[0].images.len == 1

	assert export_write_svgz(&doc, p_svgz, 150.0, false, false)
	d_svgz, ok_w := read_write_svgz(p_svgz, 150.0)
	assert ok_w && d_svgz.pages.len == 1
	assert d_svgz.pages[0].strokes.len >= 3
	assert d_svgz.pages[0].texts.len == 1
}

fn test_real_scrvn_res_files() {
	sample := 'res/Test 1 Revision.scrvn'
	if !os.exists(sample) {
		return
	}
	mut doc, ok := read_scrvn(sample)
	assert ok && doc.pages.len >= 1

	tmp := '/tmp/rawstroke_res_test'
	os.mkdir_all(tmp) or {}
	assert export_pdf(&doc, os.join_path(tmp, 'test1.pdf'), false, false)
	assert export_xopp(&doc, os.join_path(tmp, 'test1.xopp'), 'layer', false, false)
	assert export_excalidraw(&doc, os.join_path(tmp, 'test1.excalidraw'), false, false)
	assert export_write_svgz(&doc, os.join_path(tmp, 'test1.svgz'), 150.0, false, false)
	assert render_page_png_file(&doc, 0, os.join_path(tmp, 'test1_p1.png'), 900, false,
		false, false)
}
