package scrvn2write

import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"

@(test)
test_protobuf_roundtrip :: proc(t: ^testing.T) {
	w := pb_writer_make(64, context.temp_allocator)
	pb_write_varint(&w, 1, 42)
	pb_write_f32(&w, 2, 12.5)
	pb_write_string(&w, 3, "hello scrvn")

	r := pb_reader(pb_bytes(&w))
	f1, ok1 := pb_next(&r)
	testing.expect(t, ok1 && f1.num == 1 && f1.v_u64 == 42)
	f2, ok2 := pb_next(&r)
	testing.expect(t, ok2 && f2.num == 2 && f2.v_f32 == 12.5)
	f3, ok3 := pb_next(&r)
	testing.expect(t, ok3 && f3.num == 3 && string(f3.v_bytes) == "hello scrvn")
}

@(test)
test_color_parsing :: proc(t: ^testing.T) {
	c1 := parse_color_argb("#80ff1020")
	testing.expect(t, c1.a == 0x80 && c1.r == 0xff && c1.g == 0x10 && c1.b == 0x20)

	c2 := parse_color_xopp("#ff102080")
	testing.expect(t, c2.r == 0xff && c2.g == 0x10 && c2.b == 0x20 && c2.a == 0x80)

	st := default_paper_style()
	st.paper_color = "black"
	st.rule_color = "black"
	p, r, _, is_dark := resolve_paper_colors(st, false, false)
	testing.expect(t, is_dark && p.r == 0x1e && r.r == 0x42)

	ink := adapt_ink_color(COLOR_BLACK, is_dark, false)
	testing.expect(t, ink.r == 255 && ink.g == 255 && ink.b == 255)
}

@(test)
test_scrvn_xopp_rnote_pdf_roundtrip :: proc(t: ^testing.T) {
	doc := Document{
		title = "Unit Test Note",
		style = default_paper_style(),
	}
	pg := Page{uuid = gen_braced_uuid()}

	st := Stroke{color = ColorRGBA{20, 40, 200, 255}, width = 2.0}
	append(&st.points, Point{100, 120}, Point{300, 240}, Point{500, 260})
	append(&pg.strokes, st)

	append(&pg.shapes, Shape{
		kind  = .Ellipse,
		color = ColorRGBA{10, 200, 150, 255},
		width = 2.5,
		x     = 400, y = 500, w = 200, h = 150,
	})
	append(&pg.shapes, Shape{
		kind  = .Arrow,
		color = ColorRGBA{200, 50, 40, 255},
		width = 2.0,
		p0    = Point{120, 600},
		p1    = Point{360, 620},
	})
	append(&pg.texts, TextBox{
		x = 120, y = 80, w = 600, h = 50,
		text        = "Conservation of Mass",
		font_family = "Sans",
		font_size   = 14,
		font_weight = 400,
		color       = COLOR_BLACK,
	})
	append(&doc.pages, pg)

	tmp := "/tmp/scrvn2write_unit_test"
	_ = os.make_directory(tmp)
	p_scrvn, _ := filepath.join({tmp, "out.scrvn"}, context.temp_allocator)
	p_xopp, _  := filepath.join({tmp, "out.xopp"}, context.temp_allocator)
	p_rnote, _ := filepath.join({tmp, "out.rnote"}, context.temp_allocator)
	p_pdf, _   := filepath.join({tmp, "out.pdf"}, context.temp_allocator)
	p_svgz, _  := filepath.join({tmp, "out.svgz"}, context.temp_allocator)

	testing.expect(t, export_scrvn(&doc, p_scrvn))
	d_scrvn, ok_s := read_scrvn(p_scrvn)
	testing.expect(t, ok_s && len(d_scrvn.pages) == 1)
	testing.expect(t, len(d_scrvn.pages[0].strokes) == 1)
	testing.expect(t, len(d_scrvn.pages[0].shapes) == 2)
	testing.expect(t, len(d_scrvn.pages[0].texts) == 1)
	testing.expect(t, strings.contains(d_scrvn.pages[0].texts[0].text, "Conservation of Mass"))

	testing.expect(t, export_xopp(&doc, p_xopp, "layer"))
	d_xopp, ok_x := read_xopp(p_xopp)
	testing.expect(t, ok_x && len(d_xopp.pages) == 1)
	testing.expect(t, len(d_xopp.pages[0].strokes) >= 3)
	testing.expect(t, len(d_xopp.pages[0].texts) == 1)

	testing.expect(t, export_rnote(&doc, p_rnote))
	d_rnote, ok_r := read_rnote(p_rnote)
	testing.expect(t, ok_r && len(d_rnote.pages) == 1)
	testing.expect(t, len(d_rnote.pages[0].strokes) == 1)
	testing.expect(t, len(d_rnote.pages[0].shapes) == 2)
	testing.expect(t, len(d_rnote.pages[0].texts) == 1)

	testing.expect(t, export_pdf(&doc, p_pdf))
	d_pdf, ok_p := read_pdf(p_pdf, 96.0)
	testing.expect(t, ok_p && len(d_pdf.pages) == 1 && len(d_pdf.pages[0].images) == 1)

	testing.expect(t, export_write_svgz(&doc, p_svgz))
	d_svgz, ok_w := read_write_svgz(p_svgz)
	testing.expect(t, ok_w && len(d_svgz.pages) == 1)
	testing.expect(t, len(d_svgz.pages[0].strokes) >= 3)
	testing.expect(t, len(d_svgz.pages[0].texts) == 1)
}
