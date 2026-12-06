package scrvn2write

import "core:encoding/base64"
import "core:encoding/json"
import "core:fmt"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:strings"

// =====================================================================
// RNOTE (.rnote) READER & WRITER (gzipped JSON EngineSnapshot, 96 DPI)
// =====================================================================

@(private = "file")
json_f64 :: proc(v: json.Value, fallback := 0.0) -> f64 {
	#partial switch x in v {
	case json.Float:   return x
	case json.Integer: return f64(x)
	}
	return fallback
}

@(private = "file")
json_str :: proc(v: json.Value, fallback := "") -> string {
	if s, ok := v.(json.String); ok do return s
	return fallback
}

@(private = "file")
json_obj :: proc(v: json.Value) -> (json.Object, bool) {
	o, ok := v.(json.Object)
	return o, ok
}

@(private = "file")
json_arr :: proc(v: json.Value) -> (json.Array, bool) {
	a, ok := v.(json.Array)
	return a, ok
}

@(private = "file")
parse_rnote_color :: proc(v: json.Value, fallback := COLOR_BLACK) -> ColorRGBA {
	o, ok := json_obj(v)
	if !ok do return fallback
	r := json_f64(o["r"], f64(fallback.r) / 255.0)
	g := json_f64(o["g"], f64(fallback.g) / 255.0)
	b := json_f64(o["b"], f64(fallback.b) / 255.0)
	a := json_f64(o["a"], f64(fallback.a) / 255.0)
	return ColorRGBA{
		u8(clamp(int(math.round(r * 255.0)), 0, 255)),
		u8(clamp(int(math.round(g * 255.0)), 0, 255)),
		u8(clamp(int(math.round(b * 255.0)), 0, 255)),
		u8(clamp(int(math.round(a * 255.0)), 0, 255)),
	}
}

@(private = "file")
parse_rnote_vec2 :: proc(v: json.Value) -> (x, y: f64, ok: bool) {
	if a, is_a := json_arr(v); is_a && len(a) >= 2 {
		return json_f64(a[0]), json_f64(a[1]), true
	}
	if o, is_o := json_obj(v); is_o {
		if pos, has := o["pos"]; has {
			return parse_rnote_vec2(pos)
		}
		return json_f64(o["x"]), json_f64(o["y"]), true
	}
	return 0, 0, false
}

@(private = "file")
parse_rnote_style :: proc(style_val: json.Value) -> (col: ColorRGBA, width_rn: f64) {
	col = COLOR_BLACK
	width_rn = 2.0
	so, ok := json_obj(style_val)
	if !ok do return
	// Rnote Style enum: { "smooth": { ... } } | { "rough": { ... } } | { "textured": { ... } }
	inner := so
	for key in ([3]string{"smooth", "rough", "textured"}) {
		if sub, has := so[key]; has {
			if sub_o, sok := json_obj(sub); sok {
				inner = sub_o
				break
			}
		}
	}
	if sw, has := inner["stroke_width"]; has do width_rn = json_f64(sw, 2.0)
	if sc, has := inner["stroke_color"]; has {
		if sc_o, sok := json_obj(sc); sok {
			col = parse_rnote_color(sc_o, COLOR_BLACK)
		}
	}
	return
}

read_rnote :: proc(path: string) -> (doc: Document, ok: bool) {
	raw, read_err := os.read_entire_file(path, context.temp_allocator)
	if read_err != nil || len(raw) == 0 do return doc, false

	json_bytes, dec_ok := gzip_decompress(raw, context.temp_allocator)
	if !dec_ok || len(json_bytes) == 0 do return doc, false

	parsed, jerr := json.parse(json_bytes, allocator = context.temp_allocator)
	if jerr != .None do return doc, false

	root_obj, rok := json_obj(parsed)
	if !rok do return doc, false

	// Unwrap { "data": { "engine_snapshot": ... } } or { "engine_snapshot": ... } or direct snapshot
	snap := root_obj
	if d, has_d := root_obj["data"]; has_d {
		if do_, dok := json_obj(d); dok do snap = do_
	}
	if es, has_es := snap["engine_snapshot"]; has_es {
		if eso, esok := json_obj(es); esok do snap = eso
	}

	doc.title = strings.clone(strings.trim_suffix(filepath.base(path), filepath.ext(path)))
	doc.style = default_paper_style()
	doc.style.show_margin = false

	// Default A4 in Rnote units (96 DPI): 793.7 x 1122.5
	fmt_w_rn := 210.0 / MM_PER_INCH * RNOTE_DPI
	fmt_h_rn := 297.0 / MM_PER_INCH * RNOTE_DPI
	doc_x_rn := 0.0
	doc_y_rn := 0.0
	doc_h_rn := fmt_h_rn

	if dval, has_doc := snap["document"]; has_doc {
		if dobj, dok := json_obj(dval); dok {
			doc_x_rn = json_f64(dobj["x"], 0.0)
			doc_y_rn = json_f64(dobj["y"], 0.0)
			doc_h_rn = max(fmt_h_rn, json_f64(dobj["height"], fmt_h_rn))

			cfg_obj := dobj
			if cval, has_c := dobj["config"]; has_c {
				if co, cok := json_obj(cval); cok do cfg_obj = co
			}
			if fval, has_f := cfg_obj["format"]; has_f {
				if fobj, fok := json_obj(fval); fok {
					fw := json_f64(fobj["width"], fmt_w_rn)
					fh := json_f64(fobj["height"], fmt_h_rn)
					if fw > 50.0 && fh > 50.0 {
						fmt_w_rn = fw
						fmt_h_rn = fh
					}
				}
			}
			if bgval, has_bg := cfg_obj["background"]; has_bg {
				if bgobj, bgok := json_obj(bgval); bgok {
					if cval, has_c := bgobj["color"]; has_c {
						doc.style.paper_color = fmt_color_rgb(parse_rnote_color(cval, COLOR_WHITE))
					}
					if pcol, has_pc := bgobj["pattern_color"]; has_pc {
						doc.style.rule_color = fmt_color_rgb(parse_rnote_color(pcol, COLOR_RULE_DEFAULT))
					}
					pat := strings.to_lower(json_str(bgobj["pattern"], "none"), context.temp_allocator)
					switch pat {
					case "lines": doc.style.paper_type = .Ruled
					case "grid":  doc.style.paper_type = .Grid
					case "dots":  doc.style.paper_type = .Dotted
					case:         doc.style.paper_type = .Blank
					}
					if psz, has_psz := bgobj["pattern_size"]; has_psz {
						if px, py, pok := parse_rnote_vec2(psz); pok && py > 2.0 {
							doc.style.x_spacing_mm = f32(px / RNOTE_DPI * MM_PER_INCH)
							doc.style.y_spacing_mm = f32(py / RNOTE_DPI * MM_PER_INCH)
						}
					}
				}
			}
		}
	}

	w_mm := f32(fmt_w_rn / RNOTE_DPI * MM_PER_INCH)
	h_mm := f32(fmt_h_rn / RNOTE_DPI * MM_PER_INCH)
	doc.style.size_name, doc.style.width_mm, doc.style.height_mm = match_page_size(w_mm, h_mm)

	n_pages := max(1, int(math.ceil(doc_h_rn / fmt_h_rn)))
	for _ in 0..<n_pages {
		append(&doc.pages, Page{
			uuid     = gen_braced_uuid(),
			width_u  = f32(fmt_w_rn * U_PER_RNOTE),
			height_u = f32(fmt_h_rn * U_PER_RNOTE),
		})
	}

	ensure_page_for_y :: proc(doc: ^Document, y_rn, doc_y_rn, fmt_w_rn, fmt_h_rn: f64) -> (page_idx: int, local_y_rn: f64) {
		rel_y := max(0.0, y_rn - doc_y_rn)
		idx := int(math.floor(rel_y / fmt_h_rn))
		if idx < 0 do idx = 0
		if idx > 200 do idx = 200
		for len(doc.pages) <= idx {
			append(&doc.pages, Page{
				uuid     = gen_braced_uuid(),
				width_u  = f32(fmt_w_rn * U_PER_RNOTE),
				height_u = f32(fmt_h_rn * U_PER_RNOTE),
			})
		}
		return idx, rel_y - f64(idx) * fmt_h_rn
	}

	// Collect stroke components (can be an array of {value:...} or a JSON object map)
	raw_strokes := make([dynamic]json.Value, 0, 64, context.temp_allocator)
	if sc_val, has_sc := snap["stroke_components"]; has_sc {
		if sc_arr, is_a := json_arr(sc_val); is_a {
			for item in sc_arr {
				if io, iok := json_obj(item); iok {
					if val, hv := io["value"]; hv {
						append(&raw_strokes, val)
					} else {
						append(&raw_strokes, item)
					}
				}
			}
		} else if sc_obj, is_o := json_obj(sc_val); is_o {
			for _, item in sc_obj {
				append(&raw_strokes, item)
			}
		}
	}

	sid: i64 = 128
	for entry in raw_strokes {
		eo, eok := json_obj(entry)
		if !eok do continue

		// 1. BrushStroke
		if bs_val, has_bs := eo["brushstroke"]; has_bs {
			if bs, bsok := json_obj(bs_val); bsok {
				col, w_rn := parse_rnote_style(bs["style"])
				pts_rn := make([dynamic][2]f64, 0, 16, context.temp_allocator)
				if path_val, has_p := bs["path"]; has_p {
					if po, pok := json_obj(path_val); pok {
						if sx, sy, sok := parse_rnote_vec2(po["start"]); sok {
							append(&pts_rn, [2]f64{sx, sy})
						}
						if segs, has_s := json_arr(po["segments"]); has_s {
							for seg in segs {
								so, sok := json_obj(seg)
								if !sok do continue
								if lt, h1 := so["lineto"]; h1 {
									if lto, ok1 := json_obj(lt); ok1 {
										if x, y, ok2 := parse_rnote_vec2(lto["end"]); ok2 {
											append(&pts_rn, [2]f64{x, y})
										}
									}
								} else if qb, h2 := so["quadbezto"]; h2 {
									if qbo, ok1 := json_obj(qb); ok1 {
										if x, y, ok2 := parse_rnote_vec2(qbo["end"]); ok2 {
											append(&pts_rn, [2]f64{x, y})
										}
									}
								} else if cb, h3 := so["cubbezto"]; h3 {
									if cbo, ok1 := json_obj(cb); ok1 {
										if x, y, ok2 := parse_rnote_vec2(cbo["end"]); ok2 {
											append(&pts_rn, [2]f64{x, y})
										}
									}
								} else if dt, h4 := so["dot"]; h4 {
									if dto, ok1 := json_obj(dt); ok1 {
										if x, y, ok2 := parse_rnote_vec2(dto["element"]); ok2 {
											append(&pts_rn, [2]f64{x, y})
										}
									}
								}
							}
						}
					}
				}
				if len(pts_rn) > 0 {
					pidx, _ := ensure_page_for_y(&doc, pts_rn[0][1], doc_y_rn, fmt_w_rn, fmt_h_rn)
					page_top_rn := doc_y_rn + f64(pidx) * fmt_h_rn
					sid += 1
					st := Stroke{
						color          = col,
						width          = f32(max(0.4, w_rn * U_PER_RNOTE)),
						stroke_id      = sid,
						is_highlighter = col.a < 255,
					}
					for p in pts_rn {
						append(&st.points, Point{
							f32((p[0] - doc_x_rn) * U_PER_RNOTE),
							f32((p[1] - page_top_rn) * U_PER_RNOTE),
						})
					}
					append(&doc.pages[pidx].strokes, st)
				}
			}
		}

		// 2. ShapeStroke
		if ss_val, has_ss := eo["shapestroke"]; has_ss {
			if ss, ssok := json_obj(ss_val); ssok {
				col, w_rn := parse_rnote_style(ss["style"])
				if shp_val, has_sh := ss["shape"]; has_sh {
					if shp, shpok := json_obj(shp_val); shpok {
						if lv, hl := shp["line"]; hl {
							if lo, lok := json_obj(lv); lok {
								x0, y0, ok0 := parse_rnote_vec2(lo["start"])
								x1, y1, ok1 := parse_rnote_vec2(lo["end"])
								if ok0 && ok1 {
									pidx, _ := ensure_page_for_y(&doc, y0, doc_y_rn, fmt_w_rn, fmt_h_rn)
									top := doc_y_rn + f64(pidx) * fmt_h_rn
									append(&doc.pages[pidx].shapes, Shape{
										kind  = .Line,
										color = col,
										width = f32(max(0.4, w_rn * U_PER_RNOTE)),
										p0    = {f32((x0 - doc_x_rn) * U_PER_RNOTE), f32((y0 - top) * U_PER_RNOTE)},
										p1    = {f32((x1 - doc_x_rn) * U_PER_RNOTE), f32((y1 - top) * U_PER_RNOTE)},
									})
								}
							}
						} else if av, ha := shp["arrow"]; ha {
							if ao, aok := json_obj(av); aok {
								x0, y0, ok0 := parse_rnote_vec2(ao["start"])
								x1, y1, ok1 := parse_rnote_vec2(ao["tip"])
								if ok0 && ok1 {
									pidx, _ := ensure_page_for_y(&doc, y0, doc_y_rn, fmt_w_rn, fmt_h_rn)
									top := doc_y_rn + f64(pidx) * fmt_h_rn
									append(&doc.pages[pidx].shapes, Shape{
										kind  = .Arrow,
										color = col,
										width = f32(max(0.4, w_rn * U_PER_RNOTE)),
										p0    = {f32((x0 - doc_x_rn) * U_PER_RNOTE), f32((y0 - top) * U_PER_RNOTE)},
										p1    = {f32((x1 - doc_x_rn) * U_PER_RNOTE), f32((y1 - top) * U_PER_RNOTE)},
									})
								}
							}
						} else if ev, he := shp["ellipse"]; he {
							if eobj, eok2 := json_obj(ev); eok2 {
								radii_x, radii_y, rok2 := parse_rnote_vec2(eobj["radii"])
								cx, cy := 0.0, 0.0
								if tf, htf := json_obj(eobj["transform"]); htf {
									if aff, haff := json_arr(tf["affine"]); haff && len(aff) >= 6 {
										cx = json_f64(aff[4])
										cy = json_f64(aff[5])
									}
								}
								if rok2 && radii_x > 0 && radii_y > 0 {
									pidx, _ := ensure_page_for_y(&doc, cy, doc_y_rn, fmt_w_rn, fmt_h_rn)
									top := doc_y_rn + f64(pidx) * fmt_h_rn
									append(&doc.pages[pidx].shapes, Shape{
										kind  = .Ellipse,
										color = col,
										width = f32(max(0.4, w_rn * U_PER_RNOTE)),
										x     = f32((cx - radii_x - doc_x_rn) * U_PER_RNOTE),
										y     = f32((cy - radii_y - top) * U_PER_RNOTE),
										w     = f32(2.0 * radii_x * U_PER_RNOTE),
										h     = f32(2.0 * radii_y * U_PER_RNOTE),
									})
								}
							}
						} else if rv, hr := shp["rect"]; hr {
							if robj, rok2 := json_obj(rv); rok2 {
								hx, hy, okr := parse_rnote_vec2(robj["cuboid_half_extents"])
								if !okr {
									if cub, hc := json_obj(robj["cuboid"]); hc {
										hx, hy, okr = parse_rnote_vec2(cub["half_extents"])
									}
								}
								cx, cy := 0.0, 0.0
								if tf, htf := json_obj(robj["transform"]); htf {
									if aff, haff := json_arr(tf["affine"]); haff && len(aff) >= 6 {
										cx = json_f64(aff[4])
										cy = json_f64(aff[5])
									}
								}
								if okr && hx > 0 && hy > 0 {
									pidx, _ := ensure_page_for_y(&doc, cy, doc_y_rn, fmt_w_rn, fmt_h_rn)
									top := doc_y_rn + f64(pidx) * fmt_h_rn
									append(&doc.pages[pidx].shapes, Shape{
										kind  = .Rectangle,
										color = col,
										width = f32(max(0.4, w_rn * U_PER_RNOTE)),
										x     = f32((cx - hx - doc_x_rn) * U_PER_RNOTE),
										y     = f32((cy - hy - top) * U_PER_RNOTE),
										w     = f32(2.0 * hx * U_PER_RNOTE),
										h     = f32(2.0 * hy * U_PER_RNOTE),
									})
								}
							}
						}
					}
				}
			}
		}

		// 3. TextStroke
		if ts_val, has_ts := eo["textstroke"]; has_ts {
			if ts, tsok := json_obj(ts_val); tsok {
				txt := strings.trim_space(json_str(ts["text"], ""))
				if len(txt) > 0 {
					tx, ty := 20.0, 20.0
					if tf, htf := json_obj(ts["transform"]); htf {
						if aff, haff := json_arr(tf["affine"]); haff && len(aff) >= 6 {
							tx = json_f64(aff[4], 20.0)
							ty = json_f64(aff[5], 20.0)
						}
					}
					f_sz := 14.0
					f_fam := "Sans"
					f_col := COLOR_BLACK
					if tso, htso := json_obj(ts["text_style"]); htso {
						f_sz = json_f64(tso["font_size"], 14.0)
						f_fam = json_str(tso["font_family"], "Sans")
						f_col = parse_rnote_color(tso["color"], COLOR_BLACK)
					}
					pidx, local_y := ensure_page_for_y(&doc, ty, doc_y_rn, fmt_w_rn, fmt_h_rn)
					append(&doc.pages[pidx].texts, TextBox{
						x           = f32((tx - doc_x_rn) * U_PER_RNOTE),
						y           = f32(local_y * U_PER_RNOTE),
						w           = f32((fmt_w_rn - (tx - doc_x_rn)) * U_PER_RNOTE),
						h           = f32(max(24.0, f_sz * 2.0) * U_PER_RNOTE),
						text        = strings.clone(txt),
						font_family = strings.clone(f_fam),
						font_size   = f32(f_sz * 72.0 / RNOTE_DPI),
						font_weight = 400,
						color       = f_col,
					})
				}
			}
		}

		// 4. BitmapImage
		if bi_val, has_bi := eo["bitmapimage"]; has_bi {
			if bi, biok := json_obj(bi_val); biok {
				if img_obj, hi := json_obj(bi["image"]); hi {
					b64 := json_str(img_obj["data"], "")
					if len(b64) > 0 {
						if decoded, derr := base64.decode(b64); derr == nil && len(decoded) > 0 {
							cx, cy, hx, hy := 0.0, 0.0, 100.0, 100.0
							if rect_o, hro := json_obj(bi["rectangle"]); hro {
								if cub, hc := json_obj(rect_o["cuboid"]); hc {
									hx, hy, _ = parse_rnote_vec2(cub["half_extents"])
								}
								if tf, htf := json_obj(rect_o["transform"]); htf {
									if aff, haff := json_arr(tf["affine"]); haff && len(aff) >= 6 {
										cx = json_f64(aff[4])
										cy = json_f64(aff[5])
									}
								}
							}
							pidx, _ := ensure_page_for_y(&doc, cy, doc_y_rn, fmt_w_rn, fmt_h_rn)
							top := doc_y_rn + f64(pidx) * fmt_h_rn
							img_name := fmt.aprintf("%s.png", gen_braced_uuid(context.temp_allocator))
							doc.images[img_name] = decoded
							append(&doc.pages[pidx].images, ImageItem{
								name     = img_name,
								x        = f32((cx - hx - doc_x_rn) * U_PER_RNOTE),
								y        = f32((cy - hy - top) * U_PER_RNOTE),
								w        = f32(2.0 * hx * U_PER_RNOTE),
								h        = f32(2.0 * hy * U_PER_RNOTE),
								extra_f4 = 360.0,
							})
						}
					}
				}
			}
		}
	}

	return doc, true
}

// =====================================================================
// RNOTE (.rnote) WRITER
// =====================================================================

@(private = "file")
write_json_str :: proc(sb: ^strings.Builder, s: string) {
	strings.write_byte(sb, '"')
	for i in 0..<len(s) {
		ch := s[i]
		switch ch {
		case '"':  strings.write_string(sb, "\\\"")
		case '\\': strings.write_string(sb, "\\\\")
		case '\n': strings.write_string(sb, "\\n")
		case '\r': strings.write_string(sb, "\\r")
		case '\t': strings.write_string(sb, "\\t")
		case:
			if ch < 0x20 {
				fmt.sbprintf(sb, "\\u%04x", ch)
			} else {
				strings.write_byte(sb, ch)
			}
		}
	}
	strings.write_byte(sb, '"')
}

@(private = "file")
write_rnote_color :: proc(sb: ^strings.Builder, c: ColorRGBA) {
	fmt.sbprintf(sb, "{{\"r\":%.4f,\"g\":%.4f,\"b\":%.4f,\"a\":%.4f}}",
		f64(c.r) / 255.0, f64(c.g) / 255.0, f64(c.b) / 255.0, f64(c.a) / 255.0)
}

@(private = "file")
write_rnote_smooth_style :: proc(sb: ^strings.Builder, col: ColorRGBA, width_rn: f64) {
	fmt.sbprintf(sb, "{{\"smooth\":{{\"stroke_width\":%.3f,\"stroke_color\":", max(0.5, width_rn))
	write_rnote_color(sb, col)
	strings.write_string(sb, ",\"fill_color\":null,\"pressure_curve\":\"linear\"}}")
}

export_rnote :: proc(doc: ^Document, out_path: string, dark_override := false, light_override := false) -> bool {
	if len(doc.pages) == 0 do return false

	w0_u, h0_u := page_size_u(doc, 0)
	fmt_w_rn := w0_u * RNOTE_PER_U
	fmt_h_rn := h0_u * RNOTE_PER_U
	total_h_rn := fmt_h_rn * f64(len(doc.pages))

	paper_col, rule_col, _, is_dark := resolve_paper_colors(doc.style, dark_override, light_override)

	pat_name := "none"
	switch doc.style.paper_type {
	case .Blank:  pat_name = "none"
	case .Ruled:  pat_name = "lines"
	case .Grid:   pat_name = "grid"
	case .Dotted: pat_name = "dots"
	}
	pat_x := max(8.0, f64(doc.style.x_spacing_mm) / MM_PER_INCH * RNOTE_DPI)
	pat_y := max(8.0, f64(doc.style.y_spacing_mm) / MM_PER_INCH * RNOTE_DPI)

	sb := strings.builder_make(context.temp_allocator)
	strings.write_string(&sb, "{\"version\":\"0.11.0\",\"data\":{\"engine_snapshot\":{")

	// Document & config
	fmt.sbprintf(&sb, "\"document\":{{\"x\":0.0,\"y\":0.0,\"width\":%.3f,\"height\":%.3f,\"config\":{{", fmt_w_rn, total_h_rn)
	fmt.sbprintf(&sb, "\"format\":{{\"width\":%.3f,\"height\":%.3f,\"dpi\":%.1f,\"orientation\":\"portrait\",\"border_color\":{{\"r\":0.6,\"g\":0.6,\"b\":0.6,\"a\":1.0}},\"show_borders\":true,\"show_origin_indicator\":false}},",
		fmt_w_rn, fmt_h_rn, RNOTE_DPI)
	strings.write_string(&sb, "\"background\":{\"color\":")
	write_rnote_color(&sb, paper_col)
	fmt.sbprintf(&sb, ",\"pattern\":\"%s\",\"pattern_size\":[%.3f,%.3f],\"pattern_color\":", pat_name, pat_x, pat_y)
	write_rnote_color(&sb, rule_col)
	strings.write_string(&sb, "},\"layout\":\"continuous_vertical\",\"snap_positions\":false}},")

	// Camera
	strings.write_string(&sb, "\"camera\":{\"offset\":[0.0,0.0],\"size\":[1200.0,800.0],\"zoom\":1.0},")

	// Stroke components
	strings.write_string(&sb, "\"stroke_components\":[")
	count := 0

	emit_comma :: proc(sb: ^strings.Builder, count: ^int) {
		if count^ > 0 do strings.write_byte(sb, ',')
		count^ += 1
	}

	for i in 0..<len(doc.pages) {
		pg := &doc.pages[i]
		y_off_rn := f64(i) * fmt_h_rn

		// 1. Images
		for im in pg.images {
			data, has := doc.images[im.name]
			if !has || len(data) == 0 do continue
			b64 := base64.encode(data, allocator = context.temp_allocator)
			iw := f64(im.w) * RNOTE_PER_U
			ih := f64(im.h) * RNOTE_PER_U
			cx := f64(im.x) * RNOTE_PER_U + iw * 0.5
			cy := y_off_rn + f64(im.y) * RNOTE_PER_U + ih * 0.5
			emit_comma(&sb, &count)
			fmt.sbprintf(&sb, "{{\"bitmapimage\":{{\"image\":{{\"data\":\"%s\",\"pixel_width\":%d,\"pixel_height\":%d,\"memory_format\":\"png\"}},\"rectangle\":{{\"cuboid\":{{\"half_extents\":[%.3f,%.3f]}},\"transform\":{{\"affine\":[1.0,0.0,0.0,1.0,%.3f,%.3f]}}}}}}}}",
				b64, max(1, int(math.round(iw))), max(1, int(math.round(ih))),
				iw * 0.5, ih * 0.5, cx, cy)
		}

		// 2. BrushStrokes
		for sk in pg.strokes {
			if len(sk.points) == 0 do continue
			col := adapt_ink_color(sk.color, is_dark, light_override)
			w_rn := f64(sk.width) * RNOTE_PER_U
			emit_comma(&sb, &count)
			strings.write_string(&sb, "{\"brushstroke\":{\"path\":{\"start\":{\"pos\":[")
			p0 := sk.points[0]
			fmt.sbprintf(&sb, "%.3f,%.3f],\"pressure\":0.5}},\"segments\":[",
				f64(p0.x) * RNOTE_PER_U, y_off_rn + f64(p0.y) * RNOTE_PER_U)
			if len(sk.points) == 1 {
				fmt.sbprintf(&sb, "{{\"dot\":{{\"element\":{{\"pos\":[%.3f,%.3f],\"pressure\":0.5}}}}}}",
					f64(p0.x) * RNOTE_PER_U, y_off_rn + f64(p0.y) * RNOTE_PER_U)
			} else {
				for j in 1..<len(sk.points) {
					if j > 1 do strings.write_byte(&sb, ',')
					pt := sk.points[j]
					fmt.sbprintf(&sb, "{{\"lineto\":{{\"end\":{{\"pos\":[%.3f,%.3f],\"pressure\":0.5}}}}}}",
						f64(pt.x) * RNOTE_PER_U, y_off_rn + f64(pt.y) * RNOTE_PER_U)
				}
			}
			strings.write_string(&sb, "]},\"style\":")
			write_rnote_smooth_style(&sb, col, w_rn)
			strings.write_string(&sb, "}}")
		}

		// 3. ShapeStrokes
		for sh in pg.shapes {
			col := adapt_ink_color(sh.color, is_dark, light_override)
			w_rn := f64(sh.width) * RNOTE_PER_U
			emit_comma(&sb, &count)
			strings.write_string(&sb, "{\"shapestroke\":{\"shape\":")
			switch sh.kind {
			case .Line:
				fmt.sbprintf(&sb, "{{\"line\":{{\"start\":[%.3f,%.3f],\"end\":[%.3f,%.3f]}}}}",
					f64(sh.p0.x) * RNOTE_PER_U, y_off_rn + f64(sh.p0.y) * RNOTE_PER_U,
					f64(sh.p1.x) * RNOTE_PER_U, y_off_rn + f64(sh.p1.y) * RNOTE_PER_U)
			case .Arrow:
				fmt.sbprintf(&sb, "{{\"arrow\":{{\"start\":[%.3f,%.3f],\"tip\":[%.3f,%.3f]}}}}",
					f64(sh.p0.x) * RNOTE_PER_U, y_off_rn + f64(sh.p0.y) * RNOTE_PER_U,
					f64(sh.p1.x) * RNOTE_PER_U, y_off_rn + f64(sh.p1.y) * RNOTE_PER_U)
			case .Ellipse:
				rx := f64(sh.w) * 0.5 * RNOTE_PER_U
				ry := f64(sh.h) * 0.5 * RNOTE_PER_U
				cx := f64(sh.x) * RNOTE_PER_U + rx
				cy := y_off_rn + f64(sh.y) * RNOTE_PER_U + ry
				fmt.sbprintf(&sb, "{{\"ellipse\":{{\"radii\":[%.3f,%.3f],\"transform\":{{\"affine\":[1.0,0.0,0.0,1.0,%.3f,%.3f]}}}}}}",
					rx, ry, cx, cy)
			case .Rectangle:
				hx := f64(sh.w) * 0.5 * RNOTE_PER_U
				hy := f64(sh.h) * 0.5 * RNOTE_PER_U
				cx := f64(sh.x) * RNOTE_PER_U + hx
				cy := y_off_rn + f64(sh.y) * RNOTE_PER_U + hy
				fmt.sbprintf(&sb, "{{\"rect\":{{\"cuboid\":{{\"half_extents\":[%.3f,%.3f]}},\"transform\":{{\"affine\":[1.0,0.0,0.0,1.0,%.3f,%.3f]}}}}}}",
					hx, hy, cx, cy)
			}
			strings.write_string(&sb, ",\"style\":")
			write_rnote_smooth_style(&sb, col, w_rn)
			strings.write_string(&sb, "}}")
		}

		// 4. TextStrokes
		for tb in pg.texts {
			if len(tb.text) == 0 do continue
			col := adapt_ink_color(tb.color, is_dark, light_override)
			tx := f64(tb.x) * RNOTE_PER_U
			ty := y_off_rn + f64(tb.y) * RNOTE_PER_U
			f_sz := f64(tb.font_size > 1.0 ? tb.font_size : 14.0) * RNOTE_DPI / 72.0
			emit_comma(&sb, &count)
			strings.write_string(&sb, "{\"textstroke\":{\"text\":")
			write_json_str(&sb, tb.text)
			fmt.sbprintf(&sb, ",\"transform\":{{\"affine\":[1.0,0.0,0.0,1.0,%.3f,%.3f]}},\"text_style\":{{\"font_family\":", tx, ty)
			write_json_str(&sb, len(tb.font_family) > 0 ? tb.font_family : "Sans")
			fmt.sbprintf(&sb, ",\"font_size\":%.2f,\"color\":", f_sz)
			write_rnote_color(&sb, col)
			strings.write_string(&sb, "}}}")
		}
	}

	strings.write_string(&sb, "],\"chrono_components\":[")
	for k in 0..<count {
		if k > 0 do strings.write_byte(&sb, ',')
		fmt.sbprintf(&sb, "{{\"t\":%d}}", k)
	}
	fmt.sbprintf(&sb, "],\"trash_components\":[],\"chrono_counter\":%d}}}}}}", count)

	gz, gok := gzip_compress(transmute([]u8)strings.to_string(sb), context.temp_allocator)
	if !gok do return false
	return os.write_entire_file(out_path, gz) == nil
}
