package scrvn2write

import "core:encoding/base64"
import "core:encoding/xml"
import "core:fmt"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"

// =====================================================================
// XOURNAL++ (.xopp) READER
// =====================================================================

@(private = "file")
xml_attr :: proc(el: ^xml.Element, key: string) -> (string, bool) {
	for a in el.attribs {
		if a.key == key do return a.val, true
	}
	return "", false
}

@(private = "file")
xml_text_content :: proc(el: ^xml.Element, allocator := context.temp_allocator) -> string {
	sb := strings.builder_make(allocator)
	for v in el.value {
		if s, ok := v.(string); ok {
			strings.write_string(&sb, s)
		}
	}
	return strings.to_string(sb)
}

@(private = "file")
parse_f64_or :: proc(s: string, fallback: f64) -> f64 {
	v, ok := strconv.parse_f64(strings.trim_space(s))
	return ok ? v : fallback
}

read_xopp :: proc(path: string) -> (doc: Document, ok: bool) {
	raw, read_err := os.read_entire_file(path, context.temp_allocator)
	if read_err != nil || len(raw) == 0 do return doc, false

	xml_bytes, dec_ok := gzip_decompress(raw, context.temp_allocator)
	if !dec_ok || len(xml_bytes) == 0 do return doc, false

	xdoc, err := xml.parse_bytes(xml_bytes, xml.Options{
		flags = {.Decode_SGML_Entities, .Unbox_CDATA},
	}, allocator = context.temp_allocator)
	if err != .None || xdoc == nil do return doc, false

	doc.title = strings.clone(strings.trim_suffix(filepath.base(path), filepath.ext(path)))
	doc.style = default_paper_style()
	doc.style.paper_type = .Blank
	doc.style.show_margin = false

	got_first_bg := false
	sid: i64 = 128

	for &el in xdoc.elements {
		if el.ident != "page" do continue

		w_pt := parse_f64_or(xml_attr(&el, "width") or_else "595.28", 595.28)
		h_pt := parse_f64_or(xml_attr(&el, "height") or_else "841.89", 841.89)
		w_mm := f32(w_pt / 72.0 * MM_PER_INCH)
		h_mm := f32(h_pt / 72.0 * MM_PER_INCH)

		if len(doc.pages) == 0 {
			doc.style.size_name, doc.style.width_mm, doc.style.height_mm = match_page_size(w_mm, h_mm)
		}

		pg := Page{
			uuid     = gen_braced_uuid(),
			width_u  = f32(w_pt * U_PER_PT),
			height_u = f32(h_pt * U_PER_PT),
		}

		for child_val in el.value {
			cid, is_id := child_val.(xml.Element_ID)
			if !is_id do continue
			ch := &xdoc.elements[cid]

			if ch.ident == "background" && !got_first_bg {
				got_first_bg = true
				bg_type, _ := xml_attr(ch, "type")
				if bg_type == "solid" {
					if col_s, has_c := xml_attr(ch, "color"); has_c {
						c := parse_color_xopp(col_s, COLOR_WHITE)
						doc.style.paper_color = fmt_color_rgb(c)
					}
					if st_s, has_s := xml_attr(ch, "style"); has_s {
						switch st_s {
						case "plain":  doc.style.paper_type = .Blank; doc.style.show_margin = false
						case "ruled":  doc.style.paper_type = .Ruled; doc.style.show_margin = false
						case "lined":  doc.style.paper_type = .Ruled; doc.style.show_margin = true
						case "graph":  doc.style.paper_type = .Grid;  doc.style.show_margin = false
						case "dotted": doc.style.paper_type = .Dotted; doc.style.show_margin = false
						}
					}
				}
			} else if ch.ident == "layer" {
				// Skip synthetic Ruling layer on round-trip import into Document IR if named "Ruling"
				layer_name, _ := xml_attr(ch, "name")
				if layer_name == "Ruling" {
					doc.style.paper_type = .Ruled
					continue
				}
				for lval in ch.value {
					lid, is_lid := lval.(xml.Element_ID)
					if !is_lid do continue
					item := &xdoc.elements[lid]

					switch item.ident {
					case "stroke":
						tool, _ := xml_attr(item, "tool")
						col_s, _ := xml_attr(item, "color")
						w_s, _ := xml_attr(item, "width")
						col := parse_color_xopp(col_s, COLOR_BLACK)
						is_hl := (tool == "highlighter") || col.a < 255
						if tool == "highlighter" && col.a == 255 {
							col.a = 120
						}
						// Xournal++ width attribute may be a single float or space-separated per-point widths
						w_parts := strings.fields(w_s, context.temp_allocator)
						w_pt_val := 1.4
						if len(w_parts) > 0 {
							w_pt_val = parse_f64_or(w_parts[0], 1.4)
						}
						coords_txt := xml_text_content(item, context.temp_allocator)
						nums := strings.fields(coords_txt, context.temp_allocator)
						if len(nums) >= 2 {
							sid += 1
							st := Stroke{
								color          = col,
								width          = f32(max(0.3, w_pt_val * U_PER_PT)),
								stroke_id      = sid,
								is_highlighter = is_hl,
							}
							for i := 0; i + 1 < len(nums); i += 2 {
								px, ok1 := strconv.parse_f64(nums[i])
								py, ok2 := strconv.parse_f64(nums[i + 1])
								if ok1 && ok2 {
									append(&st.points, Point{f32(px * U_PER_PT), f32(py * U_PER_PT)})
								}
							}
							if len(st.points) > 0 {
								append(&pg.strokes, st)
							}
						}

					case "image":
						left   := parse_f64_or(xml_attr(item, "left") or_else "0", 0)
						top    := parse_f64_or(xml_attr(item, "top") or_else "0", 0)
						right  := parse_f64_or(xml_attr(item, "right") or_else "0", 0)
						bottom := parse_f64_or(xml_attr(item, "bottom") or_else "0", 0)
						b64_raw := strings.trim_space(xml_text_content(item, context.temp_allocator))
						// Strip any whitespace/newlines in base64 payload
						cleaned_b64, _ := strings.remove_all(b64_raw, "\n", context.temp_allocator)
						cleaned_b64, _ = strings.remove_all(cleaned_b64, "\r", context.temp_allocator)
						cleaned_b64, _ = strings.remove_all(cleaned_b64, " ", context.temp_allocator)
						if decoded, derr := base64.decode(cleaned_b64); derr == nil && len(decoded) > 0 {
							img_name := fmt.aprintf("%s.png", gen_braced_uuid(context.temp_allocator))
							doc.images[img_name] = decoded
							append(&pg.images, ImageItem{
								name     = img_name,
								x        = f32(left * U_PER_PT),
								y        = f32(top * U_PER_PT),
								w        = f32(max(1.0, (right - left) * U_PER_PT)),
								h        = f32(max(1.0, (bottom - top) * U_PER_PT)),
								extra_f4 = 360.0,
							})
						}

					case "text":
						x_pt := parse_f64_or(xml_attr(item, "x") or_else "0", 0)
						y_pt := parse_f64_or(xml_attr(item, "y") or_else "0", 0)
						f_sz := parse_f64_or(xml_attr(item, "size") or_else "12", 12)
						f_nm, _ := xml_attr(item, "font")
						col_s, _ := xml_attr(item, "color")
						txt := strings.trim_space(xml_text_content(item, context.temp_allocator))
						if len(txt) > 0 {
							append(&pg.texts, TextBox{
								x           = f32(x_pt * U_PER_PT),
								y           = f32(y_pt * U_PER_PT),
								w           = f32((w_pt - x_pt) * U_PER_PT),
								h           = f32(max(20.0, f_sz * 2.0) * U_PER_PT),
								text        = strings.clone(txt),
								font_family = strings.clone(len(f_nm) > 0 ? f_nm : "Sans"),
								font_size   = f32(f_sz),
								font_weight = 400,
								color       = parse_color_xopp(col_s, COLOR_BLACK),
							})
						}
					}
				}
			}
		}

		append(&doc.pages, pg)
	}

	return doc, len(doc.pages) > 0
}

// =====================================================================
// XOURNAL++ (.xopp) WRITER
// =====================================================================

@(private = "file")
xml_escape :: proc(s: string, allocator := context.temp_allocator) -> string {
	sb := strings.builder_make(allocator)
	for i in 0..<len(s) {
		switch s[i] {
		case '&':  strings.write_string(&sb, "&amp;")
		case '<':  strings.write_string(&sb, "&lt;")
		case '>':  strings.write_string(&sb, "&gt;")
		case '"':  strings.write_string(&sb, "&quot;")
		case '\'': strings.write_string(&sb, "&apos;")
		case:      strings.write_byte(&sb, s[i])
		}
	}
	return strings.to_string(sb)
}

@(private = "file")
write_xopp_stroke :: proc(sb: ^strings.Builder, tool: string, col: ColorRGBA, width_pt: f64, cap: string, pts: []Point) {
	if len(pts) == 0 do return
	fmt.sbprintf(sb, "<stroke tool=\"%s\" color=\"%s\" width=\"%.3f\" capStyle=\"%s\">",
		tool, fmt_color_xopp(col, context.temp_allocator), max(0.3, width_pt), cap)
	for pt, i in pts {
		if i > 0 do strings.write_byte(sb, ' ')
		fmt.sbprintf(sb, "%.3f %.3f", f64(pt.x) * PT_PER_U, f64(pt.y) * PT_PER_U)
	}
	if len(pts) == 1 {
		fmt.sbprintf(sb, " %.3f %.3f", f64(pts[0].x) * PT_PER_U, f64(pts[0].y) * PT_PER_U)
	}
	strings.write_string(sb, "</stroke>\n")
}

export_xopp :: proc(doc: ^Document, out_path: string, ruling_mode := "layer", dark_override := false, light_override := false) -> bool {
	if len(doc.pages) == 0 do return false

	paper_col, rule_col, margin_col, is_dark := resolve_paper_colors(doc.style, dark_override, light_override)

	sb := strings.builder_make(context.temp_allocator)
	strings.write_string(&sb, "<?xml version=\"1.0\" standalone=\"no\"?>\n")
	strings.write_string(&sb, "<xournal creator=\"scrvn2write\" fileversion=\"4\">\n")
	fmt.sbprintf(&sb, "<title>%s</title>\n", xml_escape(len(doc.title) > 0 ? doc.title : "Note"))

	for i in 0..<len(doc.pages) {
		pg := &doc.pages[i]
		w_u, h_u := page_size_u(doc, i)
		pw_pt := w_u * PT_PER_U
		ph_pt := h_u * PT_PER_U
		geo := compute_ruling(doc.style, w_u, h_u, context.temp_allocator)

		fmt.sbprintf(&sb, "<page width=\"%.6f\" height=\"%.6f\">\n", pw_pt, ph_pt)

		if ruling_mode == "native" {
			style_name := "plain"
			switch doc.style.paper_type {
			case .Blank:  style_name = "plain"
			case .Grid:   style_name = "graph"
			case .Dotted: style_name = "dotted"
			case .Ruled:  style_name = geo.has_margin ? "lined" : "ruled"
			}
			fmt.sbprintf(&sb, "<background type=\"solid\" color=\"%s\" style=\"%s\"/>\n",
				fmt_color_xopp(paper_col, context.temp_allocator), style_name)
		} else {
			fmt.sbprintf(&sb, "<background type=\"solid\" color=\"%s\" style=\"plain\"/>\n",
				fmt_color_xopp(paper_col, context.temp_allocator))
			if len(geo.h_lines) > 0 || len(geo.v_lines) > 0 || len(geo.dot_rows) > 0 || geo.has_margin {
				strings.write_string(&sb, "<layer name=\"Ruling\">\n")
				for y in geo.h_lines {
					pts := [2]Point{{0, f32(y)}, {f32(w_u), f32(y)}}
					write_xopp_stroke(&sb, "pen", rule_col, 1.0 * PT_PER_U, "butt", pts[:])
				}
				for x in geo.v_lines {
					pts := [2]Point{{f32(x), 0}, {f32(x), f32(h_u)}}
					write_xopp_stroke(&sb, "pen", rule_col, 1.0 * PT_PER_U, "butt", pts[:])
				}
				for y in geo.dot_rows {
					for x in geo.dot_cols {
						pts := [2]Point{{f32(x), f32(y)}, {f32(x), f32(y)}}
						write_xopp_stroke(&sb, "pen", rule_col, 2.4 * PT_PER_U, "round", pts[:])
					}
				}
				if geo.has_margin {
					pts := [2]Point{{f32(geo.margin_x), 0}, {f32(geo.margin_x), f32(h_u)}}
					write_xopp_stroke(&sb, "pen", margin_col, 1.6 * PT_PER_U, "butt", pts[:])
				}
				strings.write_string(&sb, "</layer>\n")
			}
		}

		strings.write_string(&sb, "<layer>\n")

		// Images
		for im in pg.images {
			data, has := doc.images[im.name]
			if !has || len(data) == 0 do continue
			b64 := base64.encode(data, allocator = context.temp_allocator)
			fmt.sbprintf(&sb, "<image left=\"%.3f\" top=\"%.3f\" right=\"%.3f\" bottom=\"%.3f\">%s</image>\n",
				f64(im.x) * PT_PER_U, f64(im.y) * PT_PER_U,
				f64(im.x + im.w) * PT_PER_U, f64(im.y + im.h) * PT_PER_U, b64)
		}

		// Strokes
		for sk in pg.strokes {
			if len(sk.points) == 0 do continue
			col := adapt_ink_color(sk.color, is_dark, light_override)
			tool := (sk.is_highlighter || col.a < 255) ? "highlighter" : "pen"
			write_xopp_stroke(&sb, tool, col, f64(sk.width) * PT_PER_U, "round", sk.points[:])
		}

		// Shapes
		for sh in pg.shapes {
			col := adapt_ink_color(sh.color, is_dark, light_override)
			lw := f64(sh.width) * PT_PER_U
			switch sh.kind {
			case .Line:
				pts := [2]Point{sh.p0, sh.p1}
				write_xopp_stroke(&sb, "pen", col, lw, "round", pts[:])
			case .Arrow:
				pts := [2]Point{sh.p0, sh.p1}
				write_xopp_stroke(&sb, "pen", col, lw, "round", pts[:])
				ang := math.atan2(f64(sh.p1.y - sh.p0.y), f64(sh.p1.x - sh.p0.x))
				head := max(8.0, f64(sh.width) * 4.5)
				spread := 0.45
				head_pts := [3]Point{
					{f32(f64(sh.p1.x) - head * math.cos(ang - spread)), f32(f64(sh.p1.y) - head * math.sin(ang - spread))},
					sh.p1,
					{f32(f64(sh.p1.x) - head * math.cos(ang + spread)), f32(f64(sh.p1.y) - head * math.sin(ang + spread))},
				}
				write_xopp_stroke(&sb, "pen", col, lw, "round", head_pts[:])
			case .Ellipse:
				pts := sample_ellipse_points(sh.x, sh.y, sh.w, sh.h, sh.rotation, 48, context.temp_allocator)
				write_xopp_stroke(&sb, "pen", col, lw, "round", pts[:])
			case .Rectangle:
				pts := sample_rect_points(sh.x, sh.y, sh.w, sh.h, context.temp_allocator)
				write_xopp_stroke(&sb, "pen", col, lw, "round", pts[:])
			}
		}

		// Text boxes
		for tb in pg.texts {
			if len(tb.text) == 0 do continue
			col := adapt_ink_color(tb.color, is_dark, light_override)
			fam := len(tb.font_family) > 0 ? tb.font_family : "Sans"
			sz := tb.font_size > 1.0 ? tb.font_size : 14.0
			fmt.sbprintf(&sb, "<text font=\"%s\" size=\"%.2f\" x=\"%.3f\" y=\"%.3f\" color=\"%s\">%s</text>\n",
				xml_escape(fam), sz, f64(tb.x) * PT_PER_U, f64(tb.y) * PT_PER_U,
				fmt_color_xopp(col, context.temp_allocator), xml_escape(tb.text))
		}

		strings.write_string(&sb, "</layer>\n</page>\n")
	}
	strings.write_string(&sb, "</xournal>\n")

	gz, gok := gzip_compress(transmute([]u8)strings.to_string(sb), context.temp_allocator)
	if !gok do return false
	return os.write_entire_file(out_path, gz) == nil
}
