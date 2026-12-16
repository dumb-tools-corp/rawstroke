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

fn test_excalidraw_all_features_roundtrip_and_export() {
	// 1x1 red PNG base64
	tiny_png_b64 := 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC'
	ex_json := '{
  "type": "excalidraw",
  "version": 2,
  "source": "https://excalidraw.com",
  "elements": [
    {
      "id": "rect1",
      "type": "rectangle",
      "x": 60, "y": 50, "width": 200, "height": 100, "angle": 0.15,
      "strokeColor": "#1971c2", "backgroundColor": "#a5d8ff", "fillStyle": "hachure",
      "strokeWidth": 2, "strokeStyle": "dashed", "roughness": 1, "opacity": 80,
      "roundness": {"type": 3},
      "groupIds": ["grp1"], "frameId": null,
      "boundElements": [{"id": "txt_bound", "type": "text"}],
      "link": "https://excalidraw.com", "locked": true, "isDeleted": false
    },
    {
      "id": "txt_bound",
      "type": "text",
      "x": 70, "y": 75, "width": 180, "height": 50, "angle": 0.15,
      "strokeColor": "#1e1e1e", "backgroundColor": "transparent", "fillStyle": "solid",
      "strokeWidth": 1, "strokeStyle": "solid", "roughness": 0, "opacity": 100,
      "text": "Bound Label\\nLine 2", "originalText": "Bound Label\\nLine 2",
      "fontSize": 20, "fontFamily": 5, "textAlign": "center", "verticalAlign": "middle",
      "lineHeight": 1.4, "containerId": "rect1",
      "groupIds": ["grp1"], "frameId": null, "link": null, "locked": false, "isDeleted": false
    },
    {
      "id": "dia1",
      "type": "diamond",
      "x": 320, "y": 50, "width": 140, "height": 120, "angle": 0.2,
      "strokeColor": "#e03131", "backgroundColor": "#ffc9c9", "fillStyle": "cross-hatch",
      "strokeWidth": 2, "strokeStyle": "dotted", "roughness": 2, "opacity": 100,
      "roundness": {"type": 2},
      "groupIds": [], "frameId": null, "link": null, "locked": false, "isDeleted": false
    },
    {
      "id": "ell1",
      "type": "ellipse",
      "x": 520, "y": 60, "width": 160, "height": 100, "angle": 0,
      "strokeColor": "#2f9e44", "backgroundColor": "#b2f2bb", "fillStyle": "zigzag",
      "strokeWidth": 2, "strokeStyle": "solid", "roughness": 1, "opacity": 100,
      "roundness": null, "groupIds": [], "frameId": null, "link": null, "locked": false, "isDeleted": false
    },
    {
      "id": "poly1",
      "type": "line",
      "x": 80, "y": 240, "width": 140, "height": 100, "angle": 0,
      "strokeColor": "#9c36b5", "backgroundColor": "#eebefa", "fillStyle": "solid",
      "strokeWidth": 2, "strokeStyle": "solid", "roughness": 0, "opacity": 90,
      "roundness": {"type": 2}, "polygon": true,
      "points": [[0, 0], [140, 20], [110, 100], [0, 0]],
      "groupIds": [], "frameId": null, "link": null, "locked": false, "isDeleted": false
    },
    {
      "id": "arr1",
      "type": "arrow",
      "x": 260, "y": 260, "width": 200, "height": 80, "angle": 0,
      "strokeColor": "#d9480f", "backgroundColor": "transparent", "fillStyle": "solid",
      "strokeWidth": 2, "strokeStyle": "dashed", "roughness": 1, "opacity": 100,
      "roundness": {"type": 2}, "elbowed": false,
      "points": [[0, 0], [100, -40], [200, 40]],
      "startArrowhead": "diamond_outline", "endArrowhead": "crowfoot_one_or_many",
      "startBinding": {"elementId": "rect1", "focus": 0, "gap": 1},
      "endBinding": {"elementId": "dia1", "focus": 0, "gap": 1},
      "groupIds": [], "frameId": null, "link": null, "locked": false, "isDeleted": false
    },
    {
      "id": "arr2",
      "type": "arrow",
      "x": 260, "y": 360, "width": 160, "height": 40, "angle": 0,
      "strokeColor": "#000000", "backgroundColor": "transparent", "fillStyle": "solid",
      "strokeWidth": 2, "strokeStyle": "solid", "roughness": 0, "opacity": 100,
      "roundness": null, "elbowed": true,
      "points": [[0, 0], [80, 0], [80, 40], [160, 40]],
      "startArrowhead": "bar", "endArrowhead": "triangle",
      "groupIds": [], "frameId": null, "link": null, "locked": false, "isDeleted": false
    },
    {
      "id": "fd1",
      "type": "freedraw",
      "x": 80, "y": 420, "width": 100, "height": 50, "angle": 0,
      "strokeColor": "#1e1e1e", "backgroundColor": "#ffec99", "fillStyle": "solid",
      "strokeWidth": 3, "strokeStyle": "solid", "roughness": 0, "opacity": 60,
      "points": [[0, 0], [40, 50], [100, 20], [0, 0]],
      "pressures": [0.4, 0.8, 0.6, 0.5], "simulatePressure": true,
      "groupIds": [], "frameId": null, "link": null, "locked": false, "isDeleted": false
    },
    {
      "id": "txt_mono",
      "type": "text",
      "x": 480, "y": 240, "width": 200, "height": 80, "angle": -0.1,
      "strokeColor": "#343a40", "backgroundColor": "transparent", "fillStyle": "solid",
      "strokeWidth": 1, "strokeStyle": "solid", "roughness": 0, "opacity": 100,
      "text": "code()\\nreturn 42;", "originalText": "code()\\nreturn 42;",
      "fontSize": 16, "fontFamily": 3, "textAlign": "right", "verticalAlign": "bottom",
      "lineHeight": 1.3, "containerId": null,
      "groupIds": [], "frameId": null, "link": null, "locked": false, "isDeleted": false
    },
    {
      "id": "img1",
      "type": "image",
      "x": 500, "y": 380, "width": 80, "height": 60, "angle": 0.25,
      "strokeColor": "transparent", "backgroundColor": "transparent", "fillStyle": "solid",
      "strokeWidth": 1, "strokeStyle": "solid", "roughness": 0, "opacity": 75,
      "fileId": "f_red", "scale": [-1, 1],
      "groupIds": [], "frameId": null, "link": "https://example.org", "locked": false, "isDeleted": false
    }
  ],
  "appState": {
    "gridSize": 20,
    "viewBackgroundColor": "#ffffff"
  },
  "files": {
    "f_red": {
      "mimeType": "image/png",
      "id": "f_red",
      "dataURL": "data:image/png;base64,${tiny_png_b64}",
      "created": 1700000000000
    }
  }
}'

	tmp := '/tmp/rawstroke_ex_all_test'
	os.mkdir_all(tmp) or {}
	in_ex := os.join_path(tmp, 'rich.excalidraw')
	os.write_file(in_ex, ex_json) or { assert false }

	mut doc, ok := read_excalidraw(in_ex)
	assert ok && doc.pages.len == 1
	assert doc.style.paper_type == .grid
	pg := doc.pages[0]
	assert pg.shapes.len == 6
	assert pg.strokes.len == 1
	assert pg.texts.len == 2
	assert pg.images.len == 1

	// Verify parsed features
	assert pg.shapes[0].kind == .rectangle && pg.shapes[0].fill_style == .hachure
		&& pg.shapes[0].stroke_style == .dashed && pg.shapes[0].roundness_type == 3
		&& pg.shapes[0].link == 'https://excalidraw.com' && pg.shapes[0].locked
		&& pg.shapes[0].group_ids.len == 1
	assert pg.shapes[1].kind == .diamond && pg.shapes[1].fill_style == .cross_hatch
		&& pg.shapes[1].stroke_style == .dotted && pg.shapes[1].roughness == 2
	assert pg.shapes[2].kind == .ellipse && pg.shapes[2].fill_style == .zigzag
	assert pg.shapes[3].kind == .polyline && pg.shapes[3].closed && pg.shapes[3].curved
		&& pg.shapes[3].fill_style == .solid && pg.shapes[3].points.len == 4
	assert pg.shapes[4].kind == .arrow && pg.shapes[4].curved && pg.shapes[4].points.len == 3
		&& pg.shapes[4].start_arrowhead == .diamond_outline
		&& pg.shapes[4].end_arrowhead == .crowfoot_one_or_many
		&& pg.shapes[4].start_binding_id == 'rect1' && pg.shapes[4].end_binding_id == 'dia1'
	assert pg.shapes[5].kind == .arrow && pg.shapes[5].elbowed
		&& pg.shapes[5].start_arrowhead == .bar && pg.shapes[5].end_arrowhead == .triangle
	assert pg.strokes[0].pressures.len == 4 && pg.strokes[0].simulate_pressure
		&& pg.strokes[0].fill_color.a > 0
	assert pg.texts[0].container_id == 'rect1' && pg.texts[0].text_align == .center
		&& pg.texts[0].vertical_align == .middle && pg.texts[0].ex_font_family == 5
	assert pg.texts[1].ex_font_family == 3 && pg.texts[1].text_align == .right
		&& pg.texts[1].vertical_align == .bottom
	assert pg.images[0].scale_x == -1.0 && pg.images[0].alpha < 200
		&& pg.images[0].link == 'https://example.org'

	// 1. Excalidraw roundtrip
	out_ex := os.join_path(tmp, 'roundtrip.excalidraw')
	assert export_excalidraw(&doc, out_ex, false, false)
	doc2, ok2 := read_excalidraw(out_ex)
	assert ok2 && doc2.pages.len == 1
	pg2 := doc2.pages[0]
	assert pg2.shapes.len == 6 && pg2.strokes.len == 1 && pg2.texts.len == 2 && pg2.images.len == 1
	assert pg2.shapes[1].kind == .diamond && pg2.shapes[1].fill_style == .cross_hatch
	assert pg2.shapes[4].start_arrowhead == .diamond_outline
		&& pg2.shapes[4].end_arrowhead == .crowfoot_one_or_many
	assert pg2.shapes[4].start_binding_id == 'rect1'
	assert pg2.texts[0].container_id == 'rect1' && pg2.texts[0].text_align == .center
	assert pg2.images[0].scale_x == -1.0 && pg2.images[0].link == 'https://example.org'

	// 2. PDF export (verify link annotation + Courier font + Poppler rasterization)
	out_pdf := os.join_path(tmp, 'rich.pdf')
	assert export_pdf(&doc, out_pdf, false, false)
	pdf_bytes := os.read_file(out_pdf) or { '' }
	assert pdf_bytes.contains('/URI (https://excalidraw.com)')
	assert pdf_bytes.contains('/BaseFont /Courier')
	d_pdf, ok_p := read_pdf(out_pdf, 96.0)
	assert ok_p && d_pdf.pages.len == 1

	// 3. PNG render via Cairo
	out_png := os.join_path(tmp, 'rich.png')
	assert render_page_png_file(&doc, 0, out_png, 900, false, false, false)
	png_raw := os.read_bytes(out_png) or { []u8{} }
	assert png_raw.len > 100 && png_raw[0] == 137 && png_raw[1] == `P`

	// 4. SVGZ export (verify dashes, text-anchor, links, roundtrip read)
	out_svgz := os.join_path(tmp, 'rich.svgz')
	assert export_write_svgz(&doc, out_svgz, 150.0, false, false)
	svgz_raw := os.read_bytes(out_svgz) or { []u8{} }
	svg_plain, sok := gzip_decompress(svgz_raw)
	assert sok
	svg_str := svg_plain.bytestr()
	assert svg_str.contains('stroke-dasharray=')
	assert svg_str.contains('text-anchor="middle"')
	assert svg_str.contains('xlink:href="https://excalidraw.com"')
	d_svg, ok_w := read_write_svgz(out_svgz, 150.0)
	assert ok_w && d_svg.pages.len == 1

	// 5. XOPP export (verify dash/dot/fill attributes + roundtrip read)
	out_xopp := os.join_path(tmp, 'rich.xopp')
	assert export_xopp(&doc, out_xopp, 'layer', false, false)
	xopp_raw := os.read_bytes(out_xopp) or { []u8{} }
	xopp_plain, xok := gzip_decompress(xopp_raw)
	assert xok
	xopp_str := xopp_plain.bytestr()
	assert xopp_str.contains('style="dash"')
	assert xopp_str.contains('style="dot"')
	assert xopp_str.contains('fill="')
	d_xopp, ok_x := read_xopp(out_xopp)
	assert ok_x && d_xopp.pages.len == 1

	// 6. Scrivano export (verify roundtrip read)
	out_scrvn := os.join_path(tmp, 'rich.scrvn')
	assert export_scrvn(mut doc, out_scrvn)
	d_sc, ok_sc := read_scrvn(out_scrvn)
	assert ok_sc && d_sc.pages.len == 1 && d_sc.pages[0].shapes.len == 6
		&& d_sc.pages[0].texts.len == 2 && d_sc.pages[0].images.len == 1
}

fn test_excalidraw_frames_and_infinite_canvas() {
	tmp := '/tmp/rawstroke_ex_frames_test'
	os.mkdir_all(tmp) or {}

	// Multi-frame horizontal layout with negative coordinates
	frames_json := '{
  "type": "excalidraw",
  "version": 2,
  "elements": [
    {"id": "f2", "type": "frame", "name": "Slide 2", "x": 500, "y": -100, "width": 400, "height": 300, "isDeleted": false},
    {"id": "f1", "type": "frame", "name": "Slide 1", "x": -100, "y": -100, "width": 400, "height": 300, "isDeleted": false},
    {"id": "r1", "type": "rectangle", "x": -50, "y": -50, "width": 100, "height": 60, "frameId": "f1", "strokeColor": "#000000", "isDeleted": false},
    {"id": "r2", "type": "diamond", "x": 550, "y": -40, "width": 80, "height": 80, "frameId": "f2", "strokeColor": "#ff0000", "isDeleted": false}
  ],
  "appState": {"viewBackgroundColor": "#ffffff"},
  "files": {}
}'
	p_frames := os.join_path(tmp, 'frames.excalidraw')
	os.write_file(p_frames, frames_json) or { assert false }
	d_fr, ok_fr := read_excalidraw(p_frames)
	assert ok_fr && d_fr.pages.len == 2
	assert d_fr.pages[0].name == 'Slide 1' && d_fr.pages[1].name == 'Slide 2'
	assert d_fr.pages[0].shapes.len == 1 && d_fr.pages[0].shapes[0].kind == .rectangle
	assert d_fr.pages[0].shapes[0].x > 0 && d_fr.pages[0].shapes[0].y > 0
	assert d_fr.pages[1].shapes.len == 1 && d_fr.pages[1].shapes[0].kind == .diamond
	assert d_fr.pages[1].shapes[0].x > 0 && d_fr.pages[1].shapes[0].y > 0

	// Unframed infinite canvas with negative coordinates
	inf_json := '{
  "type": "excalidraw",
  "version": 2,
  "elements": [
    {"id": "n1", "type": "rectangle", "x": -400, "y": -300, "width": 120, "height": 80, "strokeColor": "#000000", "isDeleted": false},
    {"id": "n2", "type": "ellipse", "x": 200, "y": 100, "width": 100, "height": 100, "strokeColor": "#0000ff", "isDeleted": false}
  ],
  "appState": {"viewBackgroundColor": "#ffffff"},
  "files": {}
}'
	p_inf := os.join_path(tmp, 'infinite.excalidraw')
	os.write_file(p_inf, inf_json) or { assert false }
	d_inf, ok_inf := read_excalidraw(p_inf)
	assert ok_inf && d_inf.pages.len == 1 && d_inf.pages[0].shapes.len == 2
	assert d_inf.pages[0].shapes[0].x > 0 && d_inf.pages[0].shapes[0].y > 0
	assert d_inf.pages[0].shapes[1].x > d_inf.pages[0].shapes[0].x
}
